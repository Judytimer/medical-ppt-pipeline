#!/usr/bin/env python3
"""Add or verify a small container-level provenance tag without changing pixels."""

from __future__ import annotations

import argparse
import hashlib
import json
import struct
import zlib
from pathlib import Path
from typing import Any


SCHEME = "medical-ppt-container-tag-v1"
PNG_KEYWORD = b"ContentAssetId"
JPEG_PREFIX = b"MPPTv1:"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest().upper()


def png_chunk(kind: bytes, payload: bytes) -> bytes:
    body = kind + payload
    return struct.pack(">I", len(payload)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)


def tag_png(data: bytes, asset_id: str) -> bytes:
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("Not a PNG file")
    output = bytearray(data[:8])
    position = 8
    marker = PNG_KEYWORD + b"\x00" + f"{SCHEME}:{asset_id}".encode("ascii")
    inserted = False
    while position + 12 <= len(data):
        length = struct.unpack(">I", data[position : position + 4])[0]
        end = position + 12 + length
        if end > len(data):
            raise ValueError("Invalid PNG chunk length")
        kind = data[position + 4 : position + 8]
        payload = data[position + 8 : position + 8 + length]
        is_our_old_tag = kind == b"tEXt" and payload.startswith(PNG_KEYWORD + b"\x00")
        if kind == b"IEND" and not inserted:
            output.extend(png_chunk(b"tEXt", marker))
            inserted = True
        if not is_our_old_tag:
            output.extend(data[position:end])
        position = end
        if kind == b"IEND":
            break
    if not inserted:
        raise ValueError("PNG IEND chunk was not found")
    return bytes(output)


def strip_our_jpeg_comments(data: bytes) -> bytes:
    if not data.startswith(b"\xff\xd8"):
        raise ValueError("Not a JPEG file")
    output = bytearray(data[:2])
    position = 2
    while position < len(data):
        if data[position] != 0xFF:
            output.extend(data[position:])
            break
        start = position
        while position < len(data) and data[position] == 0xFF:
            position += 1
        if position >= len(data):
            output.extend(data[start:])
            break
        marker = data[position]
        position += 1
        if marker == 0xDA:
            output.extend(data[start:])
            break
        if marker == 0xD9:
            output.extend(data[start:position])
            break
        if marker in range(0xD0, 0xD8) or marker == 0x01:
            output.extend(data[start:position])
            continue
        if position + 2 > len(data):
            raise ValueError("Invalid JPEG segment")
        length = struct.unpack(">H", data[position : position + 2])[0]
        end = position + length
        if length < 2 or end > len(data):
            raise ValueError("Invalid JPEG segment length")
        payload = data[position + 2 : end]
        if not (marker == 0xFE and payload.startswith(JPEG_PREFIX)):
            output.extend(data[start:end])
        position = end
    return bytes(output)


def tag_jpeg(data: bytes, asset_id: str) -> bytes:
    clean = strip_our_jpeg_comments(data)
    payload = JPEG_PREFIX + asset_id.encode("ascii")
    segment = b"\xff\xfe" + struct.pack(">H", len(payload) + 2) + payload
    return clean[:2] + segment + clean[2:]


def extract_png(data: bytes) -> list[str]:
    values: list[str] = []
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        return values
    position = 8
    while position + 12 <= len(data):
        length = struct.unpack(">I", data[position : position + 4])[0]
        kind = data[position + 4 : position + 8]
        payload = data[position + 8 : position + 8 + length]
        if kind == b"tEXt" and payload.startswith(PNG_KEYWORD + b"\x00"):
            values.append(payload.split(b"\x00", 1)[1].decode("ascii", errors="replace"))
        position += 12 + length
        if kind == b"IEND":
            break
    return values


def extract_jpeg(data: bytes) -> list[str]:
    values: list[str] = []
    if not data.startswith(b"\xff\xd8"):
        return values
    position = 2
    while position + 4 <= len(data):
        if data[position] != 0xFF:
            position += 1
            continue
        while position < len(data) and data[position] == 0xFF:
            position += 1
        if position >= len(data):
            break
        marker = data[position]
        position += 1
        if marker in {0xD9, 0xDA}:
            break
        if marker in range(0xD0, 0xD8) or marker == 0x01:
            continue
        if position + 2 > len(data):
            break
        length = struct.unpack(">H", data[position : position + 2])[0]
        if length < 2 or position + length > len(data):
            break
        payload = data[position + 2 : position + length]
        if marker == 0xFE and payload.startswith(JPEG_PREFIX):
            values.append(f"{SCHEME}:{payload[len(JPEG_PREFIX):].decode('ascii', errors='replace')}")
        position += length
    return values


def identify(data: bytes) -> str:
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "PNG"
    if data.startswith(b"\xff\xd8"):
        return "JPEG"
    raise ValueError("Only PNG and JPEG are supported")


def verify(path: Path, expected_asset_id: str | None = None) -> dict[str, Any]:
    data = path.read_bytes()
    image_format = identify(data)
    values = extract_png(data) if image_format == "PNG" else extract_jpeg(data)
    prefix = f"{SCHEME}:"
    asset_ids = [value[len(prefix) :] for value in values if value.startswith(prefix)]
    found = len(asset_ids) == 1
    expected_matches = None if expected_asset_id is None else found and asset_ids[0] == expected_asset_id.upper()
    return {
        "operation": "verify",
        "scheme": SCHEME,
        "path": str(path.resolve()),
        "format": image_format,
        "tag_count": len(asset_ids),
        "asset_id": asset_ids[0] if found else None,
        "found": found,
        "expected_matches": expected_matches,
        "sha256": sha256(data),
    }


def embed(input_path: Path, output_path: Path, asset_id: str | None) -> dict[str, Any]:
    data = input_path.read_bytes()
    before_hash = sha256(data)
    chosen_id = (asset_id or before_hash[:16]).upper()
    if len(chosen_id) != 16 or any(character not in "0123456789ABCDEF" for character in chosen_id):
        raise ValueError("asset id must be exactly 16 hexadecimal characters")
    image_format = identify(data)
    tagged = tag_png(data, chosen_id) if image_format == "PNG" else tag_jpeg(data, chosen_id)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_bytes(tagged)
    check = verify(output_path, chosen_id)
    if not check["found"] or check["expected_matches"] is not True:
        raise RuntimeError("Provenance tag self-check failed")
    return {
        "operation": "embed",
        "scheme": SCHEME,
        "input": str(input_path.resolve()),
        "output": str(output_path.resolve()),
        "format": image_format,
        "asset_id": chosen_id,
        "sha256_before": before_hash,
        "sha256_after": sha256(tagged),
        "pixels_reencoded": False,
        "verification": check,
        "limitation": "The container tag may be removed by platform transcoding or metadata stripping.",
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("operation", choices=("embed", "verify"))
    parser.add_argument("image", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--asset-id")
    parser.add_argument("--expected-asset-id")
    parser.add_argument("--json-output", type=Path)
    args = parser.parse_args()
    if args.operation == "embed":
        if args.output is None:
            parser.error("embed requires --output")
        report = embed(args.image, args.output, args.asset_id)
        success = bool(report["verification"]["found"])
    else:
        report = verify(args.image, args.expected_asset_id)
        success = bool(report["found"] and report["expected_matches"] is not False)
    text = json.dumps(report, ensure_ascii=False, indent=2)
    if args.json_output:
        args.json_output.parent.mkdir(parents=True, exist_ok=True)
        args.json_output.write_text(text + "\n", encoding="utf-8")
    print(text)
    return 0 if success else 2


if __name__ == "__main__":
    raise SystemExit(main())
