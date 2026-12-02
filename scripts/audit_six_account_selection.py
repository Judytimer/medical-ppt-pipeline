#!/usr/bin/env python3
"""Deterministic dedup audit for a six-account PPT selection."""

from __future__ import annotations

import argparse
import json
import sqlite3
from collections import Counter
from pathlib import Path

from build_cover_batch_manifest_from_outlines import clean_project_title, norm
from select_six_account_sources import ACCOUNTS, existing_business_titles


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--selection", required=True, type=Path)
    parser.add_argument("--registry", required=True, type=Path)
    parser.add_argument("--business-root", required=True, type=Path)
    parser.add_argument("--allow-run-id")
    parser.add_argument("--ignore-business-subfolder", action="append", default=[])
    parser.add_argument("--output", type=Path)
    parser.add_argument("--compact", action="store_true")
    args = parser.parse_args()

    selection = json.loads(args.selection.read_text(encoding="utf-8-sig"))
    projects = list(selection.get("projects", []))
    hashes = [str(row.get("source_sha256", "")).upper() for row in projects]
    title_keys = [norm(clean_project_title(str(row.get("project_name", "")))) for row in projects]
    duplicate_hashes = sorted(key for key, count in Counter(hashes).items() if key and count > 1)
    duplicate_titles = sorted(key for key, count in Counter(title_keys).items() if key and count > 1)

    with sqlite3.connect(args.registry) as connection:
        registered = {
            (str(account), str(digest).upper())
            for account, digest, run_id in connection.execute("select account_id, source_sha256, run_id from assignments")
            if not args.allow_run_id or str(run_id) != args.allow_run_id
        }
    business_titles = existing_business_titles(
        args.business_root, set(args.ignore_business_subfolder)
    )
    registry_conflicts = []
    business_title_conflicts = []
    counts = Counter()
    covers = Counter()
    no_covers = Counter()
    for row in projects:
        account = str(row.get("account_id", ""))
        digest = str(row.get("source_sha256", "")).upper()
        title = norm(clean_project_title(str(row.get("project_name", ""))))
        counts[account] += 1
        if bool(row.get("include_cover", True)):
            covers[account] += 1
        else:
            no_covers[account] += 1
        if (account, digest) in registered:
            registry_conflicts.append({"account_id": account, "source_sha256": digest})
        if title and title in business_titles.get(account, set()):
            business_title_conflicts.append({"account_id": account, "project_name": row.get("project_name")})

    account_rows = [
        {
            "account_id": account,
            "projects": counts[account],
            "covers": covers[account],
            "no_covers": no_covers[account],
        }
        for account in ACCOUNTS
    ]
    account_counts_ok = all(
        row["projects"] == 20 and row["covers"] == 16 and row["no_covers"] == 4
        for row in account_rows
    )
    status = "PASS" if not (
        duplicate_hashes
        or duplicate_titles
        or registry_conflicts
        or business_title_conflicts
        or not account_counts_ok
        or len(projects) != 120
    ) else "FAIL"
    result = {
        "schema": "medical-ppt-six-account-selection-audit-v1",
        "status": status,
        "project_count": len(projects),
        "unique_source_sha256": len(set(hashes)),
        "unique_titles": len(set(title_keys)),
        "duplicate_source_sha256": duplicate_hashes,
        "duplicate_titles": duplicate_titles,
        "registry_conflicts": registry_conflicts,
        "business_title_conflicts": business_title_conflicts,
        "accounts": account_rows,
    }
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    if args.compact:
        print(json.dumps({
            "status": status,
            "projects": len(projects),
            "unique_sha256": result["unique_source_sha256"],
            "unique_titles": result["unique_titles"],
            "registry_conflicts": len(registry_conflicts),
            "business_title_conflicts": len(business_title_conflicts),
            "accounts": account_rows,
        }, ensure_ascii=False))
    else:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if status == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
