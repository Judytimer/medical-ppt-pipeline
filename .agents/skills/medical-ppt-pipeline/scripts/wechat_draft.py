#!/usr/bin/env python3
"""Prepare or save one WeChat draft per verified PPT collage folder.

The default mode is offline planning. Live mode is deliberately gated by an
explicit flag and confirmation phrase. It creates drafts only; no publication
endpoint is implemented.
"""

from __future__ import annotations

import argparse
import hashlib
import html
import json
import os
import re
import sys
import unicodedata
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import requests


API_BASE = "https://api.weixin.qq.com/cgi-bin"
CONFIRM_PHRASE = "UPLOAD_TO_WECHAT_DRAFTS"
IMAGE_SUFFIXES = {".jpg", ".jpeg", ".png"}
MAX_BODY_IMAGE_BYTES = 1024 * 1024
COPYRIGHT_CATALOG_PATH = (
    Path(__file__).resolve().parent.parent
    / "assets"
    / "copyright-exclusions"
    / "workbuddy-infringing-titles-20261130-v1.json"
)


class DraftError(RuntimeError):
    """Known validation or API failure."""


class SubmissionUnknown(DraftError):
    """The draft request may have reached WeChat; never retry automatically."""


def now_iso() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_json(path: Path) -> Any:
    with path.open("r", encoding="utf-8") as stream:
        return json.load(stream)


def write_json(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".tmp")
    with temporary.open("w", encoding="utf-8", newline="\n") as stream:
        json.dump(data, stream, ensure_ascii=False, indent=2)
        stream.write("\n")
    temporary.replace(path)


def require_technical_ready(run_dir: Path) -> dict[str, Any]:
    qa_path = run_dir / "qa-results.json"
    if not qa_path.is_file():
        raise DraftError(f"Missing technical QA file: {qa_path}")
    qa = load_json(qa_path)
    if qa.get("status") != "TECHNICAL_READY":
        raise DraftError("qa-results.json is not TECHNICAL_READY")
    return qa


def manifest_metadata(run_dir: Path) -> tuple[dict[str, str], list[str]]:
    manifest_path = run_dir / "manifest.json"
    if not manifest_path.is_file():
        return {}, []
    rows = load_json(manifest_path)
    titles: dict[str, str] = {}
    ordered_folders: list[str] = []
    if not isinstance(rows, list):
        return titles, ordered_folders
    for row in sorted(rows, key=lambda value: value.get("order", 10**9)):
        output = row.get("output_directory")
        name = row.get("name")
        if output and name:
            folder_name = Path(output).name
            titles[folder_name] = Path(name).stem
            ordered_folders.append(folder_name)
    return titles, ordered_folders


def fallback_title(folder_name: str) -> str:
    value = re.sub(r"^\d{3}-", "", folder_name)
    return re.sub(r"_\d+页$", "", value).strip() or folder_name


def copyright_title_key(value: str, *, variant: bool) -> str:
    leaf = Path(value.strip()).name
    if Path(leaf).suffix.lower() in {".ppt", ".pptx"}:
        leaf = Path(leaf).stem
    normalized = unicodedata.normalize("NFKC", leaf).lower().strip()
    if variant:
        normalized = re.sub(r"[\(\[（【]\s*\d+\s*页\s*[\)\]）】]", "", normalized)
        normalized = re.sub(r"\s*[\(\[（【]\s*\d+\s*[\)\]）】]\s*$", "", normalized)
        normalized = re.sub(r"\s*[-_－—]*\s*(?:副本|copy)\s*\d*\s*$", "", normalized, flags=re.I)
        normalized = re.sub(r"\s*ppt\s*\d*\s*$", "", normalized, flags=re.I)
        normalized = re.sub(r"(?<=[^\W\d_])\d{1,3}\s*$", "", normalized)
    return "".join(char for char in normalized if unicodedata.category(char)[0] not in {"P", "Z", "S"})


def load_copyright_catalog() -> dict[str, Any]:
    if not COPYRIGHT_CATALOG_PATH.is_file():
        raise DraftError(f"Copyright exclusion catalog is missing: {COPYRIGHT_CATALOG_PATH}")
    catalog = load_json(COPYRIGHT_CATALOG_PATH)
    titles = catalog.get("titles")
    if (
        catalog.get("schema") != "medical-ppt-copyright-exclusion-catalog-v1"
        or not isinstance(titles, list)
        or len(titles) != catalog.get("title_count")
    ):
        raise DraftError(f"Copyright exclusion catalog is invalid: {COPYRIGHT_CATALOG_PATH}")
    return catalog


