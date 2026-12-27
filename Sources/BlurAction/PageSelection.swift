import Foundation

/// Page-number input ("1-5, 8, 1-181/4, 홀수") and copying chosen layers onto other pages.
extension PageWorkspace {
    enum PageSelectionError: LocalizedError, Equatable {
        case empty, invalid(String), outOfRange(String, Int)

        var errorDescription: String? {
            switch self {
            case .empty: return "쪽 번호를 입력하세요. 예: 1-5, 8, 12 · 1-181/4(4쪽마다)"
            case .invalid(let token):
                return "‘\(token)’은(는) 읽을 수 없습니다. 예: 1-5, 8, 12 · 1-181/4(4쪽마다) · 홀수 · 짝수 · 전체"
            case .outOfRange(let token, let count):
                return "‘\(token)’이(가) 문서 범위를 벗어납니다. 이 문서는 1쪽부터 \(count)쪽까지입니다."
            }
        }
    }

    /// Returns ascending zero-based page indices without duplicates.
    /// Accepts numbers, ranges (`3-7`, `3~7`), ranges with a step (`1-181/4` = 1, 5, 9, … up to 181)
    /// and the words 전체/홀수/짝수, separated by commas.
    static func parsePageSelection(_ text: String, pageCount: Int) throws -> [Int] {
        let tokens = text.split(whereSeparator: { ",，、;".contains($0) })
            .map { String($0.filter { !$0.isWhitespace }) }
            .filter { !$0.isEmpty }
        guard pageCount > 0, !tokens.isEmpty else { throw PageSelectionError.empty }
        var chosen = Set<Int>()
        for token in tokens {
            switch token.lowercased() {
            case "전체", "모두", "all": chosen.formUnion(0..<pageCount)
            case "홀수", "odd": chosen.formUnion(stride(from: 0, to: pageCount, by: 2))
            case "짝수", "even": chosen.formUnion(stride(from: 1, to: pageCount, by: 2))
            default:
                func number(_ part: Substring) -> Int? {
                    part.count <= 6 && !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
                }
                // "1-181/4": every 4th page of the range, counted from its first page.
                let stepped = token.split(separator: "/", omittingEmptySubsequences: false)
                let hasStep = stepped.count == 2
                let numbers = stepped[0].split(omittingEmptySubsequences: false,
                                               whereSeparator: { "-~–—".contains($0) }).map(number)
                guard stepped.count <= 2, numbers.count == 2 || (numbers.count == 1 && !hasStep),
                      !numbers.contains(nil), let step = hasStep ? number(stepped[1]) : 1, step >= 1,
                      let first = numbers[0], let last = numbers[numbers.count - 1], first <= last else {
                    throw PageSelectionError.invalid(token)
                }
                guard first >= 1, last <= pageCount else { throw PageSelectionError.outOfRange(token, pageCount) }
                chosen.formUnion(stride(from: first - 1, to: last, by: step))
            }
        }
        return chosen.sorted()
    }

