# Changelog

## [1.1.0](https://github.com/gridness/upsclr/compare/v1.0.0...v1.1.0) (2026-12-20)


### Features

* initial Upsclr v1.0.0 macOS app, CLI, agent skill, and Sparkle release pipeline ([9fb478e](https://github.com/gridness/upsclr/commit/9fb478e55365734f32d6184acf5efeb5582b690f))

## [1.0.0](https://github.com/gridness/upsclr/releases/tag/v1.0.0)

### Features

- Native macOS Apple Silicon image upscaler with five pre-compiled offline Core ML models (`universal-2x`, `universal-4x`, `photo-4x`, `art-2x`, `art-4x`).
- Automatic offline model selection (`auto` preset) inspecting EXIF metadata, transparency, flat color fills, and micro-texture.
- Artifact-free pipeline with raised-cosine feathered tiling, reflection border padding, transparent edge color bleeding, ICC profile preservation, and EXIF/IPTC/GPS passthrough.
- Native macOS document UI with unified Liquid Glass toolbar, collapsible grouped inspector, multi-window and tabbing, split before/after compare, trackpad pinch/scroll-pan, and Spacebar hold-to-peek original.
- Embedded `upsclr` CLI sharing `~/.config/upsclr/config.json`, bundled zsh/bash/fish completions, and installable agent `SKILL.md`.
- Sparkle 2 EdDSA-signed automatic updates and DMG packaging.
