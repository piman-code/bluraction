# Existing BlurAction project compatibility contract

This folder provides shared **data foundations**, not a Mac or Windows application. It adds no dependency, rendering engine, media decoder, UI, installer or remote integration. Existing Mac models, `.bluraction` versions and legacy project bytes remain unchanged. The Python module uses only the standard library (Python 3.10 or newer).

Authoritative current implementation: `ProjectFile.swift`, `MultiPageProjectFile.swift`, `RegionShape.swift`, `DrawingAnnotation.swift`, `PageWorkspace.swift` and `RegionEditing.swift` in `Sources/BlurAction/`. `bluraction-project.schema.json` documents JSON Schema draft 2020-12 structure; `portable_project.py` performs additional semantic checks. Schema validation alone is insufficient. Schema tooling is optional and is not installed or used by this foundation.

The experimental v3 video metadata contract (and v4, which adds reverse covers only) is described in [VIDEO_TIMELINE.md](VIDEO_TIMELINE.md). The shared reader preserves it; application loaders still require exact native source/decoder-clock integration before accepting it. Its existence does not certify playback, audio, export or legacy-video migration.

## Containers and geometry

| Format | Required fields | Bound |
| --- | --- | --- |
| v1 single-media | `version:1`, `mediaPath`, `regions`, `drawings` | 20 MiB UTF-8 JSON |
| v2 ordered workspace | `version:2`, `title`, `currentIndex`, `pages` | 50 MiB UTF-8 JSON; 1–1,000 pages (1–200 through Mac 0.9.13, which rejects larger projects); selected index within pages |
| v2 page | `mediaPath`, `regions`, `drawings` | Up to 1,000 regions and 5,000 drawings per page |
| v2 optional page metadata | `pdfPageIndex`, `sourceSHA256`, `pdfGeometryVersion` | PDF index 0–999 (0–199 through Mac 0.9.13); digest 64 lowercase hex characters; geometry version absent/null or 1, with 1 allowed only on PDF pages |

The pages array is the page order. Regions preserve their order and drawings preserve their order; the drawing list paints above the region list in the current Mac renderer. `currentIndex` is zero-based. Item UUIDs must be unique within a page across its regions and drawings; independent pages can reuse IDs. Groups reference UUIDs; no requirement that a separate group object exist. Undo/redo stacks, selection, media contents and output files are not saved in the project contract.

Geometry is normalized to a **1×1 bottom-left canvas**. A point and a size encode as `[x,y]` and `[width,height]`; a CGRect/NSRect encodes as `[[x,y],[width,height]]`. Values need not stay inside the visible frame: finite coordinates may range from -16 to 16. Sizes are finite 0…16; polygon bounding spans must also be at most 16. Normalized line/eraser widths scale with the Mac model's width scaling rule; a future renderer must reproduce `DrawingAnnotation.scaled` and `RegionEditing.scaled`, rather than choosing a pixel width independently.

Region shape is Swift Codable's tagged object, not a `type` field:

```json
{"rectangle":{"id":"11111111-1111-4111-8111-111111111111","origin":[0.1,0.2],"size":[0.3,0.4]}}
```

`ellipse` has the same payload. `polygon` has `{id,points:[[x,y],...]}`. Exactly one supported case is accepted. Empty/one-point polygon arrays are valid model data; validation does not invent additional shape vertices.

## Effects, drawings, motion and erasure

The current adapters add optional `sourceSHA256` to v1 as a backward-compatible
single-media integrity extension. Its value is a lowercase 64-character SHA-256.
Old projects without it remain readable, but provide no prior fingerprint proof.
Older Mac builds ignore this field; the new Mac candidate and Windows adapter
validate it before applying the project and before publishing an export. This
extension does not change the v1 video/media structure into a v2 page workspace.

