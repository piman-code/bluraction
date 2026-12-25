# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

BlurAction covers parts of videos, images and multi-page PDF/image documents with blur, mosaic or solid fill, and lets you draw shapes, arrows and text on top. Edits can follow motion over time. The repo holds three things:

- **Mac app** (`Sources/`, `Tests/BlurActionTests/`): Swift 5 / AppKit / AVFoundation / Core Image / Vision. macOS 14+ on arm64. No external Swift packages. This is the reference implementation.
- **Windows candidate** (`platforms/windows/`): a PySide6 (Qt) app that reads the same project format. Pinned deps are in `platforms/windows/requirements-dev.txt` (PySide6, PyAV, OpenCV CSRT tracking, pypdf, pillow-heif). It is not yet released. It does **not** have the Mac 0.9.x features (Vision auto-find, multi-target tracking, layer drag reorder).
- **Shared project contract** (`shared/`): stdlib-only Python plus a JSON schema for `.bluraction` files. `shared/COMPATIBILITY.md` is the spec. The Swift model files are authoritative.

The user-facing docs (README, `docs/`) are in Korean.

## Commands

```bash
make check                                    # the done-check: check-quick, then verify_mac.py on every suite except HEICCPUExporterTests (opens real windows, slow)
make check-quick                              # build only + the Python suites; opens no windows
swift build                                   # debug build
./scripts/test.sh                             # all Swift Testing suites in one process (needs ffmpeg for fixtures)
./scripts/test.sh --filter AutoFindTrackingLayerListTests              # one suite
./scripts/test.sh --filter "AutoFindTrackingLayerListTests/testName"   # one test
python3 scripts/verify_mac.py                 # authoritative Mac regression: each suite in its own process
python3 scripts/verify_mac.py --suite RegionTimingTests --suite VideoSeekTests
python3 -m unittest discover -s Tests/PortableProjectTests -v          # also VerificationRunnerTests, PackagingTests
```

Things to know about `scripts/verify_mac.py`:

- It writes a fresh `.build/mac-verification-<uuid>/report.json`, or the `--output` directory, which must not exist yet. A run passes only when the status is `source-linked-regression-pass`.
- It stops at the first failing suite. After a failure, rerun everything.
- A child process that exits 0 without printing a Swift Testing summary counts as a failure.
- `HEICCPUExporterTests` needs a helper-tool environment and normally fails locally, so leave it out.
- To pass many `--suite` arguments, build a bash array. zsh does not word-split `$var`.

Other test notes:

- Tests run real AppKit windows, Core Image and Vision. They need a logged-in macOS user session (WindowServer and media services).
- `tests` generate synthetic media with ffmpeg through `VideoExportTests().ffmpeg(...)`. Never use real faces, student data or user media in tests.
- Do not call `NSButton.performClick` in tests, async or not. It spins a nested event loop that can swallow the main run loop's stop, and the test process then exits 0 mid-run. Send the action directly with a `click(_:)` helper; see `MacCoverWorkflowTests` (it also flips toggle buttons first).
- Tests call some private `@objc` actions by name (`perform(NSSelectorFromString("undoTapped"))` and others). Keep those methods on `MainWindowController` under the same name: moving them elsewhere still builds but fails at runtime.
- Shared helpers: `waitUntil` (`MotionAndToolsTests.swift`), plus `ImageSession` and `VideoSession` (editor fixtures).

**Building an app bundle.** `./scripts/build_app.sh` with no flags rebuilds **and replaces `/Applications/BlurAction.app` and the root `BlurAction.app`**. It moves the old apps to `.build/backups/`.

- Use `--build-only --no-install` to get only `.build/BlurAction.app`.
- Installing to `/Applications` requires the user's explicit approval.
- Candidates are kept as new folders under `.build/candidates/BlurAction-<ver>-…app`. Each one is a release build plus `Resources/Info.plist` and `AppIcon.icns`, ad-hoc signed with `codesign --sign -`.

**Version.** The version lives in `Resources/Info.plist` (`CFBundleShortVersionString` / `CFBundleVersion`).

**Windows.**

- `scripts/verify_windows.py` runs each `Tests/WindowsAppTests` family in isolation. It only proves anything on real Windows.
- `platforms/windows/build_package.ps1` builds the frozen bundle.
- Windows builds happen in GitHub Actions (`.github/workflows/verify.yml`). There is no local Windows host.

## Architecture (Mac)

**`MainWindowController`** is the hub. `MainWindowController.swift` (~830 lines) holds its stored state, init, layout and canvas wiring, `checkpoint`/undo, `setExporting` and list refresh. Each feature lives in a same-type extension under `Sources/BlurAction/MainWindow/` (`+Tracking`, `+Finding`, `+Project`, `+MediaAndPages`, `+SelectedItem`, `+ItemEditing`, `+ToolInspector`, `+Sidebar`, `+Playback`, `+Export`, `+ContextMenu`, `+LayerList`, `+CoverReview`). New stored properties go in the main file. The staged plan is in `docs/설계-MainWindowController-분리-20261021.md`. It owns:

