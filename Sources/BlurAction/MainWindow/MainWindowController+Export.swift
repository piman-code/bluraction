import AppKit
import AVKit
import AVFoundation
import UniformTypeIdentifiers
import os
import Darwin

// MainWindowController: 영상 내보내기.

extension MainWindowController {
    static let singleImageFormats = ["PNG", "JPEG", "HEIC", "TIFF"]
    static let workspaceFormats = ["PDF"] + singleImageFormats

    /// Output type chosen in the format menu; PDF only exists for multi-page documents.
    var selectedOutputType: UTType {
        switch imageFormatPopup.titleOfSelectedItem {
        case "PDF": return .pdf
        case "JPEG": return .jpeg
        case "HEIC": return .heic
        case "TIFF": return .tiff
        default: return .png
        }
    }

    /// JPEG/HEIC compression for the current quality preset; PNG/TIFF ignore it.
    var imageCompression: Double {
        switch quality { case .original: return 1; case .high: return 0.92; case .medium: return 0.75; case .low: return 0.5 }
    }

    /// Multi-page documents offer PDF plus one-image-per-page formats and start at PDF;
    /// a single image offers image formats only and keeps an earlier image choice.
    /// The list is rebuilt only when the document kind changes, so a choice made
    /// for the open document survives page changes and reloads of the same kind.
    func refreshOutputFormatChoices() {
        let titles = pageWorkspace != nil ? Self.workspaceFormats : Self.singleImageFormats
        if imageFormatPopup.itemTitles != titles {
            let previous = imageFormatPopup.titleOfSelectedItem
            imageFormatPopup.removeAllItems()
            imageFormatPopup.addItems(withTitles: titles)
            if pageWorkspace == nil, let previous, titles.contains(previous) {
                imageFormatPopup.selectItem(withTitle: previous)
            }
        }
        imageFormatPopup.toolTip = pageWorkspace != nil ? "문서 저장 형식: PDF 한 개 또는 페이지마다 이미지 한 장" : "이미지 저장 형식"
        imageFormatPopup.isHidden = !doc.hasImage && pageWorkspace == nil
    }

    @objc func exportTapped() {
        guard !isExporting, doc.mediaKind != .none, let input = doc.url else { return }
        do {
            try validateExportFonts()
            // Image snapshot worker performs cancellable original verification.
            // Do not repeat its full file hash on the GUI actor before the panel.
            if doc.mediaKind != .image || pageWorkspace != nil { try doc.validateSourceUnchanged() }
        }
        catch { showError(error.localizedDescription); return }
        if pageWorkspace != nil {
            endGesture()
            saveCurrentWorkspacePage()
            exportWorkspace()
            return
        }
        guard hasEffectiveEffect else {
            showError("블러 영역을 추가하거나 그리기 도구로 표시할 내용을 추가하세요.")
            return
        }
        endGesture()
        stopPlayback()

        // 이미지 모드: BlurredImageExporter.exportImage 호출
        if doc.mediaKind == .image {
            guard let cg = doc.currentCGImage else {
                BLog("[export] abort: currentCGImage nil")
                return
            }
            exportImage(cgImage: cg)
            return
        }

        let displayRect = canvas.displayRect
        // 매핑은 appliedVideoSize 기준 — exporter가 transform 적용한 size와 일치.
        // (자연 회전된 영상에서 위치 어긋남 방지)
        let videoSize = doc.appliedVideoSize
        guard displayRect.width > 0 else {
            BLog("[export] abort: displayRect.width=0")
            return
        }
        guard videoSize.width > 0 else {
            BLog("[export] abort: videoSize.width=0 (비디오 메타 아직 로딩 안 됨)")
            return
        }
        BLog("[export] videoSize=\(videoSize) (natural=\(doc.videoSize) t=\(doc.preferredTransform)) displayRect=\(displayRect) pairs=\(pairs.count)")
        // pairs는 캔버스 좌표 그대로 전달 — exporter(makeUnionMaskImage)가 canvasBounds → renderSize 변환을 단독 수행.
        // (이전: 여기서도 변환했음 → 이중 변환으로 영역 위치/크기 어긋남)
        let mapped: [(shape: RegionShape, effect: RegionEffect)] = pairs
        let exportCanvasSize = canvas.bounds.size
        setExporting(true)
        progressIndicator.doubleValue = 0
        progressIndicator.isHidden = false
        progressLabel.stringValue = "내보내기 준비 중…"
        cancelButton.isHidden = false
        exportButton.isEnabled = false
        Task {
            await exporter.export(input: input, pairs: mapped, quality: quality, canvasBounds: exportCanvasSize,
                                  annotations: annotations, expectedSourceSHA256: doc.sourceSHA256, progressCallback: { p, txt in
                Task { @MainActor in
                    self.progressIndicator.doubleValue = p
                    self.progressLabel.stringValue = txt
                }
            })
            await MainActor.run { self.exportFinished() }
        }
    }

    func validateExportFonts() throws {
        try VideoProjectFile.requireAvailableFonts(annotations)
        if let workspace = pageWorkspace {
            for page in workspace.pages { try VideoProjectFile.requireAvailableFonts(page.drawings) }
        }
    }