| Record | Required fields | Added optional fields and Mac decode defaults |
| --- | --- | --- |
| Region record | `shape`, `effect` | None |
| Region effect | `blurRadius`, `featherRadius`, `timeRange`, `enabled`, `keyframes` | `style="blur"`, `color={red:0,green:0,blue:0,alpha:1}`, `groupID=nil`, `erasures=[]`, `name=nil`, `locked=false` |
| Drawing | `id`, `kind`, `points`, `red`, `green`, `blue`, `alpha`, `lineWidth` | `fillOpacity=0`, `timeRange=[0,0]`, `keyframes=[]`, `text=""`, `groupID=nil`, `erasures=[]`, `name=nil`, `hidden=false`, `locked=false`, `fontName=nil`, `bold=true`, `textBackground=nil` |
| Keyframe | `time`, `rect` | None |
| Eraser stroke | `points`, `width` | `from=nil` |
| RGBA color | `red`, `green`, `blue`, `alpha` | None |

Supported region cover styles are `blur`, `mosaic`, `solid`. Drawing kinds are `rectangle`, `ellipse`, `line`, `freehand`, `arrow`, `text`. Unknown enum cases are rejected; future fields on otherwise known records are retained and flagged for host review. A region's hidden state is `enabled=false`; it has no `hidden` JSON property. A drawing has a separate `hidden` flag. Locked items still render but cannot be directly picked/erased. Do not conflate those states or discard group, name, font, color or erasure metadata.

### Font requests across platforms

Keep `fontName` exactly as stored, including case, an explicit empty string and
nil/omitted defaults. Selecting text or changing its weight/background must not
replace its family. Only an explicit font choice changes the stored request.
An imported named font outside the Mac's suggested list appears as its original
name; missing named fonts remain stored and visible output is refused until the
person chooses an available font. Hidden text does not block output; locking
does not authorize missing-font output or a style change.

Both hosts resolve the following ASCII generic requests, including uppercase
and mixed-case ASCII spellings. No whitespace trimming or partial-name matching
converts a named request to a generic one. Availability and rendering use the
same native resolver on each host. Non-ASCII case-fold equivalents remain an
explicit named request: Windows recognizes generic names only with ASCII
lowercasing, so `ſerif`, `ſystem` and `monoſpace` do not become generic aliases.
Mac's exact lowercased comparisons likewise do not classify those names as
generics. Qt may normalize a requested family itself (for example its surrounding
spaces); the adapter still preserves the stored string and checks named-font
availability instead of adding its own trimming or partial matching.

The Windows picker offers all seven explicit requests below as well as installed
named families; its initial native named default remains unchanged. Text Apply
sends only fields explicitly edited in that inspector. An explicit re-selection
of the displayed font can replace an omitted/null/empty default with that name;
an unchanged Apply does not do so or add an undo entry. Only explicitly selected,
unlocked text receives the edited fields, with one undo for the transaction.
Selection/page/related raw text or lock changes discard a stale inspector draft;
unrelated refreshes retain it. Omitted or null `bold` renders and displays as
`true`, matching Swift's legacy default, while its original JSON is retained
until the person explicitly edits weight. Omitted or null `text` displays as
empty without being rewritten by a font-only or weight-only edit.

| Request | Mac native resolution | Windows native resolution |
| --- | --- | --- |
| nil, empty, `System`, `Sans Serif`, `sans-serif` | Weighted system font | Qt general/sans-serif font |
| `Monospace` | Weighted monospaced system font | Verified fixed-pitch system or installed family |
| `Serif` | System descriptor with serif design | Qt serif style hint |
| `Cursive` | First available Apple Chancery, Snell Roundhand, Zapfino | Qt cursive style hint |
| `Fantasy` | First available Papyrus, Herculanum, Copperplate | Qt fantasy style hint |

If a requested Mac generic design/family cannot be created, it is unavailable;
the output gate must not approve a system-font replacement. Old-file previews
may use a fallback while retaining the original request. These mappings are
platform choices, not promises of identical glyphs or line widths. In particular,
the Mac monospaced system font fixes Latin/ASCII widths; Korean fallback glyphs
may have other widths. Exact cross-host layout needs the same installed named
font and actual output comparison on both OSes. This policy does not install or
bundle any fonts.

