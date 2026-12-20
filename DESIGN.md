---
name: Upsclr
description: Native Apple Silicon macOS image upscaler with unified Liquid Glass chrome, collapsible grouped inspector, and before/after studio canvas.
colors:
  accent: "#007AFF"
  canvas-dark: "#1E1E1E"
  canvas-light: "#E5E5EA"
  surface-window-dark: "#262626"
  surface-window-light: "#F5F5F7"
  label-primary-dark: "#FFFFFF"
  label-primary-light: "#1D1D1F"
  label-secondary-dark: "#AEAEB2"
  label-secondary-light: "#6E6E73"
  state-success: "#34C759"
  state-warning: "#FF9F0A"
  state-error: "#FF3B30"
typography:
  empty-title:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Display, sans-serif"
    fontSize: "17px"
    fontWeight: 500
    lineHeight: 1.29
  body-control:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.38
  caption-metric:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "11px"
    fontWeight: 500
    lineHeight: 1.27
    fontFeature: "\"tnum\" 1"
rounded:
  thumb: "6px"
  tray-item: "9px"
  tray: "14px"
  pill: "9999px"
spacing:
  xs: "4px"
  sm: "8px"
  md: "12px"
  lg: "16px"
  xl: "32px"
components:
  toolbar-upscale:
    backgroundColor: "{colors.accent}"
    textColor: "{colors.label-primary-dark}"
    rounded: "{rounded.pill}"
    padding: "6px 14px"
  hud-capsule:
    backgroundColor: "{colors.surface-window-dark}"
    textColor: "{colors.label-primary-dark}"
    rounded: "{rounded.pill}"
    padding: "6px 12px"
  split-handle:
    backgroundColor: "{colors.surface-window-dark}"
    textColor: "{colors.label-primary-dark}"
    rounded: "{rounded.pill}"
    size: "30px"
  batch-tray:
    backgroundColor: "{colors.surface-window-dark}"
    textColor: "{colors.label-primary-dark}"
    rounded: "{rounded.tray}"
    padding: "8px 10px"
---

# Design System: Upsclr

## Overview

**Creative North Star: "The Quiet Darkroom Table"**

Upsclr follows Apple's own macOS imaging apps, Preview and Pixelmator Pro, using macOS 26/27 Liquid Glass surfaces and AppKit semantic colors so the user's photograph or artwork owns the window. Chrome stays native, restrained, and collapsible: primary actions sit in the unified toolbar, deeper parameters tuck into a native grouped `.inspector`, and pixel inspection controls float in compact Liquid Glass pills at the bottom edge of the canvas.

Every surface respects system Light and Dark appearance, native multi-window tabbing (`NSWindow.allowsAutomaticWindowTabbing = true`), and standard macOS trackpad and keyboard muscle memory. Custom card grids, dashed web drop boxes, decorative gradients, and non-native sidebars are rejected.

**Key Characteristics:**
- Edge-to-edge native under-page canvas supporting Light and Dark Mode seamlessly.
- Unified macOS 26/27 Liquid Glass toolbar hosting Preset (`Auto` default), Scale (`2×`/`4×`), prominent `Upscale`, quick `Copy` and `Save`, and the trailing Inspector toggle.
- Native SwiftUI `.inspector(isPresented:)` with `.formStyle(.grouped)` and `.controlSize(.small)`.
- Interactive split-screen compare loupe with Liquid Glass circular handle, pinch-to-zoom, two-finger scroll-pan, and Spacebar hold-to-peek original.

## Colors

Restrained semantic macOS palette driven entirely by system AppKit/SwiftUI tokens so Dark Mode, Light Mode, Increase Contrast, and user accent colors work automatically.

### Primary
- **System Accent** (`Color.accentColor`, reference `#007AFF`): Reserved strictly for the primary `Upscale` CTA, active `Split` segment, drop highlight border, and active batch selection ring.