- the document (`DocumentModel`, optional `PageWorkspace` for multi-page);
- the edit state: `pairs: [(shape: RegionShape, effect: RegionEffect)]` for cover regions and `annotations: [DrawingAnnotation]` for drawings, which always paint above regions;
- selection and multi-selection, undo/redo, export, tracking and auto-find.

Conventions in the controller:

- **Undo.** Call `checkpoint()` once before a mutation. It pushes an `EditorSnapshot`. One user action = one checkpoint.
- **Busy lock.** `setExporting(true)` is the global lock during export, tracking or finding. It disables controls, page navigation and seeking, and `isExporting` guards every edit path.
- **Edit time.** `playheadTime` / `presentedEditTime` stamp edits with the time of the frame **actually displayed** (`liveBlur.presentedFrameTime`), which can trail the player clock by up to one frame.
- **Cancel.** `cancelTapped` routes 취소 to whichever operation is running: project save, pending load, page export, tracking (`trackingCancellation`), find (`findTask`), or video export.

**Canvas and rendering**

- `VideoCanvasView` handles drawing and hit-testing in canvas coordinates. The origin is bottom-left (not flipped). The controller connects to it through closures (`regionsBinding`, `effectForID`, `regionsUpdate`, `creationTimeProvider`).
- `BlurRenderer` plus `DrawingAnnotation.render(in:time:)` is the single compositing path. Live preview (`LiveBlurCompositor`) and the exporters (`BlurredVideoExporter`, `BlurredImageExporter`, `HEICCPUEncoder`) both use it, so preview equals output.

**Time and motion**

- `MotionTrack` and `RegionEditing` store keyframes plus a `timeRange` per item. `MotionTrack.sameTime` (1 ms) is the merge tolerance.
- Eraser holes (`erasures` / `EraseStroke`) are stored in each item's own coordinates, so they follow moves, groups and reordering.

**Project files** (geometry normalized to a 1×1 bottom-left canvas)

- v1 single media: `ProjectFile`
- v2 multi-page workspace: `MultiPageProjectFile`
- v3 video timeline metadata: `VideoProjectFile`

Changing these formats affects `shared/` and the Windows reader. Keep them compatible and update `shared/COMPATIBILITY.md` and the schema.

**Vision features**

- `ObjectTracker.trackMany` tracks many boxes in one pass, forward or backward. Backward reading walks 1-second reader chunks in reverse.
  - Vision allows **32 live `VNTrackObjectRequest` trackers per `VNSequenceRequestHandler`**. Lost trackers are released with `isLastFrame`, and larger sets run in turns of 32.
  - Only targets that were faces at the start frame get re-acquired after being lost.
- `AutoDetector` finds faces (`VNDetectFaceRectanglesRequest`, covered with an ellipse).
  - It finds text with `VNRecognizeTextRequest` plus `VNDetectTextRectanglesRequest`, run on the whole frame, on 2×2 and 4×4 tiles, and on a contrast-raised pass.
  - Text boxes are merged per sign while the union stays within 1.3× of the real text area (`mergedText` / `unionArea`).
  - Tiny finds are enlarged to just over 1%.
  - It checks for cancellation between passes.
- `MainWindowController.findAndCover` → `coverFound`:
  - It skips a place only when existing regions' actual shapes cover it completely.
  - On video it then tracks the new covers both ways. The find and its tracking form one undo step.
- `autoDetect` is an injectable closure; tests stub it.

## Working rules for this repo

- **Git is off by default.** The user banned Git operations on 2026-10-03 because CI alerts were noisy. Commit, push, PRs and fetch need explicit per-action approval.
  - When approved, put `[skip ci]` in commit and merge subjects. Workflows run on push to `main` and on PRs.
  - Never force-push.
  - The agent cannot merge PRs (blocked by the permission classifier). Give the user the `gh pr merge … [skip ci]` command instead.
- **Codex's uncommitted files are not ours.** Another agent (Codex) works on the same branch (`codex/multipage-document-blur`). Its uncommitted `docs/*`, `build-recipes/…` and Windows docs are not ours: do not commit, revert or edit them. Stage only explicit paths.
- **Deletion.** Use `/usr/bin/trash <absolute path>` only, after stating the path and the reason.
- **Backups and records.**
  - Backups follow the user's global backup rule: the general backup folder plus an entry in its list file.
  - Session records go to this project's session-summary folder in the user's notes vault, as new files. The user's global instructions give the location.
  - Keep README feature descriptions in sync with behavior. Independent reviews have flagged README drift several times.
