from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
from PIL import Image, ImageEnhance

SCHEME = "medical-ppt-account-slide-fingerprint-v1"
SUPPORTED = {".png", ".jpg", ".jpeg"}


def file_hash(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest().upper()


def dhash_image(image: Image.Image, size: int = 16) -> int:
    arr = np.asarray(image.convert("L").resize((size + 1, size), Image.Resampling.LANCZOS), dtype=np.int16)
    bits = arr[:, 1:] > arr[:, :-1]
    value = 0
    for bit in bits.ravel():
        value = (value << 1) | int(bit)
    return value


def psnr(reference: np.ndarray, candidate: np.ndarray) -> float:
    mse = float(np.mean((reference.astype(np.float32) - candidate.astype(np.float32)) ** 2))
    if mse == 0:
        return float("inf")
    return float(20.0 * np.log10(255.0 / np.sqrt(mse)))


def parameters(account_id: str, source_hash: str, name: str) -> tuple[float, float, float, int]:
    digest = hashlib.sha256(f"{SCHEME}|{account_id}|{source_hash}|{name}".encode("utf-8")).digest()
    # Keep the account mark well below the visual-content threshold.  These
    # ranges were chosen against exported 1600x900 clinical slides so that
    # flat text edges do not accumulate an excessive perceptual-hash delta.
    # Global brightness can flip many equality bits in dHash on flat clinical
    # title slides, even when the numerical change is tiny.  Keep luminance
    # fixed and encode the deterministic distinction in chroma/noise instead.
    brightness = 1.0
    saturation = 1.0 + ((digest[1] / 255.0) * 2.0 - 1.0) * 0.002
    noise_sigma = 0.12 + (digest[2] / 255.0) * 0.16
    seed = int.from_bytes(digest[3:11], "big", signed=False)
    return brightness, saturation, noise_sigma, seed


def transform(source: Path, destination: Path, account_id: str) -> dict:
    source_hash = file_hash(source)
    brightness, saturation, noise_sigma, seed = parameters(account_id, source_hash, source.name)
    with Image.open(source) as opened:
        original_mode = opened.mode
        alpha = opened.getchannel("A") if "A" in opened.getbands() else None
        base = opened.convert("RGB")

    destination.parent.mkdir(parents=True, exist_ok=True)
    base_rgb = np.asarray(base, dtype=np.uint8)
    source_dhash = dhash_image(base)
    chosen = None
    for attenuation in (1.0, 0.75, 0.5, 0.25, 0.125):
        adjusted = ImageEnhance.Brightness(base).enhance(1.0 + (brightness - 1.0) * attenuation)
        adjusted = ImageEnhance.Color(adjusted).enhance(1.0 + (saturation - 1.0) * attenuation)
        arr = np.asarray(adjusted, dtype=np.float32)
        rng = np.random.default_rng(seed)
        arr = np.clip(
            np.rint(arr + rng.normal(0.0, noise_sigma * attenuation, size=arr.shape)), 0, 255
        ).astype(np.uint8)
        output_image = Image.fromarray(arr, mode="RGB")
        if alpha is not None:
            output_image = output_image.convert("RGBA")
            output_image.putalpha(alpha)
        if destination.suffix.lower() in {".jpg", ".jpeg"}:
            output_image.convert("RGB").save(destination, quality=97, subsampling=0, optimize=False)
        else:
            output_image.save(destination, format="PNG", optimize=False)

        with Image.open(destination) as verified:
            candidate_rgb = np.asarray(verified.convert("RGB"), dtype=np.uint8)
            dimensions = [verified.width, verified.height]
            output_mode = verified.mode
            output_dhash = dhash_image(verified)
        distance = (source_dhash ^ output_dhash).bit_count()
        score = psnr(base_rgb, candidate_rgb)
        output_hash = file_hash(destination)
        passed = dimensions == [base.width, base.height] and output_hash != source_hash and score >= 45.0 and distance <= 8
        chosen = (attenuation, "scaled_color_noise", dimensions, output_mode, distance, score, output_hash, passed)
        if passed:
            break

    if not chosen[-1]:
        # Some flat slides keep the same dHash edge flips at every enhancement
        # scale because of color-conversion rounding.  Fall back to sparse,
        # account-seeded ±1 channel marks; these survive lossless PNG storage
        # while remaining far below thumbnail/perceptual structure.
        sparse = base_rgb.copy()
        sparse_rng = np.random.default_rng(seed)
        point_count = min(64, base.width * base.height)
        ys = sparse_rng.integers(0, base.height, size=point_count)
        xs = sparse_rng.integers(0, base.width, size=point_count)
        channels = sparse_rng.integers(0, 3, size=point_count)
        directions = sparse_rng.choice(np.array([-1, 1], dtype=np.int16), size=point_count)
        for y, x, channel, direction in zip(ys, xs, channels, directions):
            value = int(sparse[y, x, channel])
            sparse[y, x, channel] = np.uint8(max(0, min(255, value + int(direction))))
        output_image = Image.fromarray(sparse, mode="RGB")
        if alpha is not None:
            output_image = output_image.convert("RGBA")
            output_image.putalpha(alpha)
        if destination.suffix.lower() in {".jpg", ".jpeg"}:
            output_image.convert("RGB").save(destination, quality=97, subsampling=0, optimize=False)
        else:
            output_image.save(destination, format="PNG", optimize=False)
        with Image.open(destination) as verified:
            candidate_rgb = np.asarray(verified.convert("RGB"), dtype=np.uint8)
            dimensions = [verified.width, verified.height]
            output_mode = verified.mode
            output_dhash = dhash_image(verified)
        distance = (source_dhash ^ output_dhash).bit_count()
        score = psnr(base_rgb, candidate_rgb)
        output_hash = file_hash(destination)
        passed = dimensions == [base.width, base.height] and output_hash != source_hash and score >= 45.0 and distance <= 8
        chosen = (0.0, "sparse_channel_mark", dimensions, output_mode, distance, score, output_hash, passed)

    attenuation, application_mode, dimensions, output_mode, distance, score, output_hash, passed = chosen
    return {
        "source": str(source.resolve()),
        "output": str(destination.resolve()),
        "source_sha256": source_hash,
        "output_sha256": output_hash,
        "dimensions": dimensions,
        "source_mode": original_mode,
        "output_mode": output_mode,
        "parameters": {
            "brightness_factor": round(brightness, 6),
            "saturation_factor": round(saturation, 6),
            "gaussian_noise_sigma": round(noise_sigma, 6),
            "attenuation_scale": attenuation,
            "application_mode": application_mode,
            "seed_sha256_prefix": f"{seed:016X}",
        },
        "qa": {
            "psnr_db": round(score, 4),
            "minimum_psnr_db": 45.0,
            "dhash256_distance": distance,
            "maximum_dhash256_distance": 8,
            "dimensions_unchanged": dimensions == [base.width, base.height],
            "sha256_changed": output_hash != source_hash,
            "pass": passed,
        },
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Create deterministic account-specific, visually minor slide variants.")
    parser.add_argument("input_path")
    parser.add_argument("--output-dir", required=True)
    parser.add_argument("--account-id", required=True)
    parser.add_argument("--manifest", required=True)
    args = parser.parse_args()

    source_path = Path(args.input_path).resolve()
    output_dir = Path(args.output_dir).resolve()
    manifest_path = Path(args.manifest).resolve()
    account_id = args.account_id.strip()
    if not account_id:
        raise SystemExit("account-id must not be empty")
    if source_path.is_dir() and output_dir == source_path:
        raise SystemExit("output-dir must be separate from input directory")
    if source_path.is_file():
        files = [source_path]
    else:
        files = sorted(p for p in source_path.iterdir() if p.is_file() and p.suffix.lower() in SUPPORTED)
    if not files:
        raise SystemExit("no PNG or JPEG slides found")

    records = [transform(path, output_dir / path.name, account_id) for path in files]
    status = "PASS" if all(row["qa"]["pass"] for row in records) else "REVIEW"
    manifest = {
        "scheme": SCHEME,
        "status": status,
        "purpose": "deterministic account-level version distinction and local provenance; not a claim of platform deduplication bypass",
        "account_id": account_id,
        "input": str(source_path),
        "output": str(output_dir),
        "originals_overwritten": False,
        "count": len(records),
        "items": records,
    }
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    summary = {
        "scheme": SCHEME,
        "status": status,
        "count": len(records),
        "minimum_psnr_db": min(row["qa"]["psnr_db"] for row in records),
        "maximum_dhash256_distance": max(row["qa"]["dhash256_distance"] for row in records),
        "manifest": str(manifest_path),
    }
    print(json.dumps(summary, ensure_ascii=False))
    if status != "PASS":
        raise SystemExit(2)


if __name__ == "__main__":
    main()
