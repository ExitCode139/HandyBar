#!/usr/bin/env python3
"""Convert the official RealESRGAN weights to Core ML; run parity; stage release assets.

Usage:
    python3 scripts/convert_models.py [--models x4plus,anime-6b,general-x4v3]
                                      [--pth-cache <dir>] [--out <dir>]
                                      [--goldens <dir>] [--manifest <path>]
                                      [--assets-dir <dir>] [--work <dir>]

Runs on a conversion machine only (needs torch + coremltools; the repo venv
`.venv-convert` provides them — see the task-5 brief). For every selected model:

1. Download the official `.pth` weights (URLs + SHA-256 pinned below,
   xinntao/Real-ESRGAN, BSD-3) into `--pth-cache` (skipped when already
   present and hash-verified).
2. Convert to a Core ML **ML Program** with the fixed app contract:
   input `"tile"` `[1,3,512,512]` (fp16 dtype for fp16 models, fp32 for the
   fp32 fallback), output `"output"`. fp16 first; a parity miss reconverts
   THAT model as fp32 (owner ruling — thresholds are never adjusted).
3. Compile the `.mlpackage` to a `.mlmodelc` directory
   (`xcrun coremlcompiler`) and place it in `--out` (the app's
   bundle-pristine model destination).
4. Parity (`scripts/parity_check.py`, CPU comparison) against a torch MPS
   fp32 reference on two inputs: `Fixtures/gradient_64.png` (64×64, run
   through the golden geometry below) and a deterministic synthetic 512×512
   image (generated on the fly, never committed). The Core ML side runs
   CPU-only (`ct.ComputeUnit.CPU_ONLY`) against the uncompiled `.mlpackage`
   — the plan judges parity numbers on CPU, and coremltools 9.0 cannot load
   the compiled `.mlmodelc` layout (the compiled artifact is the same MIL
   and is verified framework-loadable instead; see task-5 report).
   Gates — fp16: SSIM >= 0.98; fp32 fallback: PSNR >= 45 dB. A model failing
   BOTH gates is a real bug: the run stops with exit 1 (BLOCKED).
5. Write goldens (`--goldens`, torch reference outputs, 256×256) for the two
   bundled models, the release zips + METADATA (`--assets-dir`) and
   `ModelManifest.json` (`--manifest`; sha256 = hash of the staged zip).

Golden geometry contract (Task 6's CoreMLEngine must reproduce it for
`Fixtures/gradient_64.png` → `Fixtures/golden_*_256.png`):
  - TileProcessor defaults (tileSize 512, overlap 24): a 64×64 image is one
    border-touching tile, so it gets a 12 px reflection ring → 88×88.
  - The engine then center-reflect-pads the tile up to the model's fixed
    512×512 input (212 px per side for 88×88).
  - Model output 2048×2048 is cropped to the 4× core:
    [(12+212)*4 : (12+212+64)*4] per axis → 256×256.
  Reflection padding uses numpy 'reflect' semantics (edge pixel not repeated),
  identical to TileProcessor.reflectIndex. The 512×512 parity image is fed
  directly (no tiling — parity compares identical inputs, not seam blending;
  seam blending is TileProcessor's own tested domain).

Weight provenance (official releases, BSD-3, verified reachable 2026-12-13):
  - RealESRGAN_x4plus.pth            v0.1.0    (release asset)
  - RealESRGAN_x4plus_anime_6B.pth   v0.2.2.4  (release asset)
  - realesr-general-x4v3.pth         v0.2.5.0  (release asset)

Architecture code vendored below (minimal, load-only copies for conversion):
  - RRDBNet / RRDB / ResidualDenseBlock — from XPixelGroup/BasicSR
    `basicsr/archs/rrdbnet_arch.py` (Apache License 2.0); Real-ESRGAN itself
    consumes BasicSR's RRDBNet (see Real-ESRGAN scripts/pytorch2onnx.py).
  - SRVGGNetCompact — from xinntao/Real-ESRGAN
    `realesrgan/archs/srvgg_arch.py` (BSD 3-Clause, (c) 2021 Xintao Wang);
    realesr-general-x4v3 is SRVGGNetCompact(num_conv=32, act_type='prelu',
    upscale=4) — confirmed by the checkpoint's state-dict shape.

Exit codes:
  0 — all selected models converted, parity-passed, artifacts + manifest staged.
  1 — parity BLOCKED: fp16 and fp32 both missed the gate (real bug — do not
      adjust thresholds; report the numbers).
  2 — usage / I/O / environment problem (missing deps, no MPS, bad URL, ...).
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import urllib.request
import zipfile
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from PIL import Image

try:
    import coremltools as ct
except ImportError:  # clean CLI message instead of a raw traceback
    print("error: convert_models.py requires coremltools (pip install coremltools): run inside .venv-convert",
          file=sys.stderr)
    sys.exit(2)

SCRIPTS_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPTS_DIR.parent

# ---------------------------------------------------------------------------
# Vendored model architectures (minimal, load-only — see module docstring for
# provenance and licenses). Kept structurally identical to upstream so the
# official state dicts load with strict=True.
# ---------------------------------------------------------------------------

# --- BasicSR `basicsr/archs/rrdbnet_arch.py` — Apache License 2.0,
# --- Copyright the BasicSR contributors (XPixelGroup). Vendored minus the
# --- registry decorator and weight-init helpers (we load pretrained weights).
class ResidualDenseBlock(nn.Module):
    """Residual Dense Block. Used in RRDB block in ESRGAN. (BasicSR, Apache-2.0)"""

    def __init__(self, num_feat=64, num_grow_ch=32):
        super(ResidualDenseBlock, self).__init__()
        self.conv1 = nn.Conv2d(num_feat, num_grow_ch, 3, 1, 1)
        self.conv2 = nn.Conv2d(num_feat + num_grow_ch, num_grow_ch, 3, 1, 1)
        self.conv3 = nn.Conv2d(num_feat + 2 * num_grow_ch, num_grow_ch, 3, 1, 1)
        self.conv4 = nn.Conv2d(num_feat + 3 * num_grow_ch, num_grow_ch, 3, 1, 1)
        self.conv5 = nn.Conv2d(num_feat + 4 * num_grow_ch, num_feat, 3, 1, 1)
        self.lrelu = nn.LeakyReLU(negative_slope=0.2, inplace=True)

    def forward(self, x):
        x1 = self.lrelu(self.conv1(x))
        x2 = self.lrelu(self.conv2(torch.cat((x, x1), 1)))
        x3 = self.lrelu(self.conv3(torch.cat((x, x1, x2), 1)))
        x4 = self.lrelu(self.conv4(torch.cat((x, x1, x2, x3), 1)))
        x5 = self.conv5(torch.cat((x, x1, x2, x3, x4), 1))
        # Empirically, we use 0.2 to scale the residual for better performance
        return x5 * 0.2 + x


class RRDB(nn.Module):
    """Residual in Residual Dense Block. Used in RRDB-Net in ESRGAN. (BasicSR, Apache-2.0)"""

    def __init__(self, num_feat, num_grow_ch=32):
        super(RRDB, self).__init__()
        self.rdb1 = ResidualDenseBlock(num_feat, num_grow_ch)
        self.rdb2 = ResidualDenseBlock(num_feat, num_grow_ch)
        self.rdb3 = ResidualDenseBlock(num_feat, num_grow_ch)

    def forward(self, x):
        out = self.rdb1(x)
        out = self.rdb2(out)
        out = self.rdb3(out)
        # Empirically, we use 0.2 to scale the residual for better performance
        return out * 0.2 + x


class RRDBNet(nn.Module):
    """Networks consisting of Residual in Residual Dense Block (ESRGAN).
    (BasicSR, Apache-2.0) — vendored for scale=4 only."""

    def __init__(self, num_in_ch, num_out_ch, scale=4, num_feat=64, num_block=23, num_grow_ch=32):
        super(RRDBNet, self).__init__()
        self.scale = scale
        self.conv_first = nn.Conv2d(num_in_ch, num_feat, 3, 1, 1)
        self.body = nn.Sequential(*[RRDB(num_feat, num_grow_ch) for _ in range(num_block)])
        self.conv_body = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
        # upsample
        self.conv_up1 = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
        self.conv_up2 = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
        self.conv_hr = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
        self.conv_last = nn.Conv2d(num_feat, num_out_ch, 3, 1, 1)
        self.lrelu = nn.LeakyReLU(negative_slope=0.2, inplace=True)

    def forward(self, x):
        feat = self.conv_first(x)
        body_feat = self.conv_body(self.body(feat))
        feat = feat + body_feat
        # upsample
        feat = self.lrelu(self.conv_up1(F.interpolate(feat, scale_factor=2, mode='nearest')))
        feat = self.lrelu(self.conv_up2(F.interpolate(feat, scale_factor=2, mode='nearest')))
        out = self.conv_last(self.lrelu(self.conv_hr(feat)))
        return out


# --- Real-ESRGAN `realesrgan/archs/srvgg_arch.py` — BSD 3-Clause License,
# --- Copyright (c) 2021 Xintao Wang. Vendored minus the registry decorator.
class SRVGGNetCompact(nn.Module):
    """A compact VGG-style network structure for super-resolution. (Real-ESRGAN, BSD-3)"""

    def __init__(self, num_in_ch=3, num_out_ch=3, num_feat=64, num_conv=16, upscale=4, act_type='prelu'):
        super(SRVGGNetCompact, self).__init__()
        self.num_in_ch = num_in_ch
        self.num_out_ch = num_out_ch
        self.num_feat = num_feat
        self.num_conv = num_conv
        self.upscale = upscale
        self.act_type = act_type

        self.body = nn.ModuleList()
        # the first conv
        self.body.append(nn.Conv2d(num_in_ch, num_feat, 3, 1, 1))
        # the first activation
        if act_type == 'relu':
            activation = nn.ReLU(inplace=True)
        elif act_type == 'prelu':
            activation = nn.PReLU(num_parameters=num_feat)
        elif act_type == 'leakyrelu':
            activation = nn.LeakyReLU(negative_slope=0.1, inplace=True)
        self.body.append(activation)

        # the body structure
        for _ in range(num_conv):
            self.body.append(nn.Conv2d(num_feat, num_feat, 3, 1, 1))
            # activation
            if act_type == 'relu':
                activation = nn.ReLU(inplace=True)
            elif act_type == 'prelu':
                activation = nn.PReLU(num_parameters=num_feat)
            elif act_type == 'leakyrelu':
                activation = nn.LeakyReLU(negative_slope=0.1, inplace=True)
            self.body.append(activation)

        # the last conv
        self.body.append(nn.Conv2d(num_feat, num_out_ch * upscale * upscale, 3, 1, 1))
        # upsample
        self.upsampler = nn.PixelShuffle(upscale)

    def forward(self, x):
        out = x
        for i in range(0, len(self.body)):
            out = self.body[i](out)

        out = self.upsampler(out)
        # add the nearest upsampled image, so that the network learns the residual
        base = F.interpolate(x, scale_factor=self.upscale, mode='nearest')
        out += base
        return out


# ---------------------------------------------------------------------------
# Model catalog — official weights (BSD-3), URLs + SHA-256 pinned 2026-12-13.
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class ModelSpec:
    model_id: str          # manifest id: "x4plus" | "anime-6b" | "general-x4v3"
    pth_file: str          # official checkpoint file name
    pth_url: str           # official release asset URL
    pth_sha256: str        # SHA-256 of the official .pth
    file_name: str         # Core ML artifact name == manifest fileName
    kind: str              # "bundled" | "download"
    arch: str              # "rrdb" | "srvgg"
    arch_kwargs: dict      # architecture kwargs (num_block / num_conv)
    golden_name: str | None  # committed golden file name (None = not committed)


MODEL_SPECS = {
    "x4plus": ModelSpec(
        model_id="x4plus",
        pth_file="RealESRGAN_x4plus.pth",
        pth_url="https://github.com/xinntao/Real-ESRGAN/releases/download/v0.1.0/RealESRGAN_x4plus.pth",
        pth_sha256="4fa0d38905f75ac06eb49a7951b426670021be3018265fd191d2125df9d682f1",
        file_name="RealESRGAN_x4plus.mlmodelc",
        kind="bundled",
        arch="rrdb",
        arch_kwargs={"num_block": 23},
        golden_name="golden_x4plus_256.png",
    ),
    "anime-6b": ModelSpec(
        model_id="anime-6b",
        pth_file="RealESRGAN_x4plus_anime_6B.pth",
        pth_url="https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.2.4/RealESRGAN_x4plus_anime_6B.pth",
        pth_sha256="f872d837d3c90ed2e05227bed711af5671a6fd1c9f7d7e91c911a61f155e99da",
        file_name="RealESRGAN_x4plus_anime_6B.mlmodelc",
        kind="bundled",
        arch="rrdb",
        arch_kwargs={"num_block": 6},
        golden_name="golden_anime_6B_256.png",
    ),
    "general-x4v3": ModelSpec(
        model_id="general-x4v3",
        pth_file="realesr-general-x4v3.pth",
        pth_url="https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesr-general-x4v3.pth",
        pth_sha256="8dc7edb9ac80ccdc30c3a5dca6616509367f05fbc184ad95b731f05bece96292",
        file_name="realesr-general-x4v3.mlmodelc",
        kind="download",
        arch="srvgg",
        arch_kwargs={"num_conv": 32},
        golden_name=None,  # on-demand model: parity still runs, golden not committed
    ),
}
MODEL_ORDER = ["x4plus", "anime-6b", "general-x4v3"]

# Owner ruling (task brief): fp16 first; parity gates per precision.
FP16_MIN_SSIM = 0.98
FP32_MIN_PSNR = 45.0

# App model contract (plan Global Constraints).
TILE_SIZE = 512
TILE_OVERLAP = 24          # TileProcessor default
SCALE = 4

# Parity gate thresholds handed to parity_check.py (0 disables a metric).
FP16_GATE = ("--min-psnr", "0", "--min-ssim", str(FP16_MIN_SSIM))
FP32_GATE = ("--min-psnr", str(FP32_MIN_PSNR), "--min-ssim", "0")


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def sha256_of(path):
    """Lowercase hex SHA-256 of the file at `path` (streamed)."""
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def ensure_pth(spec, cache_dir):
    """Return the verified local `.pth` path; download when missing/stale."""
    cache_dir.mkdir(parents=True, exist_ok=True)
    target = cache_dir / spec.pth_file
    if target.is_file() and sha256_of(target) == spec.pth_sha256:
        return target
    tmp = target.with_suffix(".download")
    print("fetching {} ...".format(spec.pth_url))
    try:
        with urllib.request.urlopen(spec.pth_url) as response, open(tmp, "wb") as out:
            shutil.copyfileobj(response, out)
    except OSError as e:
        tmp.unlink(missing_ok=True)
        raise RuntimeError("download failed for {}: {}".format(spec.pth_url, e)) from e
    actual = sha256_of(tmp)
    if actual != spec.pth_sha256:
        tmp.unlink(missing_ok=True)
        raise RuntimeError("SHA-256 mismatch for {}: expected {} got {}".format(
            spec.pth_file, spec.pth_sha256, actual))
    os.replace(tmp, target)
    return target


def reflect_index(i, n):
    """Mirror-reflect an out-of-range index into 0..<n (numpy 'reflect'
    semantics — identical to TileProcessor.reflectIndex)."""
    if n == 1:
        return 0
    v = i
    while True:
        if v < 0:
            v = -v
        elif v >= n:
            v = 2 * (n - 1) - v
        else:
            return v


def reflect_pad_xy(arr, pad_y, pad_x):
    """Reflect-pad the spatial axes of a (H, W) or (H, W, C) array: `pad_y`
    rows and `pad_x` columns on both sides. numpy 'reflect' semantics
    (edge pixel not repeated), identical to TileProcessor.reflectIndex."""
    if pad_y == 0 and pad_x == 0:
        return arr
    h, w = arr.shape[0], arr.shape[1]
    rows = np.array([reflect_index(y - pad_y, h) for y in range(h + 2 * pad_y)])
    cols = np.array([reflect_index(x - pad_x, w) for x in range(w + 2 * pad_x)])
    return arr[rows][:, cols] if arr.ndim == 3 else arr[np.ix_(rows, cols)]


def golden_model_input(img_rgb):
    """Replicate the app pipeline's model input for `img_rgb` (uint8 HxWx3).

    Two composed reflection stages, exactly as the app runs them:
    1. TileProcessor single-tile geometry — border ring of
       min(overlap/2, min(w, h)) on every side.
    2. The engine's center-reflect pad of that tile up to the model's fixed
       512×512 input.
    The two stages are applied as two separate reflect passes (composing
    reflect pads is NOT equivalent to one larger pass). Returns the 512×512
    uint8 model input plus the output crop (left, top, size) of the model's
    2048×2048 result that corresponds to the original image.
    """
    h, w = img_rgb.shape[:2]
    pad = min(TILE_OVERLAP // 2, min(w, h))
    padded = reflect_pad_xy(img_rgb, pad, pad)
    ph, pw = padded.shape[:2]
    if ph > TILE_SIZE or pw > TILE_SIZE:
        raise ValueError("golden geometry supports inputs whose padded tile fits 512×512; "
                         "got {}×{} (padded {}×{})".format(w, h, pw, ph))
    if (TILE_SIZE - ph) % 2 or (TILE_SIZE - pw) % 2:
        raise ValueError("center pad-to-512 requires even slack; got {}×{}".format(pw, ph))
    extra_y = (TILE_SIZE - ph) // 2
    extra_x = (TILE_SIZE - pw) // 2
    canvas = reflect_pad_xy(padded, extra_y, extra_x)
    left = (pad + extra_x) * SCALE
    top = (pad + extra_y) * SCALE
    return canvas, (left, top, w * SCALE)


def synthetic_512():
    """Deterministic 512×512 uint8 RGB test image: smooth fields + sharp
    shapes + mild noise (seed pinned; generated on the fly, never committed)."""
    y, x = np.mgrid[0:TILE_SIZE, 0:TILE_SIZE].astype(np.float64)
    img = np.zeros((TILE_SIZE, TILE_SIZE, 3), dtype=np.float64)
    img[..., 0] = 128 + 70 * np.sin(2 * np.pi * (x + 0.3 * y) / 97) + 40 * np.cos(2 * np.pi * y / 31)
    img[..., 1] = 128 + 70 * np.sin(2 * np.pi * (y + 0.3 * x) / 89) + 40 * np.cos(2 * np.pi * x / 37)
    img[..., 2] = 128 + 70 * np.cos(2 * np.pi * (x - y) / 113) + 40 * np.sin(2 * np.pi * (x + y) / 43)
    rng = np.random.default_rng(20261213)
    for _ in range(12):
        cx, cy = rng.integers(32, TILE_SIZE - 32, 2)
        r = int(rng.integers(12, 60))
        mask = (x - cx) ** 2 + (y - cy) ** 2 <= r * r
        img[mask] = rng.integers(0, 256, 3)
    img += rng.normal(0.0, 6.0, img.shape)
    return np.clip(img, 0, 255).astype(np.uint8)


def load_rgb(path):
    """Load an image as uint8 RGB (H, W, 3)."""
    with Image.open(path) as im:
        return np.asarray(im.convert("RGB"), dtype=np.uint8)


def save_png(path, arr):
    Image.fromarray(arr.astype(np.uint8)).save(path)


# ---------------------------------------------------------------------------
# Torch side: model build + reference inference
# ---------------------------------------------------------------------------

def unwrap_state_dict(raw):
    """Official checkpoints wrap the state dict under params_ema / params."""
    if isinstance(raw, dict):
        for key in ("params_ema", "params"):
            inner = raw.get(key)
            if isinstance(inner, dict):
                return inner
    return raw


def build_torch_model(spec, pth_path):
    """Build the architecture for `spec` and load the official weights (strict)."""
    if spec.arch == "rrdb":
        model = RRDBNet(num_in_ch=3, num_out_ch=3, scale=SCALE, num_feat=64,
                        num_grow_ch=32, **spec.arch_kwargs)
    elif spec.arch == "srvgg":
        model = SRVGGNetCompact(num_in_ch=3, num_out_ch=3, num_feat=64,
                                upscale=SCALE, act_type="prelu", **spec.arch_kwargs)
    else:
        raise ValueError("unknown arch: {}".format(spec.arch))
    raw = torch.load(pth_path, map_location="cpu", weights_only=True)
    model.load_state_dict(unwrap_state_dict(raw), strict=True)
    model.eval()
    return model


def torch_reference_infer(model, device, img512_rgb):
    """fp32 torch reference: uint8 RGB 512×512 → uint8 RGB 2048×2048."""
    x = torch.from_numpy(img512_rgb.astype(np.float32) / 255.0)
    x = x.permute(2, 0, 1).unsqueeze(0).to(device)
    with torch.no_grad():
        out = model(x)
    out = out.clamp(0.0, 1.0)
    out = out[0].permute(1, 2, 0).cpu().numpy()
    return (out * 255.0).round().astype(np.uint8)


# ---------------------------------------------------------------------------
# Core ML side: convert + compile + inference
# ---------------------------------------------------------------------------

def convert_to_coreml(model, precision, mlmodel_path):
    """Trace + convert to an ML Program with the fixed tile/output contract."""
    example = torch.zeros(1, 3, TILE_SIZE, TILE_SIZE)
    with torch.no_grad():
        traced = torch.jit.trace(model, example)
    dtype = np.float16 if precision == "fp16" else np.float32
    compute_precision = ct.precision.FLOAT16 if precision == "fp16" else ct.precision.FLOAT32
    mlprogram = ct.convert(
        traced,
        inputs=[ct.TensorType(name="tile", shape=(1, 3, TILE_SIZE, TILE_SIZE), dtype=dtype)],
        outputs=[ct.TensorType(name="output")],
        compute_precision=compute_precision,
        minimum_deployment_target=ct.target.macOS14,
        convert_to="mlprogram",
    )
    # ct.convert already returns an MLModel; save it as an .mlpackage.
    mlprogram.save(str(mlmodel_path))


def compile_mlmodelc(mlpackage_path, mlmodelc_path):
    """Compile `.mlpackage` → `.mlmodelc` directory via Xcode's coremlcompiler.

    coremlcompiler treats its output argument as a directory and nests
    `<input-stem>.mlmodelc` inside it, so we compile into a staging directory
    and move the compiled bundle to its final flat location (the layout the
    Core ML framework loads: coremldata.bin/model.mil/metadata.json/weights).
    """
    if mlmodelc_path.exists():
        shutil.rmtree(mlmodelc_path)
    staging = mlmodelc_path.parent / (mlmodelc_path.name + ".staging")
    if staging.exists():
        shutil.rmtree(staging)
    staging.mkdir(parents=True)
    result = subprocess.run(
        ["xcrun", "coremlcompiler", "compile", str(mlpackage_path), str(staging)],
        capture_output=True, text=True)
    if result.returncode != 0:
        shutil.rmtree(staging, ignore_errors=True)
        raise RuntimeError("coremlcompiler failed for {}: {}".format(
            mlpackage_path.name, result.stderr.strip() or result.stdout.strip()))
    compiled = sorted(staging.glob("*.mlmodelc"))
    if len(compiled) != 1:
        shutil.rmtree(staging, ignore_errors=True)
        raise RuntimeError("expected one .mlmodelc in coremlcompiler output, got {}".format(
            [p.name for p in compiled]))
    shutil.move(str(compiled[0]), str(mlmodelc_path))
    shutil.rmtree(staging, ignore_errors=True)


def coreml_infer(mlpackage_path, img512_rgb, precision):
    """Core ML inference for the parity gate:
    uint8 RGB 512×512 → uint8 RGB 2048×2048.

    Runs against the uncompiled `.mlpackage` with CPU-only compute units —
    the plan's parity ruling judges numbers on CPU (CI hosts have no GPU/ANE
    either). coremltools 9.0 cannot load the compiled `.mlmodelc` layout, and
    the compiled artifact is the same MIL — its framework loadability is
    verified separately (task-5 report).
    """
    model = ct.models.MLModel(str(mlpackage_path), compute_units=ct.ComputeUnit.CPU_ONLY)
    arr = img512_rgb.astype(np.float32) / 255.0
    chw = np.transpose(arr, (2, 0, 1))[None, ...]  # [1,3,512,512]
    dtype = np.float16 if precision == "fp16" else np.float32
    prediction = model.predict({"tile": chw.astype(dtype)})
    out = np.asarray(prediction["output"], dtype=np.float64)  # [1,3,2048,2048]
    out = out[0].transpose(1, 2, 0)
    out = np.clip(out, 0.0, 1.0)
    return (out * 255.0).round().astype(np.uint8)


# ---------------------------------------------------------------------------
# Parity
# ---------------------------------------------------------------------------

def run_parity_gate(coreml_dir, reference_dir, gate_args):
    """Run scripts/parity_check.py (subprocess, output passthrough); returns rc."""
    cmd = [sys.executable, str(SCRIPTS_DIR / "parity_check.py"),
           str(coreml_dir), str(reference_dir)] + list(gate_args)
    print("  parity: {}".format(" ".join(cmd)))
    return subprocess.run(cmd).returncode


# ---------------------------------------------------------------------------
# Release staging: zips + METADATA + manifest
# ---------------------------------------------------------------------------

def stage_zip(mlmodelc_dir, zip_path):
    """Zip the `.mlmodelc` directory (top-level entry = `<fileName>/...`) with
    sorted entries + fixed timestamps → byte-stable output for identical input."""
    zip_path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as zf:
        for root, dirs, files in os.walk(mlmodelc_dir):
            dirs.sort()
            for name in sorted(files):
                full = Path(root) / name
                rel = full.relative_to(mlmodelc_dir.parent)
                info = zipfile.ZipInfo(str(rel), date_time=(1980, 1, 1, 0, 0, 0))
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o644 << 16
                zf.writestr(info, full.read_bytes())


def dir_size_bytes(path):
    """Total uncompressed size of every file under `path` (bytes)."""
    total = 0
    for root, _dirs, files in os.walk(path):
        for name in files:
            total += (Path(root) / name).stat().st_size
    return total


def write_manifest(manifest_path, entries):
    manifest = {"version": 1, "models": entries}
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    with open(manifest_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2)
        f.write("\n")


def write_metadata(assets_dir, rows):
    """METADATA: license + hashes + provenance for the staged release assets."""
    lines = [
        "HandyBar model release assets — tag: models-v1 (STAGED — NOT PUBLISHED)",
        "Generated by scripts/convert_models.py on this machine; publishing is the",
        "owner's handoff step (task-5 brief Step 6).",
        "",
        "All weights are official xinntao/Real-ESRGAN release assets,",
        "BSD 3-Clause License, Copyright (c) 2021 Xintao Wang.",
        "Architecture code for conversion is vendored in scripts/convert_models.py:",
        "  - RRDBNet/RRDB/ResidualDenseBlock from XPixelGroup/BasicSR (Apache-2.0)",
        "  - SRVGGNetCompact from xinntao/Real-ESRGAN (BSD-3-Clause)",
        "",
    ]
    for row in rows:
        lines += [
            "model: {}".format(row["id"]),
            "  artifact: {}".format(row["file_name"]),
            "  release asset: {}.zip".format(row["file_name"]),
            "  zip sha256: {}".format(row["zip_sha256"]),
            "  zip bytes: {}".format(row["zip_bytes"]),
            "  uncompressed artifact bytes: {}".format(row["size_bytes"]),
            "  precision: {}".format(row["precision"]),
            "  kind: {}".format(row["kind"]),
            "  weights: {}".format(row["pth_url"]),
            "  weights sha256: {}".format(row["pth_sha256"]),
            "  license: BSD-3",
            "",
        ]
    (assets_dir / "METADATA").write_text("\n".join(lines), encoding="utf-8")


# ---------------------------------------------------------------------------
# Per-model driver
# ---------------------------------------------------------------------------

def process_model(spec, args, device, parity_cases, goldens_dir):
    """Convert + parity + stage one model. Returns its manifest entry, or
    raises ParityBlocked / RuntimeError."""
    print("\n=== {} ({}) ===".format(spec.model_id, spec.file_name))
    pth_path = ensure_pth(spec, args.pth_cache)
    model = build_torch_model(spec, pth_path)

    # torch MPS fp32 references for both parity inputs (+ golden geometry).
    model.to(device)
    reference_dir = args.work / spec.model_id / "reference"
    coreml_dir = args.work / spec.model_id / "coreml"
    reference_dir.mkdir(parents=True, exist_ok=True)
    coreml_dir.mkdir(parents=True, exist_ok=True)
    references = {}   # name → (uint8 array, crop or None)
    for name, img, crop in parity_cases:
        model_input, out_crop = img, crop
        ref = torch_reference_infer(model, device, model_input)
        if out_crop is not None:
            left, top, size = out_crop
            ref = ref[top:top + size, left:left + size]
        save_png(reference_dir / (name + ".png"), ref)
        references[name] = (ref, out_crop)
        print("  torch reference: {} → {}×{}".format(
            name, ref.shape[1], ref.shape[0]))
    model.to("cpu")  # conversion traces on CPU

    # fp16 first; fp32 reconvert on parity miss (owner ruling).
    precision = None
    mlpackage_path = None
    for precision in ("fp16", "fp32"):
        print("  converting as {} ...".format(precision))
        # ML Programs save as .mlpackage directories (unified conversion API).
        mlpackage_path = args.work / (spec.model_id + "." + precision + ".mlpackage")
        convert_to_coreml(model, precision, mlpackage_path)

        # Parity: CPU-only inference against the uncompiled package
        # (see coreml_infer for why not the compiled artifact).
        for name, model_input, crop in parity_cases:
            out = coreml_infer(mlpackage_path, model_input, precision)
            if crop is not None:
                left, top, size = crop
                out = out[top:top + size, left:left + size]
            save_png(coreml_dir / (name + ".png"), out)

        gate = FP16_GATE if precision == "fp16" else FP32_GATE
        label = "fp16 (SSIM >= {})" .format(FP16_MIN_SSIM) if precision == "fp16" \
            else "fp32 (PSNR >= {} dB)".format(FP32_MIN_PSNR)
        print("  gate {}:".format(label))
        rc = run_parity_gate(coreml_dir, reference_dir, gate)
        if rc == 0:
            print("  PASS as {}.".format(precision))
            break
        if rc != 1:
            raise RuntimeError("parity_check.py failed with rc={} (IO/usage problem)".format(rc))
        print("  parity MISS as {}.".format(precision))
    else:
        raise ParityBlocked(
            "{} missed BOTH the fp16 SSIM >= {} and fp32 PSNR >= {} dB gates — "
            "real bug; thresholds must NOT be adjusted. Numbers above.".format(
                spec.model_id, FP16_MIN_SSIM, FP32_MIN_PSNR))

    # Compile the passing artifact only, into the app's model destination.
    mlmodelc_path = args.out / spec.file_name
    print("  compiling {} ...".format(precision))
    compile_mlmodelc(mlpackage_path, mlmodelc_path)

    # Golden: torch reference of the gradient case (256×256), committed models only.
    if spec.golden_name:
        golden_img = references["gradient_64"][0]
        goldens_dir.mkdir(parents=True, exist_ok=True)
        save_png(goldens_dir / spec.golden_name, golden_img)
        print("  golden: {} ({}×{})".format(
            spec.golden_name, golden_img.shape[1], golden_img.shape[0]))

    # Release zip + manifest entry.
    zip_path = args.assets_dir / (spec.file_name + ".zip")
    stage_zip(mlmodelc_path, zip_path)
    entry = {
        "id": spec.model_id,
        "fileName": spec.file_name,
        "kind": spec.kind,
        "precision": precision,
        "sha256": sha256_of(zip_path),
        "sizeBytes": dir_size_bytes(mlmodelc_path),
        "sourceURL": spec.pth_url,
        "license": "BSD-3",
    }
    print("  staged: {} (zip {} bytes, artifact {} bytes)".format(
        zip_path.name, zip_path.stat().st_size, entry["sizeBytes"]))
    return entry


class ParityBlocked(Exception):
    """fp16 AND fp32 both missed the parity gate — stop, report, never adjust."""


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="convert_models.py",
        description="Convert official RealESRGAN weights to Core ML + parity + release staging.")
    parser.add_argument("--models", default=",".join(MODEL_ORDER),
                        help="comma-separated model ids (default: all three)")
    parser.add_argument("--pth-cache", type=Path, default=REPO_ROOT / "build" / "pth-cache",
                        help="official .pth cache directory (default: build/pth-cache)")
    parser.add_argument("--out", type=Path,
                        default=REPO_ROOT / "Sources" / "HandyBar" / "Resources" / "Models",
                        help="Core ML artifact destination (default: Sources/HandyBar/Resources/Models)")
    parser.add_argument("--goldens", type=Path, default=REPO_ROOT / "Fixtures",
                        help="golden destination directory (default: Fixtures)")
    parser.add_argument("--manifest", type=Path,
                        default=REPO_ROOT / "Sources" / "HandyBar" / "Resources" / "ModelManifest.json",
                        help="ModelManifest.json path")
    parser.add_argument("--assets-dir", type=Path, default=REPO_ROOT / "build" / "release-assets",
                        help="release asset staging directory (default: build/release-assets)")
    parser.add_argument("--work", type=Path, default=REPO_ROOT / "build" / "parity",
                        help="scratch directory for intermediate/reference images")
    args = parser.parse_args(argv[1:] if argv is not None else None)

    selected = [m.strip() for m in args.models.split(",") if m.strip()]
    unknown = [m for m in selected if m not in MODEL_SPECS]
    if unknown:
        print("error: unknown model id(s): {} (known: {})".format(
            unknown, MODEL_ORDER), file=sys.stderr)
        return 2
    selected = [m for m in MODEL_ORDER if m in set(selected)]  # stable order

    if not torch.backends.mps.is_available():
        print("error: torch MPS backend unavailable — reference inference is required "
              "(run on an Apple Silicon Mac with a current torch).", file=sys.stderr)
        return 2
    device = torch.device("mps")

    gradient_path = REPO_ROOT / "Fixtures" / "gradient_64.png"
    if not gradient_path.is_file():
        print("error: missing fixture {} (run scripts/make-fixtures.py)".format(gradient_path),
              file=sys.stderr)
        return 2
    gradient = load_rgb(gradient_path)
    gradient_input, gradient_crop = golden_model_input(gradient)
    synthetic_input = synthetic_512()  # fed directly: already 512×512

    parity_cases = [
        ("gradient_64", gradient_input, gradient_crop),
        ("synthetic_512", synthetic_input, None),
    ]

    args.out.mkdir(parents=True, exist_ok=True)
    entries = []
    try:
        for model_id in selected:
            entries.append(process_model(
                MODEL_SPECS[model_id], args, device, parity_cases, args.goldens))
    except ParityBlocked as e:
        print("\nBLOCKED: {}".format(e), file=sys.stderr)
        return 1
    except (RuntimeError, OSError, ValueError) as e:
        print("error: {}".format(e), file=sys.stderr)
        return 2

    # Manifest: preserve the canonical order; merge with any existing entries
    # for models not selected in this run (partial reruns stay complete).
    if args.manifest.is_file():
        try:
            with open(args.manifest, encoding="utf-8") as f:
                existing = json.load(f)
            for old in existing.get("models", []):
                if old.get("id") not in {e["id"] for e in entries}:
                    entries.append(old)
        except (OSError, ValueError) as e:
            print("error: cannot read existing manifest {}: {}".format(args.manifest, e),
                  file=sys.stderr)
            return 2
    entries.sort(key=lambda e: MODEL_ORDER.index(e["id"]) if e["id"] in MODEL_ORDER else 99)
    write_manifest(args.manifest, entries)
    print("\nwrote {}".format(args.manifest))

    # METADATA for the staged release assets (all catalog models, when complete).
    staged = {e["id"]: e for e in entries}
    if all(mid in staged for mid in MODEL_ORDER):
        rows = []
        for mid in MODEL_ORDER:
            spec = MODEL_SPECS[mid]
            e = staged[mid]
            rows.append({
                "id": mid, "file_name": spec.file_name, "kind": spec.kind,
                "precision": e["precision"], "zip_sha256": e["sha256"],
                "zip_bytes": (args.assets_dir / (spec.file_name + ".zip")).stat().st_size,
                "size_bytes": e["sizeBytes"], "pth_url": spec.pth_url,
                "pth_sha256": spec.pth_sha256,
            })
        write_metadata(args.assets_dir, rows)
        print("wrote {}".format(args.assets_dir / "METADATA"))
    else:
        print("note: partial run — METADATA needs all three models staged")
    return 0


if __name__ == "__main__":
    sys.exit(main())