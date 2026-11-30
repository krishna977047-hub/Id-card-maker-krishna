# CardNova PRO — Graphic Studio Hybrid Audit & Windows-First Plan

**Status:** Audit baseline recorded; no production dependency or editor migration applied yet.  
**Target branch:** `feature/graphic-studio-hybrid-audit`  
**Production baseline:** `main` at `788805c710fc3600b719e3e5544b2993d4dd3ff7`

## 1. Safety decision

Keep the existing CardNova application as the production host. The current `CardDesign`, `CardLayer`, `Student`, Excel import, student-photo processing, ID-card preview, PDF generation, school vault, and backup/restore flows remain authoritative. The new graphic editor must be an isolated workspace with its own versioned design document and an explicit import/export adapter. Do not replace the existing card renderer or student-data model as part of the first editor integration.

All work starts on this feature branch. Do not merge to `main` until Windows build and regression tests pass.

## 2. Repository baseline found

- The tracked application is a single root-level `main.dart` file (about 522 KB / 12,825 lines at the audit commit), plus `pubspec.yaml` and one GitHub Actions workflow.
- The workflow generates Flutter platform scaffolding during CI, copies root `main.dart` into `lib/main.dart`, then runs `flutter pub get` and Windows release build. There is no checked-in `lib/` source tree or `pubspec.lock` at the root.
- `pubspec.yaml` currently allows Dart `>=3.2.0 <4.0.0`; existing UI uses the standard `package:flutter/material.dart` and `MaterialApp`.
- Current editor is `CorelStyleDesignEditorScreen`, editing a clone of `CardDesign`. It has a small custom `CardLayer` model (text/rect/circle/line/image), front/back, basic transforms, selected-object inspector, grid/snap, layers, undo/redo, and save-as-copy.
- Existing save-as-copy returns a `CardDesign` JSON object to the main screen, which stores it in `_savedTemplates` using SharedPreferences key `krishna_custom_templates_v9_3`.
- `Student` and `CardDesign` have their own JSON serialization. `CardDesign.layers` is already persisted inside the design object.
- Excel import is in `_importExcel()` and uses `FilePicker` + `excel` package. It uses header detection, then maps rows into `Student` records. Current source explicitly preserves Excel student names and class/course values exactly as supplied, with no automatic script conversion. Keep this path and its existing text values unchanged.
- The PDF/print path has a separate PDF renderer and multi-up sheet generation. The editor's on-screen renderer must not silently become the print/PDF renderer.

## 3. Engine compatibility assessment

### Candidate A — `flutter_canvas_editor` 1.2.0

Public package documentation lists Windows support and an embeddable canvas/controller, document JSON, selection, move/resize/rotate, z-order, undo/redo, text reflow, image loading, custom nodes, and PNG export. Its built-in node types are background, text, and image. It explicitly has no host zoom/pan viewport controller API. Shape/vector tools therefore need custom nodes or a host-owned overlay/tool implementation.

**Additional risk checks:** The package is very new and its linked GitHub repository currently shows 1 star, 0 forks, and 5 commits. The README claims MIT in one section, while the repository metadata and LICENSE file identify BSD-3-Clause. Resolve this licensing-label discrepancy against the actual LICENSE and publisher before shipping; do not rely on the README badge alone.

**Assessment:** Best first spike candidate for an isolated Windows proof-of-concept because it uses the normal Flutter widget integration model and leaves the toolbar/property panels under CardNova control. It is not a complete CorelDRAW engine; evaluate maintenance, actual Windows behavior, serialization, rendering fidelity, dependency constraints, and licensing before adoption.

### Candidate B — `canvas_editor_flutter` 0.24.0 + `canvas_core` + `canvas_renderer_flutter`

This package has a broader scene editor feature set: viewport, selection, snapping, layers, inspector, history, asset library, image import/tools, PNG and JSON export. However, version 0.24.0 requires Flutter 3.50 / Dart 3.14 and migrates its Material API to `package:material_ui`; the current app uses the regular Flutter Material library and declares only Dart >=3.2.0. Integrating it directly risks a host-app-wide Material migration and SDK floor increase.

**Assessment:** Do not add version 0.24.0 to the production app now. Reconsider only if CI Flutter/Dart versions are pinned and a separate compatibility spike proves the Material migration can be isolated safely.

