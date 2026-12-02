#!/usr/bin/env python3
"""Build the deterministic six-account production plan from selected PPT outlines."""

from __future__ import annotations

import argparse
import json
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

from build_cover_batch_manifest_from_outlines import (
    choose_points,
    choose_title,
    clean_project_title,
    norm,
)


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def route_theme(text: str, policy: dict) -> str:
    lowered = text.casefold()
    for rule in policy.get("rules", []):
        if any(str(keyword).casefold() in lowered for keyword in rule.get("keywords", [])):
            return str(rule["theme"])
    return str(policy["default_theme"])


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--selection", required=True, type=Path)
    parser.add_argument("--outline", required=True, type=Path)
    parser.add_argument("--profiles", required=True, type=Path)
    parser.add_argument("--policy", required=True, type=Path)
    parser.add_argument("--source-manifest", required=True, type=Path)
    parser.add_argument("--batch-id", required=True)
    parser.add_argument("--batch-date", required=True)
    parser.add_argument("--batch-subfolder", required=True)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--qa-output", required=True, type=Path)
    args = parser.parse_args()

    selection = json.loads(args.selection.read_text(encoding="utf-8-sig"))
    outlines = json.loads(args.outline.read_text(encoding="utf-8-sig"))
    profiles = json.loads(args.profiles.read_text(encoding="utf-8-sig"))
    policy = json.loads(args.policy.read_text(encoding="utf-8-sig"))
    by_path = {str(Path(row["path"]).resolve()).casefold(): row for row in outlines}
    cover_roots = {
        str(row["account_id"]): Path(str(row["cover_root"]))
        for row in profiles.get("accounts", [])
    }
    expected_accounts = list(cover_roots)
    projects = selection.get("projects", [])
    counts = Counter(str(row.get("account_id", "")) for row in projects)
    errors: list[dict] = []
    warnings: list[dict] = []
    accounts = []

    for account_id in expected_accounts:
        items = []
        account_projects = sorted(
            (row for row in projects if str(row.get("account_id")) == account_id),
            key=lambda row: int(row["order"]),
        )
        if len(account_projects) != 20:
            errors.append({"account_id": account_id, "error": "project_count_not_20", "actual": len(account_projects)})
        for project in account_projects:
            source = Path(str(project["source_ppt"])).resolve()
            outline = by_path.get(str(source).casefold())
            if not outline:
                errors.append({"account_id": account_id, "project_name": project["project_name"], "error": "outline_not_found"})
                continue
            slides = outline.get("slides", [])
            detected_title, candidates = choose_title(str(project["project_name"]), slides[:2])
            project_title = clean_project_title(str(project["project_name"]))
            pnorm, tnorm = norm(project_title), norm(detected_title)
            containment = bool(pnorm and tnorm and (pnorm in tnorm or tnorm in pnorm))
            ratio = min(len(pnorm), len(tnorm)) / max(1, max(len(pnorm), len(tnorm)))
            mismatch = not containment or ratio < 0.70 or "|" in detected_title
            display_title = project_title if mismatch else detected_title
            points, points_source = choose_points(slides, display_title)
            if not 3 <= len(points) <= 6:
                errors.append({"account_id": account_id, "project_name": project["project_name"], "error": "points_out_of_range", "points": points})
                continue
            theme = route_theme(display_title + str(project["project_name"]), policy)
            theme_path = cover_roots[account_id] / theme
            if not theme_path.is_file():
                errors.append({"account_id": account_id, "project_name": project["project_name"], "error": "theme_missing", "path": str(theme_path)})
                continue
            include_cover = bool(project.get("include_cover", True))
            items.append(
                {
                    "source_ppt": str(source),
                    "project_name": str(project["project_name"]),
                    "display_title": display_title,
                    "cover_theme": theme,
                    "points": points,
                    "business_state": "pending",
                    "include_cover": include_cover,
                }
            )
            if mismatch:
                warnings.append(
                    {
                        "account_id": account_id,
                        "project_name": project["project_name"],
                        "warning": "title_fell_back_to_project_name",
                        "detected_title": detected_title,
                        "candidates": candidates[:3],
                    }
                )
            project["derived"] = {
                "display_title": display_title,
                "points": points,
                "points_source": points_source,
                "cover_theme": theme,
                "include_cover": include_cover,
            }
        accounts.append({"account_id": account_id, "items": items})

    for account in accounts:
        covers = sum(1 for item in account["items"] if item["include_cover"])
        no_covers = len(account["items"]) - covers
        if covers != 16 or no_covers != 4:
            errors.append(
                {
                    "account_id": account["account_id"],
                    "error": "cover_split_mismatch",
                    "covers": covers,
                    "no_covers": no_covers,
                }
            )

    plan = {
        "schema": "medical-ppt-six-account-plan-v1",
        "batch_id": args.batch_id,
        "batch_date": args.batch_date,
        "batch_subfolder": args.batch_subfolder,
        "source_manifest": str(args.source_manifest.resolve()),
        "accounts": accounts,
    }
    qa = {
        "schema": "medical-ppt-six-account-plan-derivation-qa-v1",
        "generated_at_utc": utc_now(),
        "status": "READY" if not errors and len(projects) == 120 else "REVIEW",
        "project_count": len(projects),
        "account_counts": dict(counts),
        "cover_count": sum(1 for row in projects if row.get("include_cover", True)),
        "no_cover_count": sum(1 for row in projects if not row.get("include_cover", True)),
        "title_warning_count": len(warnings),
        "warnings": warnings,
        "errors": errors,
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(plan, ensure_ascii=False, indent=2), encoding="utf-8")
    args.qa_output.write_text(json.dumps(qa, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({"status": qa["status"], "projects": len(projects), "covers": qa["cover_count"], "no_covers": qa["no_cover_count"], "warnings": len(warnings), "plan": str(args.output), "qa": str(args.qa_output)}, ensure_ascii=False))
    return 0 if qa["status"] == "READY" else 2


if __name__ == "__main__":
    raise SystemExit(main())