def copyright_match(value: str, catalog: dict[str, Any]) -> list[str]:
    strict = copyright_title_key(value, variant=False)
    variant = copyright_title_key(value, variant=True)
    strict_matches = [title for title in catalog["titles"] if copyright_title_key(title, variant=False) == strict]
    if strict_matches:
        return strict_matches
    return [title for title in catalog["titles"] if copyright_title_key(title, variant=True) == variant]


def sorted_images(folder: Path) -> list[Path]:
    images = sorted(
        (path for path in folder.iterdir() if path.is_file() and path.suffix.lower() in IMAGE_SUFFIXES),
        key=lambda path: path.name,
    )
    if not images:
        raise DraftError(f"No images found in {folder}")

    sequence: list[int] = []
    for path in images:
        match = re.fullmatch(r"拼图_(\d{3})\.(?:jpg|jpeg|png)", path.name, re.IGNORECASE)
        if not match:
            raise DraftError(f"Unexpected collage filename: {path.name}")
        sequence.append(int(match.group(1)))
        size = path.stat().st_size
        if size <= 0:
            raise DraftError(f"Empty image: {path}")
        if size > MAX_BODY_IMAGE_BYTES:
            raise DraftError(
                f"Body image exceeds conservative 1 MiB upload limit: {path.name} ({size} bytes)"
            )

    expected = list(range(1, len(images) + 1))
    if sequence != expected:
        raise DraftError(f"Non-contiguous image sequence in {folder}: {sequence}")
    return images


def build_plan(run_dir: Path, account_alias: str) -> dict[str, Any]:
    qa = require_technical_ready(run_dir)
    copyright_catalog = load_copyright_catalog()
    output_dir = run_dir / "outputs-final"
    if not output_dir.is_dir():
        raise DraftError(f"Missing outputs-final directory: {output_dir}")

    titles, preferred_order = manifest_metadata(run_dir)
    folder_map = {path.name: path for path in output_dir.iterdir() if path.is_dir()}
    folders = [folder_map.pop(name) for name in preferred_order if name in folder_map]
    folders.extend(sorted(folder_map.values(), key=lambda path: path.name))
    if not folders:
        raise DraftError("No PPT output folders found")

    articles: list[dict[str, Any]] = []
    for folder in folders:
        images = sorted_images(folder)
        title = titles.get(folder.name, fallback_title(folder.name))
        matches = copyright_match(title, copyright_catalog)
        if matches:
            raise DraftError(
                "COPYRIGHT_EXCLUDED: "
                f"{title!r} matches {' / '.join(matches)}; "
                f"catalog={copyright_catalog.get('catalog_id')}; "
                f"source={copyright_catalog.get('source_url')}"
            )
        articles.append(
            {
                "source_folder": folder.name,
                "title": title,
                "image_count": len(images),
                "images": [
                    {
                        "name": image.name,
                        "path": str(image.resolve()),
                        "bytes": image.stat().st_size,
                        "sha256": sha256_file(image),
                    }
                    for image in images
                ],
            }
        )

    actual = sum(article["image_count"] for article in articles)
    qa_actual = qa.get("actual_images")
    if qa_actual is not None and actual != qa_actual:
        raise DraftError(f"Plan image count {actual} does not match QA count {qa_actual}")

    return {
        "schema_version": 1,
        "mode": "DRY_RUN",
        "created_at": now_iso(),
        "account_alias": account_alias,
        "run_dir": str(run_dir.resolve()),
        "qa_status": qa.get("status"),
        "article_count": len(articles),
        "image_count": actual,
        "articles": articles,
        "live_requirements": {
            "confirmation_phrase": CONFIRM_PHRASE,
            "credentials": "Environment variables only; never written to plan or results",
            "effect": "Uploads local images to WeChat and creates private drafts; never publishes",
        },
    }


def response_json(response: requests.Response, operation: str) -> dict[str, Any]:
    if response.status_code < 200 or response.status_code >= 300:
        raise DraftError(f"{operation} failed with HTTP {response.status_code}")
    try:
        data = response.json()
    except ValueError as exc:
        raise DraftError(f"{operation} returned non-JSON data") from exc
    if data.get("errcode") not in (None, 0):
        raise DraftError(
            f"{operation} failed: errcode={data.get('errcode')} errmsg={data.get('errmsg', '')}"
        )
    return data


