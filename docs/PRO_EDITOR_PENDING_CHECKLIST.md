# CardNova PRO — Master Pending Work Checklist

Last reviewed: 2026-12-01 (dynamic placeholder token-chip CI checkpoint)  
Target: Windows-first professional ID-card design studio. All work stays on `feature/pro-editor-hybrid-audit` until the release gates pass. Keep `main` untouched.

Legend: [x] implemented in the feature branch; [~] implementation exists but still needs validation; [ ] pending.

## 1. Editor foundations
- [x] Preserve existing CardNova `CardDesign` / `CardLayer` model and legacy JSON compatibility.
- [x] Existing text, rectangle, circle, line and image insertion/editing.
- [x] Multi-select, group/ungroup, move selected objects together.
- [x] Multi-object align, duplicate and delete.
- [x] Zoom controls and scrollable canvas viewport.
- [x] Keyboard shortcuts, undo/redo, arrow-key nudging.
- [x] Rulers and smart alignment guides.
- [x] Equal horizontal/vertical distribution controls for 3+ selected objects (Windows CI and both engine-spike jobs passed on run `46424908390`).
- [~] Validate smart-snap accuracy, locked/hidden-layer behavior, group operations and undo/redo together (static CI passed; interactive Windows GUI validation remains).

## 2. Advanced vector/design tools
- [x] Freehand Pencil/Brush: draw directly on the card; editable normalized vector points persist with brush color, width and optional smoothing controls. Undo, live canvas and PDF SVG rendering use the same smoothing setting; pressure sensitivity remains pending.
- [~] Pen tool: tap to place anchor points, finish to create an editable cubic Bezier path; anchor nodes and independent incoming/outgoing tangent handles can be dragged directly on-canvas, tangent X/Y controls and closed paths are available, and nodes/handles/closure persist through JSON and render in live canvas/PDF. Click-drag tangent creation during initial drawing and interactive Windows GUI validation remain pending.
- [x] Rounded rectangles using the existing backward-compatible `rect` layer, with editable corner radius; live canvas and PDF renderers already honor the radius.
- [x] Polygon and five-point star insertion with editable size, fill, stroke and rotation; both render in the live editor and PDF export.
- [~] Custom path/node editing: Pen-created anchors and independent incoming/outgoing cubic Bezier handles are draggable on-canvas; handle coordinates are adjustable per-node in the inspector, and paths can be closed. Click-drag tangent creation during initial drawing and arbitrary path commands remain pending.\n- [x] Multi-object duplicate and horizontal/vertical reflect-layout controls; reflect mirrors selected object placement around the selection bounds and preserves undo/redo.
- [x] Fill modes: solid fill and editable linear gradients (horizontal/vertical) plus radial gradients and independent fill transparency are implemented for rectangle, circle, polygon and star layers in live canvas and PDF/SVG paths; transparency CI passed on run `46481492944` (all three jobs). Windows GUI visual validation remains pending.
- [~] Stroke controls: width, dash pattern, cap and join; inside/center/outside alignment is editable for rectangle, circle, polygon, star and closed Bezier in the live canvas and PDF/SVG export. PDF rectangle/circle stroke overlays were added in commit `cf8a712`; CI passed on run `46491367976`. Visual PDF verification remains pending.
- [~] Object effects: editable shadow blur/offset/color render for rectangle/circle in live canvas/PDF and polygon/star/closed Bezier in live canvas/PDF. PDF vector shadows use layered SVG strokes as a lightweight approximation, not true Gaussian blur; implementation passed CI on run `46492277706`. Windows GUI/PDF visual validation remains pending.
- [x] Image fit modes: contain, cover (center crop) and fill; persisted as an optional backward-compatible `imageFit` field and rendered in both live canvas and PDF.
- [~] Advanced crop positioning: horizontal/vertical crop controls and rectangle/rounded/circle image clipping masks are saved in CardLayer JSON and applied in live canvas/PDF export; custom/freeform masks and additional image positioning modes remain pending.
- [x] Image adjustments: brightness, contrast, saturation and grayscale; backward-compatible `CardLayer` defaults preserve original appearance, values persist in JSON, and one cached processor feeds both live canvas and PDF export.
- [x] Text inspector controls: font family, size, bold, italic, underline and left/center/right paragraph alignment.
- [~] Advanced typography: line spacing, letter spacing and scale-down auto-fit are persisted and applied in live editor and PDF export; PDF auto-fit uses a conservative text-size estimate. Exact font-metric parity and Windows GUI validation remain pending.
- [~] Exact geometry inspector: X/Y/W/H and rotation controls already exist; aspect-ratio lock is persisted and enforced during on-canvas resize. Unit selection and numeric-field aspect-lock behavior remain pending.
- [x] Canvas pan/hand tool, viewport-relative fit-to-page and zoom-to-selection with centering; Windows CI passes, interactive GUI validation remains.
- [x] Multi-object clipboard copy/paste via Ctrl+C/Ctrl+V and toolbar actions; paste creates fresh IDs, remaps groups, switches to active side and applies predictable safe offsets. Interactive Windows GUI validation remains pending.
- [x] Layer visibility and lock toggles; custom layer names with rename dialog; single/multi-selection Forward/Backward and To Front/To Back ordering. CI passed on run `46470902411`; interactive Windows GUI validation remains pending.