`blurRadius` and `featherRadius` are 0…500, `lineWidth` and eraser `width` are greater than 0 and at most 16, colors and fill opacity are 0…1. Arrays of points/keyframes cap at 100,000; erasures cap at 10,000. Numeric values must be finite. Time range is `[lower,upper]` with finite nonnegative bounds and lower ≤ upper. `[0,0]` is the whole-video sentinel; another equal interval is not that sentinel. Keyframe and erasure-start times are finite/nonnegative. The Mac JSON validator does not require sorted/unique keyframe times; this loader preserves those arrays instead of silently retiming them.

Video motion applies keyframes to the base shape at the playhead. Still images/PDF pages render with `time=nil`: base geometry, all time ranges ignored, and erasure `from` ignored. Erasure points remain in their item's base coordinate geometry and move with that item. Actual interpolation, clipping, alpha/fill composition, text layout, mosaic/blur and export must be verified against the native renderer before a Windows editor can claim matching behavior.

The original Swift decoder uses `decodeIfPresent` for added optional fields, so omitted or explicit-null optional fields have the defaults above. The shared loader **does not insert defaults or remove nulls** in saved JSON; it retains the original data. JSON whitespace, key ordering and slash escaping can change on write, but all JSON values, unknown fields and array order are preserved. Duplicate keys are rejected to avoid an ambiguous interpretation. Unknown versions are rejected. Nesting beyond 64 levels is refused as a bounded-parser safeguard.

Swift `String.count` limits are extended grapheme clusters: media paths ≤4,096, title ≤255, name/fontName ≤200, text ≤1,000. Python's standard library has no complete UAX #29 grapheme iterator. ASCII limits are enforced exactly except CRLF, which Swift counts as one cluster. Strings whose code-point count exceeds the limit and contains non-ASCII or CRLF are retained with `required_reviews` for host grapheme validation. The Windows Qt adapter uses `QTextBoundaryFinder.Grapheme`, respects UTF-16 boundaries, and resolves only the exact known grapheme review reasons after checking the complete tree. Unknown extension and legacy PDF reviews remain separate; a host review cannot be cleared merely by an acknowledgement flag. The schema uses `x-swift-graphemeLimit` annotations instead of an inaccurate JSON Schema `maxLength`. `required_reviews` is **not permission to render/export**: adapters must resolve all review reasons or refuse the operation. The same rule applies to unknown extension fields whose rendering meaning is not known.

## Mac-only extension formats v5, v6 and v7

The Mac app writes three extension versions when a region effect carries any of `decoration`, `trackingReviews` (non-empty) or `automaticCover`. A project without them keeps its original version and bytes.

| Version | Same layout as | Written when |
| --- | --- | --- |
| 5 | v1 single-media | a region uses an extension field |
| 6 | v2 ordered workspace | any page's region uses an extension field |
| 7 | v3/v4 video | a region uses an extension field; reverse covers (`inverted:true`) may also be present |

The version must match the content: a v5/v6/v7 file without an extension field, or a v1/v2/v3/v4 file with one, is refused. In these versions, unknown fields are **refused**, not retained for review. That covers the root, each page, region, effect, keyframe, erasure, drawing and the three records below. Inexact integers in model fields are also refused. The shared Python reader, the Windows app and Mac builds before these formats all refuse v5–v7 as unknown versions, so the new data is never dropped silently. `bluraction-project.schema.json` stays the portable v1–v3 contract. The Mac-only versions v4–v7 are described structurally in `bluraction-project-mac.schema.json`, which references the portable schema's definitions by `$id`; `Tests/PortableProjectTests/test_mac_schema.py` checks that its references resolve and that its enums and bounds match the Swift models.

All three fields are optional effect fields; omitted or `null` means none.

