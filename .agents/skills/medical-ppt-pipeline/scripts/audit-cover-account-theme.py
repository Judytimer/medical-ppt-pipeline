#!/usr/bin/env python3
"""Audit that every cover uses the configured account family and title-routed theme."""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

from PIL import Image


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
    lowered = text.casefold()
    for rule in policy.get("rules", []):
        if any(str(keyword).casefold() in lowered for keyword in rule.get("keywords", [])):
            return str(rule["theme"])
    return str(policy["default_theme"])


def profiles_by_id(profiles: dict) -> dict[str, dict]:
    return {str(row["account_id"]): row for row in profiles.get("accounts", [])}


def resolve_cover_path(manifest_path: Path, value: str) -> Path:
    candidate = Path(value)
    if candidate.is_absolute():
        return candidate
    return manifest_path.parent / candidate


def add_issue(issues: list[dict], code: str, **detail) -> None:
    issues.append({"code": code, **detail})


def inspect_image(path: Path, issues: list[dict], prefix: str, project: str) -> str | None:
    if not path.is_file():
        add_issue(issues, f"{prefix}_COVER_MISSING", project_name=project, path=str(path))
        return None
    with Image.open(path) as image:
        if image.size != (1200, 1600):
            add_issue(
                issues,
                f"{prefix}_COVER_BAD_DIMENSIONS",
                project_name=project,
                path=str(path),
                actual=f"{image.width}x{image.height}",
            )
    return sha256(path)


def audit_plan(plan: dict, profiles: dict, policy: dict) -> dict:
    issues: list[dict] = []
    rows: list[dict] = []
    by_id = profiles_by_id(profiles)
    theme_files = set(map(str, profiles.get("theme_files", [])))
    seen_accounts: set[str] = set()

    for account in plan.get("accounts", []):
        account_id = str(account.get("account_id", ""))
        seen_accounts.add(account_id)
        profile = by_id.get(account_id)
        if not profile:
            add_issue(issues, "ACCOUNT_NOT_IN_PROFILE", account_id=account_id)
            continue
        avatar_renderer = str(profile.get("cover_renderer", ""))
        if avatar_renderer in ("avatar_rotation_v1", "avatar_landscape_v1", "avatar_dual_v1"):
            if avatar_renderer == "avatar_dual_v1":
                template_roots = [
                    Path(str(profile.get("avatar_template_root", ""))),
                    Path(str(profile.get("avatar_template_root_landscape", ""))),
                ]
            elif avatar_renderer == "avatar_landscape_v1":
                template_roots = [Path(str(profile.get("avatar_template_root_landscape", "")))]
            else:
                template_roots = [Path(str(profile.get("avatar_template_root", "")))]
            rotation = list(map(str, profile.get("avatar_rotation", [])))
            missing = [
                str(template_root / name)
                for template_root in template_roots
                for name in ("guide.png", "case.png", "scene.png")
                if not (template_root / name).is_file()
            ]
            for item in account.get("items", []):
                project = str(item.get("project_name", ""))
                title = str(item.get("display_title", ""))
                row_issues: list[str] = []
                if rotation != ["guide", "case", "scene"]:
                    row_issues.append("AVATAR_ROTATION_INVALID")
                if missing:
                    row_issues.append("AVATAR_TEMPLATE_MISSING")
                for code in row_issues:
                    add_issue(issues, code, account_id=account_id, project_name=project, missing=missing)
                rows.append(
                    {
                        "account_id": account_id,
                        "project_name": project,
                        "display_title": title,
                        "cover_renderer": avatar_renderer,
                        "avatar_template_roots": [str(path) for path in template_roots],
                        "rotation": rotation,
                        "pass": not row_issues,
                        "issues": row_issues,
                    }
                )
            continue
        if str(profile.get("cover_renderer", "")) == "dramatic_story_v1":
            background = Path(str(profile.get("dramatic_background", "")))
            for item in account.get("items", []):
                project = str(item.get("project_name", ""))
                title = str(item.get("display_title", ""))
                story_lines = item.get("cover_story_lines")
                row_issues: list[str] = []
                if not background.is_file():
                    row_issues.append("DRAMATIC_BACKGROUND_MISSING")
                if story_lines is not None and (
                    not isinstance(story_lines, list)
                    or len(story_lines) != 3
                    or any(not str(line).strip() for line in story_lines)
                ):
                    row_issues.append("DRAMATIC_STORY_LINES_INVALID")
                for code in row_issues:
                    add_issue(issues, code, account_id=account_id, project_name=project)
                rows.append(
                    {
                        "account_id": account_id,
                        "project_name": project,
                        "display_title": title,
                        "cover_renderer": "dramatic_story_v1",
                        "background": str(background),
                        "background_sha256": sha256(background) if background.is_file() else None,
                        "story_lines_mode": "explicit" if story_lines is not None else "deterministic_fallback",
                        "pass": not row_issues,
                        "issues": row_issues,
                    }
                )
            continue
        account_root = Path(str(profile["cover_root"]))
        for item in account.get("items", []):
            project = str(item.get("project_name", ""))
            title = str(item.get("display_title", ""))
            actual_theme = Path(str(item.get("cover_theme", ""))).name
            routed_theme = expected_theme(title + project, policy)
            background = account_root / actual_theme
            row_issues: list[str] = []
            if actual_theme not in theme_files:
                row_issues.append("THEME_NOT_IN_ACCOUNT_PROFILE")
            if actual_theme != routed_theme:
                row_issues.append("TITLE_THEME_MISMATCH")
            if not background.is_file():
                row_issues.append("ACCOUNT_THEME_FILE_MISSING")
            if not is_under(background, account_root):
                row_issues.append("BACKGROUND_OUTSIDE_ACCOUNT_ROOT")
            for code in row_issues:
                add_issue(issues, code, account_id=account_id, project_name=project)
            rows.append(
                {
                    "account_id": account_id,
                    "project_name": project,
                    "display_title": title,
                    "expected_theme": routed_theme,
                    "actual_theme": actual_theme,
                    "account_cover_root": str(account_root),
                    "background": str(background),
                    "background_sha256": sha256(background) if background.is_file() else None,
                    "pass": not row_issues,
                    "issues": row_issues,
                }
            )

    # A production plan may intentionally target a strict profile subset.
    # Unknown accounts are already reported per row; omitted configured
    # accounts are not an audit failure and must not cause output creation.
    if not seen_accounts:
        add_issue(issues, "ACCOUNT_SET_EMPTY")
    return {"issues": issues, "rows": rows}