class WeChatDraftClient:
    def __init__(self, app_id: str, app_secret: str, timeout: int = 30):
        self.app_id = app_id
        self.app_secret = app_secret
        self.timeout = timeout
        self.session = requests.Session()
        self._token: str | None = None

    def token(self) -> str:
        if self._token:
            return self._token
        try:
            response = self.session.get(
                f"{API_BASE}/token",
                params={
                    "grant_type": "client_credential",
                    "appid": self.app_id,
                    "secret": self.app_secret,
                },
                timeout=self.timeout,
            )
        except requests.RequestException as exc:
            # Do not stringify the exception: its URL can contain app_secret.
            raise DraftError("access_token request failed before a usable response") from exc
        data = response_json(response, "get access_token")
        token = data.get("access_token")
        if not token:
            raise DraftError("access_token response did not contain access_token")
        self._token = token
        return token

    def upload_body_image(self, path: Path) -> str:
        try:
            with path.open("rb") as stream:
                response = self.session.post(
                    f"{API_BASE}/media/uploadimg",
                    params={"access_token": self.token()},
                    files={"media": (path.name, stream, "image/jpeg" if path.suffix.lower() != ".png" else "image/png")},
                    timeout=self.timeout,
                )
        except requests.RequestException as exc:
            raise DraftError(f"body image upload failed: {path.name}") from exc
        data = response_json(response, f"upload body image {path.name}")
        url = data.get("url")
        if not url:
            raise DraftError(f"body image upload returned no URL: {path.name}")
        return url

    def upload_cover(self, path: Path) -> str:
        try:
            with path.open("rb") as stream:
                response = self.session.post(
                    f"{API_BASE}/material/add_material",
                    params={"access_token": self.token(), "type": "thumb"},
                    files={"media": (path.name, stream, "image/jpeg" if path.suffix.lower() != ".png" else "image/png")},
                    timeout=self.timeout,
                )
        except requests.RequestException as exc:
            raise DraftError(f"cover upload failed: {path.name}") from exc
        data = response_json(response, f"upload cover {path.name}")
        media_id = data.get("media_id")
        if not media_id:
            raise DraftError(f"cover upload returned no media_id: {path.name}")
        return media_id

    def add_draft(self, article: dict[str, Any]) -> str:
        try:
            response = self.session.post(
                f"{API_BASE}/draft/add",
                params={"access_token": self.token()},
                json={"articles": [article]},
                timeout=self.timeout,
            )
        except requests.RequestException as exc:
            raise SubmissionUnknown(
                "draft/add outcome is unknown; do not retry until the draft box is checked"
            ) from exc
        data = response_json(response, "add draft")
        media_id = data.get("media_id")
        if not media_id:
            raise DraftError("add draft returned no media_id")
        return media_id

    def get_draft(self, media_id: str) -> dict[str, Any]:
        try:
            response = self.session.post(
                f"{API_BASE}/draft/get",
                params={"access_token": self.token()},
                json={"media_id": media_id},
                timeout=self.timeout,
            )
        except requests.RequestException as exc:
            raise DraftError("draft/get failed") from exc
        return response_json(response, "get draft")


def article_html(title: str, image_urls: list[str]) -> str:
    image_blocks = "\n".join(
        f'<p style="margin:0;padding:0;"><img src="{html.escape(url, quote=True)}" '
        'style="display:block;width:100%;height:auto;margin:0;padding:0;" /></p>'
        for url in image_urls
    )
    return f'<section data-source="ppt-collage" data-title="{html.escape(title, quote=True)}">\n{image_blocks}\n</section>'


def verify_draft(data: dict[str, Any], expected_title: str, expected_images: int) -> dict[str, Any]:
    items = data.get("news_item")
    if not isinstance(items, list) or not items:
        return {"verified": False, "reason": "draft/get returned no news_item"}
    item = items[0]
    content = item.get("content") or ""
    actual_images = len(re.findall(r"<img\b", content, flags=re.IGNORECASE))
    actual_title = item.get("title") or ""
    return {
        "verified": actual_title == expected_title and actual_images == expected_images,
        "expected_title": expected_title,
        "actual_title": actual_title,
        "expected_images": expected_images,
        "actual_images": actual_images,
    }