    private func exportWorkspace() {
        guard let workspace = pageWorkspace else { return }
        let hasEdits = workspace.pages.contains { page in
            page.regions.contains { $0.effect.enabled } || page.drawings.contains { !$0.hidden }
        }
        guard hasEdits else {
            showError("블러 영역이나 그리기를 적어도 한 페이지에 추가하세요.")
            return
        }
        let type = selectedOutputType
        if type != .pdf { exportWorkspaceImages(workspace, type: type); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = ImageSavePanel.boundedName(stem: URL(fileURLWithPath: workspace.title)
            .deletingPathExtension().lastPathComponent, ending: "_blurred.pdf")
        guard panel.runModal() == .OK, let output = panel.url else { return }
        setExporting(true)
        let cancellation = PageExportCancellation()
        pageExportCancellation = cancellation
        progressIndicator.isIndeterminate = false
        progressIndicator.doubleValue = 0
        progressIndicator.isHidden = false
        cancelButton.isHidden = false
        progressLabel.stringValue = "\(workspace.pages.count)쪽 문서를 새 파일로 만드는 중…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var pdfSaved = false
            do {
                try workspace.exportPDF(to: output, progress: { completed, total in
                    DispatchQueue.main.async { [weak self] in
                        self?.progressIndicator.doubleValue = Double(completed) / Double(total) * 90
                        self?.progressLabel.stringValue = "PDF \(completed)/\(total)쪽 처리 중…"
                    }
                }, isCancelled: { cancellation.isCancelled })
                pdfSaved = true
                let imageFolder = try workspace.exportImageFiles(near: output,
                    isCancelled: { cancellation.isCancelled })
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.finishWorkspaceExport()
                    let alert = NSAlert()
                    alert.messageText = "저장 완료"
                    alert.informativeText = imageFolder.map {
                        "PDF: \(output.lastPathComponent)\n이미지별 PNG: \($0.lastPathComponent) 폴더"
                    } ?? "PDF: \(output.lastPathComponent)"
                    alert.addButton(withTitle: "Finder에서 보기")
                    alert.addButton(withTitle: "확인")
                    if alert.runModal() == .alertFirstButtonReturn {
                        NSWorkspace.shared.activateFileViewerSelecting([output])
                    }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.finishWorkspaceExport()
                    let prefix = pdfSaved ? "PDF는 저장됐지만 이미지별 저장이 완료되지 않았습니다. " : ""
                    self.showError(prefix + error.localizedDescription)
                }
            }
        }
    }

    /// One image per page (PDF pages included) into a new folder the user names.
    private func exportWorkspaceImages(_ workspace: PageWorkspace, type: UTType) {
        let format = imageFormatPopup.titleOfSelectedItem ?? "PNG"
        let panel = NSSavePanel()
        panel.title = "페이지별 \(format) 저장 폴더"
        panel.message = "새 폴더를 만들고 \(workspace.pages.count)쪽을 한 장씩 \(format)으로 저장합니다."
        panel.prompt = "저장"
        panel.allowedContentTypes = [.folder]
        panel.canCreateDirectories = true
        let stem = URL(fileURLWithPath: workspace.title).deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = ImageSavePanel.boundedName(stem: stem, ending: "_blurred_" + format.lowercased())
        guard panel.runModal() == .OK, let output = panel.url else { return }
        let compression = imageCompression
        setExporting(true)
        let cancellation = PageExportCancellation()
        pageExportCancellation = cancellation
        progressIndicator.isIndeterminate = false
        progressIndicator.doubleValue = 0
        progressIndicator.isHidden = false
        cancelButton.isHidden = false
        progressLabel.stringValue = "\(workspace.pages.count)쪽을 \(format)으로 만드는 중…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let folder = try workspace.exportPageImages(into: output, type: type, quality: compression,
                    progress: { completed, total in
                        DispatchQueue.main.async { [weak self] in
                            self?.progressIndicator.doubleValue = Double(completed) / Double(total) * 100
                            self?.progressLabel.stringValue = "\(format) \(completed)/\(total)쪽 처리 중…"
                        }
                    }, isCancelled: { cancellation.isCancelled })
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.finishWorkspaceExport()
                    let alert = NSAlert()
                    alert.messageText = "저장 완료"
                    alert.informativeText = "\(workspace.pages.count)쪽 → \(folder.lastPathComponent) 폴더 (\(format))"
                    alert.addButton(withTitle: "Finder에서 보기")
                    alert.addButton(withTitle: "확인")
                    if alert.runModal() == .alertFirstButtonReturn {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.finishWorkspaceExport()
                    if cancellation.isCancelled {
                        self.workflowHint.stringValue = "페이지별 이미지 저장을 취소했습니다. 결과 폴더는 만들지 않았습니다."
                    } else {
                        self.showError(error.localizedDescription)
                    }
                }
            }
        }
    }

    private func finishWorkspaceExport() {
        pageExportCancellation = nil
        progressIndicator.isHidden = true
        cancelButton.isHidden = true
        progressLabel.stringValue = ""
        setExporting(false)
    }

    private func exportFinished() {
        setExporting(false)
        progressIndicator.isHidden = true
        cancelButton.isHidden = true
        if exporter.wasCancelled { progressLabel.stringValue = "내보내기를 취소했습니다."; return }
        if let out = exporter.lastOutputURL {
            let alert = NSAlert()
            alert.messageText = "저장 완료"
            alert.informativeText = "\(out.lastPathComponent)"
            alert.addButton(withTitle: "Finder에서 보기")
            alert.addButton(withTitle: "확인")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([out])
            }
        } else if !exporter.statusText.isEmpty {
            let alert = NSAlert()
            alert.messageText = "내보내기 실패"
            alert.informativeText = exporter.statusText
            alert.addButton(withTitle: "확인")
            alert.runModal()
        }
        progressLabel.stringValue = ""
    }
}
