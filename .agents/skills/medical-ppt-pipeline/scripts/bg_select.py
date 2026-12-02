#!/usr/bin/env python3
"""Deterministic background preprocessor; not a rights or watermark certifier."""
import argparse
import csv
import hashlib
import json
from pathlib import Path

from PIL import Image, ImageOps

EXTS = {".png", ".jpg", ".jpeg", ".webp", ".bmp"}


def image_data(image):
    getter = getattr(image, "get_flattened_data", None)
    return list(getter()) if getter else list(image.getdata())


def sha256(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def dhash(image):
    gray = ImageOps.grayscale(image).resize((9, 8))
    pixels = image_data(gray)
    bits = 0
    for y in range(8):
        for x in range(8):
            bits = (bits << 1) | (pixels[y * 9 + x] > pixels[y * 9 + x + 1])
    return bits


def color_signature(image):
    return tuple(image_data(image.resize((1, 1)))[0])


def hamming_distance(left, right):
    return (left ^ right).bit_count()


def template_scores(image, templates):
    if not templates:
        return []
    import cv2
    import numpy as np

    base = cv2.cvtColor(np.array(image.convert("RGB")), cv2.COLOR_RGB2GRAY)
    results = []
    for path in templates:
        mark = cv2.imread(str(path), cv2.IMREAD_GRAYSCALE)
        if mark is None:
            continue
        for scale in (0.5, 0.75, 1.0, 1.25):
            resized = cv2.resize(mark, None, fx=scale, fy=scale)
            if min(resized.shape) < 8 or resized.shape[0] >= base.shape[0] or resized.shape[1] >= base.shape[1]:
                continue
            match = cv2.matchTemplate(base, resized, cv2.TM_CCOEFF_NORMED)
            _, score, _, location = cv2.minMaxLoc(match)
            if score >= 0.88:
                results.append({"template": path.name, "confidence": round(float(score), 3), "pixel": list(location)})
    return results


def main():
    parser = argparse.ArgumentParser(description="Prepare real-photo backgrounds without modifying originals")
    parser.add_argument("input", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--count", type=int, default=1)
    parser.add_argument("--width", type=int, default=1200)
    parser.add_argument("--height", type=int, default=1600)
    parser.add_argument("--templates", type=Path)
    parser.add_argument("--min-width", type=int, default=1200)
    parser.add_argument("--min-height", type=int, default=1200)
    parser.add_argument("--require-license", action="store_true")
    args = parser.parse_args()

    if not args.input.is_dir():
        parser.error("input must be an existing directory")
    if min(args.count, args.width, args.height, args.min_width, args.min_height) <= 0:
        parser.error("count and dimensions must be positive")
    input_dir = args.input.resolve()
    output_dir = args.output.resolve()
    if output_dir == input_dir:
        parser.error("output must differ from input")
    if output_dir.exists() and any(output_dir.iterdir()):
        parser.error("output must be new or empty")
    output_dir.mkdir(parents=True, exist_ok=True)

    template_paths = []
    if args.templates:
        if not args.templates.is_dir():
            parser.error("templates must be a directory")
        template_paths = sorted(path for path in args.templates.iterdir() if path.suffix.lower() in EXTS)

    rows = []
    background_sources = []
    seen = []
    selected = 0
    for file in sorted(input_dir.rglob("*")):
        if not file.is_file() or file.suffix.lower() not in EXTS or output_dir in file.parents:
            continue
        row = {
            "filename": str(file),
            "sha256": "",
            "source_size": "",
            "status": "SKIP",
            "reason": "",
            "output": "",
            "source_page": "",
            "source_address": "",
            "original_file_url": "",
            "author": "",
            "license": "",
            "user_provided": False,
        }
        try:
            row["sha256"] = sha256(file)
            sidecar = file.with_suffix(file.suffix + ".license.json")
            license_info = json.loads(sidecar.read_text(encoding="utf-8")) if sidecar.exists() else {}
            source_page = str(license_info.get("source_page") or license_info.get("source_url") or "")
            user_provided = bool(license_info.get("user_provided"))
            source_address = source_page or (str(file.resolve()) if user_provided else "")
            row.update(
                {
                    "source_page": source_page,
                    "source_address": source_address,
                    "original_file_url": str(license_info.get("original_file_url") or ""),
                    "author": str(license_info.get("author") or ""),
                    "license": str(license_info.get("license") or license_info.get("license_statement") or ""),
                    "user_provided": user_provided,
                }
            )
            if args.require_license:
                if not (license_info.get("usable") and license_info.get("editable")):
                    row["reason"] = "LICENSE_NOT_CONFIRMED"
                    rows.append(row)
                    continue
                if not source_address:
                    row["reason"] = "SOURCE_ADDRESS_MISSING"
                    rows.append(row)
                    continue
            with Image.open(file) as raw:
                image = ImageOps.exif_transpose(raw).convert("RGB")
            width, height = image.size
            row["source_size"] = f"{width}x{height}"
            if width < args.min_width or height < args.min_height:
                row["reason"] = "LOW_RESOLUTION"
                rows.append(row)
                continue
            fingerprint = dhash(image)
            color = color_signature(image)
            if any(hamming_distance(fingerprint, old_hash) <= 4 and max(abs(a - b) for a, b in zip(color, old_color)) < 18 for old_hash, old_color in seen):
                row["reason"] = "NEAR_DUPLICATE"
                rows.append(row)
                continue
            matches = template_scores(image, template_paths)
            if matches:
                row["reason"] = "KNOWN_MARK_MATCH"
                row["match"] = matches
                rows.append(row)
                continue
            seen.append((fingerprint, color))
            fitted = ImageOps.fit(image, (args.width, args.height), method=Image.Resampling.LANCZOS, centering=(0.5, 0.5))
            output_name = f"bg_{selected + 1:03d}.png"
            output_path = output_dir / output_name
            fitted.save(output_path, optimize=True)
            row.update({"status": "PASS", "reason": "RULES_PASSED_NOT_RIGHTS_OR_WATERMARK_CERTIFIED", "output": output_name})
            background_sources.append(
                {
                    "filename": output_name,
                    "prepared_sha256": sha256(output_path),
                    "source_file": str(file.resolve()),
                    "source_sha256": row["sha256"],
                    "source_page": source_page,
                    "source_address": source_address,
                    "original_file_url": row["original_file_url"],
                    "author": row["author"],
                    "license": row["license"],
                    "user_provided": user_provided,
                }
            )
            selected += 1
        except Exception as exc:
            row["reason"] = "READ_ERROR:" + type(exc).__name__
        rows.append(row)
        if selected >= args.count:
            break

    report = {"requested": args.count, "selected": selected, "size": [args.width, args.height], "rows": rows}
    (output_dir / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    (output_dir / "background-sources.json").write_text(
        json.dumps({"version": 1, "backgrounds": background_sources}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    with (output_dir / "report.csv").open("w", encoding="utf-8-sig", newline="") as stream:
        writer = csv.DictWriter(
            stream,
            fieldnames=[
                "filename",
                "sha256",
                "source_size",
                "status",
                "reason",
                "output",
                "source_page",
                "source_address",
                "original_file_url",
                "author",
                "license",
                "user_provided",
            ],
            extrasaction="ignore",
        )
        writer.writeheader()
        writer.writerows(rows)
    print(f"SELECTED={selected}/{args.count} REPORT={output_dir / 'report.json'}")
    if selected < args.count:
        print("INSUFFICIENT_CANDIDATES: provide real photos or optional known-mark templates")


if __name__ == "__main__":
    main()