def audit_manifest(
    manifest_path: Path,
    manifest: dict,
    account_id: str,
    profiles: dict,
    policy: dict,
    require_account_field: bool,
    require_generated: bool,
    business_root: Path | None,
    pending_account_root: Path | None,
    require_installed: bool,
) -> dict:
    issues: list[dict] = []
    rows: list[dict] = []
    by_id = profiles_by_id(profiles)
    profile = by_id.get(account_id)
    if not profile:
        return {"issues": [{"code": "ACCOUNT_NOT_IN_PROFILE", "account_id": account_id}], "rows": []}
    account_root = Path(str(profile["cover_root"]))
    theme_files = set(map(str, profiles.get("theme_files", [])))

    for item in manifest.get("items", []):
        project = str(item.get("project_name", ""))
        title = str(item.get("display_title", ""))
        recorded_account = str(item.get("account_id", ""))
        background = Path(str(item.get("background", "")))
        actual_theme = background.name
        routed_theme = expected_theme(title + project, policy)
        row_issues: list[str] = []

        if require_account_field and recorded_account != account_id:
            row_issues.append("MANIFEST_ACCOUNT_ID_MISMATCH")
        elif recorded_account and recorded_account != account_id:
            row_issues.append("MANIFEST_ACCOUNT_ID_MISMATCH")
        if not is_under(background, account_root):
            row_issues.append("BACKGROUND_OUTSIDE_ACCOUNT_ROOT")
        if actual_theme not in theme_files:
            row_issues.append("THEME_NOT_IN_ACCOUNT_PROFILE")
        if actual_theme != routed_theme:
            row_issues.append("TITLE_THEME_MISMATCH")
        if not background.is_file():
            row_issues.append("ACCOUNT_THEME_FILE_MISSING")

        generated = resolve_cover_path(manifest_path, str(item.get("cover_path", "")))
        generated_hash = None
        if require_generated:
            issue_start = len(issues)
            generated_hash = inspect_image(generated, issues, "GENERATED", project)
            row_issues.extend(issue["code"] for issue in issues[issue_start:])

        installed = None
        installed_hash = None
        if require_installed:
            if business_root is None:
                row_issues.append("BUSINESS_ROOT_REQUIRED")
            else:
                state = "待发布" if str(item.get("business_state", "pending")) == "pending" else "归档"
                if state == "待发布" and pending_account_root is not None:
                    installed = pending_account_root / project / "成品封面图.png"
                else:
                    installed = business_root / state / account_id / project / "成品封面图.png"
                issue_start = len(issues)
                installed_hash = inspect_image(installed, issues, "INSTALLED", project)
                row_issues.extend(issue["code"] for issue in issues[issue_start:])
                if generated_hash and installed_hash and generated_hash != installed_hash:
                    row_issues.append("INSTALLED_COVER_HASH_MISMATCH")

        for code in row_issues:
            if code not in {"GENERATED_COVER_MISSING", "GENERATED_COVER_BAD_DIMENSIONS", "INSTALLED_COVER_MISSING", "INSTALLED_COVER_BAD_DIMENSIONS"}:
                add_issue(issues, code, account_id=account_id, project_name=project)
        rows.append(
            {
                "account_id": account_id,
                "manifest_account_id": recorded_account or None,
                "project_name": project,
                "display_title": title,
                "expected_theme": routed_theme,
                "actual_theme": actual_theme,
                "account_cover_root": str(account_root),
                "background": str(background),
                "background_sha256": sha256(background) if background.is_file() else None,
                "generated_cover": str(generated),
                "generated_sha256": generated_hash,
                "installed_cover": str(installed) if installed else None,
                "installed_sha256": installed_hash,
                "pass": not row_issues,
                "issues": row_issues,
            }
        )
    return {"issues": issues, "rows": rows}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--profiles", required=True, type=Path)
    parser.add_argument("--policy", required=True, type=Path)
    parser.add_argument("--plan", type=Path)
    parser.add_argument("--account-id")
    parser.add_argument("--cover-manifest", type=Path)
    parser.add_argument("--business-root", type=Path)
    parser.add_argument("--pending-account-root", type=Path)
    parser.add_argument("--require-account-field", action="store_true")
    parser.add_argument("--require-generated", action="store_true")
    parser.add_argument("--require-installed", action="store_true")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--compact-summary", action="store_true")
    args = parser.parse_args()

    if bool(args.plan) == bool(args.cover_manifest):
        parser.error("provide exactly one of --plan or --cover-manifest")
    if args.cover_manifest and not args.account_id:
        parser.error("--account-id is required with --cover-manifest")

    profiles = read_json(args.profiles)
    policy = read_json(args.policy)
    if args.plan:
        audited = audit_plan(read_json(args.plan), profiles, policy)
        mode = "plan"
    else:
        audited = audit_manifest(
            args.cover_manifest,
            read_json(args.cover_manifest),
            args.account_id,
            profiles,
            policy,
            args.require_account_field,
            args.require_generated,
            args.business_root,
            args.pending_account_root,
            args.require_installed,
        )
        mode = "manifest"

    result = {
        "schema": "medical-ppt-cover-account-theme-audit-v1",
        "generated_at_utc": utc_now(),
        "mode": mode,
        "status": "PASS" if not audited["issues"] else "FAIL",
        "profile_id": profiles.get("profile_id"),
        "policy_id": policy.get("policy_id"),
        "item_count": len(audited["rows"]),
        "issue_count": len(audited["issues"]),
        "issues": audited["issues"],
        "rows": audited["rows"],
        "content_review": "SKIPPED_BY_USER; ORIGINAL_COPYRIGHT_CONFIRMED",
    }
    encoded = json.dumps(result, ensure_ascii=False, indent=2)
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(encoded, encoding="utf-8")
    stdout_result = result
    if args.compact_summary:
        stdout_result = {
            "status": result["status"],
            "mode": result["mode"],
            "items": result["item_count"],
            "issues": result["issue_count"],
            "issue_details": result["issues"][:50],
            "issues_truncated": max(0, result["issue_count"] - 50),
            "report": str(args.output) if args.output else None,
        }
    # ASCII-escaped stdout stays lossless when PowerShell captures native output
    # under a legacy Windows code page. The optional report file remains UTF-8.
    print(json.dumps(stdout_result, ensure_ascii=True))
    return 0 if result["status"] == "PASS" else 2


if __name__ == "__main__":
    sys.exit(main())
