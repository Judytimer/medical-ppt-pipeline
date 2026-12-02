#!/usr/bin/env python3
"""Inspect image containers for explicit provenance or watermark markers.

This is a container/metadata and basic pixel-statistics inspector. A clean result
does not prove that a proprietary frequency-domain or steganographic watermark is
absent.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
import struct
from pathlib import Path
from typing import Any

import numpy as np
from PIL import ExifTags, Image


TERMS = re.compile(
    r"watermark|stegan|stego|provenance|content.?credential|c2pa|水印|隐形|隐藏|盲水印",
    re.IGNORECASE,
)


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest().upper()


def safe_value(value: Any) -> Any:
    if isinstance(value, bytes):
        return {"bytes": len(value), "sha256": digest(value)}
    if isinstance(value, (str, int, float, bool)) or value is None:
        return value if not isinstance(value, str) else value[:500]
    return str(value)[:500]


def jpeg_segments(data: bytes) -> tuple[list[dict[str, Any]], int]:
    if not data.startswith(b"\xff\xd8"):
        return [], 0
    names = {
        0xE0: "APP0",
        0xE1: "APP1",
        0xE2: "APP2",
        0xED: "APP13",
        0xEE: "APP14",
        0xFE: "COM",
        0xDB: "DQT",
        0xC0: "SOF0",
        0xC2: "SOF2",
        0xC4: "DHT",
        0xDA: "SOS",
        0xDD: "DRI",
    }
    result: list[dict[str, Any]] = []
    pos = 2
    eoi = data.rfind(b"\xff\xd9")
    while pos + 3 < len(data):
        if data[pos] != 0xFF:
            pos += 1
            continue
        while pos < len(data) and data[pos] == 0xFF:
            pos += 1
        if pos >= len(data):
            break
        marker = data[pos]
        pos += 1
        if marker == 0xD9:
            break
        if marker in range(0xD0, 0xD8) or marker == 0x01:
            continue
        if pos + 2 > len(data):
            break
        length = struct.unpack(">H", data[pos : pos + 2])[0]
        if length < 2 or pos + length > len(data):
            break
        payload = data[pos + 2 : pos + length]
        entry: dict[str, Any] = {
            "marker": names.get(marker, f"0xFF{marker:02X}"),
            "payload_bytes": len(payload),
            "sha256": digest(payload),
        }
        if marker in {0xE0, 0xE1, 0xE2, 0xED, 0xEE, 0xFE}:
            printable = "".join(chr(b) if 32 <= b < 127 else " " for b in payload)
            printable = " ".join(printable.split())[:300]
            if printable:
                entry["printable_prefix"] = printable
        result.append(entry)
        if marker == 0xDA:
            break
        pos += length
    trailer = 0 if eoi < 0 else len(data) - (eoi + 2)
    return result, trailer


def png_chunks(data: bytes) -> list[dict[str, Any]]:
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        return []
    result: list[dict[str, Any]] = []
    pos = 8
    while pos + 12 <= len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        kind = data[pos + 4 : pos + 8].decode("latin1")
        payload = data[pos + 8 : pos + 8 + length]
        result.append({"type": kind, "payload_bytes": length, "sha256": digest(payload)})
        pos += 12 + length
        if kind == "IEND":
            break
    return result


def lsb_statistics(image: Image.Image) -> dict[str, Any]:
    rgb = np.asarray(image.convert("RGB"), dtype=np.uint8)
    stats: dict[str, Any] = {}
    for index, name in enumerate(("R", "G", "B")):
        bits = (rgb[..., index].reshape(-1) & 1).astype(np.float64)
        ratio = float(bits.mean())
        if bits.size > 1 and bits.std() > 0:
            correlation = float(np.corrcoef(bits[:-1], bits[1:])[0, 1])
        else:
            correlation = 0.0
        entropy = 0.0
        for probability in (ratio, 1.0 - ratio):
            if probability > 0:
                entropy -= probability * math.log2(probability)
        stats[name] = {
            "ones_ratio": round(ratio, 6),
            "serial_correlation": round(correlation, 6),
            "entropy_bits": round(entropy, 6),
        }
    return stats


def inspect(path: Path) -> dict[str, Any]:
    data = path.read_bytes()
    with Image.open(path) as image:
        exif = {
            ExifTags.TAGS.get(tag, str(tag)): safe_value(value)
            for tag, value in image.getexif().items()
        }
        info = {key: safe_value(value) for key, value in image.info.items()}
        pixels = lsb_statistics(image)

    segments, trailer = jpeg_segments(data)
    chunks = png_chunks(data)
    searchable = json.dumps(
        {"exif": exif, "info": info, "segments": segments, "chunks": chunks},
        ensure_ascii=False,
    )
    return {
        "path": str(path.resolve()),
        "bytes": len(data),
        "sha256": digest(data),
        "format": image.format,
        "mode": image.mode,
        "dimensions": [image.width, image.height],
        "exif": exif,
        "image_info": info,
        "jpeg_segments": segments,
        "jpeg_trailing_bytes": trailer,
        "png_chunks": chunks,
        "pixel_lsb_statistics": pixels,
        "recognized_watermark_terms_in_container": sorted(set(TERMS.findall(searchable))),
        "scope_note": (
            "No recognized container marker is not proof that an unknown pixel- or "
            "frequency-domain watermark is absent."
        ),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("images", nargs="+", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    report = [inspect(path) for path in args.images]
    text = json.dumps(report, ensure_ascii=False, indent=2)
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(text + "\n", encoding="utf-8")
    print(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
