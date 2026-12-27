import AppKit
import AVKit
import AVFoundation
import UniformTypeIdentifiers
import os
import Darwin

// MainWindowController: 미디어 열기와 여러 페이지 작업.

extension MainWindowController {
    func load(url: URL) { load(urls: [url]) }

    /// Read-only transaction diagnostics; tests still drive the actual controller commands.
    struct MediaLoadSessionDiagnostics: Equatable {
        let sourceURL: URL?
        let sourceSHA256: String?
        let undoDepth: Int
        let redoDepth: Int
        let selectedRegion: UUID?
        let selectedDrawing: UUID?
        let multiSelection: [UUID]
        let workspaceIndex: Int?
        let dirty: Bool
        let pending: Bool
    }
    var mediaLoadSessionDiagnostics: MediaLoadSessionDiagnostics {
        MediaLoadSessionDiagnostics(sourceURL: doc.url, sourceSHA256: doc.sourceSHA256,
            undoDepth: history.undo.count, redoDepth: history.redo.count,
            selectedRegion: selectedID, selectedDrawing: selectedDrawingID,
            multiSelection: multiSelection, workspaceIndex: pageWorkspace?.currentIndex,
            dirty: window?.isDocumentEdited ?? false, pending: pendingDocument != nil)
    }

    var canLoadFiles: Bool { !isExporting }

    func load(urls: [URL]) {
        guard canLoadFiles, !urls.isEmpty else { return }
        if urls.contains(where: ProjectFile.isProject) {
            guard urls.count == 1 else {
                showError("프로젝트 파일은 한 번에 하나만 열 수 있습니다. 프로젝트 파일 하나만 골라 주세요.")
                return
            }
            openProject(at: urls[0])
            return
        }
        if urls.count == 1, urls[0].pathExtension.lowercased() != "pdf" {
            load(url: urls[0], project: nil)
            return
        }
        do {
            let workspace = try PageWorkspace.open(urls)
            let image = try workspace.image(at: 0)
            load(url: workspace.pages[0].source.url, project: nil, pageImage: image, workspace: workspace)
        } catch { showError(error.localizedDescription) }
    }

    /// Prepare a separate document; the operating session is untouched until completion.
    func load(url: URL, project: ProjectFile?, pageImage: CGImage? = nil,
                      workspace: PageWorkspace? = nil, workspaceNavigation: Bool = false,
                      videoProject: VideoProjectFile? = nil, template: Bool = false) {
        Self.dropLoadLog.notice("load-requested")
        guard canLoadFiles else {
            Self.dropLoadLog.notice("load-blocked-by-export")
            return
        }
        guard url.isFileURL else {
            Self.dropLoadLog.notice("load-rejected-nonfile")
            showError("이 Mac에 저장된 파일을 선택하세요.")
            return
        }
        let candidate = DocumentModel(videoLoader: videoLoader)
        pendingDocument = candidate
        pendingProject = project
        pendingVideoProject = videoProject
        pendingTemplate = template
        pendingWorkspace = workspace
        pendingWorkspaceNavigation = workspaceNavigation
        pendingProgressText = progressLabel.stringValue
        setExporting(true)
        cancelButton.isHidden = false
        progressLabel.stringValue = "원본을 확인하는 중… 기존 작업은 유지됩니다."
        candidate.onLoad = { [weak self, weak candidate] in
            guard let self, let candidate, self.pendingDocument === candidate else { return }
            self.completeMediaLoad(candidate)
        }
        beforeMediaLoad?(url)
        guard pendingDocument === candidate else { return }
        if let workspace, let pageImage {
            candidate.load(pageImage: pageImage, sourceURL: url,
                           name: "\(workspace.title) · \(workspace.currentIndex + 1)/\(workspace.pages.count)")
        } else {
            candidate.load(url: url, expectedSourceSHA256: project?.sourceSHA256,
                           videoProject: template ? nil : videoProject)
        }
    }

    /// Cancellation only discards the candidate, including late video metadata callbacks.
    func cancelPendingMediaLoad() {
        guard let pendingDocument else { return }
        pendingDocument.cancelLoading()
        finishPendingMediaLoad()
    }

    private func finishPendingMediaLoad() {
        pendingDocument?.onLoad = nil
        pendingDocument = nil
        pendingProject = nil
        pendingVideoProject = nil
        pendingTemplate = false
        pendingWorkspace = nil
        pendingWorkspaceNavigation = false
        progressLabel.stringValue = pendingProgressText
        cancelButton.isHidden = true
        setExporting(false)
    }

