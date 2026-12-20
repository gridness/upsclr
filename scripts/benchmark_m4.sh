#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

CLI="dist/Upsclr.app/Contents/MacOS/upsclr"
if [[ ! -x "$CLI" ]]; then
    echo "Build the app bundle first: just bundle" >&2
    exit 1
fi

TMP_DIR="$(mktemp -d /tmp/upsclr-bench.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

# Generate realistic 512x512 photo-like and art-like test PNGs
uv run --python 3.12 --with pillow --with numpy python - "$TMP_DIR" <<'PY'
import sys, numpy as np
from pathlib import Path
from PIL import Image, ImageDraw

out = Path(sys.argv[1])

# 1. Photo-like synthetic image (512x512 smooth lighting, foliage-like textures, bokeh circles, JPEG-compressed)
h, w = 512, 512
yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
rng = np.random.default_rng(42)
sky_r = np.clip(0.25 + 0.55 * (1.0 - yy / h) + 0.08 * np.sin(xx / 45.0), 0, 1)
sky_g = np.clip(0.35 + 0.45 * (1.0 - yy / h) + 0.05 * np.cos(yy / 35.0), 0, 1)
sky_b = np.clip(0.55 + 0.35 * (1.0 - yy / h), 0, 1)
photo = np.stack([sky_r, sky_g, sky_b], axis=-1)
# Horizon hill with subtle micro-texture
hill = yy > (280 + 35 * np.sin(xx / 80.0))
grain = rng.normal(0, 0.035, (h, w, 3))
photo[hill] = np.clip(np.array([0.18, 0.34, 0.22]) + grain[hill], 0, 1)
# Soft bokeh sun disc
dist = np.hypot(xx - 360, yy - 130)
sun = np.clip(1.0 - dist / 65.0, 0, 1)[..., None] ** 2
photo = np.clip(photo + sun * np.array([0.9, 0.78, 0.45]), 0, 1)
Image.fromarray((photo * 255).astype(np.uint8), "RGB").save(out / "photo_512.jpg", quality=78)

# 2. Clean crisp digital art with transparency (512x512 RGBA)
art = Image.new("RGBA", (w, h), (0, 0, 0, 0))
draw = ImageDraw.Draw(art)
draw.rounded_rectangle([40, 40, 472, 472], radius=64, fill=(28, 36, 56, 255), outline=(92, 198, 255, 255), width=8)
draw.ellipse([120, 110, 392, 382], fill=(244, 114, 92, 255), outline=(255, 245, 230, 255), width=6)
draw.polygon([(256, 140), (350, 330), (162, 330)], fill=(250, 214, 102, 255), outline=(30, 30, 40, 255), width=5)
draw.line([(80, 420), (432, 92)], fill=(120, 240, 190, 255), width=6)
art.save(out / "art_512_alpha.png")
PY

echo "==> Upsclr M4 Benchmark (512x512 inputs)"
echo ""
for pair in \
    "universal:2:photo_512.jpg" \
    "universal:4:photo_512.jpg" \
    "photo:2:photo_512.jpg" \
    "photo:4:photo_512.jpg" \
    "art:2:art_512_alpha.png" \
    "art:4:art_512_alpha.png"
do
    IFS=':' read -r preset scale fname <<< "$pair"
    out_file="$TMP_DIR/out_${preset}_${scale}x_${fname%.*}.png"
    "$CLI" upscale "$TMP_DIR/$fname" --preset "$preset" --scale "$scale" -o "$out_file" --overwrite --json | \
        python3 -c 'import sys, json; d=json.load(sys.stdin); print("  %-10s %dx%d -> %dx%d  model=%-13s  tiles=%2d  time=%.3fs" % (d["preset"], d["inputWidth"], d["inputHeight"], d["outputWidth"], d["outputHeight"], d["modelID"], d["tiles"], d["elapsedSeconds"]))'
done
