#!/usr/bin/env python3
"""Fail closed when a batch cover uses an unapproved or mismatched base image."""

from __future__ import annotations

import argparse
import fnmatch
import hashlib
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

from PIL import Image


POLICY_FILENAME = "approved-cover-backgrounds.json"


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def read_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8-sig"))


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest().upper()


def is_under(path: Path, root: Path) -> bool:
    try:
        path.resolve().relative_to(root.resolve())
        return True
    except ValueError:
        return False


def expected_theme(text: str, policy: dict) -> str:
    low = text.casefold()
    for rule in policy["rules"]:
        if any(str(keyword).casefold() in low for keyword in rule["keywords"]):
            return str(rule["theme"])
    return str(policy["default_theme"])


def validate_policy(approved_root: Path) -> tuple[dict, list[dict]]:
    issues: list[dict] = []
    policy_path = approved_root / POLICY_FILENAME
    if not policy_path.is_file():
        return {}, [{"code": "POLICY_MISSING", "path": str(policy_path)}]
    policy = read_json(policy_path)
    themes = policy.get("themes", {})
    if len(themes) != 13:
        issues.append({"code": "THEME_COUNT_NOT_13", "actual": len(themes)})
    for name, expected_hash in themes.items():
        path = approved_root / name
        if not path.is_file():
            issues.append({"code": "APPROVED_THEME_MISSING", "theme": name})
            continue
        actual_hash = sha256(path)
        if actual_hash != str(expected_hash).upper():
            issues.append({
                "code": "APPROVED_THEME_HASH_MISMATCH",
                "theme": name,
                "expected": str(expected_hash).upper(),
                "actual": actual_hash,
            })
    declared = set(themes)
    if policy.get("default_theme") not in declared:
        issues.append({"code": "DEFAULT_THEME_UNDECLARED", "theme": policy.get("default_theme")})
    for index, rule in enumerate(policy.get("rules", []), 1):
        if rule.get("theme") not in declared:
            issues.append({"code": "RULE_THEME_UNDECLARED", "rule": index, "theme": rule.get("theme")})
        if not rule.get("keywords"):
            issues.append({"code": "RULE_WITHOUT_KEYWORDS", "rule": index})
    return policy, issues


