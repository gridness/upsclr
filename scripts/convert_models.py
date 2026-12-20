#!/usr/bin/env -S uv run --python 3.12 --script
# /// script
# requires-python = "==3.12.*"
# dependencies = [
#   "torch==2.6.0",
#   "coremltools>=8.2,<9.0",
#   "spandrel>=0.4.1",
#   "safetensors>=0.4.5",
#   "numpy>=1.26,<2.2",
#   "pillow>=10.0",
# ]
# ///
"""
Download open-license PyTorch upscaler weights and convert them to FP16 Core ML (.mlpackage).

Models (all verified open licenses):
- universal-2x : Phips/2xNomosUni_span_multijpg_ldl (SPAN, 2x, CC-BY-4.0)
- universal-4x : Phips/4xNomosUni_span_multijpg     (SPAN, 4x, CC-BY-4.0)
- photo-4x     : Phips/4xNomosWebPhoto_RealPLKSR    (RealPLKSR, 4x, CC-BY-4.0)
- art-2x       : Phips/2xHFA2k_LUDVAE_SPAN          (SPAN, 2x, CC-BY-4.0)
- art-4x       : RealESRGAN_x4plus_anime_6B         (RRDBNet-6B, 4x, BSD-3-Clause)
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import sys
import types
import urllib.request
from dataclasses import dataclass
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
import torch.nn as nn
from spandrel import ImageModelDescriptor, ModelLoader


@dataclass(frozen=True)
class ModelSpec:
    id: str
    display_name: str
    preset: str
    scale: int
    architecture: str
    tile_sizes: tuple[int, ...]
    default_tile_size: int
    preferred_compute: str | None
    license: str
    author: str
    source_url: str
    download_url: str
    filename: str
    description: str


MODELS: list[ModelSpec] = [
    ModelSpec(
        id="universal-2x",
        display_name="NomosUni SPAN 2x",
        preset="universal",
        scale=2,
        architecture="SPAN",
        tile_sizes=(256, 512),
        default_tile_size=512,
        preferred_compute=None,
        license="CC-BY-4.0",
        author="Philip Hofmann (Phhofm)",
        source_url="https://huggingface.co/Phips/2xNomosUni_span_multijpg_ldl",
        download_url="https://huggingface.co/Phips/2xNomosUni_span_multijpg_ldl/resolve/main/2xNomosUni_span_multijpg_ldl.safetensors",
        filename="2xNomosUni_span_multijpg_ldl.safetensors",
        description="Fast 2x universal upscaler for photos, mixed graphics, and clean web images.",
    ),
    ModelSpec(
        id="universal-4x",
        display_name="NomosUni SPAN 4x",
        preset="universal",
        scale=4,
        architecture="SPAN",
        tile_sizes=(256, 512),
        default_tile_size=512,
        preferred_compute=None,
        license="CC-BY-4.0",
        author="Philip Hofmann (Phhofm)",
        source_url="https://huggingface.co/Phips/4xNomosUni_span_multijpg",
        download_url="https://huggingface.co/Phips/4xNomosUni_span_multijpg/resolve/main/4xNomosUni_span_multijpg.safetensors",
        filename="4xNomosUni_span_multijpg.safetensors",
        description="Fast 4x universal upscaler for photos, web graphics, and general imagery.",
    ),
    ModelSpec(
        id="photo-4x",
        display_name="NomosWebPhoto RealPLKSR 4x",
        preset="photo",
        scale=4,
        architecture="RealPLKSR",
        tile_sizes=(256, 512),
        default_tile_size=512,
        preferred_compute="cpuAndGPU",
        license="CC-BY-4.0",
        author="Philip Hofmann (Phhofm)",
        source_url="https://huggingface.co/Phips/4xNomosWebPhoto_RealPLKSR",
        download_url="https://huggingface.co/Phips/4xNomosWebPhoto_RealPLKSR/resolve/main/4xNomosWebPhoto_RealPLKSR.safetensors",
        filename="4xNomosWebPhoto_RealPLKSR.safetensors",
        description="High-fidelity 4x photo restoration upscaler preserving natural texture and depth of field.",
    ),
    ModelSpec(
        id="art-2x",
        display_name="HFA2k LUDVAE SPAN 2x",
        preset="art",
        scale=2,
        architecture="SPAN",
        tile_sizes=(256, 512),
        default_tile_size=512,
        preferred_compute=None,
        license="CC-BY-4.0",
        author="Philip Hofmann (Phhofm)",
        source_url="https://huggingface.co/Phips/2xHFA2k_LUDVAE_SPAN",
        download_url="https://huggingface.co/Phips/2xHFA2k_LUDVAE_SPAN/resolve/main/2xHFA2k_LUDVAE_SPAN.safetensors",
        filename="2xHFA2k_LUDVAE_SPAN.safetensors",
        description="Crisp 2x upscaler for illustrations, digital art, anime, and clean linework.",
    ),
    ModelSpec(
        id="art-4x",
        display_name="Real-ESRGAN Anime 6B 4x",
        preset="art",
        scale=4,
        architecture="RRDBNet-6B",
        tile_sizes=(256, 512),
        default_tile_size=512,
        preferred_compute=None,
        license="BSD-3-Clause",
        author="Xintao Wang (Tencent ARC)",
        source_url="https://github.com/xinntao/Real-ESRGAN",
        download_url="https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.2.4/RealESRGAN_x4plus_anime_6B.pth",
        filename="RealESRGAN_x4plus_anime_6B.pth",
        description="Dedicated 4x upscaler for anime, illustrations, cel art, and sharp graphic edges.",
    ),
]


class ClampedSR(nn.Module):
    def __init__(self, inner: nn.Module) -> None:
        super().__init__()
        self.inner = inner

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return torch.clamp(self.inner(x), 0.0, 1.0)


def _plk_split_cat_forward(self: nn.Module, x: torch.Tensor) -> torch.Tensor:
    # Avoid in-place `x[:, :idx] = conv(x[:, :idx])` which lowers to Core ML MIL `slice_update`.
    # On Apple Silicon Metal GPU (cpuAndGPU), MPSGraph `slice_update` silently outputs all zeros at 512x512.
    # Mathematically identical to PLKConv2d's own training-mode path.
    x1, x2 = torch.split(x, [self.idx, x.size(1) - self.idx], dim=1)
    return torch.cat([self.conv(x1), x2], dim=1)


def patch_coreml_unsafe_ops(module: nn.Module) -> int:
    patched = 0
    for sub in module.modules():
        if type(sub).__name__ == "PLKConv2d" and hasattr(sub, "idx") and hasattr(sub, "conv"):
            sub.forward = types.MethodType(_plk_split_cat_forward, sub)
            patched += 1
    return patched


def make_test_tile(size: int) -> np.ndarray:
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float32) / float(max(size - 1, 1))
    return np.stack(
        [
            np.clip(xx * 0.8 + 0.2 * ((xx - 0.5) ** 2 + (yy - 0.5) ** 2 < 0.08), 0.0, 1.0),
            np.clip(yy * 0.8 + 0.3 * ((xx > 0.3) & (xx < 0.7) & (yy > 0.2) & (yy < 0.4)), 0.0, 1.0),
            np.clip(0.5 * (1.0 - xx) + 0.1 * np.sin(xx * 20.0), 0.0, 1.0),
        ],
        axis=0,
    )[None, ...].astype(np.float32)


def compute_unit_from_pref(pref: str | None) -> ct.ComputeUnit:
    if pref == "cpuAndGPU":
        return ct.ComputeUnit.CPU_AND_GPU
    if pref == "cpuAndNeuralEngine":
        return ct.ComputeUnit.CPU_AND_NE
    if pref == "cpuOnly":
        return ct.ComputeUnit.CPU_ONLY
    return ct.ComputeUnit.ALL


def download_file(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists() and dest.stat().st_size > 100_000:
        print(f"  [cache] {dest.name} ({dest.stat().st_size / 1_048_576:.2f} MB)")
        return
    tmp = dest.with_suffix(dest.suffix + ".part")
    print(f"  [download] {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "upsclr-model-converter/1.0.0"})
    with urllib.request.urlopen(req, timeout=120) as resp, open(tmp, "wb") as f:
        shutil.copyfileobj(resp, f)
    tmp.replace(dest)
    print(f"  [saved] {dest.name} ({dest.stat().st_size / 1_048_576:.2f} MB)")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def convert_one(spec: ModelSpec, cache_dir: Path, out_dir: Path, force: bool, skip_predict: bool = False) -> dict:
    print(f"\n==> Converting {spec.id} ({spec.display_name})")
    weight_path = cache_dir / spec.filename
    download_file(spec.download_url, weight_path)

    mlpackage_path = out_dir / f"{spec.id}.mlpackage"
    if mlpackage_path.exists() and not force:
        print(f"  [skip] {mlpackage_path} already exists (use --force to reconvert)")
        return {
            "id": spec.id,
            "displayName": spec.display_name,
            "preset": spec.preset,
            "scale": spec.scale,
            "architecture": spec.architecture,
            "tileSizes": list(spec.tile_sizes),
            "defaultTileSize": spec.default_tile_size,
            "preferredCompute": spec.preferred_compute,
            "license": spec.license,
            "author": spec.author,
            "sourceURL": spec.source_url,
            "description": spec.description,
            "weightsSHA256": sha256_file(weight_path),
        }

    descriptor = ModelLoader(device=torch.device("cpu")).load_from_file(str(weight_path))
    if not isinstance(descriptor, ImageModelDescriptor):
        raise TypeError(f"{spec.id}: expected ImageModelDescriptor, got {type(descriptor)}")

    print(
        f"  [loaded] arch={descriptor.architecture.name} scale={descriptor.scale} "
        f"in_ch={descriptor.input_channels} out_ch={descriptor.output_channels}"
    )
    if descriptor.scale != spec.scale:
        raise ValueError(f"{spec.id}: expected scale {spec.scale}, got {descriptor.scale}")

    patched = patch_coreml_unsafe_ops(descriptor.model)
    if patched:
        print(f"  [patch] replaced {patched} in-place PLKConv2d ops with Core ML-safe split/cat")

    wrapper = ClampedSR(descriptor.model.eval().float()).eval()
    sample_size = spec.tile_sizes[0]
    sample_np = make_test_tile(sample_size)
    example_input = torch.from_numpy(sample_np)

    with torch.no_grad():
        ref_out = wrapper(example_input)
        print(
            f"  [pytorch] in={tuple(example_input.shape)} -> out={tuple(ref_out.shape)} "
            f"range=[{ref_out.min().item():.4f}, {ref_out.max().item():.4f}]"
        )
        traced = torch.jit.trace(wrapper, example_input)

    if len(spec.tile_sizes) > 1:
        shape = ct.EnumeratedShapes(
            shapes=[[1, 3, s, s] for s in spec.tile_sizes],
            default=[1, 3, spec.default_tile_size, spec.default_tile_size],
        )
    else:
        s = spec.tile_sizes[0]
        shape = (1, 3, s, s)

    mlmodel = ct.convert(
        traced,
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.macOS15,
        compute_precision=ct.precision.FLOAT16,
        inputs=[ct.TensorType(name="input", shape=shape, dtype=np.float32)],
        outputs=[ct.TensorType(name="output", dtype=np.float32)],
    )

    mlmodel.author = spec.author
    mlmodel.license = spec.license
    mlmodel.short_description = spec.description
    mlmodel.version = "1.0.0"

    if mlpackage_path.exists():
        shutil.rmtree(mlpackage_path)
    out_dir.mkdir(parents=True, exist_ok=True)
    mlmodel.save(str(mlpackage_path))

    # Numerical sanity check across EVERY supported tile size using the model's preferred compute unit
    # (skip on headless CI VMs lacking virtual Metal/ANE).
    if not skip_predict:
        cu = compute_unit_from_pref(spec.preferred_compute)
        verify_model = ct.models.MLModel(str(mlpackage_path), compute_units=cu)
        for tile_sz in spec.tile_sizes:
            tile_np = sample_np if tile_sz == sample_size else make_test_tile(tile_sz)
            print(f"  [verify] running Core ML ({cu.name}) on {tile_sz}x{tile_sz} tile...")
            pred = verify_model.predict({"input": tile_np})["output"]
            if not np.isfinite(pred).all():
                raise RuntimeError(f"{spec.id}: non-finite values at tile={tile_sz} ({cu.name})")
            pred_mean = float(pred.mean())
            pred_std = float(pred.std())
            if pred_mean < 0.1 or pred_std < 0.05:
                raise RuntimeError(
                    f"{spec.id}: degenerate/black output at tile={tile_sz} ({cu.name}): "
                    f"mean={pred_mean:.4f}, std={pred_std:.4f}"
                )
            if tile_sz == sample_size:
                ref_np = ref_out.numpy()
                max_diff = float(np.max(np.abs(pred - ref_np)))
                mean_diff = float(np.mean(np.abs(pred - ref_np)))
                print(
                    f"  [verify] tile={tile_sz} shape={pred.shape} mean={pred_mean:.4f} "
                    f"mean_abs_diff={mean_diff:.5f} max_abs_diff={max_diff:.5f}"
                )
                if mean_diff > 0.02:
                    raise RuntimeError(f"{spec.id}: excessive FP16 conversion drift (mean_abs_diff={mean_diff:.5f})")
            else:
                print(f"  [verify] tile={tile_sz} shape={pred.shape} mean={pred_mean:.4f} std={pred_std:.4f}")
    else:
        print("  [verify] skipped runtime prediction (--skip-predict / CI VM)")

    pkg_size_mb = sum(p.stat().st_size for p in mlpackage_path.rglob("*") if p.is_file()) / 1_048_576
    print(f"  [done] {mlpackage_path.name} ({pkg_size_mb:.2f} MB)")

    return {
        "id": spec.id,
        "displayName": spec.display_name,
        "preset": spec.preset,
        "scale": spec.scale,
        "architecture": spec.architecture,
        "tileSizes": list(spec.tile_sizes),
        "defaultTileSize": spec.default_tile_size,
        "preferredCompute": spec.preferred_compute,
        "license": spec.license,
        "author": spec.author,
        "sourceURL": spec.source_url,
        "description": spec.description,
        "weightsSHA256": sha256_file(weight_path),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Convert upscaler PyTorch weights to Core ML FP16 .mlpackage")
    parser.add_argument("--cache-dir", type=Path, default=Path("build/weights"))
    parser.add_argument("--out-dir", type=Path, default=Path("build/mlpackages"))
    parser.add_argument("--manifest", type=Path, default=Path("Resources/Models/manifest.json"))
    parser.add_argument("--only", nargs="*", help="Only convert specific model IDs")
    parser.add_argument("--force", action="store_true", help="Force reconversion even if output exists")
    parser.add_argument(
        "--skip-predict",
        action="store_true",
        default=os.environ.get("CI", "").lower() in {"1", "true"},
        help="Skip Core ML runtime prediction verification (default on CI VMs without GPU/ANE)",
    )
    args = parser.parse_args()

    selected = MODELS
    if args.only:
        wanted = set(args.only)
        selected = [m for m in MODELS if m.id in wanted]
        unknown = wanted - {m.id for m in selected}
        if unknown:
            print(f"Unknown model IDs: {sorted(unknown)}", file=sys.stderr)
            return 2

    manifest_entries = []
    for spec in selected:
        entry = convert_one(spec, args.cache_dir, args.out_dir, args.force, skip_predict=args.skip_predict)
        manifest_entries.append(entry)

    if not args.only:
        args.manifest.parent.mkdir(parents=True, exist_ok=True)
        args.manifest.write_text(json.dumps({"version": "1.0.0", "models": manifest_entries}, indent=2) + "\n")
        print(f"\nWrote manifest to {args.manifest}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