### Neutral
- **Under-Page Canvas** (`NSColor.underPageBackgroundColor`, Dark `#1E1E1E` / Light `#E5E5EA`): Full-bleed stage behind the artwork.
- **Window & Inspector Ground** (`NSColor.windowBackgroundColor`, Dark `#262626` / Light `#F5F5F7`): Native grouped inspector and Settings form surfaces.
- **Primary Label** (`Color.primary`, Dark `#FFFFFF` / Light `#1D1D1F`): Titles, controls, and Liquid Glass HUD readouts.
- **Secondary Label** (`Color.secondary`, Dark `#AEAEB2` / Light `#6E6E73`): Dimensions, captions, model metadata, and subtitles.

### Semantic State
- **Completion Green** (`Color.green`, `#34C759`): Upscale completion timing and installed skill/CLI indicators.
- **Warning Amber** (`Color.orange`, `#FF9F0A`): Recoverable error toasts and settings warnings.
- **Failure Red** (`Color.red`, `#FF3B30`): Failed item status badges.

**The One-Accent Rule.** Accent color marks only the primary `Upscale` action and current selection; passive metadata and chrome stay neutral.

## Typography

**System UI Font:** San Francisco (`SF Pro Display` / `SF Pro Text`) via SwiftUI semantic text styles. Zero custom display faces or decorative monospace styling.

### Hierarchy
- **Empty Title** (`.title2.weight(.medium)`, ~17pt): Calm single-line drop invitation when a window has no loaded image.
- **Body & Controls** (`.callout` / `.subheadline`, 13pt): Inspector form labels, toolbar controls, and Settings rows.
- **Metrics & Dimensions** (`.caption.monospacedDigit()`, 11pt, tabular numerals): Pixel dimensions (`320×320 → 1280×1280`, never locale-grouped with spaces), zoom percentage, and inference timings (`0.31s`).

**The Tabular Dimension Rule.** Every pixel dimension, zoom percentage, and timing value uses `.monospacedDigit()` and explicit ungrouped integer formatting so numbers never jitter or split with locale thousand separators.

## Layout

- **Minimum window size:** `780 × 540 pt`; default `1120 × 720 pt`.
- **Multi-window & tabs:** `WindowGroup(id: "workspace", for: UUID.self)` with `NSWindow.allowsAutomaticWindowTabbing = true` and `window.tabbingMode = .preferred`. Each window/tab holds its own independent `DocumentState`.
- **Collapsible Inspector:** Native `.inspector(isPresented:)` sized `min: 256pt, ideal: 280pt, max: 324pt`. Starts hidden on empty windows, expands on first image load unless manually toggled, and toggles anytime via `⌘I` or the trailing toolbar button.
- **Canvas clearance:** `48pt` horizontal padding and `96pt` bottom clearance (`166pt` when the multi-image batch tray is visible) around fit-to-window imagery.

## Elevation & Depth

Depth uses native macOS 26/27 Liquid Glass (`GlassEffectContainer` + `.glassEffect(.regular, in:)` with `.regularMaterial` fallback on macOS 15) rather than hand-rolled shadows or heavy borders.

- **Artwork shadow:** Soft ambient drop shadow (`rgba(0, 0, 0, 0.20)`, `16pt` blur, `5pt` Y offset) separating imagery from the under-page canvas.
- **Split divider:** `1.5pt` white hairline (`0.9` opacity) with tight contrast shadow (`rgba(0, 0, 0, 0.55)`, `2pt` blur) and a `30pt` interactive Liquid Glass circular thumb with `1pt` subtle white rim.

**The Real-Glass Rule.** Binary Mach-O `LC_BUILD_VERSION` stamps the installed macOS 26+/27 SDK version (`minos 15.0`, `sdk 27.3`) so macOS enables genuine WindowServer Liquid Glass for toolbars, inspectors, and `.glassEffect` containers.

## Shapes

