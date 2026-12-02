#!/usr/bin/env python3
"""Fetch traceable CC0/public-domain Wikimedia Commons photos for a batch."""

from __future__ import annotations

import argparse
import hashlib
import json
import mimetypes
import re
import sys
import urllib.parse
import urllib.request
import urllib.error
import time
from datetime import datetime, timezone
from pathlib import Path


USER_AGENT = "MedicalPPTPipeline/1.0 (local batch background fetch)"


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def request_json(url: str) -> dict:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(request, timeout=90) as response:
                return json.load(response)
        except urllib.error.HTTPError as exc:
            if exc.code != 429 or attempt == 3:
                raise
            time.sleep(5 * (attempt + 1))


def download(url: str, path: Path) -> None:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(request, timeout=180) as response, path.open("wb") as out:
                while True:
                    chunk = response.read(1024 * 1024)
                    if not chunk:
                        break
                    out.write(chunk)
            return
        except urllib.error.HTTPError as exc:
            if path.exists():
                path.unlink()
            if exc.code != 429 or attempt == 3:
                raise
            time.sleep(8 * (attempt + 1))


def digest(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest().upper()


def strip_html(value: str) -> str:
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", "", value or "")).strip()


def collect_used_source_pages(runs_root: Path, excluded_root: Path) -> set[str]:
    used: set[str] = set()

    def walk(value):
        if isinstance(value, dict):
            for key, child in value.items():
                if key in {"source_page", "source_address"} and isinstance(child, str):
                    used.add(child)
                else:
                    walk(child)
        elif isinstance(value, list):
            for child in value:
                walk(child)

    if not runs_root.exists():
        return used
    for path in runs_root.rglob("*.json"):
        try:
            if path.is_relative_to(excluded_root):
                continue
        except ValueError:
            pass
        if path.name not in {
            "background-sources.json",
            "background-assignments.json",
            "manifest.json",
            "acquisition-manifest.json",
        }:
            continue
        try:
            walk(json.loads(path.read_text(encoding="utf-8-sig")))
        except Exception:
            continue
    return used


def commons_info(title: str) -> dict:
    if not title.startswith("File:"):
        title = "File:" + title
    params = urllib.parse.urlencode(
        {
            "action": "query",
            "format": "json",
            "titles": title,
            "prop": "imageinfo",
            "iiprop": "url|size|mime|extmetadata",
            "iiurlwidth": "2400",
        }
    )
    doc = request_json("https://commons.wikimedia.org/w/api.php?" + params)
    pages = list(doc.get("query", {}).get("pages", {}).values())
    if len(pages) != 1 or not pages[0].get("imageinfo"):
        raise RuntimeError(f"Commons file not found: {title}")
    page = pages[0]
    info = page["imageinfo"][0]
    metadata = info.get("extmetadata", {})
    license_name = metadata.get("LicenseShortName", {}).get("value", "")
    if not re.search(r"CC0|Public domain", license_name, re.I):
        raise RuntimeError(f"Unsupported license for {title}: {license_name}")
    if not str(info.get("mime", "")).startswith("image/"):
        raise RuntimeError(f"Not a raster image: {title}")
    return {
        "title": page["title"],
        "source_page": info["descriptionurl"],
        "original_file_url": info["url"],
        "download_url": info.get("thumburl") or info["url"],
        "author": strip_html(metadata.get("Artist", {}).get("value", "")),
        "license": license_name,
        "width": int(info["width"]),
        "height": int(info["height"]),
        "mime": info.get("mime", ""),
    }


def commons_search(query: str, limit: int = 100) -> list[str]:
    params = urllib.parse.urlencode(
        {
            "action": "query",
            "format": "json",
            "list": "search",
            "srnamespace": 6,
            "srlimit": limit,
            "srsearch": query,
        }
    )
    doc = request_json("https://commons.wikimedia.org/w/api.php?" + params)
    return [str(row["title"]) for row in doc.get("query", {}).get("search", [])]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--runs-root", required=True, type=Path)
    parser.add_argument("--title", action="append", default=[])
    parser.add_argument("--search", action="append", default=[])
    parser.add_argument("--count", type=int)
    parser.add_argument("--resume", action="store_true")
    args = parser.parse_args()
    args.out_dir.mkdir(parents=True, exist_ok=args.resume)
    used_pages = collect_used_source_pages(args.runs_root, args.out_dir)
    titles = list(args.title)
    if args.search:
        discovered = []
        for query in args.search:
            discovered.extend(commons_search(query))
        titles.extend(discovered)
    titles = list(dict.fromkeys(titles))
    target_count = args.count or len(args.title)
    if target_count <= 0:
        parser.error("provide --title or --search with a positive --count")

    rows = []
    seen_pages: set[str] = set()
    if args.resume:
        for sidecar_path in sorted(args.out_dir.glob("source_*.*.license.json")):
            image_path = sidecar_path.with_name(sidecar_path.name.removesuffix(".license.json"))
            if not image_path.is_file():
                continue
            sidecar = json.loads(sidecar_path.read_text(encoding="utf-8-sig"))
            page = str(sidecar.get("source_page", ""))
            if not page or page in seen_pages:
                continue
            seen_pages.add(page)
            rows.append(
                {
                    "file": str(image_path),
                    "source_page": page,
                    "original_file_url": sidecar.get("original_file_url"),
                    "author": sidecar.get("author"),
                    "license": sidecar.get("license"),
                    "sha256": digest(image_path),
                }
            )
    rejected = []
    blocked_words = re.compile(r"\b(person|people|woman|man|child|portrait|logo|flag|map|diagram|sign|text|building|city)\b", re.I)
    for title in titles:
        if len(rows) >= target_count:
            break
        if blocked_words.search(title.replace("_", " ")):
            rejected.append({"title": title, "reason": "title_filter"})
            continue
        try:
            info = commons_info(title)
            time.sleep(0.2)
        except Exception as exc:
            rejected.append({"title": title, "reason": str(exc)})
            continue
        page = info["source_page"]
        if page in used_pages:
            rejected.append({"title": title, "reason": "historically_used"})
            continue
        if page in seen_pages:
            continue
        if info["width"] < 1600 or info["height"] < 900:
            rejected.append({"title": title, "reason": "source_too_small"})
            continue
        seen_pages.add(page)
        index = len(rows) + 1
        subtype = mimetypes.guess_extension(info["mime"].split(";", 1)[0]) or ".jpg"
        if subtype == ".jpe":
            subtype = ".jpg"
        image_path = args.out_dir / f"source_{index:02d}{subtype}"
        download(info["download_url"], image_path)
        file_hash = digest(image_path)
        sidecar = {
            "usable": True,
            "editable": True,
            "source_page": page,
            "original_file_url": info["original_file_url"],
            "author": info["author"],
            "license": info["license"],
            "retrieved_at_utc": utc_now(),
            "sha256": file_hash,
            "downloaded_derivative_url": info["download_url"],
            "commons_source_dimensions": f"{info['width']}x{info['height']}",
        }
        sidecar_path = image_path.with_name(image_path.name + ".license.json")
        sidecar_path.write_text(json.dumps(sidecar, ensure_ascii=False, indent=2), encoding="utf-8")
        rows.append({"file": str(image_path), **info, "sha256": file_hash})
    if len(rows) != target_count:
        raise RuntimeError(f"Only acquired {len(rows)} eligible backgrounds; requested {target_count}")
    manifest = {
        "generated_at_utc": utc_now(),
        "status": "ACQUIRED_UNINSPECTED",
        "count": len(rows),
        "backgrounds": rows,
        "rejected_count": len(rejected),
        "rejected": rejected,
    }
    manifest_path = args.out_dir / "acquisition-manifest.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({"status": "ACQUIRED_UNINSPECTED", "count": len(rows), "manifest": str(manifest_path)}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
