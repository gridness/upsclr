# Changelog

## [1.2.0](https://github.com/gridness/upsclr/compare/v1.1.0...v1.2.0) (2026-12-21)


### Features

* **finder:** add native Finder Quick Actions for upscaling and frame generation ([76e4ac0](https://github.com/gridness/upsclr/commit/76e4ac0fad1b4cd2f14099124f7139ed0e1c15f9))

## [1.1.0](https://github.com/gridness/upsclr/compare/v1.0.0...v1.1.0) (2026-12-20)


### Features

* **video:** add video upscaling and frame generation (Apple VT + Core ML) ([8fa1790](https://github.com/gridness/upsclr/commit/8fa1790519f65d544d0f022f02b4e5a0aca057a8))


### Bug Fixes

* **models:** fix photo-4x black output on 512px GPU tiles ([7d8ab2f](https://github.com/gridness/upsclr/commit/7d8ab2f0b780f8038e9701590230ac8852137c25))

## [1.0.0](https://github.com/gridness/upsclr/releases/tag/v1.0.0)

### Features

- Native macOS Apple Silicon image upscaler with five pre-compiled offline Core ML models (`universal-2x`, `universal-4x`, `photo-4x`, `art-2x`, `art-4x`).
- Automatic offline model selection (`auto` preset) inspecting EXIF metadata, transparency, flat color fills, and micro-texture.
- Artifact-free pipeline with raised-cosine feathered tiling, reflection border padding, transparent edge color bleeding, ICC profile preservation, and EXIF/IPTC/GPS passthrough.
- Native macOS document UI with unified Liquid Glass toolbar, collapsible grouped inspector, multi-window and tabbing, split before/after compare, trackpad pinch/scroll-pan, and Spacebar hold-to-peek original.
- Embedded `upsclr` CLI sharing `~/.config/upsclr/config.json`, bundled zsh/bash/fish completions, and installable agent `SKILL.md`.
- Sparkle 2 EdDSA-signed automatic updates and DMG packaging.