def collect_forbidden_hashes(roots: list[Path]) -> set[str]:
    result: set[str] = set()
    for root in roots:
        if not root.is_dir():
            continue
        for path in root.rglob("*.png"):
            if path.is_file():
                result.add(sha256(path))
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--selection", required=True, type=Path)
    parser.add_argument("--cover-manifest", required=True, type=Path)
    parser.add_argument("--pending-root", required=True, type=Path)
    parser.add_argument("--approved-root", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--forbidden-root", action="append", default=[], type=Path)
    args = parser.parse_args()

    selection = read_json(args.selection)
    manifest = read_json(args.cover_manifest)
    policy, issues = validate_policy(args.approved_root)
    forbidden_hashes = collect_forbidden_hashes(args.forbidden_root)

    expected_projects = {
        str(row["project_name"]): bool(row.get("cover_required"))
        for row in selection.get("projects", [])
    }
    required_names = {name for name, required in expected_projects.items() if required}
    items = manifest.get("items", [])
    actual_names = [str(item.get("project_name", "")) for item in items]
    if len(actual_names) != len(set(actual_names)):
        issues.append({"code": "DUPLICATE_PROJECT_IN_COVER_MANIFEST"})
    if set(actual_names) != required_names:
        issues.append({
            "code": "COVER_PROJECT_SET_MISMATCH",
            "missing": sorted(required_names - set(actual_names)),
            "unexpected": sorted(set(actual_names) - required_names),
        })

    policy_path = args.approved_root / POLICY_FILENAME
    if policy:
        manifest_policy_hash = str(manifest.get("cover_background_policy_sha256", "")).upper()
        actual_policy_hash = sha256(policy_path)
        if manifest_policy_hash and manifest_policy_hash != actual_policy_hash:
            issues.append({
                "code": "MANIFEST_POLICY_HASH_MISMATCH",
                "expected": actual_policy_hash,
                "actual": manifest_policy_hash,
            })

    rows = []
    forbidden_patterns = policy.get("forbidden_patterns", []) if policy else []
    for item in items:
        project = str(item.get("project_name", ""))
        background = Path(str(item.get("background", "")))
        background_name = background.name
        combined_title = str(item.get("display_title", "")) + project
        expected = expected_theme(combined_title, policy) if policy else None
        generated = Path(str(item.get("cover_path", "")))
        installed = args.pending_root / project / "成品封面图.png"
        row_issues = []

        if not is_under(background, args.approved_root):
            row_issues.append("BACKGROUND_OUTSIDE_APPROVED_ROOT")
        if background_name not in policy.get("themes", {}):
            row_issues.append("BACKGROUND_NOT_IN_APPROVED_SET")
        if any(fnmatch.fnmatch(background_name.casefold(), pattern.casefold()) for pattern in forbidden_patterns):
            row_issues.append("FORBIDDEN_BACKGROUND_FILENAME")
        if expected and background_name != expected:
            row_issues.append("THEME_KEYWORD_MISMATCH")
        if background.is_file() and background_name in policy.get("themes", {}):
            if sha256(background) != str(policy["themes"][background_name]).upper():
                row_issues.append("BACKGROUND_HASH_NOT_APPROVED")
        else:
            row_issues.append("BACKGROUND_FILE_MISSING")

        generated_hash = sha256(generated) if generated.is_file() else None
        installed_hash = sha256(installed) if installed.is_file() else None
        if not generated_hash:
            row_issues.append("GENERATED_COVER_MISSING")
        if not installed_hash:
            row_issues.append("INSTALLED_COVER_MISSING")
        if generated_hash and installed_hash and generated_hash != installed_hash:
            row_issues.append("INSTALLED_COVER_HASH_MISMATCH")
        if installed_hash and installed_hash in forbidden_hashes:
            row_issues.append("INSTALLED_COVER_MATCHES_FORBIDDEN_OUTPUT")
        for image_path, label in ((generated, "GENERATED"), (installed, "INSTALLED")):
            if image_path.is_file():
                with Image.open(image_path) as image:
                    if image.size != (1200, 1600):
                        row_issues.append(f"{label}_COVER_BAD_DIMENSIONS")

        rows.append({
            "project_name": project,
            "display_title": item.get("display_title"),
            "expected_theme": expected,
            "actual_theme": background_name,
            "background_sha256": sha256(background) if background.is_file() else None,
            "generated_cover": str(generated),
            "installed_cover": str(installed),
            "generated_sha256": generated_hash,
            "installed_sha256": installed_hash,
            "pass": not row_issues,
            "issues": row_issues,
        })
        issues.extend({"code": code, "project_name": project} for code in row_issues)

    for project, required in expected_projects.items():
        if required:
            continue
        unexpected = args.pending_root / project / "成品封面图.png"
        if unexpected.exists():
            issues.append({"code": "COVER_PRESENT_WHEN_NOT_REQUIRED", "project_name": project, "path": str(unexpected)})

    result = {
        "schema_version": 1,
        "generated_at_utc": utc_now(),
        "status": "PASS" if not issues else "FAIL",
        "policy_id": policy.get("policy_id") if policy else None,
        "policy_path": str(policy_path),
        "policy_sha256": sha256(policy_path) if policy_path.is_file() else None,
        "approved_theme_count": len(policy.get("themes", {})) if policy else 0,
        "required_cover_count": len(required_names),
        "audited_cover_count": len(items),
        "forbidden_output_hash_count": len(forbidden_hashes),
        "issue_count": len(issues),
        "issues": issues,
        "rows": rows,
        "content_review": "SKIPPED_BY_USER; ORIGINAL_COPYRIGHT_CONFIRMED",
        "scope_note": "审查封面底图来源、主题路由、成品哈希和尺寸。",
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({
        "status": result["status"],
        "covers": len(items),
        "issues": len(issues),
        "report": str(args.output),
    }, ensure_ascii=False))
    return 0 if result["status"] == "PASS" else 2


if __name__ == "__main__":
    sys.exit(main())
