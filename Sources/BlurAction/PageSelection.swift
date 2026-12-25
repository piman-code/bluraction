import Foundation

/// Page-number input ("1-5, 8, 홀수") and copying chosen layers onto other pages.
extension PageWorkspace {
    enum PageSelectionError: LocalizedError, Equatable {
        case empty, invalid(String), outOfRange(String, Int)

        var errorDescription: String? {
            switch self {
            case .empty: return "쪽 번호를 입력하세요. 예: 1-5, 8, 12"
            case .invalid(let token):
                return "‘\(token)’은(는) 읽을 수 없습니다. 예: 1-5, 8, 12 · 홀수 · 짝수 · 전체"
            case .outOfRange(let token, let count):
                return "‘\(token)’이(가) 문서 범위를 벗어납니다. 이 문서는 1쪽부터 \(count)쪽까지입니다."
            }
        }
    }

    /// Returns ascending zero-based page indices without duplicates.
    /// Accepts numbers, ranges (`3-7`, `3~7`) and the words 전체/홀수/짝수, separated by commas.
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
                let parts = token.split(omittingEmptySubsequences: false, whereSeparator: { "-~–—".contains($0) })
                let numbers = parts.map { part -> Int? in
                    part.count <= 6 && !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
                }
                guard (1...2).contains(numbers.count), !numbers.contains(nil),
                      let first = numbers[0], let last = numbers[numbers.count - 1], first <= last else {
                    throw PageSelectionError.invalid(token)
                }
                guard first >= 1, last <= pageCount else { throw PageSelectionError.outOfRange(token, pageCount) }
                chosen.formUnion((first - 1)..<last)
            }
        }
        return chosen.sorted()
    }

    /// Adds layers of page `source` to the end of each target page and keeps what is
    /// already there. `ids == nil` copies every layer. Copies get new identities, so a
    /// page never holds one id twice; a layer the target already has (same geometry
    /// and effect) is skipped. Each changed page gains one undo step.
    @discardableResult
    mutating func appendLayers(_ ids: Set<UUID>?, from source: Int,
                               to targets: [Int]) -> (layers: Int, pages: Int) {
        var copies: [UUID: UUID] = [:]
        return appendLayers(ids, from: source, to: targets, copies: &copies)
    }

    /// Layers of page `source` that "apply to all pages" has not sent out yet.
    func undistributedLayerIDs(on source: Int) -> Set<UUID> {
        guard pages.indices.contains(source) else { return [] }
        return Set(pages[source].regions.map(\.shape.id) + pages[source].drawings.map(\.id))
            .subtracting(distributedLayerIDs)
    }

    /// "Apply to all pages": adds layers of page `source` to every other page and keeps
    /// what those pages hold, including their own later edits. `ids == nil` sends only the
    /// layers that were not sent before, so a second run carries just the work made since
    /// the first. Explicit ids are sent again on request. Sent layers and their copies are
    /// remembered for this session.
    @discardableResult
    mutating func distributeLayers(_ ids: Set<UUID>?, from source: Int) -> (layers: Int, pages: Int) {
        let chosen = ids ?? undistributedLayerIDs(on: source)
        guard !chosen.isEmpty else { return (0, 0) }
        var copies: [UUID: UUID] = [:]
        let result = appendLayers(chosen, from: source, to: Array(pages.indices), copies: &copies)
        if result.layers > 0 { distributedLayerIDs.formUnion(chosen.union(copies.keys)) }
        return result
    }

    /// The first layer a copy descends from; a layer that was never copied is its own origin.
    func layerOrigin(_ id: UUID) -> UUID { layerOrigins[id] ?? id }

    /// Pages and layers that `removeLayersEverywhere` would touch for the same input.
    func layersEverywhere(matching ids: Set<UUID>, on source: Int) -> (layers: Int, pages: Int) {
        var copy = self
        return copy.removeLayersEverywhere(ids, from: source)
    }

    /// Removes the chosen layers of page `source` from every page: the layers themselves,
    /// the copies made from them (also after a page moved or restyled its copy) and layers
    /// with the same geometry and effect. Other work stays, and each changed page gains
    /// one undo step.
    @discardableResult
    mutating func removeLayersEverywhere(_ ids: Set<UUID>, from source: Int) -> (layers: Int, pages: Int) {
        guard pages.indices.contains(source), !ids.isEmpty else { return (0, 0) }
        let regions = pages[source].regions.filter { ids.contains($0.shape.id) }
        let drawings = pages[source].drawings.filter { ids.contains($0.id) }
        guard !regions.isEmpty || !drawings.isEmpty else { return (0, 0) }
        let origins = Set((regions.map(\.shape.id) + drawings.map(\.id)).map(layerOrigin))
        let sameRegions = regions.map(Self.anonymous)
        let sameDrawings = drawings.map(Self.anonymous)
        let links = layerOrigins
        func origin(_ id: UUID) -> UUID { links[id] ?? id }
        var removed = 0, changedPages = 0
        for index in pages.indices {
            let before = Edit(regions: pages[index].regions, drawings: pages[index].drawings)
            pages[index].regions.removeAll {
                origins.contains(origin($0.shape.id)) || sameRegions.contains(Self.anonymous($0))
            }
            pages[index].drawings.removeAll {
                origins.contains(origin($0.id)) || sameDrawings.contains(Self.anonymous($0))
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

    private mutating func appendLayers(_ ids: Set<UUID>?, from source: Int, to targets: [Int],
                                       copies: inout [UUID: UUID]) -> (layers: Int, pages: Int) {
        defer { for (copy, original) in copies { layerOrigins[copy] = layerOrigin(original) } }
        guard pages.indices.contains(source) else { return (0, 0) }
        let regions = pages[source].regions.filter { ids?.contains($0.shape.id) ?? true }
        let drawings = pages[source].drawings.filter { ids?.contains($0.id) ?? true }
        guard !regions.isEmpty || !drawings.isEmpty else { return (0, 0) }
        var changedPages = 0
        for index in Set(targets).sorted() where index != source && pages.indices.contains(index) {
            let before = Edit(regions: pages[index].regions, drawings: pages[index].drawings)
            let existingRegions = before.regions.map(Self.anonymous)
            let existingDrawings = before.drawings.map(Self.anonymous)
            var groups: [UUID: UUID] = [:]
            func group(_ old: UUID?) -> UUID? {
                guard let old else { return nil }
                if groups[old] == nil { groups[old] = UUID() }
                return groups[old]
            }
            for region in regions where !existingRegions.contains(Self.anonymous(region)) {
                var copy = region
                copy.shape = region.shape.withID(UUID())
                copy.effect.groupID = group(region.effect.groupID)
                pages[index].regions.append(copy)
                copies[copy.shape.id] = region.shape.id
            }
            for drawing in drawings where !existingDrawings.contains(Self.anonymous(drawing)) {
                var copy = drawing
                copy.id = UUID()
                copy.groupID = group(drawing.groupID)
                pages[index].drawings.append(copy)
                copies[copy.id] = drawing.id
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

    private static let noID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    private static func anonymous(_ region: ProjectFile.Region) -> ProjectFile.Region {
        var copy = region
        copy.shape = region.shape.withID(noID)
        copy.effect.groupID = nil
        return copy
    }

    private static func anonymous(_ drawing: DrawingAnnotation) -> DrawingAnnotation {
        var copy = drawing
        copy.id = noID
        copy.groupID = nil
        return copy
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