    /// Adds layers of page `source` to the end of each target page and keeps what is
    /// already there. `ids == nil` copies every layer. A copy keeps its layer's id, so the
    /// same id on several pages marks one layer and its copies, and a saved project keeps
    /// that link (ids only have to be unique within a page). A page that already holds
    /// the id, or a layer with the same geometry and effect, is skipped. Groups get a new
    /// id per page. Each changed page gains one undo step.
    @discardableResult
    mutating func appendLayers(_ ids: Set<UUID>?, from source: Int,
                               to targets: [Int]) -> (layers: Int, pages: Int) {
        guard pages.indices.contains(source) else { return (0, 0) }
        let regions = pages[source].regions.filter { ids?.contains($0.shape.id) ?? true }
        let drawings = pages[source].drawings.filter { ids?.contains($0.id) ?? true }
        guard !regions.isEmpty || !drawings.isEmpty else { return (0, 0) }
        var changedPages = 0
        for index in Set(targets).sorted() where index != source && pages.indices.contains(index) {
            let before = Edit(regions: pages[index].regions, drawings: pages[index].drawings)
            let held = Self.layerIDs(pages[index])
            var groups: [UUID: UUID] = [:]
            func group(_ old: UUID?) -> UUID? {
                guard let old else { return nil }
                if groups[old] == nil { groups[old] = UUID() }
                return groups[old]
            }
            for region in regions where !held.contains(region.shape.id)
                && !before.regions.contains(where: { Self.sameLayer($0, region) }) {
                var copy = region
                copy.effect.groupID = group(region.effect.groupID)
                pages[index].regions.append(copy)
            }
            for drawing in drawings where !held.contains(drawing.id)
                && !before.drawings.contains(where: { Self.sameLayer($0, drawing) }) {
                var copy = drawing
                copy.groupID = group(drawing.groupID)
                pages[index].drawings.append(copy)
            }
            guard pages[index].regions.count != before.regions.count ||
                  pages[index].drawings.count != before.drawings.count else { continue }
            pages[index].undo.append(before)
            if pages[index].undo.count > EditHistory.limit { pages[index].undo.removeFirst() }
            pages[index].redo = []
            changedPages += 1
        }
        return (regions.count + drawings.count, changedPages)
    }

    private static func layerIDs(_ page: Page) -> Set<UUID> {
        Set(page.regions.map(\.shape.id) + page.drawings.map(\.id))
    }

    /// Ids of the given layers that another page than `source` holds too.
    private func heldElsewhere(_ ids: Set<UUID>, than source: Int) -> Set<UUID> {
        var found = Set<UUID>()
        for index in pages.indices where index != source {
            found.formUnion(ids.intersection(Self.layerIDs(pages[index])))
        }
        return found
    }

    /// Layers of page `source` that "apply to all pages" has not sent out yet. Sent means:
    /// sent in this session, or loaded from a project file in which another page holds the
    /// same id (the file cannot tell "all pages" from "some pages"). A layer this session
    /// added to chosen pages only is still unsent.
    func undistributedLayerIDs(on source: Int) -> Set<UUID> {
        guard pages.indices.contains(source) else { return [] }
        let unsent = Self.layerIDs(pages[source]).subtracting(distributedLayerIDs)
        return unsent.subtracting(heldElsewhere(unsent.intersection(reopenedLayerIDs), than: source))
    }

    /// "Apply to all pages": adds layers of page `source` to every other page and keeps
    /// what those pages hold, including their own later edits. `ids == nil` sends only the
    /// layers that were not sent before, so a second run carries just the work made since
    /// the first. Explicit ids are sent again on request, to the pages that no longer hold them.
    @discardableResult
    mutating func distributeLayers(_ ids: Set<UUID>?, from source: Int) -> (layers: Int, pages: Int) {
        let chosen = ids ?? undistributedLayerIDs(on: source)
        guard !chosen.isEmpty else { return (0, 0) }
        let result = appendLayers(chosen, from: source, to: Array(pages.indices))
        if result.layers > 0 { distributedLayerIDs.formUnion(chosen) }
        return result
    }

    /// Pages and layers that `removeLayersEverywhere` would touch for the same input.
    func layersEverywhere(matching ids: Set<UUID>, on source: Int) -> (layers: Int, pages: Int) {
        var copy = self
        return copy.removeLayersEverywhere(ids, from: source)
    }