def execute_plan(
    plan: dict[str, Any],
    result_path: Path,
    app_id: str,
    app_secret: str,
    author: str,
    shared_cover_media_id: str | None,
) -> dict[str, Any]:
    client = WeChatDraftClient(app_id, app_secret)
    result: dict[str, Any] = {
        "schema_version": 1,
        "mode": "EXECUTE",
        "started_at": now_iso(),
        "account_alias": plan["account_alias"],
        "status": "IN_PROGRESS",
        "articles": [],
        "secrets_written": False,
        "publish_endpoint_called": False,
    }
    write_json(result_path, result)

    for article_plan in plan["articles"]:
        item: dict[str, Any] = {
            "source_folder": article_plan["source_folder"],
            "title": article_plan["title"],
            "expected_images": article_plan["image_count"],
            "status": "IN_PROGRESS",
            "started_at": now_iso(),
        }
        result["articles"].append(item)
        write_json(result_path, result)
        try:
            image_paths = [Path(row["path"]) for row in article_plan["images"]]
            uploaded_urls = [client.upload_body_image(path) for path in image_paths]
            cover_media_id = shared_cover_media_id or client.upload_cover(image_paths[0])
            content = article_html(article_plan["title"], uploaded_urls)
            payload = {
                "title": article_plan["title"],
                "author": author,
                "digest": "",
                "content": content,
                "content_source_url": "",
                "thumb_media_id": cover_media_id,
                "need_open_comment": 0,
                "only_fans_can_comment": 0,
            }
            media_id = client.add_draft(payload)
            verification = verify_draft(
                client.get_draft(media_id), article_plan["title"], article_plan["image_count"]
            )
            item.update(
                {
                    "status": "DRAFT_SAVED" if verification["verified"] else "DRAFT_VERIFY_FAILED",
                    "draft_media_id": media_id,
                    "uploaded_body_images": len(uploaded_urls),
                    "cover_source": "shared_media_id" if shared_cover_media_id else "first_collage_image",
                    "verification": verification,
                    "finished_at": now_iso(),
                }
            )
            if not verification["verified"]:
                result["status"] = "PARTIAL"
                write_json(result_path, result)
                break
        except SubmissionUnknown as exc:
            item.update({"status": "DRAFT_SAVE_UNKNOWN", "error": str(exc), "finished_at": now_iso()})
            result["status"] = "DRAFT_SAVE_UNKNOWN"
            write_json(result_path, result)
            break
        except DraftError as exc:
            item.update({"status": "FAILED", "error": str(exc), "finished_at": now_iso()})
            result["status"] = "PARTIAL" if len(result["articles"]) > 1 else "FAILED"
            write_json(result_path, result)
            break
        write_json(result_path, result)

    statuses = [row["status"] for row in result["articles"]]
    if len(statuses) == plan["article_count"] and all(status == "DRAFT_SAVED" for status in statuses):
        result["status"] = "DRAFT_SAVED"
    elif result["status"] == "IN_PROGRESS":
        result["status"] = "PARTIAL"
    result["finished_at"] = now_iso()
    write_json(result_path, result)
    return result


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Plan or create one WeChat draft per TECHNICAL_READY PPT collage folder"
    )
    parser.add_argument("--run-dir", required=True, type=Path)
    parser.add_argument("--account-alias", default="default")
    parser.add_argument("--plan-output", type=Path)
    parser.add_argument("--execute", action="store_true", help="Perform uploads and create drafts")
    parser.add_argument("--confirm", help=f"Live mode requires exact phrase: {CONFIRM_PHRASE}")
    parser.add_argument("--app-id-env", default="WECHAT_APP_ID")
    parser.add_argument("--app-secret-env", default="WECHAT_APP_SECRET")
    parser.add_argument("--author", default="")
    parser.add_argument("--cover-media-id", help="Reuse an existing cover media_id for every draft")
    parser.add_argument("--result-output", type=Path)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    run_dir = args.run_dir.resolve()
    plan_path = (args.plan_output or (run_dir / "draft-plan.json")).resolve()
    result_path = (args.result_output or (run_dir / "draft-results.json")).resolve()
    try:
        plan = build_plan(run_dir, args.account_alias)
        write_json(plan_path, plan)
        print(json.dumps({"status": "DRAFT_PLAN_READY", "plan": str(plan_path), "articles": plan["article_count"], "images": plan["image_count"]}, ensure_ascii=False))
        if not args.execute:
            return 0

        if args.confirm != CONFIRM_PHRASE:
            raise DraftError(f"Live mode requires --confirm {CONFIRM_PHRASE}")
        app_id = os.environ.get(args.app_id_env)
        app_secret = os.environ.get(args.app_secret_env)
        if not app_id or not app_secret:
            raise DraftError(
                f"Missing credentials in environment variables {args.app_id_env} and/or {args.app_secret_env}"
            )
        result = execute_plan(
            plan,
            result_path,
            app_id,
            app_secret,
            args.author,
            args.cover_media_id,
        )
        print(json.dumps({"status": result["status"], "result": str(result_path)}, ensure_ascii=False))
        return 0 if result["status"] == "DRAFT_SAVED" else 2
    except DraftError as exc:
        print(json.dumps({"status": "ERROR", "message": str(exc)}, ensure_ascii=False), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
