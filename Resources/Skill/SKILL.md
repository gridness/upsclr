---
name: upsclr
description: Upscale images offline on macOS with Upsclr (Core ML on Apple Silicon). Use when asked to upscale, enlarge, sharpen, or clean compression artifacts from photos, illustrations, anime, or folders of images, or to inspect and change Upsclr defaults.
compatibility: macOS 15+ on Apple Silicon with the upsclr CLI installed.
metadata:
  version: "1.0.0" # x-release-please-version
---

# Upsclr

Offline Core ML image upscaler for Apple Silicon. The CLI and `Upsclr.app` share one Core ML engine and one config file at `~/.config/upsclr/config.json`.

## Binary check

Verify `command -v upsclr`. If missing, check `/Applications/Upsclr.app/Contents/MacOS/upsclr` or ask the user to install the CLI from `Upsclr.app` settings or `upsclr install-cli`.

Check `upsclr --help` and `upsclr upscale --help` for full flags.

## Pick preset and scale

Match the preset to the source image, or leave `auto` (default) to classify offline:

| Source type | Preset | Scale guidance |
|---|---|---|
| Automatic detection (default) | `auto` | Inspects EXIF, alpha, flat color fills, and micro-texture to pick `photo`, `art`, or `universal` |
| Real photos, portraits, compressed web photos | `photo` | `4` for full detail, `2` for supersampled 2x without artifacts |
| Illustrations, anime, digital art, icons, linework | `art` | `2` for already-clean art, `4` for small art needing heavy enlargement |
| Mixed content, screenshots, quick batches | `universal` | `2` default fast pass, `4` for large scaling |

Use `--width`, `--height`, or `--max-edge` when the user asks for an exact target dimension. Upsclr runs neural upscaling first and downscales cleanly with Lanczos to hit the requested size.

## Run upscaling

Pass `--json` so output paths, dimensions, model used, and timing return cleanly:

```sh
upsclr upscale input.jpg --preset photo --scale 4 --json
upsclr upscale art.png --preset art --scale 2 -o art_2x.png --json
upsclr upscale ./folder --preset universal --scale 2 -o ./out --json
```

Notes:

- Transparent PNGs keep clean alpha edges automatically.
- Original ICC color profiles (sRGB, Display P3) and EXIF/IPTC metadata carry over unless `--no-metadata` is set.
- Use `--overwrite` only when the user wants to replace existing files; otherwise Upsclr writes `<name>_upscaled.<ext>` or into `-o`.
- If the user asks to inspect quality, open or view the output image directly and verify dimensions from the `--json` payload.

## Configure defaults

Configuration changes apply to both the CLI and `Upsclr.app`:

```sh
upsclr config show --json
upsclr config set preset photo
upsclr config set scale 2
upsclr config set format png
upsclr config reset
```

Run `upsclr models list --json` to inspect bundled and custom Core ML models, or `upsclr info --json` to check version, hardware, and install paths.
