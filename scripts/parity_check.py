#!/usr/bin/env python3
"""Compare Core ML upscaled outputs against torch reference outputs.

Usage: python3 Scripts/parity_check.py <coreml_dir_or_file> <reference_dir_or_file>
                                       [--min-psnr 45] [--min-ssim 0.98]

Both arguments are directories of images (paired by file name) or single
image files. A run passes when every pair has PSNR >= --min-psnr AND
SSIM >= --min-ssim; set a threshold to 0 to disable that metric (e.g. the
fp16 parity gate judges SSIM only, the fp32 gate PSNR only).

Dependencies: numpy + pillow only (no torch).

Exit codes:
  0 — every pair meets both thresholds.
  1 — at least one pair is below a threshold (per-image PSNR/SSIM printed).
  2 — usage or I/O problem (bad arguments, missing/unreadable images,
      unpaired file names, empty input).
"""
import argparse
import math
import sys
from pathlib import Path

try:
    import numpy as np
    from PIL import Image
except ImportError as e:  # clean CLI message instead of a raw traceback
    print("error: parity_check.py requires numpy and pillow (pip install numpy pillow): {}"
          .format(e), file=sys.stderr)
    sys.exit(2)

IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp", ".tif", ".tiff", ".bmp"}

# SSIM constants (Wang et al. 2004), data range L=255 for 8-bit images.
_SSIM_K1 = 0.01
_SSIM_K2 = 0.003
_SSIM_L = 255.0
_C1 = (_SSIM_K1 * _SSIM_L) ** 2
_C2 = (_SSIM_K2 * _SSIM_L) ** 2


def _gaussian_kernel(size=11, sigma=1.5):
    """Normalized 1-D Gaussian kernel (the 11×11 SSIM window profile)."""
    x = np.arange(size, dtype=np.float64) - (size - 1) / 2.0
    g = np.exp(-(x ** 2) / (2.0 * sigma ** 2))
    return g / g.sum()


_GAUSS = _gaussian_kernel()


def _blur(img):
    """Separable 11×11 Gaussian blur of a (H, W) or (H, W, C) float array.

    Reflect-pads the spatial axes, then convolves with the normalized 1-D
    kernel in two passes (rows, then columns) — equivalent to the full 2-D
    Gaussian window.
    """
    g = _GAUSS
    k = len(g)
    pad = k // 2
    spatial_pad = [(pad, pad), (pad, pad)] + [(0, 0)] * (img.ndim - 2)
    mode = "reflect" if min(img.shape[0], img.shape[1]) > pad else "edge"
    padded = np.pad(img, spatial_pad, mode=mode)
    h, w = img.shape[0], img.shape[1]

    # Vertical pass: output row i aligns with original row i; columns stay
    # at the padded width so the horizontal pass can 'valid'-window them.
    vertical = np.zeros((h, padded.shape[1]) + img.shape[2:], dtype=np.float64)
    for j in range(k):
        vertical += g[j] * padded[j:j + h]

    # Horizontal pass: 'valid' windows over the vertically blurred result.
    out = np.zeros(img.shape, dtype=np.float64)
    for j in range(k):
        out += g[j] * vertical[:, j:j + w]
    return out


def _ssim_channel(x, y):
    """Mean SSIM over one 2-D channel."""
    mu_x = _blur(x)
    mu_y = _blur(y)
    sigma_x_sq = _blur(x * x) - mu_x * mu_x
    sigma_y_sq = _blur(y * y) - mu_y * mu_y
    sigma_xy = _blur(x * y) - mu_x * mu_y
    numerator = (2.0 * mu_x * mu_y + _C1) * (2.0 * sigma_xy + _C2)
    denominator = (mu_x * mu_x + mu_y * mu_y + _C1) * (sigma_x_sq + sigma_y_sq + _C2)
    return float(np.mean(numerator / denominator))


def psnr(a, b):
    """Peak signal-to-noise ratio (dB) of two float arrays on the 0..255 scale.

    PSNR = 10 * log10(255^2 / MSE). Identical arrays give inf (MSE = 0).
    Raises ValueError on shape mismatch.
    """
    a = np.asarray(a, dtype=np.float64)
    b = np.asarray(b, dtype=np.float64)
    if a.shape != b.shape:
        raise ValueError("shape mismatch: {} vs {}".format(a.shape, b.shape))
    mse = float(np.mean((a - b) ** 2))
    if mse == 0.0:
        return float("inf")
    return 10.0 * math.log10((_SSIM_L ** 2) / mse)


