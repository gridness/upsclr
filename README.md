# Upsclr v1.1.0 <!-- x-release-please-version -->

Native macOS offline image and video upscaler with optical-flow frame generation for Apple Silicon. Runs Core ML and Apple VideoToolbox directly on the Neural Engine and Metal GPU with zero cloud calls.

Ships with:

- **Upsclr.app.** SwiftUI macOS app with drag-and-drop for images and videos, split before/after loupe, synced before/after video compare, single-frame preview, batch queue, and settings.
- **Built-in `upsclr` CLI.** Embedded at `Upsclr.app/Contents/MacOS/upsclr`, sharing the same Core ML + VideoToolbox engines and `~/.config/upsclr/config.json`.
- **Video upscaling + frame generation.** Dual-engine video pipeline (`auto` picks Apple Temporal SR on macOS 26+ for live-action <= 1080p, or Upsclr Core ML models for art/anime, >1080p, macOS 15, and strict offline use) plus VideoToolbox Frame Rate Conversion (2x, 4x, 60/120 fps up to 8K) with scene-cut protection and lossless audio passthrough.
- **Native Finder Quick Actions.** `Upscale with Upsclr` (images and videos) and `Frame Gen with Upsclr` (videos only) in the Finder Preview pane, Quick Look, and right-click Quick Actions menu. Opens a compact Quick Sheet (or Option-click for instant run) with live Finder file progress and non-overwriting output next to the source file.
- **Shell autocompletions.** Zsh, bash, and fish via `upsclr completions install`.
- **Agent skill.** Installable `SKILL.md` via `upsclr skill install` so AI agents can run and configure Upsclr.

## Bundled presets and models

| Preset | Scale | Model | Architecture | Best for |
|---|---:|---|---|---|
| `auto` (default) | 2x / 4x | Auto-detected | Core ML | Classifies each image offline into `photo`, `art`, or `universal` |
| `universal` | 2x | `universal-2x` (NomosUni SPAN LDL) | SPAN | Fast general photos, mixed art, web graphics |
| `universal` | 4x | `universal-4x` (NomosUni SPAN) | SPAN | Fast 4x all-rounder |
| `photo` | 4x / 2x | `photo-4x` (NomosWebPhoto) | RealPLKSR | Real photos, portraits, JPEG cleanup, natural grain |
| `art` | 2x | `art-2x` (HFA2k LUDVAE) | SPAN | Illustrations, anime, digital art, icons |
| `art` | 4x | `art-4x` (Real-ESRGAN Anime 6B) | RRDBNet-6B | Heavy 4x enlargement for lineart and cel art |

Artifact prevention in the pipeline:

- Raised-cosine feathered tile overlap removes grid seams.
- Reflection border padding avoids dark edge ringing.
- Transparent PNGs unpremultiply and bleed edge colors before inference, then upscale alpha separately with Lanczos to prevent dark halos.
- Original RGB ICC profiles (sRGB, Display P3) and EXIF/IPTC/GPS metadata pass through intact.

## Install with Homebrew

```sh
brew install --cask gridness/oosama/upsclr
xattr -dr com.apple.quarantine /Applications/Upsclr.app
upsclr skill install
```

Homebrew installs `Upsclr.app`, the `upsclr` CLI, and zsh, bash, and fish shell completions automatically. Built-in Sparkle updates check GitHub Releases automatically (`Upsclr -> Check for Updates…`).

## Build locally

Requires macOS 15+ on Apple Silicon, Swift 6 Command Line Tools, `just`, and `uv` (only needed to convert weights once).

```sh
just models   # Download open-license weights, convert to Core ML FP16, compile .mlmodelc
just test     # Run unit and Core ML integration tests
just bundle   # Build release dist/Upsclr.app with embedded CLI, models, icon, and skill
just run      # Launch dist/Upsclr.app locally
```

## CLI quickstart

Run directly from the built app bundle before installing globally:

```sh
./dist/Upsclr.app/Contents/MacOS/upsclr info
./dist/Upsclr.app/Contents/MacOS/upsclr upscale photo.jpg --preset photo --scale 4
./dist/Upsclr.app/Contents/MacOS/upsclr upscale art.png --preset art --scale 2 -o art_2x.png --json
./dist/Upsclr.app/Contents/MacOS/upsclr upscale clip.mp4 --scale 2 --fps 60 --json
./dist/Upsclr.app/Contents/MacOS/upsclr upscale anime.mp4 --preset art --video-engine coreml --scale 2 --fps 2x
./dist/Upsclr.app/Contents/MacOS/upsclr upscale clip.mp4 --scale 1 --fps 60 -o clip_60fps.mp4
./dist/Upsclr.app/Contents/MacOS/upsclr config set preset photo
./dist/Upsclr.app/Contents/MacOS/upsclr models list
```

## Optional global install

```sh
just install-app            # Copy dist/Upsclr.app to /Applications/Upsclr.app
just install-cli            # Symlink upsclr to ~/.local/bin/upsclr
just install-completions    # Install zsh/bash/fish completions
just install-quick-actions  # Install Finder Quick Actions into ~/Library/Services
just install-skill          # Install SKILL.md to ~/.agents/skills/upsclr/SKILL.md
```

Or run `just install` for all five. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for model licenses and attributions.