    /// Removes the chosen layers of page `source` from every page: the layers themselves and
    /// their copies, which carry the same id also after a page moved or restyled its copy.
    /// Projects saved by 0.9.12 gave copies new ids. So a chosen layer that came from a
    /// project file and whose id no other page holds is also matched, among the layers of
    /// that file, by equal geometry and effect; layers made in this session are never
    /// matched that way. Other work stays, and each changed page gains one undo step.
    @discardableResult
    mutating func removeLayersEverywhere(_ ids: Set<UUID>, from source: Int) -> (layers: Int, pages: Int) {
        guard pages.indices.contains(source), !ids.isEmpty else { return (0, 0) }
        let regions = pages[source].regions.filter { ids.contains($0.shape.id) }
        let drawings = pages[source].drawings.filter { ids.contains($0.id) }
        guard !regions.isEmpty || !drawings.isEmpty else { return (0, 0) }
        let chosen = Set(regions.map(\.shape.id) + drawings.map(\.id))
        let reopened = reopenedLayerIDs
        let unlinked = chosen.intersection(reopened).subtracting(heldElsewhere(chosen, than: source))
        let sameRegions = regions.filter { unlinked.contains($0.shape.id) }
        let sameDrawings = drawings.filter { unlinked.contains($0.id) }
        var removed = 0, changedPages = 0
        for index in pages.indices {
            let before = Edit(regions: pages[index].regions, drawings: pages[index].drawings)
            pages[index].regions.removeAll {
                let region = $0
                return chosen.contains(region.shape.id) || (reopened.contains(region.shape.id)
                    && sameRegions.contains { Self.sameLayer($0, region) })
            }
            pages[index].drawings.removeAll {
                let drawing = $0
                return chosen.contains(drawing.id) || (reopened.contains(drawing.id)
                    && sameDrawings.contains { Self.sameLayer($0, drawing) })
            }
            let count = before.regions.count - pages[index].regions.count
                + before.drawings.count - pages[index].drawings.count
            guard count > 0 else { continue }
            pages[index].undo.append(before)
            if pages[index].undo.count > EditHistory.limit { pages[index].undo.removeFirst() }
            pages[index].redo = []
            removed += count
            changedPages += 1
        }
        return (removed, changedPages)
    }

    /// Page coordinates pass through canvas points and back when a page is shown, which can
    /// move a value by a rounding step; equal layers are compared within this distance.
    private static let sameDistance: CGFloat = 1e-6

    private static func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= sameDistance }
    private static func near(_ a: CGPoint, _ b: CGPoint) -> Bool { near(a.x, b.x) && near(a.y, b.y) }
    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        near(a.minX, b.minX) && near(a.minY, b.minY) && near(a.width, b.width) && near(a.height, b.height)
    }
    private static func near(_ a: [RegionKeyframe], _ b: [RegionKeyframe]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.time == $1.time && near($0.rect, $1.rect) }
    }

    /// Same geometry and effect, whatever the identity or group.
    static func sameLayer(_ a: ProjectFile.Region, _ b: ProjectFile.Region) -> Bool {
        switch (a.shape, b.shape) {
        case (.rectangle, .rectangle), (.ellipse, .ellipse):
            guard near(a.shape.boundingRect, b.shape.boundingRect) else { return false }
        case (.polygon(_, let p), .polygon(_, let q)):
            guard p.count == q.count, zip(p, q).allSatisfy({ near($0, $1) }) else { return false }
        default: return false
        }
        var x = a.effect, y = b.effect
        guard near(x.keyframes, y.keyframes), x.erasures.count == y.erasures.count else { return false }
        x.keyframes = []; y.keyframes = []
        x.erasures = []; y.erasures = []
        x.groupID = nil; y.groupID = nil
        return x == y
    }

    static func sameLayer(_ a: DrawingAnnotation, _ b: DrawingAnnotation) -> Bool {
        guard a.points.count == b.points.count, zip(a.points, b.points).allSatisfy({ near($0, $1) }),
              near(a.lineWidth, b.lineWidth), near(a.keyframes, b.keyframes),
              a.erasures.count == b.erasures.count else { return false }
        var x = a, y = b
        x.id = b.id; x.groupID = nil; y.groupID = nil
        x.points = []; y.points = []
        x.lineWidth = 0; y.lineWidth = 0
        x.keyframes = []; y.keyframes = []
        x.erasures = []; y.erasures = []
        return x == y
    }
}

extension RegionShape {
    /// The same geometry under another identity.
    func withID(_ id: UUID) -> RegionShape {
        switch self {
        case .rectangle(_, let origin, let size): return .rectangle(id: id, origin: origin, size: size)
        case .ellipse(_, let origin, let size): return .ellipse(id: id, origin: origin, size: size)
        case .polygon(_, let points): return .polygon(id: id, points: points)
        }
    }
}
