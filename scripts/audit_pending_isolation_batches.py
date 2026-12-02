#!/usr/bin/env python3
"""Run final deterministic QA for one or more hidden pending PPT batches."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

from PIL import Image


PUNCT_RE = re.compile(r"[\s\-_—–·•，。！？；：、,.!?;:（）()【】\[\]《》<>“”‘’'\"]+")


def now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def norm(value: str) -> str:
    return PUNCT_RE.sub("", value.casefold().replace("pptx", "").replace("ppt", ""))


def read(path: Path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest().upper()


def is_hidden(path: Path) -> bool:
    attrs = getattr(path.stat(), "st_file_attributes", 0)
    return bool(attrs & 0x2)


def is_readonly(path: Path) -> bool:
    attrs = getattr(path.stat(), "st_file_attributes", 0)
    return bool(attrs & 0x1) or not os.access(path, os.W_OK)


def expected_background_groups(project_count: int, per_group: int = 5) -> int:
    return (project_count + per_group - 1) // per_group


def expected_group_sizes(project_count: int, per_group: int = 5) -> list[int]:
    full, remainder = divmod(project_count, per_group)
    result = [per_group] * full
    if remainder:
        result.append(remainder)
    return result


def load_preflight(run_root: Path) -> dict:
    """Accept the legacy preflight.json directory and the corrected file names."""
    candidates = [
        run_root / "preflight" / "decision.json",
        run_root / "preflight.json" / "decision.json",
        run_root / "preflight-decision.json",
    ]
    for path in candidates:
        if path.is_file():
            return read(path)
    return {"issues": 0, "missing": True}


def audit_one(run_root: Path) -> dict:
    selection = read(run_root / "selection-manifest.json")
    target = Path(selection["target_root"])
    manifest = read(run_root / "manifest.json")
    assignments = read(run_root / "outputs-cli" / "background-assignments.json")
    cover_qa_path = run_root / "cover-install-qa.json"
    if not cover_qa_path.is_file():
        cover_qa_path = run_root / "cover-install-report.json"
    cover_qa = read(cover_qa_path)
    cover_idem = read(run_root / "cover-install-idempotency.json")
    cover_derive = read(run_root / "cover-manifest-derivation-qa.json")
    cover_background_audit_path = run_root / "cover-background-audit.json"
    cover_background_audit = read(cover_background_audit_path) if cover_background_audit_path.is_file() else {}
    preflight = load_preflight(run_root)

    checks = []

    def check(name: str, passed: bool, detail) -> None:
        checks.append({"name": name, "pass": bool(passed), "detail": detail})

    expected_names = [row["project_name"] for row in selection["projects"]]
    expected_count = len(expected_names)
    required_cover_count = sum(bool(row.get("cover_required")) for row in selection["projects"])
    no_cover_names = [row["project_name"] for row in selection["projects"] if not row.get("cover_required")]
    actual_dirs = sorted([p for p in target.iterdir() if p.is_dir()], key=lambda p: p.name)
    actual_names = [p.name for p in actual_dirs]
    check("target_hidden", is_hidden(target), str(target))
    check("project_count", len(actual_dirs) == expected_count, f"{len(actual_dirs)}/{expected_count}")
    check("project_names_exact", set(actual_names) == set(expected_names), {
        "missing": sorted(set(expected_names) - set(actual_names)),
        "unexpected": sorted(set(actual_names) - set(expected_names)),
    })

    project_rows = []
    all_dimensions_ok = True
    no_non_png = True
    covers_ok = True
    collages_ok = True
    total_collages = 0
    for project in selection["projects"]:
        folder = target / project["project_name"]
        files = [p for p in folder.iterdir() if p.is_file()] if folder.is_dir() else []
        pngs = [p for p in files if p.suffix.casefold() == ".png"]
        non_png = [p.name for p in files if p.suffix.casefold() != ".png"]
        covers = [p for p in pngs if p.name == "成品封面图.png"]
        collages = [p for p in pngs if p.name != "成品封面图.png"]
        expected_cover = 1 if project["cover_required"] else 0
        covers_ok &= len(covers) == expected_cover
        collages_ok &= len(collages) == int(project["expected_collage_count"])
        no_non_png &= not non_png
        total_collages += len(collages)
        bad_dimensions = []
        for image_path in pngs:
            with Image.open(image_path) as image:
                if image.size != (1200, 1600):
                    bad_dimensions.append({"file": image_path.name, "size": image.size})
        all_dimensions_ok &= not bad_dimensions
        project_rows.append({
            "order": project["order"],
            "project_name": project["project_name"],
            "slides": project["slide_count"],
            "expected_collages": project["expected_collage_count"],
            "actual_collages": len(collages),
            "expected_cover": expected_cover,
            "actual_cover": len(covers),
            "non_png": non_png,
            "bad_dimensions": bad_dimensions,
        })
    check("cover_policy_matches_manifest", covers_ok, {
        "without_cover": no_cover_names, "required_cover_projects": required_cover_count
    })
    check("collage_counts_match_route", collages_ok, total_collages)
    check("all_png_dimensions_1200x1600", all_dimensions_ok, "all business PNGs")
    check("business_dirs_png_only", no_non_png, "all project files")
    check("technical_manifest_ready", manifest.get("status") == "TECHNICAL_READY" and manifest.get("project_count") == expected_count, manifest.get("status"))

    snapshot_rows = []
    snapshot_ok = True
    allowed_snapshot_paths = set()
    for project in selection["projects"]:
        snapshot = Path(project["snapshot_path"])
        allowed_snapshot_paths.add(str(snapshot.resolve()).casefold())
        exists = snapshot.is_file()
        actual_hash = sha256(snapshot) if exists else None
        hash_ok = exists and actual_hash == str(project["sha256"]).upper()
        readonly_ok = exists and is_readonly(snapshot)
        snapshot_ok &= hash_ok and readonly_ok
        snapshot_rows.append({
            "project_name": project["project_name"],
            "exists": exists,
            "sha256_matches": hash_ok,
            "readonly": readonly_ok,
        })
    check("input_snapshots_hash_and_readonly", snapshot_ok, snapshot_rows)

    run_ppts = [p for p in run_root.rglob("*") if p.is_file() and p.suffix.casefold() in {".ppt", ".pptx"}]
    unexpected_ppts = [str(p) for p in run_ppts if str(p.resolve()).casefold() not in allowed_snapshot_paths]
    check("no_generated_or_misplaced_ppt", not unexpected_ppts and len(run_ppts) == expected_count, {
        "ppt_files_found": len(run_ppts), "unexpected": unexpected_ppts
    })
    local_failures = sum(1 for row in assignments.get("assignments", []) if row.get("status") != "TECHNICAL_READY")
    group_counts = {}
    for row in assignments.get("assignments", []):
        group_counts[str(row["background_group"])] = group_counts.get(str(row["background_group"]), 0) + 1
    background_rows = assignments.get("background_groups", [])
    background_hashes = [row.get("sha256") for row in background_rows]
    required_groups = expected_background_groups(expected_count)
    source_fields_ok = all(
        row.get("source_page") and row.get("original_file_url") and row.get("author") and row.get("license")
        for row in background_rows
    )
    check("background_rotation", assignments.get("boundary_rotation_verified") is True and len(background_hashes) == required_groups and len(set(background_hashes)) == required_groups and sorted(group_counts.values(), reverse=True) == sorted(expected_group_sizes(expected_count), reverse=True) and source_fields_ok, {
        "boundary_rotation_verified": assignments.get("boundary_rotation_verified"),
        "group_counts": group_counts,
        "unique_backgrounds": len(set(background_hashes)),
        "required_groups": required_groups,
        "source_fields_complete": source_fields_ok,
    })
    check("local_failures_zero", local_failures == 0, local_failures)
    check("cover_install", cover_qa.get("failed_count") == 0 and cover_qa.get("item_count") == required_cover_count, {
        "status": cover_qa.get("status"), "failed": cover_qa.get("failed_count"), "items": cover_qa.get("item_count")
    })
    idem_skipped = sum(1 for row in cover_idem.get("rows", []) if row.get("applied_action") == "skipped_same_hash")
    check("cover_idempotency", cover_idem.get("failed_count") == 0 and idem_skipped == required_cover_count, {
        "failed": cover_idem.get("failed_count"), "skipped_same_hash": idem_skipped
    })
    check("cover_manifest_matches_policy", cover_derive.get("status") == "READY" and cover_derive.get("item_count") == required_cover_count, cover_derive.get("component_distribution"))
    check("cover_background_selection_audit", cover_background_audit.get("status") == "PASS" and cover_background_audit.get("audited_cover_count") == required_cover_count, {
        "status": cover_background_audit.get("status", "MISSING"),
        "audited_cover_count": cover_background_audit.get("audited_cover_count"),
        "issue_count": cover_background_audit.get("issue_count"),
        "report": str(cover_background_audit_path),
    })

    technical_names = [row.get("project") for row in manifest.get("projects", [])]
    key_mismatches = sorted(set(technical_names) ^ set(expected_names))
    review_flags = {
        "preflight_issue_count": int(preflight.get("issues", 0)),
        "preflight_missing": bool(preflight.get("missing", False)),
        "cover_title_mismatch_warnings": int(cover_derive.get("title_mismatch_warnings", 0)),
        "cover_install_warning_count": int(cover_qa.get("warning_count", 0)),
        "technical_project_key_mismatch": key_mismatches,
        "scope_note": "未做医学、隐私、版权或发布审核；未自动发布。",
    }
    blocking = [row for row in checks if not row["pass"]]
    result = {
        "generated_at_utc": now(),
        "task_id": selection["task_id"],
        "status": "FAIL" if blocking else ("PASS_WITH_EXPECTED_WARNINGS" if any([
            review_flags["preflight_issue_count"], review_flags["cover_title_mismatch_warnings"],
            review_flags["cover_install_warning_count"]
        ]) else "PASS"),
        "target_root": str(target),
        "checks": checks,
        "review_flags": review_flags,
        "summary": {
            "projects": len(actual_dirs),
            "collages": total_collages,
            "covers": sum(row["actual_cover"] for row in project_rows),
            "backgrounds": len(background_hashes),
            "blocking_failures": len(blocking),
        },
        "projects": project_rows,
    }
    (run_root / "final-qa.json").write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--run-root", action="append", required=True, type=Path)
    parser.add_argument("--selection-preview", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--pending-account", type=Path)
    parser.add_argument("--archive-account", type=Path)
    parser.add_argument("--protected-batch", default="待发布2")
    parser.add_argument("--expected-direct-pending", type=int)
    parser.add_argument("--expected-archive", type=int)
    args = parser.parse_args()
    preview = read(args.selection_preview)
    results = [audit_one(path) for path in args.run_root]
    expected_total = sum(
        len(read(path / "selection-manifest.json").get("projects", []))
        for path in args.run_root
    )
    all_hashes = []
    all_names = []
    for path in args.run_root:
        selection = read(path / "selection-manifest.json")
        all_hashes.extend(row["sha256"] for row in selection["projects"])
        all_names.extend(row["project_name"] for row in selection["projects"])
    cross_checks = [
        {"name": "selection_preview_ready", "pass": preview.get("status") == "READY" and preview.get("selected") == expected_total, "detail": preview.get("selected")},
        {"name": "source_hashes_unique", "pass": len(all_hashes) == expected_total and len(set(all_hashes)) == expected_total, "detail": len(set(all_hashes))},
        {"name": "project_names_unique", "pass": len(all_names) == expected_total and len({norm(x) for x in all_names}) == expected_total, "detail": len({norm(x) for x in all_names})},
        {"name": "no_prior_hash_or_reserved_name_conflicts", "pass": preview.get("status") == "READY", "detail": {
            "prior_processed_hash_count": preview.get("prior_processed_hash_count"),
            "reserved_exact_name_count": preview.get("reserved_exact_name_count"),
        }},
    ]
    if args.pending_account:
        protected = args.pending_account / args.protected_batch
        protected_names = {p.name for p in protected.iterdir() if p.is_dir()} if protected.is_dir() else set()
        direct_pending = [p for p in args.pending_account.iterdir() if p.is_dir() and not re.fullmatch(r"待发布\d+", p.name)]
        cross_checks.extend([
            {"name": "protected_batch_untouched", "pass": protected.is_dir() and is_hidden(protected) and len(protected_names) == 20 and not (protected_names & set(all_names)), "detail": {"path": str(protected), "projects": len(protected_names), "name_overlap": sorted(protected_names & set(all_names))}},
            {"name": "direct_pending_count_observed" if args.expected_direct_pending is None else "direct_pending_count_unchanged", "pass": args.expected_direct_pending is None or len(direct_pending) == args.expected_direct_pending, "detail": len(direct_pending)},
        ])
    if args.archive_account:
        archive_count = len([p for p in args.archive_account.iterdir() if p.is_dir()])
        cross_checks.append({"name": "archive_count_observed" if args.expected_archive is None else "archive_count_unchanged", "pass": args.expected_archive is None or archive_count == args.expected_archive, "detail": archive_count})
    overall_failures = [c for c in cross_checks if not c["pass"]] + [r for r in results if r["status"] == "FAIL"]
    overall = {
        "generated_at_utc": now(),
        "status": "FAIL" if overall_failures else ("PASS_WITH_EXPECTED_WARNINGS" if any(r["status"] == "PASS_WITH_EXPECTED_WARNINGS" for r in results) else "PASS"),
        "batch_count": len(results),
        "project_count": sum(r["summary"]["projects"] for r in results),
        "collage_count": sum(r["summary"]["collages"] for r in results),
        "cover_count": sum(r["summary"]["covers"] for r in results),
        "cross_batch_checks": cross_checks,
        "batches": [{"task_id": r["task_id"], "status": r["status"], **r["summary"]} for r in results],
        "scope_note": "仅完成技术加工与私有待发布入库；未做医学、隐私、版权或发布审核，未自动发布。",
    }
    args.output.write_text(json.dumps(overall, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(overall, ensure_ascii=False))
    return 0 if overall["status"] != "FAIL" else 2


if __name__ == "__main__":
    sys.exit(main())