## 3. Document and template integration
- [~] JSON round-trip preserves unknown fields for Student/CardLayer/CardDesign/SchoolProject; supported-feature engine adapter proof remains pending.
- [x] Preserve unsupported/legacy fields; `Student`, `CardLayer`, `CardDesign` and `SchoolProject` retain unknown JSON properties through parse/serialize; nested model fields are preserved and canonical fields take precedence.
- [~] Template application clones and retains all existing CardLayer objects (including front/back side flags and preserved JSON fields) while applying template defaults; regression test also checks school metadata and field-visibility settings. Visual and saved-project regression validation remains pending.
- [~] Save as New Design already clones the source into a separate custom template without overwriting the built-in; interactive save/reopen validation remains pending.
- [~] Front/back layers are stored with independent `CardLayer.isBack` flags; live editor and PDF renderer filter layers by selected side, and legacy card preview/PDF have separate back-side rendering. Full UI side-switch/save/reopen and printed duplex alignment validation remain pending.
- [x] Template application regression covers preservation of school name, tagline, emergency phone, back-side rules and field visibility settings alongside independent front/back layers. Student/school text placeholders now resolve in live layer preview and PDF layer export; supported tokens and unknown-token preservation are regression-tested (runs `46608251259` and `46608281666` passed all three jobs). Visual Windows GUI and saved-project validation remain pending.
- [ ] Autosave/recovery and clear unsaved-change handling.
- [ ] Keep current editor as fallback until new editor parity is proven.

## 4. Print and export
- [x] Single-card PNG export and bulk PNG ZIP export offer 150/300/450/600 DPI; Windows analyzer, release build, portable ZIP and both canvas-engine checks passed on run `46474486276`.
- [x] Single-card PDF page dimensions and custom-sheet slot sizing use configured card width/height; CI passed on run `46475735641`.
- [x] Front/back PDF page ordering and horizontal back-side slot mirroring are centralized in tested helpers; A4 and custom-sheet exporters use the same sequence/mapping logic. Regression tests cover paired page order, front-only output and mirrored row positions. Physical printer duplex registration and visual PDF alignment remain pending.
- [~] Custom-sheet PDF exposes 0/1/2/3 mm bleed, page margins, cutting crop marks and an optional dashed safe-area guide with 3/5/8/10 mm inset. Safe-area code passed all three CI jobs in runs `46577817042` and `46577821788`; visual PDF and physical print alignment remain pending.
- [ ] Multiple cards per sheet with margins, gutters and page setup.
- [ ] SVG export only for content that can be represented faithfully as vectors.
- [ ] Verify color, transparency, fonts, image quality and dimensions in exported files.

## 5. Existing app regression — must not break
- [~] Excel import: English stays English; no Hindi translation/transliteration; exact/partial heading mapping and realistic school-register header cases are regression-tested. CI runs `46599869275` and `46603468505` passed; real workbook import and row-count validation remain pending.
- [ ] Student add/edit/delete/search/class filters remain stable.
- [~] Hindi/English photo matching helpers are extracted and regression-tested for Rahul Sharma, Pooja Verma and tolerant spelling; CI run `46583029242` passed all three jobs. Real photo-folder matching and manual photo assignment still need Windows GUI validation.
- [ ] School name, logo, tagline, colors and ID-card fields render correctly.
- [ ] Existing templates and front/back previews remain unchanged.
- [ ] Bulk ID generation and batch export remain stable.
- [ ] Existing PNG/PDF/print output remains compatible.
- [ ] Old saved designs load; new editor saves safely as a copy.