## 4. Recommended hybrid architecture

1. Keep `main.dart` and all existing ID-card/data-entry behavior working during the first phase.
2. Introduce a dedicated Graphic Studio workspace, launched separately from Data Entry.
3. Define a versioned `GraphicDocument` schema with artboard dimensions, units, page/side, nodes, asset references, z-order, transforms, typography, fills, strokes, effects, groups, and metadata.
4. Add a one-way initial adapter from `CardDesign` / `CardLayer` to the new editor document for opening an existing design as a copy. Do not mutate the original `CardDesign` while editing.
5. Save native editor projects separately in a new My Designs storage key/folder. Use atomic writes and schema migrations. Preserve existing `krishna_custom_templates_v9_3` values.
6. Add an explicit “Use in ID Card” action only after the adapter can map supported nodes back to existing `CardDesign` fields. Unsupported effects or shapes must be reported rather than silently discarded.
7. Use a renderer boundary: interactive canvas rendering for editing; existing card/PDF renderer for current print workflows until output parity is proven.
8. Keep Excel-to-`Student` import entirely separate from GraphicDocument parsing. No automatic language conversion or normalization of imported names.

## 5. Windows-first implementation phases

### Phase 0 — Compatibility spike (first)
- Pin and report the Flutter/Dart versions used by Windows CI.
- Add a disposable example/smoke target on this branch for the candidate canvas package.
- Verify package resolution, Windows build, image import, custom fonts, JSON round-trip, PNG export, high-DPI scaling, and file path handling.
- Compare the candidate's rendered output against a known ID-card template.
- No production dependency change until all checks pass.

### Phase 1 — Document and persistence foundation
- Add editor-only source files and a versioned document schema.
- Add serialization/deserialization tests and schema migration tests.
- Add project create/open/save-copy/duplicate/rename/delete.
- Store assets under an app-managed project directory; do not rely on temporary picker paths for long-term projects.

### Phase 2 — Core editor workspace
- Desktop layout: left tool rail, central artboard/viewport, right inspector, bottom status/zoom, top command bar.
- Selection, multi-selection, move, resize, rotate, duplicate, delete, copy/paste.
- Layers: reorder, rename, lock, hide, group/ungroup.
- Rulers, guides, grid, snapping, zoom, pan, exact X/Y/W/H/rotation, align/distribute.
- Undo/redo with transactions for drags and property edits.

### Phase 3 — Professional design tools
- Text: font family, size, weight, italic, underline, alignment, tracking, line-height, outline and shadow.
- Shapes: rectangle, rounded rectangle, ellipse, line, polygon, freehand, pen/path and node editing.
- Fill/stroke: solid, gradient, transparency, stroke width/dash, shadow and blur where supported.
- Images: import, replace, crop, fit/fill, clipping masks and frame styling.
- Front/back and multiple artboards/pages.

### Phase 4 — CardNova workflows and export
- Template opens as a new editable copy; original catalog template remains untouched.
- “Use in ID Card” adapter with explicit supported-field mapping.
- PNG/JPG/SVG/PDF export and print-safe resolution.
- Keep current multi-up PDF printing and student batch generation unchanged unless separately regression-tested.

## 6. Non-negotiable regression gates

Before merging any editor change:
- Windows release build succeeds.
- Excel import tests cover English headers, Hindi headers if already supported, reordered columns, missing optional columns, empty workbook, and unchanged English cell values.
- Student add/edit/delete/search and photo assignment still work.
- Existing default templates and front/back previews remain unchanged.
- Existing PDF export, multi-up layouts, and print output remain unchanged.
- Save/reopen, full backup/restore, and saved-school switching preserve their current JSON data.
- A design edited in Graphic Studio cannot overwrite the source template unless the user explicitly chooses a supported replace action.
- No dependency or model migration is merged without a Windows build and regression evidence.

## 7. Immediate next action

Build the isolated Windows compatibility spike for `flutter_canvas_editor` and compare it against the current custom editor. Decide to adopt, wrap, or reject the package based on actual CI results. Until then, leave `pubspec.yaml`, Excel import, `CardDesign`, `Student`, and the production editor entry path unchanged.