    private func completeMediaLoad(_ candidate: DocumentModel) {
        do {
            if let error = candidate.errorMessage { throw NSError(domain: "BlurAction.Load", code: 1,
                userInfo: [NSLocalizedDescriptionKey: error]) }
            guard candidate.mediaKind != .none else { throw DocumentModel.LoadError.noVideo }
            if let expected = pendingProject?.sourceSHA256, pendingVideoProject == nil || pendingTemplate {
                try candidate.validateSourceUnchanged(expectedSourceSHA256: expected)
            }
            if let project = pendingVideoProject, !pendingTemplate {
                guard let binding = candidate.videoProjectBinding else { throw ProjectFile.ProjectError.invalidContent }
                try project.verify(binding: binding)
                try binding.source.validateIdentity()
            }
            if let binding = candidate.videoProjectBinding { try binding.source.validateIdentity() }
            if let workspace = pendingWorkspace { try workspace.validateSourcesUnchanged() }
        } catch {
            finishPendingMediaLoad()
            showError(error.localizedDescription)
            return
        }
        let project = pendingProject
        let videoProject = pendingVideoProject
        let template = pendingTemplate
        let workspace = pendingWorkspace
        let replacingWorkspace = !pendingWorkspaceNavigation
        candidate.onLoad = nil
        pendingDocument = nil
        pendingWorkspace = nil
        pendingWorkspaceNavigation = false
        pendingProject = project
        pendingVideoProject = videoProject
        pendingTemplate = template
        doc = candidate
        videoProjectBaseline = nil
        videoProjectNativeBaseline = nil
        pageWorkspace = workspace
        if replacingWorkspace { workspaceWindowFitted = false }
        // Only a verified candidate can reach these destructive session resets.
        stopPlayback()
        resetPlaybackTime(duration: 0)
        mainContainer.slider.isEnabled = false
        mainContainer.playPauseButton.isEnabled = false
        playerItemStatusObserver?.invalidate()
        playerItemStatusObserver = nil
        if let timeObserver { player.removeTimeObserver(timeObserver); self.timeObserver = nil }
        player.currentItem?.cancelPendingSeeks()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        pairs.removeAll(); annotations.removeAll(); history.clearForNewDocument()
        selectedID = nil
        selectedDrawingID = nil
        multiSelection.removeAll()
        canvas.resetInteraction()
        canvas.isEditable = false
        canvas.currentVideoTime = 0
        player.replaceCurrentItem(with: nil)
        mainContainer.playerLayer.isHidden = true
        liveBlur.detach()
        liveBlur.sourceCGImage = nil
        liveBlur.contents = nil
        progressLabel.stringValue = pendingProgressText
        cancelButton.isHidden = true
        exportButton.isEnabled = false
        refreshRegionList(); refreshSelectedEditor()
        if replacingWorkspace { window?.isDocumentEdited = false }
        documentLoaded()
    }


    private func normalizedEdit(_ snapshot: EditorSnapshot) -> PageWorkspace.Edit {
        let size = canvas.bounds.size
        let regions = RegionEditing.scaled(snapshot.pairs, from: size, to: unitPageSize)
            .map { ProjectFile.Region(shape: $0.shape, effect: $0.effect) }
        let drawings = snapshot.annotations.map { $0.scaled(from: size, to: unitPageSize) }
        return PageWorkspace.Edit(regions: regions, drawings: drawings)
    }

    private func canvasEdit(_ edit: PageWorkspace.Edit) -> EditorSnapshot {
        let size = canvas.bounds.size
        let pairs = RegionEditing.scaled(edit.regions.map { ($0.shape, $0.effect) },
                                         from: unitPageSize, to: size)
        return EditorSnapshot(pairs: pairs,
                              annotations: edit.drawings.map { $0.scaled(from: unitPageSize, to: size) })
    }

    func saveCurrentWorkspacePage() {
        guard var workspace = pageWorkspace, workspace.pages.indices.contains(workspace.currentIndex),
              canvas.bounds.width > 0, canvas.bounds.height > 0 else { return }
        let edit = normalizedEdit(EditorSnapshot(pairs: pairs, annotations: annotations))
        workspace.pages[workspace.currentIndex].regions = edit.regions
        workspace.pages[workspace.currentIndex].drawings = edit.drawings
        workspace.pages[workspace.currentIndex].undo = history.undo.map(normalizedEdit)
        workspace.pages[workspace.currentIndex].redo = history.redo.map(normalizedEdit)
        pageWorkspace = workspace
    }