## 6. Engine and architecture decision
- [x] Isolated Windows CI compatibility spikes for `flutter_canvas_editor` and `canvas_editor_flutter` both compile/analyze successfully; manual Windows runtime interaction is still pending.
- [ ] Review both spike build/analyzer results and inspect actual Windows runtime interaction.
- [ ] Compare licensing, SDK constraints, maintenance, performance and feature gaps.
- [ ] Select engine only if it passes Windows runtime and round-trip tests; otherwise keep/improve native editor.
- [ ] Do not add an unproven engine to production dependencies.
- [ ] Refactor editor code into maintainable modules only at safe boundaries; avoid risky wholesale rewrite of monolithic app.

## 7. Release quality gates
- [ ] All feature-branch CI jobs pass on final commit.
- [ ] Flutter dependency resolution and analyzer pass with no blocking errors.
- [ ] Windows release build succeeds from clean checkout.
- [ ] Portable ZIP/installer generated and artifact integrity checked.
- [ ] Windows GUI smoke test: launch, open template, edit, save, reopen, import Excel, match photo, export PDF/PNG.
- [ ] Performance test with a realistic large batch and layered design.
- [ ] Android compatibility audit/build if Android remains a supported target.
- [ ] Only after approval and all gates: prepare PR/merge to `main` and final user download.

- Duplex PDF regression implementation: paired front/back page sequencing and mirrored back-side slot indexing are covered by `test/model_json_compatibility_test.dart`; runs `46576902046`, `46576905888`, `46576911759` and latest `46576953554` all passed all three jobs.

## Latest CI checkpoint
- Run `46603468505` on commit `69b3d3a7047e705ebc463dc49abfbe229999671e`: all three jobs passed (Windows editor compatibility and both canvas-engine spikes); the missing `dart:ui` Color import in the template compatibility test is fixed.
- Run `46571496633` on checklist commit `28f56c64439af0fdf1072012338db2d4aa6b901e`: all three jobs passed.
- Runs `46570698608` and `46570709463` on the JSON round-trip regression batch: all three jobs passed in both runs (Windows editor compatibility and both canvas-engine spikes).
- Run `46569970080` on commit `7be827407a4a66089758238e5d52eb0c07c62a2e`: unknown JSON field preservation passed all three jobs.
- Run `46492277706` on commit `e365c2e28cae1e5a65a03d008f5ce73c3482c302`: PDF vector-shadow approximation for polygon/star/closed Bezier passed all three jobs, including Windows analyzer, release build and portable ZIP packaging.
- Run `46491367976` on commit `cf8a712653cccad45242eb454753538d4f590bcb`: PDF rectangle/circle stroke alignment passed all three jobs; visual PDF verification remains pending.
- Run `46489802171` on commit `4996f5be701b457dc8f03c944a8f338aea82f2f5`: editable vector-shape shadow controls and live canvas rendering passed all three jobs, including Windows analyzer, release build and portable ZIP packaging. PDF shadow parity remains pending.
- Run `46488355781` on commit `38aad38c58b13e60549d7acf150561f7c68ebd1f`: rectangle/circle stroke-alignment controls passed all three jobs; PDF renderer still needs equivalent alignment.
- Run `46485121813` on commit `3f0e6c7adca5ddb2a482764b3a0cd356f22e9500`: stroke-alignment clipping API compatibility fix passed all three jobs, including Windows analyzer, release build and portable ZIP packaging.
- Run `46481492944` on commit `f3fae3424404cf52d924594970b7af39b4fcaef1`: editable fill transparency and all painter call sites passed all three jobs (Windows editor compatibility and both canvas-engine spikes).
- Run `46473572543` on commit `fbc1fa46557d98cf285a00befb6f2bea3ed74430`: single-card selectable DPI PNG export type fix passed all three jobs, including Windows analyzer, release build and portable ZIP packaging.
- Run `46470902411` on commit `b8394ab098cfd48cd951d9a887d74465747f7b0f`: editable layer names and multi-select layer ordering passed all three jobs (Windows editor compatibility and both canvas-engine spikes).
- Run `46469511759` on commit `72ef38a77aef2150f8b6394111003d2c1866aa2a`: radial-gradient live painter wiring passed all three jobs (Windows editor compatibility and both canvas-engine spikes).
- Run `46461430158` on commit `5561f5784105bc69e94446ae1f6f053f3faadd4c`: multi-object clipboard toolbar actions and safe paste bounds passed all three jobs.
- Run `46459846977` on commit `d1258b302c907a548a139f851440ce556377181a`: PDF typography spacing and auto-fit changes passed all three workflow jobs, including Windows release build and portable ZIP packaging.
- Run `46458466108` on commit `3f954a583affde4a39a80040b40e8948a342bec9`: viewport-relative Fit Page and centered Zoom to Selection passed all three workflow jobs, including Windows release build and portable ZIP packaging.
- Run `46457134552` on commit `d337eace254032d82b753d6486c6939c245a86d1`: hand/pan tool and zoom controls passed all three workflow jobs, including Windows release build and portable ZIP packaging.
- Run `46454886252` on commit `58d30ab880845a0879c0290f28a516d72b6d990d`: rectangle/rounded/circle image clipping masks passed all three workflow jobs.

