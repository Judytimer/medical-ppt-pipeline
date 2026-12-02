#!/usr/bin/env python3
"""Select, de-duplicate, and snapshot PPTs for hidden pending batches.

This is deliberately limited to preparation. Rendering, QA, and business-folder
installation stay with the medical-ppt-pipeline PowerShell scripts.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import re
import shutil
import sys
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from xml.etree import ElementTree as ET


PML_NS = "http://schemas.openxmlformats.org/presentationml/2006/main"
RUN_RE = re.compile(r"[ _-]\d+页_[^_]+_[0-9a-fA-F]{8}$")
PUNCT_RE = re.compile(r"[\s\-_—–·•，。！？；：、,.!?;:（）()【】\[\]《》<>“”‘’'\"]+")


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest().upper()


def normalized_name(value: str) -> str:
    value = value.casefold().replace("pptx", "").replace("ppt", "")
    return PUNCT_RE.sub("", value)


def project_name_from_stem(stem: str) -> str:
    result = RUN_RE.sub("", stem).strip().rstrip(". ")
    return result or stem.strip().rstrip(". ")


def ppt_dimensions(path: Path) -> tuple[int, float]:
    with zipfile.ZipFile(path) as zf:
        root = ET.fromstring(zf.read("ppt/presentation.xml"))
        sld_sz = root.find(f"{{{PML_NS}}}sldSz")
        if sld_sz is None:
            raise ValueError("missing p:sldSz")
        cx = int(sld_sz.attrib["cx"])
        cy = int(sld_sz.attrib["cy"])
        slides = sum(
            1
            for name in zf.namelist()
            if re.fullmatch(r"ppt/slides/slide\d+\.xml", name)
        )
    return slides, round(cx / cy, 4)


def iter_json_files(root: Path):
    if not root.exists():
        return
    for path in root.rglob("*.json"):
        if path.name in {"manifest.json", "selection-manifest.json"}:
            yield path


def collect_processed_hashes(runs_root: Path) -> set[str]:
    hashes: set[str] = set()
    for path in iter_json_files(runs_root):
        try:
            doc = json.loads(path.read_text(encoding="utf-8-sig"))
        except Exception:
            continue
        for row in doc.get("projects", []) if isinstance(doc, dict) else []:
            if not isinstance(row, dict):
                continue
            value = row.get("input_sha256") or row.get("sha256")
            if value:
                hashes.add(str(value).upper())
    return hashes


def collect_reserved_names(pending_account: Path, archive_account: Path) -> tuple[set[str], set[str]]:
    exact: set[str] = set()
    normalized: set[str] = set()

    def add(name: str) -> None:
        exact.add(name.casefold())
        normalized.add(normalized_name(name))

    if archive_account.exists():
        for item in archive_account.iterdir():
            if item.is_dir():
                add(item.name)
    if pending_account.exists():
        for item in pending_account.iterdir():
            if not item.is_dir():
                continue
            if re.fullmatch(r"待发布\d+", item.name):
                for child in item.iterdir():
                    if child.is_dir():
                        add(child.name)
            else:
                add(item.name)
    return exact, normalized


def load_inventory(path: Path) -> list[dict[str, str]]:
    with path.open("r", encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))


def expected_collages(slides: int) -> int:
    if slides <= 30:
        return slides // 2
    if slides <= 45:
        return (slides + 2) // 3
    return (slides + 4) // 5


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--inventory", required=True, type=Path)
    parser.add_argument("--source-root", required=True, type=Path)
    parser.add_argument("--runs-root", required=True, type=Path)
    parser.add_argument("--pending-account", required=True, type=Path)
    parser.add_argument("--archive-account", required=True, type=Path)
    parser.add_argument("--run-base", required=True, type=Path)
    parser.add_argument("--task-prefix", required=True)
    parser.add_argument("--batches", nargs="+", required=True)
    parser.add_argument("--count", type=int, default=20)
    parser.add_argument("--execute", action="store_true")
    parser.add_argument("--reuse-empty-target", action="store_true")
    parser.add_argument("--preview-report", type=Path)
    args = parser.parse_args()

    needed = len(args.batches) * args.count
    processed = collect_processed_hashes(args.runs_root)
    reserved_exact, reserved_normalized = collect_reserved_names(
        args.pending_account, args.archive_account
    )
    selected: list[dict] = []
    selected_hashes: set[str] = set()
    selected_normalized: set[str] = set()
    rejection_counts: dict[str, int] = {}

    def reject(reason: str) -> None:
        rejection_counts[reason] = rejection_counts.get(reason, 0) + 1

    for row in load_inventory(args.inventory):
        if row.get("bucket") != "主要素材":
            reject("not_main_asset")
            continue
        file_hash = str(row.get("sha256", "")).upper()
        if not file_hash or file_hash in processed or file_hash in selected_hashes:
            reject("hash_used_or_duplicate")
            continue
        source = args.source_root / row["relative_path"]
        if not source.is_file():
            reject("missing_source")
            continue
        project_name = project_name_from_stem(Path(row["filename"]).stem)
        norm = normalized_name(project_name)
        if project_name.casefold() in reserved_exact or norm in reserved_normalized:
            reject("reserved_name")
            continue
        if norm in selected_normalized:
            reject("selected_name_collision")
            continue
        try:
            slide_count, aspect_ratio = ppt_dimensions(source)
        except Exception:
            reject("invalid_pptx")
            continue
        if slide_count < 2:
            reject("too_few_slides")
            continue
        if abs(aspect_ratio - (16 / 9)) > 0.02:
            reject("not_16_9")
            continue
        actual_hash = sha256(source)
        if actual_hash != file_hash:
            reject("inventory_hash_mismatch")
            continue
        selected.append(
            {
                "project_name": project_name,
                "source_path": str(source),
                "source_filename": source.name,
                "sha256": actual_hash,
                "slide_count": slide_count,
                "aspect_ratio": aspect_ratio,
                "expected_collage_count": expected_collages(slide_count),
            }
        )
        selected_hashes.add(actual_hash)
        selected_normalized.add(norm)
        if len(selected) == needed:
            break

    status = "READY" if len(selected) == needed else "BLOCKED"
    preview = {
        "generated_at_utc": utc_now(),
        "status": status,
        "requested": needed,
        "selected": len(selected),
        "prior_processed_hash_count": len(processed),
        "reserved_exact_name_count": len(reserved_exact),
        "reserved_normalized_name_count": len(reserved_normalized),
        "rejection_counts": rejection_counts,
        "batches": [],
    }
    for batch_index, batch_name in enumerate(args.batches):
        chunk = selected[batch_index * args.count : (batch_index + 1) * args.count]
        preview["batches"].append(
            {
                "name": batch_name,
                "count": len(chunk),
                "projects": [r["project_name"] for r in chunk],
            }
        )

    report_path = args.preview_report or (args.run_base / f"{args.task_prefix}-selection-preview.json")
    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(json.dumps(preview, ensure_ascii=False, indent=2), encoding="utf-8")
    if status != "READY":
        print(json.dumps({"status": status, "selected": len(selected), "requested": needed, "report": str(report_path)}, ensure_ascii=False))
        return 2
    if not args.execute:
        print(json.dumps({"status": status, "selected": len(selected), "report": str(report_path)}, ensure_ascii=False))
        return 0

    conflicts = []
    for batch_name in args.batches:
        target = args.pending_account / batch_name
        run_root = args.run_base / f"{args.task_prefix}-{batch_name.replace('待发布', 'pending')}"
        if target.exists():
            target_items = list(target.iterdir()) if target.is_dir() else [target]
            if not args.reuse_empty_target or target_items:
                conflicts.append(str(target))
        if run_root.exists():
            conflicts.append(str(run_root))
    if conflicts:
        raise SystemExit("Refusing to overwrite existing paths: " + "; ".join(conflicts))

    for batch_index, batch_name in enumerate(args.batches):
        chunk = selected[batch_index * args.count : (batch_index + 1) * args.count]
        task_id = f"{args.task_prefix}-{batch_name.replace('待发布', 'pending')}"
        run_root = args.run_base / task_id
        snapshot = run_root / "input-snapshot"
        target = args.pending_account / batch_name
        snapshot.mkdir(parents=True)
        target.mkdir(parents=True, exist_ok=args.reuse_empty_target)
        manifest_projects = []
        for order, row in enumerate(chunk, 1):
            source = Path(row["source_path"])
            # Use the collision-checked business project name for the snapshot
            # filename so PhotoCraft's output directory key matches project_name.
            snap = snapshot / f"{row['project_name']}.pptx"
            if snap.exists():
                snap = snapshot / f"{row['project_name']}_{row['sha256'][:8]}.pptx"
            shutil.copy2(source, snap)
            os.chmod(snap, 0o444)
            copied_hash = sha256(snap)
            if copied_hash != row["sha256"]:
                raise RuntimeError(f"Snapshot hash mismatch: {snap}")
            manifest_projects.append(
                {
                    "order": order,
                    **row,
                    "snapshot_path": str(snap),
                    "archive_exact_conflict": False,
                    "archive_normalized_conflict": False,
                    "pending_exact_conflict": False,
                    "cover_required": order > 2,
                }
            )
        manifest = {
            "task_id": task_id,
            "created_at_utc": utc_now(),
            "source_inventory": str(args.inventory),
            "selection_rule": "stable inventory order; main assets only; exclude all historical SHA256 and exact/punctuation-normalized business names; require 16:9 and >=2 slides; unique across all requested batches",
            "project_count": len(manifest_projects),
            "target_root": str(target),
            "target_hidden": True,
            "first_two_without_cover": True,
            "projects": manifest_projects,
        }
        (run_root / "selection-manifest.json").write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8"
        )
    print(json.dumps({"status": "PREPARED", "selected": len(selected), "report": str(report_path)}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