| Record | Fields (all required) | Rules (`CoverDecoration.swift`, `TrackingReview.swift`, `AutomaticCover.swift`) |
| --- | --- | --- |
| `decoration` | `text`, `scale`, `color` | Text drawn centred on the cover. `text` not blank, ≤1,000 graphemes, no NUL. `scale` 0.1…1. `color` is an RGBA color. Not applied to reverse covers. |
| `trackingReviews[]` | `id`, `start`, `end`, `reason`, `status` | `id` is a UUID, unique within the effect. `start`/`end` are finite seconds with 0 ≤ start ≤ end. `reason` is one of `lostTarget`, `recognitionGap`, `cancelled`, `sampledInterval`. `status` is `needsReview` or `corrected`. At most 10,000 per effect. |
| `automaticCover` | `kind`, `evidencePoints`, `sourceSize`, `baseNormalizedSize`, `safetyMargin`, `mode`; optional `evidenceKeyframes`, `phrases` | `kind` is `face` or `text`. `mode` is `recommended` or `generous`. `safetyMargin` is 4…32 source pixels. `sourceSize` components are 1…100,000 pixels. `baseNormalizedSize` components are in (0, 4]. `evidencePoints` holds 3…512 `[x,y]` points in −2…3, local to the tracking box, with a hull of at least 3 points. `evidenceKeyframes[]` is `{time, points}` with strictly increasing finite nonnegative times, at most 10,000. `phrases` holds at most 64 normalized phrases of 1…200 graphemes. |

`automaticCover` never replaces the stored base shape. The base shape and keyframes stay the generous fallback that `mode:"generous"` restores. `recommended` derives the displayed and exported shape from the evidence and the source-pixel margin at render time. A future reader that renders these covers must reproduce `AutomaticCover.shape(base:rect:time:reviews:)`, not approximate it.

## Paths, source identity and relinking

Project loading validates JSON only and never opens a referenced media file. `resolve_reference` uses lexical PurePath operations; it does not search the disk. Relative references resolve to the filename next to the project, matching the Mac basename rule, with both separator syntaxes flattened to prevent traversal. A new relative reference should be a bare filename.

Native POSIX absolute paths remain absolute on Mac; native Windows drive/UNC paths remain absolute on Windows. A path from the other OS yields `needs_relink`. Drive-relative `C:file.png` and root-relative `\file.png` are ambiguous and require explicit relinking. Windows reserved names (including COM/LPT superscript ¹²³ aliases), trailing dots/spaces, stream separators and invalid filename characters are not silently renamed. Windows output validation checks every path component before `Path` normalization, rejects device namespace and drive-relative destinations, and applies to project and media output. Normal drive-absolute and UNC paths remain supported. Mac POSIX destinations retain their native semantics. Path semantics are not a reason to guess that another same-named file is the original source.

`check_source` is an explicit opt-in helper: the caller supplies the selected resolved source and approved local roots. No approved roots means no source access. It reads only a nonempty, bounded regular file, refuses symlink leaves/intermediates, and checks size/inode/mtime/canonical identity around streaming SHA-256. It returns `verified`, `unverified` (no baseline), `changed`, `missing`, `blocked` or `needs_relink`. The initial lexical scope check precedes source inspection. The helper does not decode image/PDF/video data, upload it or copy it into a project.

Within a Mac video session (v3 `VideoProjectSourceBinding`), the opened source is re-verified before project save, project import, export and tracking/finding. Device, inode, size, canonical path, the parent-directory chain and the SHA-256 digest must all match the opening capture. mtime/ctime alone are **not** a change: macOS rewrites them without touching bytes (screen-recording post-processing, `com.apple.lastuseddate#PS` and other extended attributes, iCloud, Finder tags). When only the timestamps moved, the file is hashed again and must still match before the operation proceeds; a new inode, a retargeted parent symlink or different bytes are still rejected. This changes no project field or schema: nothing about timestamps is written to `.bluraction`. The Windows candidate still compares ctime strictly inside a session (`same_domain` in `source_identity.py`); aligning it is separate work.

For v2, compare saved `sourceSHA256` on **original paths as well as replacement paths** before opening/exporting. Repeat source identity verification immediately before export. An existing digest is never silently replaced. A missing hash in v1/legacy v2 is not integrity proof. `relink_media` requires the exact checked replacement path and matching saved digests; changed bytes are rejected even with a review flag. With no baseline, explicit reviewed-source acknowledgement is required. Relinking returns a new tree, changes only matching `mediaPath`, and retains all digests, geometry metadata, edits and unknown fields. Save it under a new project name using `save_project_new`.