    private func restoreWorkspacePage(_ page: PageWorkspace.Page) {
        let snapshot = canvasEdit(PageWorkspace.Edit(regions: page.regions, drawings: page.drawings))
        pairs = snapshot.pairs
        annotations = snapshot.annotations
        history.replaceSteps(undo: page.undo.map(canvasEdit), redo: page.redo.map(canvasEdit))
        selectedID = nil
        selectedDrawingID = nil
        multiSelection.removeAll()
        canvas.setRegionsFromExternal(pairs.map(\.shape))
        refreshAfterEdit()
    }

    private func loadWorkspacePage(at index: Int, savingCurrent: Bool = true) throws {
        guard !isExporting, var workspace = pageWorkspace,
              workspace.pages.indices.contains(index) else { return }
        let image = try workspace.image(at: index)
        if savingCurrent, canvas.bounds.width > 0, canvas.bounds.height > 0 {
            let edit = normalizedEdit(EditorSnapshot(pairs: pairs, annotations: annotations))
            workspace.pages[workspace.currentIndex].regions = edit.regions
            workspace.pages[workspace.currentIndex].drawings = edit.drawings
            workspace.pages[workspace.currentIndex].undo = history.undo.map(normalizedEdit)
            workspace.pages[workspace.currentIndex].redo = history.redo.map(normalizedEdit)
        }
        workspace.currentIndex = index
        load(url: workspace.pages[index].source.url, project: nil, pageImage: image,
             workspace: workspace, workspaceNavigation: true)
    }

    @objc func previousPageTapped() {
        guard let workspace = pageWorkspace else { return }
        do { try loadWorkspacePage(at: workspace.currentIndex - 1) }
        catch { showError(error.localizedDescription) }
    }

    @objc func nextPageTapped() {
        guard let workspace = pageWorkspace else { return }
        do { try loadWorkspacePage(at: workspace.currentIndex + 1) }
        catch { showError(error.localizedDescription) }
    }

    /// Keyboard page turning. Returns false outside multi-page documents so the key keeps its usual meaning.
    func stepPage(_ step: Int) -> Bool {
        guard let workspace = pageWorkspace, workspace.pages.count > 1 else { return false }
        guard !isExporting else { return true }
        let last = workspace.pages.count - 1
        let target = step == .min ? 0 : step == .max ? last
            : min(max(workspace.currentIndex + step, 0), last)
        goToPage(target)
        return true
    }

    func goToPage(_ index: Int) {
        guard !isExporting, let workspace = pageWorkspace,
              workspace.pages.indices.contains(index), index != workspace.currentIndex else { return }
        endGesture()
        do { try loadWorkspacePage(at: index) }
        catch { showError(error.localizedDescription) }
    }

    /// Return in the page field: jumps to that page; out-of-range numbers go to the nearest page.
    @objc func pageJumpEntered() {
        let field = mainContainer.pageJumpField
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        field.stringValue = ""
        guard let workspace = pageWorkspace, !text.isEmpty else { return }
        guard text.count <= 6, text.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(text) else {
            NSSound.beep()
            workflowHint.stringValue = "쪽 번호는 숫자로 입력하세요. (1–\(workspace.pages.count))"
            return
        }
        goToPage(min(max(number, 1), workspace.pages.count) - 1)
        window?.makeFirstResponder(canvas)
    }

