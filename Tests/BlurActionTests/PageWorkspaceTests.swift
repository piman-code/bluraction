import AppKit
import CoreImage
import CoreText
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import BlurAction

@Suite(.serialized)
struct PageWorkspaceTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("blur-pages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func image(at url: URL, color: CGColor) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8,
                                bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func redPixel(in url: URL, x: Int, y: Int) throws -> UInt8 {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let crop = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &bytes, width: 1, height: 1,
            bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes[0]
    }

    @Test
    func multipleImagesExportSeparatePNGsAndOneFlattenedPDF() throws {
        let dir = try directory()
        let first = dir.appendingPathComponent("first.png")
        let second = dir.appendingPathComponent("second.png")
        try image(at: first, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        try image(at: second, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        let before = try [Data(contentsOf: first), Data(contentsOf: second)]
        var workspace = try PageWorkspace.open([first, second])
        var effect = RegionEffect()
        effect.style = .solid
        effect.featherRadius = 0
        workspace.pages[0].regions = [ProjectFile.Region(
            shape: .rectangle(id: UUID(), origin: CGPoint(x: 0.1, y: 0.1),
                              size: CGSize(width: 0.4, height: 0.4)), effect: effect)]
        let projectURL = dir.appendingPathComponent("session.bluraction")
        let project = try MultiPageProjectFile.decode(MultiPageProjectFile.from(workspace, projectURL: projectURL).encoded())
        #expect(project.pages.count == 2)
        #expect(project.pages[0].regions.count == 1)
        let reopened = try project.workspace(relativeTo: projectURL)
        #expect(reopened.pages[0].regions.count == 1)
        #expect(reopened.pages[1].regions.isEmpty)

        let output = dir.appendingPathComponent("result.pdf")
        try workspace.exportPDF(to: output)
        #expect(PDFDocument(url: output)?.pageCount == 2)
        #expect(throws: (any Error).self) { try workspace.exportPDF(to: output) }
        let imageFolder = try #require(try workspace.exportImageFiles(near: output))
        let names = try FileManager.default.contentsOfDirectory(atPath: imageFolder.path)
        #expect(names.count == 2)
        #expect(names.allSatisfy { $0.hasSuffix("_blurred.png") })
        let firstOutput = imageFolder.appendingPathComponent("001_first_blurred.png")
        let secondOutput = imageFolder.appendingPathComponent("002_second_blurred.png")
        #expect(try redPixel(in: firstOutput, x: 20, y: 40) < 30)
        #expect(try redPixel(in: secondOutput, x: 20, y: 40) > 220)
        #expect(try Data(contentsOf: first) == before[0])
        #expect(try Data(contentsOf: second) == before[1])
    }

    private func twoPagePDF(at url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 160, height: 120)
        let writer = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for gray in [CGFloat(1), CGFloat(0.9)] {
            writer.beginPage(mediaBox: &box)
            writer.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
            writer.fill(box)
            writer.endPage()
        }
        writer.closePDF()
    }

    private func solidCover() -> ProjectFile.Region {
        var effect = RegionEffect()
        effect.style = .solid
        effect.featherRadius = 0
        return ProjectFile.Region(shape: .rectangle(id: UUID(), origin: CGPoint(x: 0.1, y: 0.1),
                                                    size: CGSize(width: 0.4, height: 0.4)), effect: effect)
    }

    @Test(arguments: [UTType.png, .jpeg, .heic, .tiff])
    func pdfAndImagePagesExportAsSelectedImageFormatIntoNewFolder(type: UTType) throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appendingPathComponent("contract.pdf")
        let photo = dir.appendingPathComponent("photo.png")
        try twoPagePDF(at: pdf)
        try image(at: photo, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        let originals = try [pdf, photo].map { try Data(contentsOf: $0) }
        var workspace = try PageWorkspace.open([pdf, photo])
        #expect(workspace.pages.count == 3)
        workspace.pages[0].regions = [solidCover()]
        workspace.pages[2].regions = [solidCover()]
        let ext = try #require(type.preferredFilenameExtension)
        let target = dir.appendingPathComponent("contract_blurred_\(ext)")
        var steps: [Int] = []
        let folder = try workspace.exportPageImages(into: target, type: type, quality: 0.92,
                                                    progress: { done, total in #expect(total == 3); steps.append(done) })
        #expect(steps == [1, 2, 3])
        #expect(folder.lastPathComponent == target.lastPathComponent)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["001_contract_p1_blurred.\(ext)", "002_contract_p2_blurred.\(ext)", "003_photo_blurred.\(ext)"])
        for name in names {
            let url = folder.appendingPathComponent(name)
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            #expect(CGImageSourceGetType(source) as String? == type.identifier)
            let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(decoded.width > 0 && decoded.height > 0)
        }
        // The covered photo is black inside the cover and white outside it.
        let coveredPhoto = folder.appendingPathComponent(names[2])
        #expect(try redPixel(in: coveredPhoto, x: 20, y: 40) < 40)
        #expect(try redPixel(in: coveredPhoto, x: 70, y: 5) > 200)
        // Never reuse or overwrite an existing folder.
        #expect(throws: PageWorkspace.WorkspaceError.destinationExists) {
            try workspace.exportPageImages(into: target, type: type, quality: 0.92)
        }
        #expect(try [pdf, photo].map { try Data(contentsOf: $0) } == originals)
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: dir.path)).contains { $0.hasPrefix(".blur-action-images-") })
    }

    @Test
    func cancelledPageImageExportPublishesNoFolder() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appendingPathComponent("pages.pdf")
        try twoPagePDF(at: pdf)
        var workspace = try PageWorkspace.open([pdf])
        workspace.pages[0].regions = [solidCover()]
        let namesBefore = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        var checks = 0
        #expect(throws: PageWorkspace.WorkspaceError.cancelled) {
            try workspace.exportPageImages(into: dir.appendingPathComponent("pages_blurred_png"), type: .png, quality: 1,
                                           isCancelled: { checks += 1; return checks > 1 })
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) == namesBefore,
                "No result folder or private staging directory may remain")
        #expect(throws: PageWorkspace.WorkspaceError.invalidInput) {
            try workspace.exportPageImages(into: dir.appendingPathComponent("as-pdf"), type: .pdf, quality: 1)
        }
    }

    @Test
    func cancellationAfterLastPDFCheckCannotPublishAndPreservesExistingFiles() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.png")
        try image(at: source, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        let sourceBytes = try Data(contentsOf: source)
        let existing = dir.appendingPathComponent("existing.pdf")
        let existingBytes = Data("existing output must remain unchanged".utf8)
        try existingBytes.write(to: existing, options: .withoutOverwriting)
        let namesBefore = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        let workspace = try PageWorkspace.open([source])
        let digest = try PageWorkspace.digest(of: source)
        let output = dir.appendingPathComponent("cancelled.pdf")
        var completed = 0, checks = 0
        var cancelRequested = false, completedBeforeCancellation = false
        // Capture a false snapshot, then request cancellation immediately after the
        // final pre-validation observation. The next observation must see true.
        #expect(throws: PageWorkspace.WorkspaceError.cancelled) {
            try workspace.exportPDF(to: output, progress: { current, _ in completed = current }, isCancelled: {
                let observed = cancelRequested
                checks += 1
                if checks == 2 {
                    completedBeforeCancellation = completed == workspace.pages.count
                    cancelRequested = true
                }
                return observed
            })
        }
        #expect(cancelRequested && completedBeforeCancellation && checks > 2)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) == namesBefore,
                "No published PDF or private staging file may remain")
        #expect(try Data(contentsOf: existing) == existingBytes)
        #expect(try Data(contentsOf: source) == sourceBytes)
        #expect(try PageWorkspace.digest(of: source) == digest)
    }

    @Test
    func cancellationAfterLastImageCheckCannotPublishAndPreservesExistingFolder() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.png")
        try image(at: source, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        let sourceBytes = try Data(contentsOf: source)
        let existingFolder = dir.appendingPathComponent("cancelled_images", isDirectory: true)
        try FileManager.default.createDirectory(at: existingFolder, withIntermediateDirectories: false)
        let existing = existingFolder.appendingPathComponent("existing.png")
        let existingBytes = Data("existing PNG must remain unchanged".utf8)
        try existingBytes.write(to: existing, options: .withoutOverwriting)
        let namesBefore = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        let workspace = try PageWorkspace.open([source])
        let digest = try PageWorkspace.digest(of: source)
        var checks = 0
        var cancelRequested = false
        // One image: this is its first and last processing observation. Cancel
        // after its false snapshot, while encoding/final validation still follows.
        #expect(throws: PageWorkspace.WorkspaceError.cancelled) {
            try workspace.exportImageFiles(near: dir.appendingPathComponent("cancelled.pdf"), isCancelled: {
                let observed = cancelRequested
                checks += 1
                if checks == 1 { cancelRequested = true }
                return observed
            })
        }
        #expect(cancelRequested && checks > 1)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) == namesBefore,
                "No new image folder or private staging directory may remain")
        #expect(try FileManager.default.contentsOfDirectory(atPath: existingFolder.path) == ["existing.png"])
        #expect(try Data(contentsOf: existing) == existingBytes)
        #expect(try Data(contentsOf: source) == sourceBytes)
        #expect(try PageWorkspace.digest(of: source) == digest)
    }

    @Test
    func changedSourceRequiresPageReviewBeforeExportOrProjectReopen() throws {
        let dir = try directory()
        let source = dir.appendingPathComponent("source.png")
        try image(at: source, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        let workspace = try PageWorkspace.open([source])
        let projectURL = dir.appendingPathComponent("session.bluraction")
        let saved = try MultiPageProjectFile.decode(
            MultiPageProjectFile.from(workspace, projectURL: projectURL).encoded())
        #expect(saved.pages[0].sourceSHA256?.count == 64)

        try image(at: source, color: .init(red: 0, green: 0, blue: 0, alpha: 1))
        let output = dir.appendingPathComponent("result.pdf")
        #expect(throws: PageWorkspace.WorkspaceError.sourceChanged) {
            try workspace.exportPDF(to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(throws: PageWorkspace.WorkspaceError.sourceChanged) {
            try saved.workspace(relativeTo: projectURL)
        }
    }

    @Test
    func retargetedParentSymlinkCannotBypassSourceCheck() throws {
        let dir = try directory()
        let firstFolder = dir.appendingPathComponent("first", isDirectory: true)
        let secondFolder = dir.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: firstFolder, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: false)
        try image(at: firstFolder.appendingPathComponent("page.png"), color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        try image(at: secondFolder.appendingPathComponent("page.png"), color: .init(red: 0, green: 0, blue: 0, alpha: 1))
        let alias = dir.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: firstFolder)
        let workspace = try PageWorkspace.open([alias.appendingPathComponent("page.png")])
        try FileManager.default.moveItem(at: alias, to: dir.appendingPathComponent("old-alias"))
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: secondFolder)
        let output = dir.appendingPathComponent("result.pdf")
        #expect(throws: PageWorkspace.WorkspaceError.sourceChanged) {
            try workspace.exportPDF(to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(throws: PageWorkspace.WorkspaceError.sourceChanged) {
            try MultiPageProjectFile.from(workspace, projectURL: dir.appendingPathComponent("session.bluraction"))
        }
    }

    @Test
    func pdfOpensAsIndividualPages() throws {
        let dir = try directory()
        let source = dir.appendingPathComponent("source.pdf")
        var media = CGRect(x: 0, y: 0, width: 100, height: 80)
        let context = try #require(CGContext(source as CFURL, mediaBox: &media, nil))
        for _ in 0..<3 {
            context.beginPage(mediaBox: &media)
            context.setFillColor(NSColor.white.cgColor)
            context.fill(media)
            let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
            let text = NSAttributedString(string: "SECRET", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                .foregroundColor: NSColor.black
            ])
            context.textPosition = CGPoint(x: 10, y: 30)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPage()
        }
        context.closePDF()
        #expect(PDFDocument(url: source)?.string?.contains("SECRET") == true)
        let workspace = try PageWorkspace.open([source])
        #expect(workspace.pages.count == 3)
        #expect(try workspace.image(at: 2).width > 0)
        let saved = try MultiPageProjectFile.decode(MultiPageProjectFile.from(
            workspace, projectURL: dir.appendingPathComponent("session.bluraction")).encoded())
        #expect(saved.pages[2].pdfPageIndex == 2)
        let output = dir.appendingPathComponent("flattened.pdf")
        try workspace.exportPDF(to: output)
        #expect(PDFDocument(url: output)?.pageCount == 3)
        #expect(PDFDocument(url: output)?.string?.contains("SECRET") != true)
    }

    /// PDFKit draws /Rotate and crop origins itself. Check asymmetric page
    /// geometry and independent corner colors so a rotated/cropped page cannot
    /// pass merely because it has nonempty pixels or a plausible aspect ratio.
    @Test(arguments: [0, 90, 180, 270])
    func pdfRotationAndCropPreserveEdgesAnnotationsAndExportGeometry(rotation: Int) throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let geometries = [
            (CGRect(x: 0, y: 0, width: 100, height: 160), CGRect(x: 0, y: 0, width: 100, height: 160)),
            (CGRect(x: 0, y: 0, width: 120, height: 180), CGRect(x: 10, y: 20, width: 100, height: 140)),
            (CGRect(x: 30, y: 40, width: 120, height: 180), CGRect(x: 40, y: 60, width: 100, height: 140))
        ]
        for (index, geometry) in geometries.enumerated() {
            let source = dir.appendingPathComponent("geometry-\(index).pdf")
            try geometryPDF(at: source, media: geometry.0, crop: geometry.1, rotation: rotation)
            let sourceBytes = try Data(contentsOf: source)
            var workspace = try PageWorkspace.open([source])
            let displayedSize = rotation % 180 == 0 ? geometry.1.size
                : CGSize(width: geometry.1.height, height: geometry.1.width)
            let original = try workspace.image(at: 0)
            #expect(original.width == Int(displayedSize.width * 3))
            #expect(original.height == Int(displayedSize.height * 3))
            try expectPDFGeometryMarkers(original, crop: geometry.1, rotation: rotation)

            var cover = RegionEffect.alwaysOn()
            cover.style = .solid; cover.featherRadius = 0
            workspace.pages[0].regions = [ProjectFile.Region(
                shape: .rectangle(id: UUID(), origin: CGPoint(x: 0.35, y: 0.18),
                                  size: CGSize(width: 0.1, height: 0.1)), effect: cover)]
            workspace.pages[0].drawings = [DrawingAnnotation(kind: .rectangle,
                points: [CGPoint(x: 0.7, y: 0.65), CGPoint(x: 0.8, y: 0.75)],
                color: NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1),
                lineWidth: 0.002, fillOpacity: 1)]
            let rendered = try workspace.renderedImage(at: 0, context: CIContext())
            #expect(rendered.width == original.width && rendered.height == original.height)
            try expectPDFGeometryMarkers(rendered, crop: geometry.1, rotation: rotation)
            expectPixel(rendered, normalized: CGPoint(x: 0.4, y: 0.23), equals: [0, 0, 0, 255])
            expectPixel(rendered, normalized: CGPoint(x: 0.75, y: 0.7), equals: [0, 255, 255, 255])

            let output = dir.appendingPathComponent("geometry-\(index)-output.pdf")
            try workspace.exportPDF(to: output)
            let page = try #require(PDFDocument(url: output)?.page(at: 0))
            #expect(page.bounds(for: .mediaBox).size == displayedSize)
            #expect(page.rotation == 0)
            let exported = try PageWorkspace.open([output]).image(at: 0)
            #expect(exported.width == original.width && exported.height == original.height)
            try expectPDFGeometryMarkers(exported, crop: geometry.1, rotation: rotation)
            expectPixel(exported, normalized: CGPoint(x: 0.4, y: 0.23), equals: [0, 0, 0, 255])
            expectPixel(exported, normalized: CGPoint(x: 0.75, y: 0.7), equals: [0, 255, 255, 255])
            #expect(try Data(contentsOf: source) == sourceBytes)
        }
    }

    @Test
    func ordinaryPDFNormalizedProjectEditsStillSaveAndRestore() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("ordinary.pdf")
        let box = CGRect(x: 0, y: 0, width: 100, height: 160)
        try geometryPDF(at: source, media: box, crop: box, rotation: 0)
        var workspace = try PageWorkspace.open([source])
        var effect = RegionEffect.alwaysOn(); effect.style = .solid; effect.featherRadius = 0
        workspace.pages[0].regions = [ProjectFile.Region(
            shape: .rectangle(id: UUID(), origin: CGPoint(x: 0.35, y: 0.18),
                              size: CGSize(width: 0.1, height: 0.1)), effect: effect)]
        workspace.pages[0].drawings = [DrawingAnnotation(kind: .rectangle,
            points: [CGPoint(x: 0.7, y: 0.65), CGPoint(x: 0.8, y: 0.75)],
            color: NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1),
            lineWidth: 0.002, fillOpacity: 1)]
        let projectURL = dir.appendingPathComponent("ordinary.bluraction")
        let project = try MultiPageProjectFile.from(workspace, projectURL: projectURL)
        try project.encoded().write(to: projectURL)
        let reopened = try MultiPageProjectFile.decode(Data(contentsOf: projectURL)).workspace(relativeTo: projectURL)
        #expect(reopened.pages[0].regions == workspace.pages[0].regions)
        #expect(reopened.pages[0].drawings == workspace.pages[0].drawings)
        let image = try reopened.renderedImage(at: 0, context: CIContext())
        try expectPDFGeometryMarkers(image, crop: box, rotation: 0)
        expectPixel(image, normalized: CGPoint(x: 0.4, y: 0.23), equals: [0, 0, 0, 255])
        expectPixel(image, normalized: CGPoint(x: 0.75, y: 0.7), equals: [0, 255, 255, 255])
    }

    @Test
    func legacyPDFEditsRequireReviewOnlyWhenTheirDisplayGeometryChanges() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cases: [(crop: CGRect, rotation: Int, affected: Bool)] = [
            (CGRect(x: 0, y: 0, width: 100, height: 160), 0, false),
            (CGRect(x: 0, y: 0, width: 100, height: 160), 180, false),
            (CGRect(x: 0, y: 0, width: 100, height: 100), 90, false),
            (CGRect(x: 0, y: 0, width: 100, height: 160), 90, true),
            (CGRect(x: 0, y: 0, width: 100, height: 160), 270, true),
            (CGRect(x: 10, y: 20, width: 100, height: 140), 0, true),
            (CGRect(x: 10, y: 20, width: 100, height: 140), 180, true)
        ]
        for (index, item) in cases.enumerated() {
            let source = dir.appendingPathComponent("legacy-\(index).pdf")
            let media = CGRect(x: 0, y: 0, width: max(100, item.crop.maxX), height: max(160, item.crop.maxY))
            try geometryPDF(at: source, media: media, crop: item.crop, rotation: item.rotation)
            let sourceHash = try PageWorkspace.digest(of: source)
            var workspace = try PageWorkspace.open([source])
            var effect = RegionEffect.alwaysOn(); effect.style = .solid; effect.featherRadius = 0
            workspace.pages[0].regions = [ProjectFile.Region(
                shape: .rectangle(id: UUID(), origin: CGPoint(x: 0.2, y: 0.2), size: CGSize(width: 0.2, height: 0.2)), effect: effect)]
            workspace.pages[0].drawings = [DrawingAnnotation(kind: .rectangle,
                points: [CGPoint(x: 0.6, y: 0.6), CGPoint(x: 0.8, y: 0.8)], lineWidth: 0.002)]
            let legacyURL = dir.appendingPathComponent("legacy-\(index).bluraction")
            let fixed = try MultiPageProjectFile.from(workspace, projectURL: legacyURL)
            #expect(fixed.pages[0].pdfGeometryVersion == 1)
            var legacy = fixed; legacy.pages[0].pdfGeometryVersion = nil
            let legacyBytes = try legacy.encoded(); try legacyBytes.write(to: legacyURL)
            let decodedLegacy = try MultiPageProjectFile.decode(Data(contentsOf: legacyURL))
            if item.affected {
                #expect(throws: PageWorkspace.WorkspaceError.legacyPDFEditsNeedReview) {
                    try decodedLegacy.workspace(relativeTo: legacyURL)
                }
                var drawingOnly = decodedLegacy; drawingOnly.pages[0].regions = []
                #expect(throws: PageWorkspace.WorkspaceError.legacyPDFEditsNeedReview) {
                    try drawingOnly.workspace(relativeTo: legacyURL)
                }
            } else {
                let restored = try decodedLegacy.workspace(relativeTo: legacyURL)
                #expect(restored.currentIndex == legacy.currentIndex)
                #expect(restored.pages[0].regions == legacy.pages[0].regions)
                #expect(restored.pages[0].drawings == legacy.pages[0].drawings)
            }
            var empty = legacy; empty.pages[0].regions = []; empty.pages[0].drawings = []
            #expect(try empty.workspace(relativeTo: legacyURL).pages[0].regions.isEmpty)
            let fixedRestored = try MultiPageProjectFile.decode(fixed.encoded()).workspace(relativeTo: legacyURL)
            #expect(fixedRestored.pages[0].regions == workspace.pages[0].regions)
            #expect(fixedRestored.pages[0].drawings == workspace.pages[0].drawings)
            let second = try MultiPageProjectFile.from(fixedRestored, projectURL: legacyURL)
            #expect(second.pages[0].pdfGeometryVersion == 1)
            #expect(try MultiPageProjectFile.decode(second.encoded()).workspace(relativeTo: legacyURL).pages.count == 1)
            #expect(try Data(contentsOf: legacyURL) == legacyBytes)
            #expect(try PageWorkspace.digest(of: source) == sourceHash)
            for version in [0, 2, -1] {
                var unknown = fixed; unknown.pages[0].pdfGeometryVersion = version
                #expect(throws: ProjectFile.ProjectError.invalidContent) { try MultiPageProjectFile.decode(unknown.encoded()) }
            }
        }
        let imageURL = dir.appendingPathComponent("image.png")
        try image(at: imageURL, color: NSColor.white.cgColor)
        var imageProject = try MultiPageProjectFile.from(PageWorkspace.open([imageURL]),
            projectURL: dir.appendingPathComponent("image.bluraction"))
        #expect(imageProject.pages[0].pdfGeometryVersion == nil)
        imageProject.pages[0].pdfGeometryVersion = 1
        #expect(throws: ProjectFile.ProjectError.invalidContent) { try MultiPageProjectFile.decode(imageProject.encoded()) }
    }

    @MainActor
    @Test
    func refusingAffectedLegacyPDFKeepsTheCurrentControllerWorkspace() throws {
        _ = NSApplication.shared
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("first.png"), second = dir.appendingPathComponent("second.png")
        try image(at: first, color: NSColor.white.cgColor); try image(at: second, color: NSColor.white.cgColor)
        var current = try PageWorkspace.open([first, second]); current.currentIndex = 1
        current.pages[1].regions = [ProjectFile.Region(
            shape: .rectangle(id: UUID(), origin: CGPoint(x: 0.2, y: 0.2), size: CGSize(width: 0.2, height: 0.2)), effect: .alwaysOn())]
        let currentURL = dir.appendingPathComponent("current.bluraction")
        let currentProject = try MultiPageProjectFile.from(current, projectURL: currentURL)
        let affectedSource = dir.appendingPathComponent("rotated.pdf")
        try geometryPDF(at: affectedSource, media: CGRect(x: 0, y: 0, width: 100, height: 160),
                        crop: CGRect(x: 0, y: 0, width: 100, height: 160), rotation: 90)
        var affected = try MultiPageProjectFile.from(PageWorkspace.open([affectedSource]),
            projectURL: dir.appendingPathComponent("affected.bluraction"))
        affected.pages[0].regions = current.pages[1].regions; affected.pages[0].pdfGeometryVersion = nil
        let controller = MainWindowController(); controller.showWindow(nil)
        defer { controller.close() }
        try controller.openWorkspaceProject(currentProject, relativeTo: currentURL)
        let container = try #require(controller.window?.contentViewController as? MainContainerViewController)
        #expect(container.pageLabel.stringValue == "2 / 2")
        #expect(throws: PageWorkspace.WorkspaceError.legacyPDFEditsNeedReview) {
            try controller.openWorkspaceProject(affected, relativeTo: dir.appendingPathComponent("affected.bluraction"))
        }
        #expect(container.pageLabel.stringValue == "2 / 2")
        #expect(container.canvas.regionsBinding?().map(\.id) == current.pages[1].regions.map { $0.shape.id })
        let savedURL = dir.appendingPathComponent("still-current.bluraction")
        try controller.saveWorkspaceProject(to: savedURL)
        let preserved = try MultiPageProjectFile.decode(Data(contentsOf: savedURL))
        #expect(preserved.title == current.title && preserved.currentIndex == 1 && preserved.pages.count == 2)
        #expect(preserved.pages.allSatisfy { $0.pdfPageIndex == nil && $0.pdfGeometryVersion == nil })
        #expect(preserved.pages[1].regions.map { $0.shape.id } == current.pages[1].regions.map { $0.shape.id })
    }

    private func geometryPDF(at url: URL, media: CGRect, crop: CGRect, rotation: Int) throws {
        var box = media
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPage(mediaBox: &box)
        context.setFillColor(NSColor.white.cgColor); context.fill(media)
        let squares = [
            CGRect(x: crop.minX + 3, y: crop.minY + 3, width: 10, height: 10),
            CGRect(x: crop.maxX - 13, y: crop.minY + 3, width: 10, height: 10),
            CGRect(x: crop.minX + 3, y: crop.maxY - 13, width: 10, height: 10),
            CGRect(x: crop.maxX - 13, y: crop.maxY - 13, width: 10, height: 10)
        ]
        let colors = [NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1),
                      NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
                      NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1),
                      NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)]
        for (square, color) in zip(squares, colors) {
            context.setFillColor(color.cgColor); context.fill(square)
        }
        context.endPage(); context.closePDF()
        let document = try #require(PDFDocument(url: url))
        let page = try #require(document.page(at: 0))
        page.setBounds(crop, for: .cropBox); page.rotation = rotation
        let annotation = PDFAnnotation(bounds: CGRect(x: crop.midX - 6, y: crop.midY - 6, width: 12, height: 12),
                                       forType: .square, withProperties: nil)
        annotation.color = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        annotation.interiorColor = annotation.color
        page.addAnnotation(annotation)
        #expect(document.write(to: url))
    }

    private func expectPDFGeometryMarkers(_ image: CGImage, crop: CGRect, rotation: Int) throws {
        let positions = [CGPoint(x: 8, y: 8), CGPoint(x: crop.width - 8, y: 8),
                         CGPoint(x: 8, y: crop.height - 8), CGPoint(x: crop.width - 8, y: crop.height - 8),
                         CGPoint(x: crop.width / 2, y: crop.height / 2)]
        let colors = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255], [255, 255, 0, 255], [255, 0, 255, 255]]
        let displaySize = rotation % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
        for (point, color) in zip(positions, colors) {
            let rotated: CGPoint
            switch rotation {
            case 90: rotated = CGPoint(x: point.y, y: crop.width - point.x)
            case 180: rotated = CGPoint(x: crop.width - point.x, y: crop.height - point.y)
            case 270: rotated = CGPoint(x: crop.height - point.y, y: point.x)
            default: rotated = point
            }
            expectPixel(image, normalized: CGPoint(x: rotated.x / displaySize.width, y: rotated.y / displaySize.height), equals: color)
        }
    }

    private func expectPixel(_ image: CGImage, normalized point: CGPoint, equals expected: [Int]) {
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes { data in
            CIContext().render(CIImage(cgImage: image), toBitmap: data.baseAddress!, rowBytes: 4,
                               bounds: CGRect(x: floor(point.x * CGFloat(image.width)), y: floor(point.y * CGFloat(image.height)), width: 1, height: 1),
                               format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        #expect(zip(bytes.map(Int.init), expected).allSatisfy { abs($0 - $1) <= 2 })
    }

    @MainActor
    @Test
    func switchingPagesKeepsEachPagesEditsAndUndoHistory() throws {
        _ = NSApplication.shared
        let dir = try directory()
        let first = dir.appendingPathComponent("a.png")
        let second = dir.appendingPathComponent("b.png")
        try image(at: first, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        try image(at: second, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(pasteboard.writeObjects([first as NSURL, second as NSURL]))
        #expect(VideoCanvasView.supportedDroppedURLs(from: pasteboard)?.count == 2)
        let controller = MainWindowController()
        controller.showWindow(nil)
        defer { controller.close() }
        controller.load(urls: [first, second])
        let container = try #require(controller.window?.contentViewController as? MainContainerViewController)
        #expect(container.pageLabel.stringValue == "1 / 2")
        #expect(container.canvas.regionsBinding?().count == 0)
        controller.perform(NSSelectorFromString("addRegionTapped"))
        #expect(container.canvas.regionsBinding?().count == 1)
        click(container.nextPageButton)
        #expect(container.pageLabel.stringValue == "2 / 2")
        #expect(container.canvas.regionsBinding?().count == 0)
        click(container.previousPageButton)
        #expect(container.canvas.regionsBinding?().count == 1)
        controller.perform(NSSelectorFromString("undoTapped"))
        #expect(container.canvas.regionsBinding?().count == 0)
        controller.perform(NSSelectorFromString("addRegionTapped"))
        controller.applyCurrentPageToAll()
        click(container.nextPageButton)
        #expect(container.canvas.regionsBinding?().count == 1)
        controller.perform(NSSelectorFromString("addRegionTapped"))
        #expect(container.canvas.regionsBinding?().count == 2)
        click(container.previousPageButton)
        #expect(container.canvas.regionsBinding?().count == 1)
    }

    @MainActor
    @Test
    func windowControlsNavigatePDFAndMultipleImages() throws {
        _ = NSApplication.shared
        let dir = try directory()
        let pdfURL = dir.appendingPathComponent("visual-pages.pdf")
        var media = CGRect(x: 0, y: 0, width: 600, height: 800)
        let pdf = try #require(CGContext(pdfURL as CFURL, mediaBox: &media, nil))
        for index in 1...3 {
            pdf.beginPage(mediaBox: &media)
            pdf.setFillColor(NSColor.white.cgColor)
            pdf.fill(media)
            pdf.setFillColor(NSColor.systemRed.cgColor)
            pdf.fill(CGRect(x: 100, y: 570, width: 180, height: 90))
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: "SYNTHETIC PDF PAGE \(index)", attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String):
                        CTFontCreateWithName("Helvetica" as CFString, 24, nil)
                ]))
            pdf.textPosition = CGPoint(x: 60, y: 680)
            CTLineDraw(line, pdf)
            pdf.endPage()
        }
        pdf.closePDF()
        let images = (1...3).map { dir.appendingPathComponent("visual-\($0).png") }
        for (index, url) in images.enumerated() {
            try image(at: url, color: CGColor(red: CGFloat(index) / 4,
                                              green: 0.7, blue: 0.9, alpha: 1))
        }

        let controller = MainWindowController()
        controller.showWindow(nil)
        defer { controller.close() }
        let container = try #require(controller.window?.contentViewController as? MainContainerViewController)
        controller.load(urls: [pdfURL])
        #expect(container.pageLabel.stringValue == "1 / 3")
        let pdfWindowSize = try #require(controller.window?.contentView?.bounds.size)
        controller.perform(NSSelectorFromString("addRegionTapped"))
        click(container.nextPageButton)
        #expect(container.pageLabel.stringValue == "2 / 3")
        #expect(controller.window?.contentView?.bounds.size == pdfWindowSize)
        #expect(container.canvas.regionsBinding?().isEmpty == true)
        click(container.previousPageButton)
        controller.applyCurrentPageToAll()
        click(container.nextPageButton)
        #expect(container.canvas.regionsBinding?().count == 1)
        controller.perform(NSSelectorFromString("addRegionTapped"))
        #expect(container.canvas.regionsBinding?().count == 2)
        captureWindow(controller.window, name: "pdf-page-two")
        click(container.nextPageButton)
        #expect(container.canvas.regionsBinding?().count == 1)
        let pdfProjectURL = dir.appendingPathComponent("pdf-session.bluraction")
        try controller.saveWorkspaceProject(to: pdfProjectURL)
        #expect(throws: (any Error).self) { try controller.saveWorkspaceProject(to: pdfProjectURL) }
        let reopenedPDFProject = try MultiPageProjectFile.decode(Data(contentsOf: pdfProjectURL))
        let reopenedController = MainWindowController()
        reopenedController.showWindow(nil)
        defer { reopenedController.close() }
        try reopenedController.openWorkspaceProject(reopenedPDFProject, relativeTo: pdfProjectURL)
        let reopenedContainer = try #require(reopenedController.window?.contentViewController as? MainContainerViewController)
        #expect(reopenedContainer.pageLabel.stringValue == "3 / 3")
        #expect(reopenedContainer.canvas.regionsBinding?().count == 1)
        click(reopenedContainer.previousPageButton)
        #expect(reopenedContainer.canvas.regionsBinding?().count == 2)
        let pdfResult = dir.appendingPathComponent("pdf-result.pdf")
        try reopenedPDFProject.workspace(relativeTo: pdfProjectURL).exportPDF(to: pdfResult)
        #expect(PDFDocument(url: pdfResult)?.pageCount == 3)

        controller.load(urls: images)
        #expect(container.pageLabel.stringValue == "1 / 3")
        let imageWindowSize = try #require(controller.window?.contentView?.bounds.size)
        #expect(imageWindowSize.height >= min(760, (NSScreen.main?.visibleFrame.height ?? 760) - 80))
        controller.perform(NSSelectorFromString("addRegionTapped"))
        controller.applyCurrentPageToAll()
        click(container.nextPageButton)
        #expect(container.canvas.regionsBinding?().count == 1)
        #expect(controller.window?.contentView?.bounds.size == imageWindowSize)
        captureWindow(controller.window, name: "image-page-two")
        let imageProjectURL = dir.appendingPathComponent("image-session.bluraction")
        try controller.saveWorkspaceProject(to: imageProjectURL)
        let reopenedImageProject = try MultiPageProjectFile.decode(Data(contentsOf: imageProjectURL))
        try reopenedController.openWorkspaceProject(reopenedImageProject, relativeTo: imageProjectURL)
        #expect(reopenedContainer.pageLabel.stringValue == "2 / 3")
        #expect(reopenedContainer.canvas.regionsBinding?().count == 1)
        let imageWorkspace = try reopenedImageProject.workspace(relativeTo: imageProjectURL)
        let imageResult = dir.appendingPathComponent("image-result.pdf")
        try imageWorkspace.exportPDF(to: imageResult)
        #expect(PDFDocument(url: imageResult)?.pageCount == 3)
        let imageFolder = try #require(try imageWorkspace.exportImageFiles(near: imageResult))
        #expect(try FileManager.default.contentsOfDirectory(atPath: imageFolder.path).count == 3)
    }

    @MainActor
    private func captureWindow(_ window: NSWindow?, name: String) {
        guard let destination = ProcessInfo.processInfo.environment["BLURACTION_GUI_CAPTURE_DIR"],
              let view = window?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.displayIfNeeded()
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        let output = URL(fileURLWithPath: destination, isDirectory: true)
            .appendingPathComponent("\(name)-\(UUID().uuidString).png")
        try? data.write(to: output)
    }

    @Test
    func pageSelectionTextBecomesPageIndices() throws {
        #expect(try PageWorkspace.parsePageSelection("1-3, 8, 2", pageCount: 10) == [0, 1, 2, 7])
        #expect(try PageWorkspace.parsePageSelection(" 4 ~ 5 ，10", pageCount: 10) == [3, 4, 9])
        #expect(try PageWorkspace.parsePageSelection("홀수", pageCount: 5) == [0, 2, 4])
        #expect(try PageWorkspace.parsePageSelection("짝수, 1", pageCount: 5) == [0, 1, 3])
        #expect(try PageWorkspace.parsePageSelection("전체", pageCount: 3) == [0, 1, 2])
        // A range with a step: every 4th page counted from the first page of the range.
        #expect(try PageWorkspace.parsePageSelection("1-181/4", pageCount: 200) == Array(stride(from: 0, through: 180, by: 4)))
        #expect(try PageWorkspace.parsePageSelection("2~10/3, 9", pageCount: 10) == [1, 4, 7, 8])
        #expect(try PageWorkspace.parsePageSelection("3-4/9", pageCount: 5) == [2])
        #expect(try PageWorkspace.parsePageSelection("1-5/1", pageCount: 5) == [0, 1, 2, 3, 4])
        #expect(throws: PageWorkspace.PageSelectionError.outOfRange("1-9/4", 5)) {
            try PageWorkspace.parsePageSelection("1-9/4", pageCount: 5)
        }
        #expect(throws: PageWorkspace.PageSelectionError.empty) {
            try PageWorkspace.parsePageSelection(" , ", pageCount: 5)
        }
        #expect(throws: PageWorkspace.PageSelectionError.outOfRange("6", 5)) {
            try PageWorkspace.parsePageSelection("1, 6", pageCount: 5)
        }
        #expect(throws: PageWorkspace.PageSelectionError.outOfRange("0-2", 5)) {
            try PageWorkspace.parsePageSelection("0-2", pageCount: 5)
        }
        for bad in ["5-3", "a", "1-", "-2", "1-2-3", "1.5", "9999999", "1-5/0", "1-5/", "5/2", "1-5/2/2", "/2", "1-5/a"] {
            #expect(throws: PageWorkspace.PageSelectionError.invalid(bad)) {
                try PageWorkspace.parsePageSelection(bad, pageCount: 5)
            }
        }
    }

    /// Every document that opens must also export: the total covers the page limit
    /// at the per-page render limit. (A 5억 total used to stop A4 PDFs near 110 pages.)
    @Test
    func exportPixelBudgetCoversEveryOpenablePage() {
        #expect(PageWorkspace.maximumExportPixels == PageWorkspace.maximumPages * PageWorkspace.maximumPagePixels)
        #expect(PageWorkspace.maximumPages == 1000)
        #expect(PageWorkspace.maximumExportPixels >= PageWorkspace.maximumPages * 1785 * 2526)
        for error in [PageWorkspace.WorkspaceError.resourceLimit, .pdfTooLarge, .imageTooLarge,
                      .sourcesTooLarge, .outputTooLarge] {
            #expect(error.errorDescription?.isEmpty == false)
        }
        #expect(Set([PageWorkspace.WorkspaceError.resourceLimit, .pdfTooLarge, .imageTooLarge,
                     .sourcesTooLarge, .outputTooLarge].map(\.errorDescription)).count == 5)
    }

    /// Slow (renders 150 A4 pages at 3x), so it only runs on request:
    /// `BLURACTION_LONG_EXPORT=1 ./scripts/test.sh --filter PageWorkspaceTests`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BLURACTION_LONG_EXPORT"] == "1"))
    func longA4DocumentExportsPastTheFormerPixelBudget() throws {
        let dir = try directory()
        let source = dir.appendingPathComponent("long.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
        for page in 0..<150 {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 1, green: CGFloat(page) / 150, blue: 0, alpha: 1))
            context.fill(CGRect(x: 100, y: 100, width: 200, height: 200))
            context.endPDFPage()
        }
        context.closePDF()
        var workspace = try PageWorkspace.open([source])
        #expect(workspace.pages.count == 150)
        workspace.pages[0].regions = [solidCover()]
        _ = workspace.appendLayers(nil, from: 0, to: Array(1..<150))
        let output = dir.appendingPathComponent("long_blurred.pdf")
        try workspace.exportPDF(to: output)
        #expect(PDFDocument(url: output)?.pageCount == 150)
    }

    @Test
    func appendingLayersKeepsExistingWorkAndCanBeUndonePerPage() throws {
        let url = URL(fileURLWithPath: "/nonexistent/a.png")
        var first = solidCover()
        var second = solidCover()
        second.shape = .ellipse(id: UUID(), origin: CGPoint(x: 0.5, y: 0.5), size: CGSize(width: 0.2, height: 0.2))
        let group = UUID()
        first.effect.groupID = group
        second.effect.groupID = group
        let existing = ProjectFile.Region(
            shape: .rectangle(id: UUID(), origin: CGPoint(x: 0.7, y: 0.1), size: CGSize(width: 0.1, height: 0.1)),
            effect: RegionEffect())
        var workspace = PageWorkspace(pages: [
            .init(source: .image(url), regions: [first, second]),
            .init(source: .image(url), regions: [existing]),
            .init(source: .image(url)),
        ], title: "t")

        let result = workspace.appendLayers(nil, from: 0, to: [0, 1, 2, 2, 9])
        #expect(result.layers == 2 && result.pages == 2)
        #expect(workspace.pages[0].regions == [first, second])
        #expect(workspace.pages[1].regions.count == 3)
        #expect(workspace.pages[1].regions[0] == existing)
        let copies = Array(workspace.pages[1].regions.dropFirst())
        #expect(copies.map(\.shape.boundingRect) == [first, second].map(\.shape.boundingRect))
        // A copy keeps its layer's id: the same id on several pages is one layer and its copies.
        #expect(copies.map(\.shape.id) == [first.shape.id, second.shape.id])
        #expect(copies[0].effect.groupID == copies[1].effect.groupID)
        #expect(copies[0].effect.groupID != nil && copies[0].effect.groupID != group)
        #expect(workspace.pages[1].undo.count == 1)
        #expect(workspace.pages[1].undo[0].regions == [existing])
        #expect(workspace.pages[2].undo.count == 1 && workspace.pages[2].undo[0].regions.isEmpty)

        // The same request again adds nothing and leaves no extra undo step.
        let again = workspace.appendLayers(nil, from: 0, to: [1, 2])
        #expect(again.pages == 0)
        #expect(workspace.pages[1].regions.count == 3 && workspace.pages[1].undo.count == 1)

        // Only the chosen layer is copied.
        var single = PageWorkspace(pages: [
            .init(source: .image(url), regions: [first, second]), .init(source: .image(url)),
        ], title: "t")
        let one = single.appendLayers([second.shape.id], from: 0, to: [1])
        #expect(one.layers == 1 && one.pages == 1)
        #expect(single.pages[1].regions.map(\.shape.boundingRect) == [second.shape.boundingRect])
    }

    @Test
    func applyingToAllPagesSendsOnlyNewLayersAndKeepsManualPageEdits() throws {
        let url = try directory().appendingPathComponent("p.png")
        try image(at: url, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        func cover(_ x: CGFloat) -> ProjectFile.Region {
            ProjectFile.Region(shape: .rectangle(id: UUID(), origin: CGPoint(x: x, y: 0.1),
                                                 size: CGSize(width: 0.1, height: 0.1)), effect: RegionEffect())
        }
        let first = cover(0.1)
        var workspace = PageWorkspace(pages: [
            .init(source: .image(url), regions: [first]), .init(source: .image(url)), .init(source: .image(url)),
        ], title: "t")
        let one = workspace.distributeLayers(nil, from: 0)
        #expect(one.layers == 1 && one.pages == 2)

        // Manual work on the other pages: page 2 moves its copy, page 3 deletes it.
        let moved = cover(0.6)
        workspace.pages[1].regions = [moved]
        workspace.pages[2].regions = []

        // Nothing new yet: a second run changes no page.
        #expect(workspace.distributeLayers(nil, from: 0) == (0, 0))

        let second = cover(0.3)
        workspace.pages[0].regions.append(second)
        let two = workspace.distributeLayers(nil, from: 0)
        #expect(two.layers == 1 && two.pages == 2)
        #expect(workspace.pages[0].regions == [first, second])
        #expect(workspace.pages[1].regions.map(\.shape.boundingRect) == [moved, second].map(\.shape.boundingRect))
        #expect(workspace.pages[2].regions.map(\.shape.boundingRect) == [second.shape.boundingRect])
        #expect(workspace.pages[1].undo.last?.regions == [moved])

        // A copy on another page counts as sent, so applying from that page resends nothing.
        #expect(workspace.distributeLayers(nil, from: 2) == (0, 0))
        // Choosing a sent layer sends it again on request.
        let again = workspace.distributeLayers([first.shape.id], from: 0)
        #expect(again.layers == 1 && again.pages == 2)
        #expect(workspace.pages[2].regions.count == 2)

        // Drawings (shapes, arrows, text) follow the same rule as covers.
        let arrow = DrawingAnnotation(kind: .arrow, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.4, y: 0.4)])
        workspace.pages[0].drawings = [arrow]
        #expect(workspace.distributeLayers(nil, from: 0).layers == 1)
        let own = DrawingAnnotation(kind: .line, points: [CGPoint(x: 0.2, y: 0.8), CGPoint(x: 0.9, y: 0.8)])
        workspace.pages[1].drawings = [own]
        let box = DrawingAnnotation(kind: .rectangle, points: [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.7, y: 0.7)])
        workspace.pages[0].drawings.append(box)
        let drawn = workspace.distributeLayers(nil, from: 0)
        #expect(drawn.layers == 1 && drawn.pages == 2)
        #expect(workspace.pages[1].drawings.map(\.kind) == [.line, .rectangle])
        #expect(workspace.pages[1].drawings[0] == own)
        #expect(workspace.pages[2].drawings.map(\.kind) == [.arrow, .rectangle])
        #expect(workspace.pages[1].regions.count == 3 && workspace.pages[2].regions.count == 2)
    }

    @Test
    func removingFromAllPagesTakesTheLayerAndItsCopiesAndKeepsOtherWork() throws {
        let url = try directory().appendingPathComponent("p.png")
        try image(at: url, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        func cover(_ x: CGFloat) -> ProjectFile.Region {
            ProjectFile.Region(shape: .rectangle(id: UUID(), origin: CGPoint(x: x, y: 0.1),
                                                 size: CGSize(width: 0.1, height: 0.1)), effect: RegionEffect())
        }
        let first = cover(0.1), second = cover(0.3)
        let arrow = DrawingAnnotation(kind: .arrow, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.4, y: 0.4)])
        var workspace = PageWorkspace(pages: [
            .init(source: .image(url), regions: [first, second], drawings: [arrow]),
            .init(source: .image(url)), .init(source: .image(url)), .init(source: .image(url)),
        ], title: "t")
        workspace.distributeLayers(nil, from: 0)

        // Page 2 moves its copy of the first cover and adds its own; page 3 removed the copy.
        let own = cover(0.8)
        if case .rectangle(let id, _, let size) = workspace.pages[1].regions[0].shape {
            workspace.pages[1].regions[0].shape = .rectangle(id: id, origin: CGPoint(x: 0.6, y: 0.6), size: size)
        }
        workspace.pages[1].regions.append(own)
        workspace.pages[2].regions.removeFirst()
        let undoBefore = workspace.pages.map(\.undo.count)

        let preview = workspace.layersEverywhere(matching: [first.shape.id, arrow.id], on: 0)
        #expect(preview.layers == 7 && preview.pages == 4)
        #expect(workspace.pages[0].regions.count == 2)
        let result = workspace.removeLayersEverywhere([first.shape.id, arrow.id], from: 0)
        #expect(result.layers == 7 && result.pages == 4)
        #expect(workspace.pages[0].regions == [second] && workspace.pages[0].drawings.isEmpty)
        #expect(workspace.pages[1].regions.map(\.shape.boundingRect)
                == [second, own].map(\.shape.boundingRect))
        #expect(workspace.pages[2].regions.map(\.shape.boundingRect) == [second.shape.boundingRect])
        #expect(workspace.pages[3].regions.count == 1)
        #expect(workspace.pages.map(\.drawings.count) == [0, 0, 0, 0])
        #expect(workspace.pages.map(\.undo.count) == undoBefore.map { $0 + 1 })
        #expect(workspace.pages[1].undo.last?.regions.count == 3)

        // Starting from a copy reaches the original and the other copies too.
        let copyID = workspace.pages[3].regions[0].shape.id
        let fromCopy = workspace.removeLayersEverywhere([copyID], from: 3)
        #expect(fromCopy.layers == 4 && fromCopy.pages == 4)
        #expect(workspace.pages[1].regions.map(\.shape.boundingRect) == [own.shape.boundingRect])
        #expect(workspace.removeLayersEverywhere([copyID], from: 3) == (0, 0))

        // Layers made in this session are matched by copy link only: an equal cover made
        // separately on another page stays.
        var separate = PageWorkspace(pages: [
            .init(source: .image(url), regions: [first]), .init(source: .image(url), regions: [first, own]),
        ], title: "t")
        separate.pages[1].regions[0].shape = first.shape.withID(UUID())
        #expect(separate.removeLayersEverywhere([first.shape.id], from: 0) == (1, 1))
        #expect(separate.pages[1].regions.count == 2)

        // A reopened project has no copy links; its equal layers are found, also after the
        // shown page's coordinates moved by a rounding step.
        var nudged = first
        nudged.shape = .rectangle(id: UUID(), origin: CGPoint(x: 0.1 + 1e-12, y: 0.1),
                                  size: CGSize(width: 0.1, height: 0.1 - 1e-12))
        var reopened = PageWorkspace(pages: [
            .init(source: .image(url), regions: [first]), .init(source: .image(url), regions: [nudged, own]),
        ], title: "t")
        reopened.reopenedLayerIDs = [first.shape.id, nudged.shape.id, own.shape.id]
        #expect(reopened.appendLayers(nil, from: 0, to: [1]).pages == 0)
        #expect(reopened.removeLayersEverywhere([first.shape.id], from: 0) == (2, 2))
        #expect(reopened.pages[1].regions == [own])
    }

    @Test
    func copiesShareTheirLayersIDSoASavedProjectKeepsTheLink() throws {
        let dir = try directory()
        let urls = try (0..<3).map { index -> URL in
            let url = dir.appendingPathComponent("s\(index).png")
            try image(at: url, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
            return url
        }
        func cover(_ x: CGFloat) -> ProjectFile.Region {
            ProjectFile.Region(shape: .rectangle(id: UUID(), origin: CGPoint(x: x, y: 0.1),
                                                 size: CGSize(width: 0.1, height: 0.1)), effect: RegionEffect())
        }
        let first = cover(0.1)
        let arrow = DrawingAnnotation(kind: .arrow, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.4, y: 0.4)])
        var workspace = try PageWorkspace.open(urls)
        workspace.pages[0].regions = [first]
        workspace.pages[0].drawings = [arrow]
        workspace.distributeLayers(nil, from: 0)
        #expect(workspace.pages.map { $0.regions.map(\.shape.id) } == Array(repeating: [first.shape.id], count: 3))
        #expect(workspace.pages.map { $0.drawings.map(\.id) } == Array(repeating: [arrow.id], count: 3))
        // Page 2 moves its copy; page 3 removes its copy of the cover.
        workspace.pages[1].regions[0].shape = .rectangle(id: first.shape.id, origin: CGPoint(x: 0.6, y: 0.6),
                                                         size: CGSize(width: 0.2, height: 0.2))
        workspace.pages[2].regions = []

        // Save and open again: no session memory is left.
        let projectURL = dir.appendingPathComponent("linked.bluraction")
        let saved = try MultiPageProjectFile.from(workspace, projectURL: projectURL).encoded()
        var reopened = try MultiPageProjectFile.decode(saved).workspace(relativeTo: projectURL)
        #expect(reopened.distributedLayerIDs.isEmpty)
        // What other pages still hold counts as sent; only new work travels.
        #expect(reopened.undistributedLayerIDs(on: 0).isEmpty)
        let second = cover(0.3)
        reopened.pages[0].regions.append(second)
        #expect(reopened.undistributedLayerIDs(on: 0) == [second.shape.id])
        let sent = reopened.distributeLayers(nil, from: 0)
        #expect(sent.layers == 1 && sent.pages == 2)
        #expect(reopened.pages[2].regions.map(\.shape.id) == [second.shape.id])
        // Sending the first cover again reaches only the page that removed it.
        let again = reopened.distributeLayers([first.shape.id], from: 0)
        #expect(again.pages == 1 && reopened.pages[1].regions.count == 2 && reopened.pages[2].regions.count == 2)
        // A cover this session added to one chosen page only is still new for "all pages".
        let third = cover(0.5)
        reopened.pages[0].regions.append(third)
        #expect(reopened.appendLayers([third.shape.id], from: 0, to: [2]).pages == 1)
        #expect(reopened.undistributedLayerIDs(on: 0) == [third.shape.id])
        let rest = reopened.distributeLayers(nil, from: 0)
        #expect(rest.layers == 1 && rest.pages == 1)
        #expect(reopened.pages.map { $0.regions.filter { $0.shape.id == third.shape.id }.count } == [1, 1, 1])
        #expect(reopened.removeLayersEverywhere([third.shape.id], from: 0) == (3, 3))
        // Removing reaches the moved copy by id, and leaves the other layers.
        let removed = reopened.removeLayersEverywhere([first.shape.id], from: 0)
        #expect(removed.layers == 3 && removed.pages == 3)
        #expect(reopened.pages.map { $0.regions.map(\.shape.id) } == Array(repeating: [second.shape.id], count: 3))
        #expect(reopened.pages.map(\.drawings.count) == [1, 1, 1])

        // In a reopened project, a layer whose copies share its id is matched by id only:
        // an equal cover with another id on another page stays.
        var twin = second
        twin.shape = second.shape.withID(UUID())
        reopened.pages[2].regions.append(twin)
        reopened.reopenedLayerIDs.insert(twin.shape.id)
        #expect(reopened.removeLayersEverywhere([second.shape.id], from: 0) == (3, 3))
        #expect(reopened.pages[2].regions.map(\.shape.id) == [twin.shape.id])
    }

    @MainActor
    @Test
    func removeFromAllPagesClearsThisPageAndOtherPagesWithUndo() throws {
        _ = NSApplication.shared
        let dir = try directory()
        let urls = try (0..<3).map { index -> URL in
            let url = dir.appendingPathComponent("r\(index).png")
            try image(at: url, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
            return url
        }
        let controller = MainWindowController()
        controller.showWindow(nil)
        defer { controller.close() }
        controller.load(urls: urls)
        let container = try #require(controller.window?.contentViewController as? MainContainerViewController)
        let canvas = container.canvas
        func count() -> Int { canvas.regionsBinding?().count ?? -1 }

        #expect(!controller.removeFromAllPagesButton.isHiddenOrHasHiddenAncestor)
        controller.perform(NSSelectorFromString("addRegionTapped"))
        #expect(controller.applyCurrentPageToAll())
        controller.goToPage(1)
        controller.perform(NSSelectorFromString("addRegionTapped"))
        #expect(count() == 2)
        controller.goToPage(0)
        // Nothing selected: nothing is removed.
        #expect(!controller.removeChosenLayersFromAllPages())
        canvas.selectRegion(id: try #require(canvas.regionsBinding?().first?.id))
        #expect(controller.removeChosenLayersFromAllPages())
        #expect(count() == 0)
        controller.goToPage(1)
        #expect(count() == 1)
        controller.goToPage(2)
        #expect(count() == 0)
        controller.perform(NSSelectorFromString("undoTapped"))
        #expect(count() == 1)
        controller.goToPage(0)
        controller.perform(NSSelectorFromString("undoTapped"))
        #expect(count() == 1)
    }

    @MainActor
    @Test
    func applyToAllPagesButtonKeepsEditsMadeOnOtherPages() throws {
        _ = NSApplication.shared
        let dir = try directory()
        let urls = try (0..<3).map { index -> URL in
            let url = dir.appendingPathComponent("a\(index).png")
            try image(at: url, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
            return url
        }
        let controller = MainWindowController()
        controller.showWindow(nil)
        defer { controller.close() }
        controller.load(urls: urls)
        let container = try #require(controller.window?.contentViewController as? MainContainerViewController)
        let canvas = container.canvas
        func count() -> Int { canvas.regionsBinding?().count ?? -1 }
        // A new cover always appears at the same place; nudging tells the covers apart.
        func addCover(nudges: Int) throws {
            controller.perform(NSSelectorFromString("addRegionTapped"))
            for _ in 0..<nudges {
                canvas.keyDown(with: try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.window!.windowNumber,
                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124)))
            }
        }

        try addCover(nudges: 0)
        #expect(controller.applyCurrentPageToAll())
        controller.goToPage(2); controller.goToPage(0)   // turning pages drops the selection
        #expect(!controller.applyCurrentPageToAll())

        // Page 2: delete the copy and add two covers by hand.
        controller.goToPage(1)
        #expect(count() == 1)
        controller.perform(NSSelectorFromString("undoTapped"))
        #expect(count() == 0)
        try addCover(nudges: 1)
        try addCover(nudges: 2)
        #expect(count() == 2)

        // Page 1: two more covers, then apply again. Both travel although only the last
        // one drawn is selected, and the cover sent before does not.
        controller.goToPage(0)
        try addCover(nudges: 3)
        try addCover(nudges: 4)
        #expect(count() == 3)
        #expect(controller.applyCurrentPageToAll())
        controller.goToPage(1)
        #expect(count() == 4)
        controller.perform(NSSelectorFromString("undoTapped"))
        #expect(count() == 2)
        controller.goToPage(2)
        #expect(count() == 3)
        // With nothing new, a selected cover is sent again; pages that hold it are skipped.
        controller.goToPage(0)
        canvas.selectRegion(id: try #require(canvas.regionsBinding?().first?.id))
        #expect(controller.applyCurrentPageToAll())
        controller.goToPage(1)
        #expect(count() == 3)
        controller.goToPage(2)
        #expect(count() == 3)
    }

    @MainActor
    @Test
    func keysAndPageFieldTurnPagesAndChosenLayersReachOtherPages() throws {
        _ = NSApplication.shared
        let dir = try directory()
        let urls = try (0..<4).map { index -> URL in
            let url = dir.appendingPathComponent("p\(index).png")
            try image(at: url, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
            return url
        }
        final class Errors { var texts: [String] = [] }
        let errors = Errors()
        let controller = MainWindowController(loadErrorPresenter: { errors.texts.append($0) })
        controller.showWindow(nil)
        defer { controller.close() }
        controller.load(urls: urls)
        let container = try #require(controller.window?.contentViewController as? MainContainerViewController)
        let canvas = container.canvas
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            canvas.keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.window!.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
        }
        let label = container.pageLabel
        #expect(label.stringValue == "1 / 4")
        try press(124); #expect(label.stringValue == "2 / 4")
        try press(123); #expect(label.stringValue == "1 / 4")
        try press(123); #expect(label.stringValue == "1 / 4")
        try press(121); #expect(label.stringValue == "2 / 4")
        try press(119); #expect(label.stringValue == "4 / 4")
        try press(124); #expect(label.stringValue == "4 / 4")
        try press(116); #expect(label.stringValue == "3 / 4")
        try press(115); #expect(label.stringValue == "1 / 4")

        // With a layer selected the arrows nudge it; Page Down still turns the page.
        controller.perform(NSSelectorFromString("addRegionTapped"))
        let before = try #require(canvas.regionsBinding?().first?.boundingRect)
        try press(124)
        #expect(label.stringValue == "1 / 4")
        let moved = try #require(canvas.regionsBinding?().first?.boundingRect)
        #expect(moved.minX > before.minX)
        try press(121); #expect(label.stringValue == "2 / 4")
        #expect(canvas.regionsBinding?().count == 0)
        try press(123); #expect(label.stringValue == "1 / 4")
        #expect(canvas.regionsBinding?().count == 1)
        // Turning pages by key leaves the page's undo history exact.
        controller.perform(NSSelectorFromString("undoTapped"))
        // (Positions pass through page-normalized coordinates, so compare within rounding.)
        let undone = try #require(canvas.regionsBinding?().first?.boundingRect)
        #expect(abs(undone.minX - before.minX) < 0.01 && abs(moved.minX - undone.minX) > 0.5)
        controller.perform(NSSelectorFromString("redoTapped"))

        // Page field: a number jumps, an out-of-range number goes to the nearest page.
        container.pageJumpField.stringValue = "3"
        controller.pageJumpEntered()
        #expect(label.stringValue == "3 / 4")
        #expect(container.pageJumpField.stringValue.isEmpty)
        container.pageJumpField.stringValue = "99"
        controller.pageJumpEntered()
        #expect(label.stringValue == "4 / 4")
        container.pageJumpField.stringValue = "abc"
        controller.pageJumpEntered()
        #expect(label.stringValue == "4 / 4")
        try press(115)

        // Page 3 already has its own cover; adding from page 1 keeps it.
        try press(119); try press(116)
        #expect(label.stringValue == "3 / 4")
        controller.perform(NSSelectorFromString("addRegionTapped"))
        try press(125, .shift)
        try press(115)
        #expect(!controller.applyChosenLayers(toPagesText: "2-9"))
        #expect(errors.texts.count == 1)
        #expect(controller.applyChosenLayers(toPagesText: "1, 3-4"))
        #expect(errors.texts.count == 1)
        #expect(!controller.applyChosenLayers(toPagesText: "3-4"))
        try press(121); #expect(canvas.regionsBinding?().count == 0)
        try press(121); #expect(canvas.regionsBinding?().count == 2)
        controller.perform(NSSelectorFromString("undoTapped"))
        #expect(canvas.regionsBinding?().count == 1)
        try press(121); #expect(canvas.regionsBinding?().count == 1)
        try press(115); #expect(canvas.regionsBinding?().count == 1)

        // Busy: keys are swallowed and the page stays.
        controller.setExporting(true)
        try press(121); #expect(label.stringValue == "1 / 4")
        #expect(!container.pageJumpField.isEnabled)
        controller.setExporting(false)
    }

    /// A saved project opens through the ordinary paths too (Finder, drop, ⌘O), not only 프로젝트 열기….
    @MainActor
    @Test
    func savedProjectOpensThroughOrdinaryFileLoading() throws {
        _ = NSApplication.shared
        let dir = try directory()
        let first = dir.appendingPathComponent("a.png")
        let second = dir.appendingPathComponent("b.png")
        try image(at: first, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        try image(at: second, color: .init(red: 1, green: 1, blue: 1, alpha: 1))
        var workspace = try PageWorkspace.open([first, second])
        workspace.pages[1].regions = [solidCover()]
        workspace.currentIndex = 1
        let project = dir.appendingPathComponent("work.bluraction")
        try MultiPageProjectFile.from(workspace, projectURL: project).encoded().write(to: project)
        let other = dir.appendingPathComponent("other.bluraction")
        try FileManager.default.copyItem(at: project, to: other)

        func dropped(_ urls: [URL]) -> [URL]? {
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            pasteboard.writeObjects(urls as [NSURL])
            return VideoCanvasView.supportedDroppedURLs(from: pasteboard)
        }
        #expect(dropped([project]) == [project])
        #expect(dropped([project, other]) == nil)
        #expect(dropped([project, first]) == nil)
        #expect(!VideoCanvasView.isSupportedDropFile(project))

        final class Errors { var texts: [String] = [] }
        let errors = Errors()
        let controller = MainWindowController(loadErrorPresenter: { errors.texts.append($0) })
        controller.showWindow(nil)
        defer { controller.close() }
        let container = try #require(controller.window?.contentViewController as? MainContainerViewController)
        controller.load(urls: [project, first])
        #expect(errors.texts.count == 1)
        #expect(container.pageControls.isHidden)
        controller.load(urls: [project])
        #expect(errors.texts.count == 1)
        #expect(container.pageLabel.stringValue == "2 / 2")
        #expect(container.canvas.regionsBinding?().count == 1)
        // The canvas drop callback takes the same route.
        controller.load(urls: [first])
        container.canvas.onFileLoad?(project)
        #expect(container.pageLabel.stringValue == "2 / 2")
        #expect(errors.texts.count == 1)
    }

    /// Sends the button's action directly. `performClick` spins a nested
    /// event loop that can end a test run early. Toggle-style
    /// buttons (checkbox, disclosure, on/off) change state first, as a click would.
    private func click(_ button: NSButton) {
        guard button.isEnabled, let action = button.action else { return }
        if let cell = button.cell as? NSButtonCell, !cell.showsStateBy.isEmpty { button.setNextState() }
        NSApp.sendAction(action, to: button.target, from: button)
    }
}
