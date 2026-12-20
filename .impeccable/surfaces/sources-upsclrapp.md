---
version: 1
slug: "sources-upsclrapp"
primary_target: "Sources/UpsclrApp"
related_targets: ["Sources/UpsclrCore","Sources/UpsclrCLI"]
---

# Upsclr Main Document Window

## Scope & Mode

- Target: `Sources/UpsclrApp` (main document window, toolbar, collapsible inspector, compare canvas, settings).
- Mode: Operate.
- Primary job: Drop or open a single image, let automatic model selection choose the right offline Core ML upscaler, inspect before/after sharpness at pixel scale, and save or copy in one click.

## Direction contract

- **THESIS:** An authentic Apple Silicon macOS imaging studio modeled on Preview and Pixelmator with native macOS 26/27 Liquid Glass surfaces, refusing boxed cross-platform sidebars and upload-widget web clichés so the image owns the window.
- **OWN-WORLD:** Semantic macOS window and under-page canvas grounds, adaptive Light and Dark Mode appearances, system San Francisco typography with tabular numerals (`monospacedDigit`), single system accent tint reserved for primary actions and active states, native unified toolbar, collapsible `.inspector` with `.formStyle(.grouped)`, and `GlassEffectContainer` / `.glassEffect` Liquid Glass floating HUD and compare handle on macOS 26+ (graceful native materials on macOS 15).
- **STORY:** User drops, opens, or pastes an image into any document window or tab, immediately sees source-to-target resolution and the auto-detected preset (`Auto -> Photo / Art / Universal`), runs offline upscaling from the toolbar or `⌘↩`, inspects detail via Liquid Glass split loupe, pinch-zoom, two-finger scroll-pan, and Spacebar hold-to-peek original, then copies or saves in one toolbar click.
- **FIRST VIEWPORT:** Edge-to-edge native canvas stage beneath a unified macOS titlebar and toolbar holding Preset (`Auto` default), Scale (`2×`/`4×`), prominent `Upscale`, one-click `Copy` and `Save`, and the trailing Inspector toggle. Empty state centers a calm native drop invitation (`Open…`, `Paste`) without dashed boxes; loaded state frames the full image with a compact floating Liquid Glass bottom HUD (`Split/After/Before`, zoom controls, timing) and optional collapsible right `.inspector`.
- **FORM:** Native macOS document window with unified toolbar, collapsible grouped inspector, native multi-window/tabbing, and Liquid Glass floating HUD; `seed: none (pinned)` — pinned by user brief: "redesign the app ui to make it mac native", "Standard macOS document window with native toolbar, collapsible inspector, and titlebar like Preview or Pixelmator, Native multi-window or tabbing so each image or batch can live in its own window, Fast one-click export or copy straight from the toolbar without digging in the sidebar, Trackpad pinch-to-zoom, scroll-pan, and Spacebar hold to peek original, also liquid glass support that is still looking mac native", "yes + model auto select".
- **FINISH:** "unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance"
