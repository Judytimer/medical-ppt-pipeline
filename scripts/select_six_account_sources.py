#!/usr/bin/env python3
"""Select 120 unique, unused, 16:9 PPTX sources for six-account production."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sqlite3
import zipfile
from collections import Counter
from pathlib import Path
from xml.etree import ElementTree as ET

from build_cover_batch_manifest_from_outlines import clean_project_title, norm


ACCOUNTS = ["ppt赶稿库", "星盏PPT", "莹点PPT", "小贴纸PPT", "PPT救急包", "小棉花PPT"]
EXCLUDED_PARTS = {"【已归档-勿重复加工】", "【重复文件备份-20261024】"}
BUSINESS_IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".webp"}


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest().upper()


def pptx_shape(path: Path) -> tuple[int, float]:
    with zipfile.ZipFile(path) as archive:
        slides = sum(1 for name in archive.namelist() if re.fullmatch(r"ppt/slides/slide\d+\.xml", name))
        root = ET.fromstring(archive.read("ppt/presentation.xml"))
        node = root.find("{http://schemas.openxmlformats.org/presentationml/2006/main}sldSz")
        if node is None:
            raise ValueError("slide size missing")
        cx, cy = int(node.attrib["cx"]), int(node.attrib["cy"])
        return slides, cx / cy


def existing_business_titles(root: Path, ignored_subfolders: set[str] | None = None) -> dict[str, set[str]]:
    """Return normalized project titles present in each account's queues.

    Account roots may contain legacy project folders directly or isolated batch
    subfolders such as 待发布7. A project is recognized by image files directly
    inside it, which avoids treating the batch folder itself as a project.
    """
    titles: dict[str, set[str]] = {account: set() for account in ACCOUNTS}
    ignored = ignored_subfolders or set()
    if not root.is_dir():
        return titles
    for state in ("待发布", "归档"):
        for account in ACCOUNTS:
            account_root = root / state / account
            if not account_root.is_dir():
                continue
            for directory in account_root.rglob("*"):
                if not directory.is_dir():
                    continue
                relative_parts = directory.relative_to(account_root).parts
                if any(part in ignored for part in relative_parts):
                    continue
                try:
                    has_image = any(
                        child.is_file() and child.suffix.casefold() in BUSINESS_IMAGE_SUFFIXES
                        for child in directory.iterdir()
                    )
                except OSError:
                    continue
                if not has_image:
                    continue
                key = norm(clean_project_title(directory.name))
                if key:
                    titles[account].add(key)
    return titles


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--registry", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--business-root", type=Path, default=Path(r"F:\医疗\医疗拼图"))
    parser.add_argument("--allow-run-id")
    parser.add_argument("--ignore-business-subfolder", action="append", default=[])
    parser.add_argument("--exclude-sha256", action="append", default=[])
    parser.add_argument("--per-account", type=int, default=20)
    parser.add_argument("--max-bytes", type=int, default=110_000_000)
    args = parser.parse_args()

    active = args.root / "QQ新下载解压-20261022"
    if not active.is_dir():
        raise SystemExit(f"active source root missing: {active}")
    raw_files = [
        path for path in active.rglob("*.pptx")
        if not path.name.startswith("~$") and not any(part in EXCLUDED_PARTS for part in path.parts)
    ]
    names = Counter(path.name.casefold() for path in raw_files)
    with sqlite3.connect(args.registry) as connection:
        used_hashes_by_account: dict[str, set[str]] = {account: set() for account in ACCOUNTS}
        for account_id, digest, run_id in connection.execute("select account_id, source_sha256, run_id from assignments"):
            account = str(account_id)
            if args.allow_run_id and str(run_id) == args.allow_run_id:
                continue
            if account in used_hashes_by_account:
                used_hashes_by_account[account].add(str(digest).upper())
    used_business_titles_by_account = existing_business_titles(
        args.business_root, set(args.ignore_business_subfolder)
    )
    excluded_hashes = {str(value).upper() for value in args.exclude_sha256}

    needed = len(ACCOUNTS) * args.per_account
    rejected = Counter()
    seen_hashes: set[str] = set()
    seen_titles: set[str] = set()
    ordered_files = sorted(raw_files, key=lambda p: (-p.stat().st_mtime_ns, str(p).casefold()))
    metadata_cache: dict[Path, dict | None] = {}
    allocations: dict[str, list[dict]] = {account: [] for account in ACCOUNTS}

    for account_id in ACCOUNTS:
        for path in ordered_files:
            if len(allocations[account_id]) >= args.per_account:
                break
            try:
                title_key = norm(clean_project_title(path.stem))
                if not title_key or title_key in used_business_titles_by_account[account_id]:
                    rejected["existing_business_title_for_account"] += 1
                    continue
                if title_key in seen_titles:
                    rejected["duplicate_title_in_batch"] += 1
                    continue
                if path not in metadata_cache:
                    if names[path.name.casefold()] != 1:
                        rejected["ambiguous_filename"] += 1
                        metadata_cache[path] = None
                        continue
                    size = path.stat().st_size
                    if size <= 0 or size > args.max_bytes:
                        rejected["size"] += 1
                        metadata_cache[path] = None
                        continue
                    digest = sha256(path)
                    if digest in excluded_hashes:
                        rejected["explicitly_excluded_sha"] += 1
                        metadata_cache[path] = None
                        continue
                    slides, ratio = pptx_shape(path)
                    if slides < 2:
                        rejected["too_few_slides"] += 1
                        metadata_cache[path] = None
                        continue
                    if abs(ratio - 16 / 9) > 0.02:
                        rejected["not_16_9"] += 1
                        metadata_cache[path] = None
                        continue
                    metadata_cache[path] = {
                        "path": path,
                        "sha256": digest,
                        "bytes": size,
                        "slides": slides,
                        "aspect_ratio": ratio,
                    }
                row = metadata_cache[path]
                if row is None:
                    continue
                digest = str(row["sha256"])
                if digest in used_hashes_by_account[account_id]:
                    rejected["used_sha_for_account"] += 1
                    continue
                if digest in seen_hashes:
                    rejected["duplicate_sha_in_batch"] += 1
                    continue
                allocations[account_id].append(row)
                seen_hashes.add(digest)
                seen_titles.add(title_key)
            except Exception:
                rejected["unreadable"] += 1

        if len(allocations[account_id]) < args.per_account:
            raise SystemExit(
                f"only {len(allocations[account_id])} eligible unique PPTX files for {account_id}; "
                f"need {args.per_account} (batch total so far {sum(map(len, allocations.values()))}/{needed})"
            )

    projects = []
    for account_id in ACCOUNTS:
        for order, row in enumerate(allocations[account_id], 1):
            projects.append(
                {
                    "account_id": account_id,
                    "order": order,
                    "source_ppt": str(row["path"].resolve()),
                    "project_name": row["path"].stem.rstrip(),
                    "source_sha256": row["sha256"],
                    "bytes": row["bytes"],
                    "slides": row["slides"],
                    "aspect_ratio": round(row["aspect_ratio"], 6),
                    "include_cover": order <= args.per_account - 4,
                }
            )
    result = {
        "schema": "medical-ppt-six-account-selection-v1",
        "status": "READY",
        "root": str(args.root.resolve()),
        "active_root": str(active.resolve()),
        "project_count": len(projects),
        "per_account": args.per_account,
        "cover_count": sum(1 for row in projects if row["include_cover"]),
        "no_cover_count": sum(1 for row in projects if not row["include_cover"]),
        "unique_sha256": len({row["source_sha256"] for row in projects}),
        "unique_titles": len({norm(clean_project_title(row["project_name"])) for row in projects}),
        "existing_business_titles_scanned": {
            account: len(titles) for account, titles in used_business_titles_by_account.items()
        },
        "rejected": dict(rejected),
        "projects": projects,
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({key: result[key] for key in ("status", "project_count", "per_account", "cover_count", "no_cover_count", "unique_sha256", "unique_titles")}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