Mac workspace source limits additionally require PDF ≤512 MiB, image ≤128 MiB and deduplicated total source bytes ≤1 GiB, readable/decodeable formats, unlocked PDFs and actual page index bounds. The generic helper defaults to ≤1 GiB for a selected file; adapters must pass the type-specific bound and enforce the total, file type, page count and decoder constraints. It is not a complete workspace opener. Filesystem race checks are best-effort integrity checks across platforms; OS-native secure file-handle ownership must be used where an adversarially mutable directory is in scope.

`pdfGeometryVersion=nil` means legacy PDF geometry. The Mac opener refuses edited legacy PDF pages when crop origin is nonzero or old crop dimensions differ from fixed display dimensions (epsilon 1e-6). Unaffected legacy pages and legacy empty pages remain valid. An edited legacy page produces a shared host-review reason because the dependency-free loader cannot inspect crop/rotation. A host must reproduce that geometry check or refuse export; **no automatic coordinate migration** and no implicit `pdfGeometryVersion=1` upgrade is provided. The Windows adapter now implements this raw geometry inspection with pinned pypdf 6.19.0, compares original PDF boxes/rotation with Qt display dimensions, and checks source identity/SHA before and after inspection. The 12-case synthetic set has two unaffected legacy pages and ten affected pages; actual raw backend execution remains pending in the current local environment. Missing pypdf explicitly refuses edited legacy PDF projects while preserving the current workspace. Unsupported UserUnit, malformed/inconsistent boxes or ambiguous geometry remain review gaps, without automatic migration. Marker 1 is retained exactly; an unknown marker or a marker on an image page is rejected.

`save_project_new` uses exclusive creation and never overwrites an existing destination (including a symlink). It writes project JSON only. Completed-content visibility is not atomic; consumers must wait for successful return. On failed writes it leaves the public path intact and raises `IncompleteProjectError.partial_output`: an inode check followed by unlink would still allow a replacement race. Inspect that explicitly incomplete output before manual removal. This helper is not a release/installer or a media-bundling operation.

## Focused verification and evidence boundaries

From the repository root:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s Tests/PortableProjectTests -v
```

Tests use temporary synthetic bytes, pure cross-OS path strings and only specifically named existing synthetic Mac QA JSON files. They never follow those fixture media references. `fixtures/GenerateSwiftContractFixtures.swift` lets the parent serial compiler create actual Swift-encoded v1/v2 rich JSON fixtures with every shape/kind, motion/erasure/style/text field. That generator references `synthetic.png` and `synthetic.pdf` by name only; it does not open or bundle media. The rich fixture test intentionally fails until the generated JSON files exist, so invented Python examples cannot substitute for actual Mac Codable evidence.

A parent-side command to build the generator (use a new QA build directory):

```sh
: "${CONTRACT_QA_BUILD:?Set a new QA build directory}"
mkdir -p "$CONTRACT_QA_BUILD/module-cache"
contract_sources=()
for contract_source in Sources/BlurAction/*.swift; do
  if [[ "${contract_source##*/}" != App.swift ]]; then
    contract_sources+=("$contract_source")
  fi
done
swiftc -target arm64-apple-macos14.0 -module-cache-path "$CONTRACT_QA_BUILD/module-cache" "${contract_sources[@]}" shared/fixtures/GenerateSwiftContractFixtures.swift -o "$CONTRACT_QA_BUILD/GenerateSwiftContractFixtures"
"$CONTRACT_QA_BUILD/GenerateSwiftContractFixtures" "$PWD/shared/fixtures"
```

The command uses a zsh/bash array and excludes `App.swift`. The parent owns compiler/test sequencing. The parent compiled and ran the generator and the shared tests on Mac; current evidence and limitations are recorded in `docs/검증-상태.md`. Python schema/data/source checks on Mac are not Windows native-runtime, installer or actual OS-input verification. The rich v2 fixture's digest is a deliberate placeholder, not a verified media baseline; source-hash tests use their own temporary synthetic bytes.