def ssim(a, b):
    """Structural similarity (Wang et al. 2004), 11×11 Gaussian window (σ=1.5).

    SSIM(x, y) = mean( (2·μx·μy + C1) · (2·σxy + C2)
                       / ((μx² + μy² + C1) · (σx² + σy² + C2)) )
    with C1 = (0.01·255)², C2 = (0.003·255)². Local statistics come from a
    separable Gaussian blur (reflect padding at borders). Multi-channel
    images are scored per channel and averaged. Identical arrays give 1.0.
    Raises ValueError on shape mismatch.
    """
    a = np.asarray(a, dtype=np.float64)
    b = np.asarray(b, dtype=np.float64)
    if a.shape != b.shape:
        raise ValueError("shape mismatch: {} vs {}".format(a.shape, b.shape))
    if a.ndim == 2:
        return _ssim_channel(a, b)
    return float(np.mean([_ssim_channel(a[..., c], b[..., c])
                          for c in range(a.shape[-1])]))


def _list_images(path):
    """Sorted image files under `path`; a plain file yields [path] itself."""
    if path.is_file():
        return [path]
    if path.is_dir():
        return sorted(p for p in path.iterdir() if p.suffix.lower() in IMAGE_EXTENSIONS)
    raise IOError("not a file or directory: {}".format(path))


def _load_array(path):
    with Image.open(path) as img:
        return np.asarray(img.convert("RGB"), dtype=np.float64)


def _format_psnr(value):
    return "inf" if math.isinf(value) else "{:.2f} dB".format(value)


def compare(coreml, reference, min_psnr, min_ssim):
    """Compare paired images; returns an exit code (0 pass / 1 fail / 2 IO)."""
    try:
        coreml_images = _list_images(coreml)
        reference_images = _list_images(reference)
    except IOError as e:
        print("error: {}".format(e), file=sys.stderr)
        return 2
    if not coreml_images:
        print("error: no images found in {}".format(coreml), file=sys.stderr)
        return 2

    # Pairing: directory inputs pair by file name; a single-file reference
    # applies to its (only) counterpart regardless of names.
    reference_is_dir = reference.is_dir()
    reference_by_name = {p.name: p for p in reference_images}
    all_pass = True
    for coreml_image in coreml_images:
        if reference_is_dir:
            counterpart = reference_by_name.get(coreml_image.name)
        else:
            counterpart = reference_images[0] if reference_images else None
        if counterpart is None:
            print("error: no reference image for {}".format(coreml_image.name),
                  file=sys.stderr)
            return 2
        try:
            actual = _load_array(coreml_image)
            expected = _load_array(counterpart)
        except (OSError, ValueError) as e:  # unreadable/corrupt image
            print("error: cannot read {}: {}".format(coreml_image.name, e),
                  file=sys.stderr)
            return 2
        if actual.shape != expected.shape:
            print("FAIL {}: shape mismatch {} vs {}".format(
                coreml_image.name, actual.shape, expected.shape))
            all_pass = False
            continue
        p = psnr(actual, expected)
        s = ssim(actual, expected)
        pair_pass = p >= min_psnr and s >= min_ssim
        print("{}: PSNR={} SSIM={:.6f} [{}]".format(
            coreml_image.name, _format_psnr(p), s, "pass" if pair_pass else "fail"))
        if not pair_pass:
            all_pass = False
    return 0 if all_pass else 1


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="parity_check.py",
        description="Compare Core ML outputs against reference outputs (PSNR/SSIM).")
    parser.add_argument("coreml", help="directory of images, or single image "
                                        "(Core ML outputs)")
    parser.add_argument("reference", help="directory of images, or single image "
                                           "(reference outputs)")
    parser.add_argument("--min-psnr", type=float, default=45.0,
                        help="minimum PSNR in dB (default: 45; 0 disables)")
    parser.add_argument("--min-ssim", type=float, default=0.98,
                        help="minimum SSIM (default: 0.98; 0 disables)")
    args = parser.parse_args(argv[1:] if argv is not None else None)
    return compare(Path(args.coreml), Path(args.reference),
                   args.min_psnr, args.min_ssim)


if __name__ == "__main__":
    sys.exit(main())