    @objc func applyToPagesTapped() {
        guard !isExporting, let workspace = pageWorkspace, workspace.pages.count > 1 else { return }
        endGesture()
        let chosen = layersChosenForOtherPages()
        guard !pairs.isEmpty || !annotations.isEmpty else {
            NSSound.beep()
            workflowHint.stringValue = "먼저 이 쪽에 가림이나 그림을 만든 뒤 다른 쪽에 추가하세요."
            return
        }
        let alert = NSAlert()
        alert.messageText = chosen.map { "선택한 \($0.count)개를 어느 쪽에 추가할까요?" } ?? "이 쪽의 작업 전체를 어느 쪽에 추가할까요?"
        alert.informativeText = "쪽 번호를 쉼표로 나눠 적습니다. 예: 1-5, 8, 12 · 홀수 · 짝수 · 전체\n일정한 간격은 1-181/4처럼 적습니다(1쪽부터 181쪽까지 4쪽마다: 1, 5, 9 …).\n같은 위치에 더하며, 그 쪽에 이미 있는 작업은 그대로 둡니다. 지금은 \(workspace.currentIndex + 1)쪽이고 문서는 \(workspace.pages.count)쪽입니다."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "예: 1-5, 8, 12 또는 1-181/4"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "추가")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        applyChosenLayers(toPagesText: field.stringValue)
    }

    /// Selected layers with their whole groups, or nil when nothing is selected (= the whole page).
    private func layersChosenForOtherPages() -> Set<UUID>? {
        var ids = Set(multiSelection)
        if let current = currentSelectionID { ids.insert(current) }
        guard !ids.isEmpty else { return nil }
        let groups = Set(ids.compactMap { groupIDOfItem($0) })
        ids.formUnion(pairs.filter { $0.effect.groupID.map(groups.contains) ?? false }.map(\.shape.id))
        ids.formUnion(annotations.filter { $0.groupID.map(groups.contains) ?? false }.map(\.id))
        return ids
    }

    /// Adds the selected layers (or the whole page) to the pages written as "1-5, 8".
    /// Existing work on those pages stays, and each changed page can undo the addition.
    @discardableResult
    func applyChosenLayers(toPagesText text: String) -> Bool {
        guard !isExporting, let workspace = pageWorkspace, workspace.pages.count > 1 else { return false }
        let targets: [Int]
        do { targets = try PageWorkspace.parsePageSelection(text, pageCount: workspace.pages.count) }
        catch { showError(error.localizedDescription); return false }
        endGesture()
        let chosen = layersChosenForOtherPages()
        saveCurrentWorkspacePage()
        guard var updated = pageWorkspace else { return false }
        let result = updated.appendLayers(chosen, from: updated.currentIndex, to: targets)
        pageWorkspace = updated
        guard result.pages > 0 else {
            workflowHint.stringValue = result.layers == 0
                ? "추가할 가림이나 그림이 없습니다."
                : "추가할 쪽이 없습니다. 지금 쪽만 골랐거나, 고른 쪽에 같은 작업이 이미 있습니다."
            return false
        }
        window?.isDocumentEdited = true
        workflowHint.stringValue = "\(result.layers)개를 \(result.pages)쪽에 추가했습니다. 그 쪽에서 ⌘Z로 되돌릴 수 있습니다."
        return true
    }

    @objc func copyCurrentPageToAll() {
        guard !isExporting, let workspace = pageWorkspace, workspace.pages.count > 1 else { return }
        endGesture()
        saveCurrentWorkspacePage()
        guard let sending = layersForAllPages() else {
            NSSound.beep()
            workflowHint.stringValue = Self.nothingNewForAllPages
            return
        }
        let alert = NSAlert()
        alert.messageText = sending.again
            ? "이미 적용한 선택 항목 \(sending.ids.count)개를 모든 페이지에 다시 추가할까요?"
            : "이 쪽에서 새로 만든 \(sending.ids.count)개를 모든 페이지에 추가할까요?"
        alert.informativeText = "같은 위치에 더합니다. 다른 페이지에 이미 있는 작업과 직접 고친 내용은 그대로 둡니다."
            + (sending.again ? " 그 항목을 아직 갖고 있는 페이지는 건너뜁니다." : " 전에 모든 페이지에 적용한 것은 다시 보내지 않습니다.")
        alert.addButton(withTitle: "모든 페이지에 추가")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        applyCurrentPageToAll()
    }

    private static let nothingNewForAllPages =
        "모든 페이지에 새로 적용할 작업이 없습니다. 이미 적용한 것을 다시 보내려면 그 항목을 선택한 뒤 누르세요."

    /// What "apply to all pages" sends: every layer of this page not sent before, whatever
    /// is selected (a new layer is selected as soon as it is drawn). With nothing new, the
    /// selected layers are sent again. Call after `saveCurrentWorkspacePage()`.
    private func layersForAllPages() -> (ids: Set<UUID>, again: Bool)? {
        guard let workspace = pageWorkspace else { return nil }
        let unsent = workspace.undistributedLayerIDs(on: workspace.currentIndex)
        if !unsent.isEmpty { return (unsent, false) }
        return layersChosenForOtherPages().map { ($0, true) }
    }

    /// Adds the layers made since the last run (or, with none, the selected layers again) to
    /// every other page. Other pages keep their own work, and each changed page can undo the addition.
    @discardableResult
    func applyCurrentPageToAll() -> Bool {
        guard !isExporting, let workspace = pageWorkspace, workspace.pages.count > 1 else { return false }
        endGesture()
        saveCurrentWorkspacePage()
        guard let sending = layersForAllPages(), var updated = pageWorkspace else {
            workflowHint.stringValue = Self.nothingNewForAllPages
            return false
        }
        let result = updated.distributeLayers(sending.ids, from: updated.currentIndex)
        pageWorkspace = updated
        guard result.pages > 0 else {
            workflowHint.stringValue = result.layers == 0
                ? Self.nothingNewForAllPages
                : "다른 페이지에 같은 작업이 이미 있어 추가하지 않았습니다."
            return false
        }
        window?.isDocumentEdited = true
        workflowHint.stringValue = "\(result.layers)개를 \(result.pages)쪽에 추가했습니다. 다른 페이지의 기존 작업은 그대로이고, 그 쪽에서 ⌘Z로 되돌릴 수 있습니다."
        return true
    }

    @objc func removeFromAllPagesTapped() {
        guard !isExporting, let workspace = pageWorkspace, workspace.pages.count > 1 else { return }
        endGesture()
        guard let chosen = layersChosenForOtherPages() else {
            NSSound.beep()
            workflowHint.stringValue = "모든 페이지에서 뺄 가림이나 그림을 먼저 선택하세요."
            return
        }
        saveCurrentWorkspacePage()
        guard let found = pageWorkspace?.layersEverywhere(matching: chosen, on: workspace.currentIndex),
              found.layers > 0 else { return }
        let alert = NSAlert()
        alert.messageText = "선택한 것과 그 복사본 \(found.layers)개를 \(found.pages)쪽에서 뺄까요?"
        alert.informativeText = "이 쪽의 선택 항목과, 다른 페이지에 더해진 복사본(옮기거나 고친 것 포함)을 지웁니다. 그 밖의 작업은 그대로 두고, 각 페이지에서 ⌘Z로 되살릴 수 있습니다."
        alert.addButton(withTitle: "모든 페이지에서 빼기")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        removeChosenLayersFromAllPages()
    }

    /// Removes the selected layers and their copies from every page, this one included.
    /// Each changed page can undo its own removal.
    @discardableResult
    func removeChosenLayersFromAllPages() -> Bool {
        guard !isExporting, let workspace = pageWorkspace, workspace.pages.count > 1 else { return false }
        endGesture()
        guard let chosen = layersChosenForOtherPages() else { return false }
        saveCurrentWorkspacePage()
        guard var updated = pageWorkspace else { return false }
        let result = updated.removeLayersEverywhere(chosen, from: updated.currentIndex)
        guard result.pages > 0 else { return false }
        pageWorkspace = updated
        restoreWorkspacePage(updated.pages[updated.currentIndex])
        window?.isDocumentEdited = true
        workflowHint.stringValue = "\(result.layers)개를 \(result.pages)쪽에서 뺐습니다. 각 페이지에서 ⌘Z로 되살릴 수 있습니다."
        return true
    }

    private func documentLoaded() {
        Self.dropLoadLog.notice("load-succeeded")
        fileLabel.stringValue = doc.displayName
        window?.title = "BlurAction — \(doc.displayName)"
        resetPlaybackTime(duration: doc.duration)
        mainContainer.mediaSize = doc.appliedVideoSize
        if pageWorkspace == nil {
            fitWindowToMedia(doc.appliedVideoSize)
        } else if !workspaceWindowFitted {
            fitWindowToMedia(doc.appliedVideoSize, forWorkspace: true)
            workspaceWindowFitted = true
        }
        frameRow.isHidden = !doc.hasVideo
        recordPositionButton.isHidden = !doc.hasVideo
        previousKeyButton.isHidden = !doc.hasVideo
        nextKeyButton.isHidden = !doc.hasVideo
        workflowHint.stringValue = doc.hasVideo
            ? "① 영역 그리기  ② 블러·시간 조정  ③ 필요하면 위치 기록  ④ 내보내기"
            : "① 영역 그리기  ② 블러·경계 조정  ③ 화질 선택  ④ 내보내기"
        refreshMediaInformation()
        liveBlur.videoSize = doc.appliedVideoSize
        liveBlur.videoTransform = doc.preferredTransform
        liveBlur.currentTime = doc.hasVideo ? doc.firstVideoFrameTime : 0
        canvas.currentVideoTime = liveBlur.currentTime
        mainContainer.playPauseButton.isHidden = doc.hasImage
        mainContainer.slider.isHidden = doc.hasImage
        mainContainer.timeLabel.stringValue = doc.hasImage ? (doc.url?.pathExtension.lowercased() == "gif" ? "GIF · 첫 프레임만 편집" : "이미지 · 정적 편집") : "00:00.00 / \(format(doc.duration))"
        refreshOutputFormatChoices()
        if doc.hasImage {
            mainContainer.playerLayer.isHidden = true
            liveBlur.sourceCGImage = doc.currentCGImage
        } else if let url = doc.url {
            mainContainer.playerLayer.isHidden = false
            mainContainer.playerLayer.player = player
            let item = AVPlayerItem(asset: VideoAssetPolicy.asset(url: url))
            player.replaceCurrentItem(with: item)
            liveBlur.sourceCGImage = nil
            liveBlur.attach(item: item, player: player)
            observePlaybackTime(for: item)
            endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.player.currentItem === item,
                          !self.seekCoordinator.suppressesTimeObserver else { return }
                    self.stopPlayback()
                }
            }
        }
        mainContainer.refreshMediaLayout()
        setExporting(false)
        // A leading empty segment is part of the original timeline. Open at its
        // first media frame after busy clears, while the slider still permits seeking to zero.
        if doc.hasVideo { seek(to: doc.firstVideoFrameTime) }
        refreshEraserControls()
        if let project = pendingProject {
            pendingProject = nil
            let original = pendingVideoProject
            let template = pendingTemplate
            pendingVideoProject = nil; pendingTemplate = false
            applyProject(project, clipToTarget: template)
            if let original, !template {
                videoProjectBaseline = original
                videoProjectNativeBaseline = ProjectFile(mediaPath: original.mediaPath,
                    regions: pairs.map { ProjectFile.Region(shape: $0.shape, effect: $0.effect) }, drawings: annotations)
            }
        }
        if let review = doc.videoProjectReview { workflowHint.stringValue = review }
        if let workspace = pageWorkspace {
            restoreWorkspacePage(workspace.pages[workspace.currentIndex])
            mainContainer.pageControls.isHidden = false
            mainContainer.pageLabel.stringValue = "\(workspace.currentIndex + 1) / \(workspace.pages.count)"
            mainContainer.previousPageButton.isEnabled = workspace.currentIndex > 0
            mainContainer.nextPageButton.isEnabled = workspace.currentIndex + 1 < workspace.pages.count
            copyToAllPagesButton.isHidden = workspace.pages.count < 2
            applyToPagesButton.isHidden = workspace.pages.count < 2
            removeFromAllPagesButton.isHidden = workspace.pages.count < 2
            mainContainer.pageJumpField.isHidden = workspace.pages.count < 2
            mainContainer.pageJumpField.stringValue = ""
            mainContainer.timeLabel.isHidden = true
            sourceInfoLabel.stringValue += " · \(workspace.currentIndex + 1)/\(workspace.pages.count)쪽"
            qualityTitle.stringValue = "문서 출력"
            refreshQualityInfo()
        } else {
            mainContainer.pageControls.isHidden = true
            copyToAllPagesButton.isHidden = true
            applyToPagesButton.isHidden = true
            removeFromAllPagesButton.isHidden = true
            mainContainer.timeLabel.isHidden = false
            qualityTitle.stringValue = "내보내기 화질"
            qualityPopup.isHidden = false
        }
        refreshRegionList(); refreshSelectedEditor()
        canvas.refreshOverlay(); liveBlur.refresh()
    }

    /// Start near the media's pixel size while keeping the whole image on screen.
    /// Subsequent user window resizing still uses the canvas's aspect-fit layout.
    private func fitWindowToMedia(_ size: CGSize, forWorkspace: Bool = false) {
        guard let window, let screen = window.screen ?? NSScreen.main,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return }
        let visible = screen.visibleFrame
        let chrome = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 0, height: 0)).height
        let maxWidth = max(640, visible.width - 48)
        let maxHeight = max(420, visible.height - chrome - 48)
        let sidebarWidth = MainContainerViewController.sidebarWidth + 1
        let mediaWidth = maxWidth - sidebarWidth
        let mediaHeight = maxHeight - 104
        let scale = min(1, mediaWidth / size.width, mediaHeight / size.height)
        let minimumWidth: CGFloat = forWorkspace ? min(maxWidth, 1180) : 640
        let minimumHeight: CGFloat = min(maxHeight, forWorkspace ? 760 : 700)
        let target = CGSize(width: max(minimumWidth, ceil(size.width * scale) + sidebarWidth),
                            height: max(minimumHeight, ceil(size.height * scale) + 104))
        guard let content = window.contentView,
              abs(content.bounds.width - target.width) > 1 ||
              abs(content.bounds.height - target.height) > 1 else { return }
        window.setContentSize(target)
        window.center()
    }

    func format(_ t: Double) -> String {
        guard t.isFinite else { return "00:00.00" }
        let m = Int(t) / 60, s = Int(t) % 60, cs = Int((t - floor(t)) * 100)
        return String(format: "%02d:%02d.%02d", m, s, cs)
    }

    private func refreshMediaInformation() {
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(doc.sourceBytes), countStyle: .file)
        let size = doc.appliedVideoSize
        if doc.hasImage {
            sourceInfoLabel.stringValue = "원본: \(Int(size.width)) × \(Int(size.height))px · \(doc.url?.pathExtension.uppercased() ?? "이미지") · \(bytes)"
        } else if doc.hasVideo {
            let fps = doc.videoFPS > 0 ? String(format: "%.2f fps", doc.videoFPS) : "fps 정보 없음"
            let bitRate = doc.videoBitRate > 0 ? String(format: "%.2f Mb/s", doc.videoBitRate / 1_000_000) : "비트레이트 정보 없음"
            sourceInfoLabel.stringValue = "원본: \(Int(size.width)) × \(Int(size.height))px · \(fps) · \(doc.videoCodec)\n\(bitRate) · \(format(doc.duration)) · \(bytes)"
        } else {
            sourceInfoLabel.stringValue = "파일을 열면 원본 정보가 표시됩니다."
        }
        refreshQualityInfo()
    }

    func refreshQualityInfo() {
        if let workspace = pageWorkspace {
            let format = imageFormatPopup.titleOfSelectedItem ?? "PDF"
            let note = "\n민감 정보는 단색·경계 0으로 가리세요."
            // Compression only matters for JPEG/HEIC.
            qualityPopup.isHidden = !["JPEG", "HEIC"].contains(format)
            if format == "PDF" {
                let extra = workspace.hasImageSources ? " + 이미지별 PNG" : ""
                qualityInfoLabel.stringValue = "출력: \(workspace.pages.count)쪽 · 새 PDF\(extra) (페이지를 이미지로 굳힘)" + note
            } else {
                let detail = ["PNG", "TIFF"].contains(format) ? "무손실" :
                    String(format: "압축 품질 %.0f%%", imageCompression * 100)
                qualityInfoLabel.stringValue = "출력: \(workspace.pages.count)쪽 · 페이지마다 \(format) 한 장 · \(detail) · 새 폴더" + note
            }
        } else if doc.hasImage {
            let format = imageFormatPopup.titleOfSelectedItem ?? "PNG"
            let detail = ["PNG", "TIFF"].contains(format) ? "무손실" :
                String(format: "압축 품질 %.0f%%", imageCompression * 100)
            qualityInfoLabel.stringValue = "출력: \(Int(doc.imageSize.width)) × \(Int(doc.imageSize.height))px · \(format) · \(detail)"
        } else if doc.hasVideo {
            let size = doc.appliedVideoSize
            let fps = max(1, doc.videoFPS)
            let rate = quality == .original ? max(500_000, doc.videoBitRate) :
                max(500_000, size.width * size.height * fps * quality.bitsPerPixelPerSecond)
            let fpsLabel = doc.videoFPS > 0 ? String(format: "%.2f fps", doc.videoFPS) : "원본 프레임 유지"
            qualityInfoLabel.stringValue = "출력: \(Int(size.width)) × \(Int(size.height))px · \(fpsLabel)\nH.264 · 목표 \(String(format: "%.2f", rate / 1_000_000)) Mb/s · MP4/MOV\n원본 화질도 재인코딩\(doc.hasAudio ? " · 오디오 AAC 128 kb/s" : "")"
        } else {
            qualityInfoLabel.stringValue = "파일을 열면 출력 사양이 표시됩니다."
        }
    }
}