- **Floating HUD pills & toolbar buttons:** Full capsule (`Capsule()`).
- **Split handle:** `30pt` circle (`Circle()`).
- **Batch tray & drop ring:** `14pt` continuous rounded rectangle (`RoundedRectangle(cornerRadius: 14, style: .continuous)`).
- **Batch thumbnails:** `6pt` continuous radius inside `9pt` selection frame.
- **App icon (`Resources/AppIcon.icns`):** Exact Apple HIG `824×824` continuous squircle on a `1024×1024` canvas (`22.5%` corner radius) in Apple system blue gradient (`#30B8FF` → `#087AFC` → `#0557E0`) with a crisp white `2×2` pixel cluster expanding diagonally into a bold corner viewfinder frame (`scripts/generate_icon.swift`).

## Components

- **Unified Toolbar (`MainWorkspaceView`):** Leading (`+` Open, Clear), Principal (`Auto · Photo/Art/Universal/Apple SR` preset menu with SF Symbol + `2×`/`4×` segmented control for images, or `1×`/`2×`/`4×` + `FPS` frame-gen menu for videos), Trailing (prominent `Upscale`/`Generate FPS` button with icon + label, one-click `Copy`, `Save`/`Export All`, and `Inspector` toggle).
- **Split Compare Stage (`CompareCanvasView`, `VideoStageView`):** Named coordinate space (`"compareSplit"` / `"videoSplit"`) prevents drag feedback jitter; double-click toggles Fit ↔ 100% on images; `CanvasInteractionBridge` wires two-finger scroll-pan, trackpad pinch-zoom, and Spacebar hold-to-peek original (or Play/Pause for videos); videos support synced Before/After/Split playback plus instant single-frame Split preview before full render.
- **Floating Liquid Glass Bottom HUD (`UpsclrGlassContainer`):** Groups Compare Mode (`Split` / `After` / `Before`), Zoom capsule (images) or Play/Pause + timecode scrubber (videos), and Live Progress / Result / Preview Frame capsule.
- **Grouped Inspector (`InspectorView`):** Native macOS `Form` (`.formStyle(.grouped)`, `.controlSize(.small)`) adapting seamlessly between Image (`Image`, `Model`, `Export`, `Core ML Engine`) and Video (`Video`, `Upscaling`, `Frame Generation`, `Export`, `Core ML Engine`).
- **Settings Window (`SettingsView`):** Native macOS `Settings` scene (`560 × 460 pt`) with `General` (including Video Defaults), `Models` (including Apple VideoToolbox engines status & download), and `CLI & Skill` tabs synced directly with `~/.config/upsclr/config.json`.

## Do's and Don'ts

### Do:
- **Do** keep primary actions (`Preset`, `Scale`, `Upscale`, `Copy`, `Save`, `Inspector`) reachable in one click from the unified macOS toolbar.
- **Do** use `@Observable` and SwiftUI's native `.inspector(isPresented:)` and `.formStyle(.grouped)` for all macOS panels (avoiding Xcode-only `@State` macros so CLT Swift 6 builds remain green).
- **Do** stamp the installed macOS SDK version on `UpsclrApp` in `scripts/bundle_app.sh` so macOS 26/27 Liquid Glass stays active while preserving `minos 15.0`.
- **Do** display ungrouped tabular pixel dimensions (`1280×1280`) with `.monospacedDigit()`.

### Don't:
- **Don't** put dashed web-upload boxes, custom card stacks, or fixed non-collapsible `HStack` sidebars into the workspace.
- **Don't** apply `.backgroundExtensionEffect()` to a flat empty canvas background color.
- **Don't** use `.buttonStyle(.glassProminent)` inside a macOS toolbar item where `.buttonStyle(.borderedProminent)` already receives native toolbar Liquid Glass accent styling.
- **Don't** share one singleton document state across windows; each window/tab owns its own `DocumentState`.