## Latest CI checkpoint
- Run `46430504835` on commit `7583bc6682c4919d1c26c0bcd033e40045fc0cb6`: Polygon/Star implementation passed all workflow jobs; the same build also compiles the existing image-adjustment pipeline and inspector controls.
- Run `46424908390` on commit `8884707e5cedd65dffb9d04aae0809445097e22e`: Windows editor compatibility, `flutter_canvas_editor` spike and `canvas_editor_flutter` spike all passed, including Windows release build and portable ZIP packaging.
- Earlier failures were fixed: distribution icon constants and smart-guide nullable snap calculations. This is the first clean CI result for the distribution/smart-snap batch; interactive Windows GUI validation remains a separate release gate.

## Work order
1. Finish and inspect current CI; fix failures before stacking risky changes.
2. Deliver a coherent native-editor advanced-tools batch (shape/path, text/image controls and inspector) with tests.
3. Complete print/export controls and verify physical output.
4. Run integration/regression checks against existing Excel, photos, templates and batch workflows.
5. Decide engine adoption based on evidence, then run final Windows release and GUI smoke tests.


- Run `46583029242` on commit `440fa4c9285b5ef5738bc25d22ab6a51604b490d` (`Remove unused Hindi transliteration wrapper`): Windows editor compatibility and both canvas-engine checks all passed. Hindi-English photo-matching helper tests are covered by the preceding test commit; real photo-folder and GUI validation remain pending.


## Student and school placeholder checkpoint
- Added `resolveCardLayerPlaceholders` for `{{student.*}}` and `{{school.*}}` tokens, including student identity/contact/address/custom fields and school identity/contact/session/rules/signature labels.
- Live layer preview and PDF layer export use the same resolver; unknown tokens remain unchanged and ordinary text is unaffected.
- Regression tests cover populated values, aliases, ordinary text and unknown tokens.
- Run `46608251259` on commit `93c015c6949ce636ca80777ceba32a4896e0f525`: Windows editor compatibility and both canvas-engine spikes passed.
- Run `46608281666` on commit `4493490987e3b8daad6f49c3420ed19a6f91958d`: all three jobs passed, including placeholder regression tests.
- Added copyable dynamic-field ActionChips below the text editor; tapping copies a `{{token}}` to the clipboard for pasting into the text field. Includes student name, roll, class, father name, DOB, mobile, address and school name/tagline/phone/session.
- Run `46610844793` on commit `6578539190101ee6ce6cb9c7c93879894fc0c2ee`: all three jobs passed (Windows editor compatibility and both canvas-engine spikes). The preceding token-chip attempt (`46610799086`) failed due to malformed newline formatting; corrected in `6578539` and verified green.
- Remaining: Windows GUI visual check, confirm clipboard paste interaction, and saved-project reopen validation.
