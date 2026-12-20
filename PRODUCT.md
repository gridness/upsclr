# Product

<!-- impeccable:product-schema 1 -->

## Platform

ios

## Users

Solo Mac power user on Apple Silicon (M4, macOS 27) and local AI agents running CLI tools. Most GUI sessions are quick single-image drops: bring in a photo, illustration, or screenshot, upscale offline in a second or two, inspect detail at pixel level, and save or copy out. Occasional batch folder runs are secondary in the GUI and common in the CLI.

## Product Purpose

Upscale photos, illustrations, anime, icons, web graphics, and videos (with optional optical-flow frame generation) completely offline on Apple Silicon without artifacts, cloud uploads, or slow Python runtimes. Success means opening or dropping an image or video, getting the right neural engine selected automatically, confirming crisp artifact-free detail with zero friction, and exporting or copying in one click.

## Positioning

Native ~32 MB Apple Silicon macOS app with five pre-compiled FP16 Core ML models, Apple VideoToolbox Temporal Super-Resolution and Frame Rate Conversion integration, an embedded `upsclr` CLI, shell completions, and an installable agent `SKILL.md` sharing one engine and one config file at `~/.config/upsclr/config.json`.

## Operating Context

- Native macOS 15+ desktop app running on Apple Silicon (verified on M4, macOS 27.3), using SwiftUI and AppKit.
- Standard macOS document-style workspace alongside Preview and Pixelmator: native unified toolbar, collapsible inspector, native multi-window and window tabbing, drag-and-drop onto windows or Dock icon, clipboard paste (`⌘V`), one-click toolbar export/copy, trackpad pinch-to-zoom, scroll-pan, and Spacebar hold to peek original.
- Paired with built-in CLI (`Upsclr.app/Contents/MacOS/upsclr`) for terminal workflows and AI agent automation.

## Capabilities and Constraints

- Offline Core ML inference via `UpsclrCore` with automatic model selection (`auto`) plus explicit presets (`universal`, `photo`, `art`) and explicit model overrides at `2x` and `4x` scales.
- Automatic model classifier inspects EXIF camera metadata, alpha transparency, color sparsity, and edge/flat-region structure to pick `photo`, `art`, or `universal` without user guesswork, while keeping manual override one click away.
- Artifact-free pipeline: raised-cosine feathered tile blending, reflection border padding, alpha-safe edge color bleeding, Lanczos alpha scaling, ICC color profile preservation (sRGB, Display P3), and EXIF/IPTC/GPS metadata passthrough.
- Must compile with Apple Command Line Tools Swift 6 (no Xcode-only `SwiftUIMacros`; use `@Observable` for state instead of `@State` macro).
- Must look and behave unmistakably macOS-native, adopting macOS 26/27 Liquid Glass surfaces and controls natively while degrading gracefully to standard macOS materials on macOS 15.

## Brand Commitments

- Name: `Upsclr`, starting at `v1.0.0`.
- Binding visual reference from user brief: standard macOS document window like Preview or Pixelmator, native macOS toolbar, collapsible inspector, multi-window/tabbing, and native Liquid Glass support that stays genuinely macOS-native.
- Existing icon asset: `Resources/AppIcon.icns`.

## Evidence on Hand

- Live Core ML models and manifest in `Resources/Models/` (`universal-2x`, `universal-4x`, `photo-4x`, `art-2x`, `art-4x`).
- Verified M4 cold CLI timings in `scripts/benchmark_m4.sh` (0.64s to 1.96s on 512x512 inputs; warm in-app inference 0.08s to 0.32s for SPAN and Anime 6B).
- App icon in `Resources/AppIcon.icns`, CLI skill in `Resources/Skill/SKILL.md`.
- No fabricated testimonials, cloud features, or unverified benchmarks.

## Product Principles

1. The image is the workspace; chrome stays native, quiet, and collapsible.
2. Zero guesswork by default: automatic model selection chooses the right upscaler, shows what it picked, and lets the user override in one click.
3. Muscle memory first: every macOS window, toolbar, tab, trackpad, and keyboard shortcut behaves like Apple's own imaging apps.
4. One truth across GUI and CLI: shared config, shared engine, identical output quality.

## Accessibility & Inclusion

- Full Light Mode and Dark Mode semantic system colors and materials.
- Keyboard-complete workflows (`⌘O`, `⌘V`, `⌘N`, `⌘↩`, `⌘S`, `⇧⌘C`, `⌘I` inspector, `Space` hold to peek original, zoom shortcuts) and VoiceOver labels on every toolbar and canvas control.
- Respect Reduce Motion and Reduce Transparency via native SwiftUI system materials and standard transitions.
