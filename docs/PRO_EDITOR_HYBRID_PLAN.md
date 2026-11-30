# CardNova PRO — Hybrid Professional Editor Plan

## Status
- Date: 2026-11-30
- Target: Windows desktop first; Android compatibility retained but not the release gate for editor milestones.
- Strategy: hybrid — retain CardNova's existing product workflows and domain model, evaluate a reusable canvas engine behind an adapter, and build CardNova-specific editor chrome/workflows around it.
- Safety: all work in `feature/pro-editor-hybrid-audit`; do not merge to `main` until Windows build and regression gates pass.

## Repository baseline audit
- The repository is currently a compact Flutter source layout: root `main.dart`, root `pubspec.yaml`, and a GitHub Actions workflow. The workflow generates the platform project at build time and copies root `main.dart` into `lib/main.dart`.
- Current pubspec declares Dart `>=3.2.0 <4.0.0` and Flutter packages including `excel`, `pdf`, `printing`, `file_picker`, `image`, `shared_preferences`, `google_fonts`, and ML Kit OCR.
- The existing design editor is `CorelStyleDesignEditorScreen`, operating directly on `CardDesign` and `CardLayer`. It already has text/rectangle/circle/line/image insertion, object movement and resize, rotation/opacity/color, text font/bold/italic/underline/alignment, grid/snap, numeric geometry, front/back, basic layer ordering, hide/lock, undo/redo and save-copy.
- The current editor is not yet a full vector editor: no confirmed multi-selection/grouping, node/Bezier editing, ruler/guides, gradient/effects pipeline, crop/mask editor, or SVG/PDF vector document model.
- The current workflow's push trigger targets `main` only. A dedicated branch CI workflow is therefore required to validate work before merge.

## Engine compatibility review (research snapshot)
### Candidate A — `flutter_canvas_editor`
- Pub.dev currently documents Windows support and a controller-driven canvas engine with drag/resize/rotate, layer ordering, undo/redo, text reflow, custom node registry, JSON persistence and PNG export.
- Its UI chrome is host-owned, which fits CardNova's need for a custom professional toolbar/inspector.
- Published under BSD-3-Clause according to its package license page.
- Important limitations found in its published API: built-in node types are background/text/image; rectangles, circles, lines and Bezier paths would need custom nodes. The documented API also says there is no host zoom/pan viewport controller. These gaps mean it is a useful reference/spike candidate, but not yet a complete fit for the full CorelDRAW-like target.
- Main concern: verify package maturity, actual Windows runtime behavior, APIs, and round-trip compatibility before adopting it.

### Candidate B — `canvas_editor_flutter`
- Provides a broader turnkey scene editor: selection, snapping, viewport, inspector, layers, history, image import/tools and PNG/JSON export; Windows is listed.
- Current 0.24.0 documentation requires Flutter 3.50 / Dart 3.14 and uses `package:material_ui` instead of Flutter's legacy Material widgets. This is a significant integration constraint for CardNova's current Material-based 500k+ character app.
- Apache-2.0 license.
- Decision: do not add this dependency to the production app until the current Flutter toolchain and Material migration impact are proven in an isolated prototype.

### Candidate C — `canvas_editor`
- MIT-licensed and supports basic overlay widgets, transforms and undo/redo, but its feature depth is too limited for the full target.

## Engine decision
- Do not add a canvas package to production dependencies yet.
- Run a two-engine spike: `canvas_editor_flutter` for its broader turnkey selection/layer/snap/history/image/inspector surface, and `flutter_canvas_editor` for its composable controller and host-owned UI.
- Compare both against the actual must-have checklist: Windows, multi-select/grouping, viewport zoom/pan, vector shapes/paths, typography, image crop/masks, persistence, PNG/PDF/SVG export, and no destructive loss when converting CardNova's existing layers.
- The package metadata and README are not enough to certify runtime quality. A Windows prototype build and manual interaction test are mandatory before choosing.

## Provisional architecture
1. Preserve `CardDesign` and `CardLayer` as CardNova's business-facing design format initially.
2. Add a separate editor adapter/module that maps CardNova layers to/from the selected engine's document model. The adapter must be loss-aware: unsupported engine properties must never silently erase existing CardNova data.
3. Keep student records, Excel import/mapping, photo matching, school settings, license state, templates and PDF/print generation outside the editor engine.
4. Save editor projects as new design copies in CardNova's existing saved-design workflow. Never mutate the built-in source template in place.
5. Keep the current editor available behind a fallback/feature flag until parity and migration tests pass.
6. Build a CardNova-specific Windows-first workspace: tool rail, canvas/viewport, rulers/guides, inspector, layers panel, document tabs and status/zoom controls.

## Feature delivery phases
- Phase 0 — safety and CI: isolated branch, Windows build workflow, capture current behavior and establish regression fixtures.
- Phase 1 — engine spike: prototype candidate(s) in a separate sample target; test Windows build, text metrics, images, transforms, selection, history, serialization and PNG export. No production dependency until all pass.
- Phase 2 — document adapter: map text, image, rectangle, circle and line layers; verify exact CardNova round-trip and unchanged PDF output.
- Phase 3 — professional interaction: multi-select, group/ungroup, keyboard shortcuts, rulers, smart guides, snapping, pan/zoom and exact geometry.
- Phase 4 — advanced graphics: pen/Bezier/path nodes, freehand, polygon/custom shapes, gradients, transparency, stroke, shadows, masks/crop and image adjustments.
- Phase 5 — print workflow: front/back pages, bleed/safe-area guides, DPI-aware PNG, print-ready PDF, SVG only where genuinely vector-safe.
- Phase 6 — integration and hardening: Excel bulk generation, template placeholders, save/open, autosave recovery, Windows packaging, accessibility and performance tests.

## Non-negotiable regression gates
- Excel import: English names remain English; values are not translated/transliterated; column mapping and row counts remain stable.
- Student data: import/edit/delete/search/class filters and photo matching remain unchanged.
- Existing ID-card preview: built-in template appearance, front/back, school name/logo/tagline, colors and photo layout remain stable.
- Output: generated PNG/PDF/print dimensions and batch generation remain stable.
- Persistence: old saved designs and templates still load; new editor saves as a copy.
- Windows: clean dependency resolution, `flutter analyze` review, `flutter build windows --release`, package ZIP and smoke test.

## Immediate next actions
1. Add branch-only Windows CI so every editor change is compiled without touching the production workflow.
2. Build an isolated engine proof-of-concept; do not change `pubspec.yaml` until the engine passes compatibility checks.
3. Refactor only the editor boundary into separate files after locating stable seams; avoid wholesale edits to the monolithic `main.dart`.
