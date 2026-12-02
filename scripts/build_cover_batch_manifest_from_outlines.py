#!/usr/bin/env python3
"""Create deterministic medical cover manifests from extracted PPT outlines."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from datetime import datetime, timezone
from difflib import SequenceMatcher
from pathlib import Path


PUNCT_RE = re.compile(r"[\s\-_—–·•，。！？；：、,.!?;:（）()【】\[\]《》<>“”‘’'\"/\\]+")
NUMBER_RE = re.compile(r"^(?:\d{1,3}|[一二三四五六七八九十百]+|[壹贰叁肆伍陆柒捌玖拾]+|0\d)$")
DATE_RE = re.compile(r"^(?:20\d{2}(?:[./年-]\d{1,2})?|\d{1,2}[./-]\d{1,2})")
GENERIC = {
    "目录", "contents", "content", "感谢观看", "谢谢观看", "感谢聆听", "欢迎指正",
    "谢谢聆听", "汇报人", "日期", "科室", "医院", "前言", "结束语", "参考文献", "文献",
    "学习目标", "课程目录", "汇报提纲",
}
GENERIC_NORM = {PUNCT_RE.sub("", x.casefold()) for x in GENERIC}
COMPOUND_HEADINGS = (
    "疾病基础认知", "相关知识", "病例介绍", "病情评估", "护理评估", "护理诊断及目标",
    "护理措施", "护理评价", "临床表现", "治疗策略与护理配合", "并发症预警与护理",
    "健康宣教", "护理质量评价与前沿进展", "参考文献及引用说明",
)
POLICY_FILENAME = "approved-cover-backgrounds.json"


def now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest().upper()


def norm(value: str) -> str:
    return PUNCT_RE.sub("", value.casefold().replace("pptx", "").replace("ppt", ""))


def compact(value: str) -> str:
    return re.sub(r"\s+", " ", value).strip()


def clean_project_title(value: str) -> str:
    """Remove storage/version decoration while keeping the clinical subject."""
    title = re.sub(r"(?i)(?:\s*(?:pptx?|课件))+$", "", compact(value)).strip()
    color_suffix = re.compile(
        r"(?:[（(]\s*[红蓝绿黄橙紫黑白](?:色)?\s*[）)]|[红蓝绿黄橙紫黑白]色|[红蓝绿黄橙紫黑白])$"
    )
    while color_suffix.search(title):
        title = color_suffix.sub("", title).strip()
    return title or compact(value)


def is_junk(value: str, *, point: bool = False) -> bool:
    text = compact(value)
    low = text.casefold()
    if not text or norm(text) in GENERIC_NORM or NUMBER_RE.fullmatch(text) or DATE_RE.match(text):
        return True
    if any(token in text for token in ("汇报人", "主讲人", "演讲人", "日期：", "科室：")):
        return True
    if point and ("目录" in text and "contents" in low):
        return True
    if re.fullmatch(r"[A-Za-z ]+", text) and len(text.split()) <= 4:
        return True
    if len(text) <= 1 or len(text) > (28 if point else 60):
        return True
    if point and len(text) > 22:
        return True
    return False


def choose_title(project_name: str, first_two_slides: list[dict]) -> tuple[str, list[dict]]:
    project_norm = norm(project_name)
    candidates = []
    for slide in first_two_slides:
        for order, raw in enumerate(slide.get("texts", [])):
            text = compact(str(raw))
            if is_junk(text):
                continue
            candidate_norm = norm(text)
            if not candidate_norm:
                continue
            ratio = SequenceMatcher(None, project_norm, candidate_norm).ratio()
            containment = 1.0 if candidate_norm in project_norm or project_norm in candidate_norm else 0.0
            length_bonus = 0.18 if 5 <= len(text) <= 34 else 0.0
            first_slide_bonus = 0.12 if int(slide.get("slide", 0)) == 1 else 0.0
            early_bonus = max(0, 0.06 - order * 0.01)
            generic_penalty = 0.35 if any(x in text for x in ("守护", "关怀", "欢迎", "汇报时间")) and ratio < 0.45 else 0
            score = ratio + 0.55 * containment + length_bonus + first_slide_bonus + early_bonus - generic_penalty
            candidates.append({"text": text, "score": round(score, 4), "slide": slide.get("slide"), "order": order})
    if not candidates:
        return project_name, []
    candidates.sort(key=lambda x: (-x["score"], x["slide"], x["order"]))
    title = re.sub(r"(?i)(?:\s*(?:ppt|课件))+$", "", candidates[0]["text"]).strip()
    if title.endswith("的"):
        suffix = next(
            (
                item["text"]
                for item in candidates[1:]
                if item["slide"] == candidates[0]["slide"]
                and re.search(r"(?:个案)?护理(?:报告|实践|查房)$", item["text"])
            ),
            "",
        )
        if suffix:
            title += suffix
    title = re.sub(r"\(\s+", "(", title)
    title = re.sub(r"\s+\)", ")", title)
    return title or candidates[0]["text"], candidates[:8]


def unique_texts(values):
    seen = set()
    result = []
    for value in values:
        value = compact(str(value))
        key = norm(value)
        if not key or key in seen:
            continue
        seen.add(key)
        result.append(value)
    return result


def heading_candidate(value: str) -> str:
    text = compact(value)
    if "：" in text:
        prefix = text.split("：", 1)[0].strip()
        if 2 <= len(prefix) <= 22:
            return prefix
    if ":" in text:
        prefix = text.split(":", 1)[0].strip()
        if 2 <= len(prefix) <= 22:
            return prefix
    for prefix in ("相关检查", "病例介绍", "护理评估", "护理诊断", "护理措施", "护理评价"):
        if text.startswith(prefix):
            return prefix
    return text


def expand_directory_text(value: str) -> list[str]:
    text = compact(value)
    matches = [(text.find(token), token) for token in COMPOUND_HEADINGS if token in text]
    matches = sorted((pos, token) for pos, token in matches if pos >= 0)
    if len(matches) >= 3:
        return [token for _, token in matches]
    text = re.sub(r"^(?:第?[一二三四五六七八九十百\d]+(?:部分|章|节)?[、.：:]?)", "", text).strip()
    if "——" in text:
        text = text.split("——", 1)[0].strip()
    if "：" in text and re.match(r"^(?:第一|第二|第三|第四|第五|第六|第七|第八|第九|第十|\d+)", value):
        text = text.split("：", 1)[1].split("——", 1)[0].strip()
    return [text]


def choose_points(slides: list[dict], display_title: str) -> tuple[list[str], str]:
    title_norm = norm(display_title)
    first_slide_norms = {norm(str(x)) for x in (slides[0].get("texts", []) if slides else [])}
    for slide in slides[:6]:
        texts = [compact(str(x)) for x in slide.get("texts", [])]
        if not any(norm(x) in {"目录", "contents", "content"} for x in texts):
            continue
        values = []
        for text in texts:
            if is_junk(text, point=True) or norm(text) == title_norm or norm(text) in first_slide_norms:
                continue
            if re.search(r"[。！？；]", text):
                continue
            values.extend(expand_directory_text(text))
        points = unique_texts(values)
        if len(points) >= 3:
            return points[:6], f"directory_slide_{slide.get('slide')}"

    headings = []
    for slide in slides[1:]:
        texts = [compact(str(x)) for x in slide.get("texts", [])]
        for text in texts[:5]:
            text = heading_candidate(text)
            if is_junk(text, point=True) or norm(text) == title_norm:
                continue
            if re.search(r"[。！？；]", text):
                continue
            cleaned = re.sub(r"^(?:0?\d+|[一二三四五六七八九十百壹贰叁肆伍陆柒捌玖拾]+)[、.：:]?", "", text).strip()
            if not is_junk(cleaned, point=True):
                headings.append(cleaned)
                break
    points = unique_texts(headings)
    if len(points) >= 3:
        return points[:6], "slide_headings"

    fallback = []
    for slide in slides[1:10]:
        for text in slide.get("texts", []):
            text = heading_candidate(str(text))
            if not is_junk(text, point=True) and not re.search(r"[。！？；]", text):
                fallback.append(text)
    points = unique_texts(fallback)
    if len(points) < 3:
        points = unique_texts(points + ["疾病相关知识", "护理评估", "护理措施", "健康指导"])
    return points[:6], "short_text_fallback"


def choose_background(title: str, background_root: Path, policy: dict) -> Path:
    low = title.casefold()
    for rule in policy["rules"]:
        if any(str(word).casefold() in low for word in rule["keywords"]):
            return background_root / rule["theme"]
    raise ValueError(
        f"No approved cover theme keyword matched title: {title!r}. "
        "Add an explicit reviewed routing rule before generating the cover."
    )


def validate_cover_background_root(background_root: Path) -> dict:
    """Reject collage/photo background folders before any cover is built.

    A valid cover root is the reviewed 13-theme motherboard set.  Requiring
    all named files prevents a directory of PhotoCraft scenery (for example
    bg_001.png) from being silently accepted as cover art.
    """
    if not background_root.is_dir():
        raise FileNotFoundError(f"Cover background root does not exist: {background_root}")
    policy_path = background_root / POLICY_FILENAME
    if not policy_path.is_file():
        raise RuntimeError(f"Missing approved cover policy: {policy_path}")
    policy = json.loads(policy_path.read_text(encoding="utf-8-sig"))
    themes = policy.get("themes", {})
    if len(themes) != 13:
        raise RuntimeError(f"Approved cover policy must declare exactly 13 themes; got {len(themes)}.")
    missing = [name for name in themes if not (background_root / name).is_file()]
    if missing:
        raise RuntimeError(
            "Invalid cover background root; expected the reviewed 13-theme set. "
            f"Missing {len(missing)} file(s): {', '.join(missing)}. "
            "PhotoCraft scenery folders are not valid cover roots."
        )
    mismatched = [
        name for name, expected in themes.items()
        if sha256(background_root / name) != str(expected).upper()
    ]
    if mismatched:
        raise RuntimeError(
            "Approved cover background hash mismatch: " + ", ".join(mismatched)
        )
    known = set(themes)
    unknown_rules = [rule.get("theme") for rule in policy.get("rules", []) if rule.get("theme") not in known]
    if policy.get("default_theme") not in known or unknown_rules:
        raise RuntimeError("Cover theme policy references an undeclared theme.")
    return policy


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--selection", required=True, type=Path)
    parser.add_argument("--outline", required=True, type=Path)
    parser.add_argument("--background-root", required=True, type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--account", required=True)
    args = parser.parse_args()

    policy = validate_cover_background_root(args.background_root)

    selection = json.loads(args.selection.read_text(encoding="utf-8-sig"))
    outlines = json.loads(args.outline.read_text(encoding="utf-8-sig"))
    by_path = {str(Path(row["path"]).resolve()).casefold(): row for row in outlines}
    # The renderer writes directly to --out-dir.  Keep cover_path aligned with
    # that contract so batch installation does not gain a phantom covers/covers
    # segment.
    covers_dir = args.out_dir
    covers_dir.mkdir(parents=True, exist_ok=True)
    items = []
    qa = []
    errors = []
    for project in selection["projects"]:
        if not project.get("cover_required"):
            continue
        key = str(Path(project["snapshot_path"]).resolve()).casefold()
        outline = by_path.get(key)
        if not outline:
            errors.append({"project_name": project["project_name"], "error": "outline_not_found"})
            continue
        slides = outline.get("slides", [])
        detected_title, title_candidates = choose_title(project["project_name"], slides[:2])
        project_title = clean_project_title(project["project_name"])
        pnorm, tnorm = norm(project_title), norm(detected_title)
        containment = pnorm in tnorm or tnorm in pnorm
        length_ratio = min(len(pnorm), len(tnorm)) / max(1, max(len(pnorm), len(tnorm)))
        # A very short subtitle can be contained in the project name while
        # still omitting the clinical subject (for example "—健康宣教").
        mismatch = not containment or length_ratio < 0.70 or "|" in detected_title
        title = project_title if mismatch else detected_title
        points, points_source = choose_points(slides, title)
        if len(points) < 3:
            errors.append({"project_name": project["project_name"], "error": "fewer_than_3_points", "points": points})
            continue
        background = choose_background(title + project["project_name"], args.background_root, policy)
        filename = project["project_name"] + ".png"
        items.append(
            {
                "project_name": project["project_name"],
                "display_title": title,
                "source_ppt": project["snapshot_path"],
                "background": str(background),
                "points": points,
                "filename": filename,
                "cover_path": str(covers_dir / filename),
                "business_state": "pending",
                "expected_collage_count": project["expected_collage_count"],
            }
        )
        qa.append(
            {
                "project_name": project["project_name"],
                "display_title": title,
                "ppt_title_detected": detected_title,
                "title_mismatch_warning": mismatch,
                "title_source": "project_name_fallback" if mismatch else "ppt_title",
                "title_candidates": title_candidates,
                "points_source": points_source,
                "points": points,
                "component_count": len(points),
                "background": str(background),
                "theme_file": background.name,
                "normalized_title_length_ratio": round(length_ratio, 4),
            }
        )
    manifest = {
        "task_id": selection["task_id"] + "-covers",
        "created_at_utc": now(),
        "account": args.account,
        "cover_background_policy": "reviewed_13_theme_set_only",
        "cover_background_policy_id": policy["policy_id"],
        "cover_background_policy_sha256": sha256(args.background_root / POLICY_FILENAME),
        "cover_background_root": str(args.background_root.resolve()),
        "first_two_without_cover": [p["project_name"] for p in selection["projects"][:2]],
        "project_count": len(items),
        "items": items,
    }
    qa_doc = {
        "generated_at_utc": now(),
        "status": "READY" if not errors and len(items) == 18 else "REVIEW",
        "cover_background_policy": "reviewed_13_theme_set_only",
        "cover_background_policy_id": policy["policy_id"],
        "cover_background_policy_sha256": sha256(args.background_root / POLICY_FILENAME),
        "cover_background_root": str(args.background_root.resolve()),
        "cover_theme_file_count": len(policy["themes"]),
        "item_count": len(items),
        "component_distribution": {str(i): sum(1 for row in qa if row["component_count"] == i) for i in range(3, 7)},
        "title_mismatch_warnings": sum(1 for row in qa if row["title_mismatch_warning"]),
        "errors": errors,
        "projects": qa,
    }
    manifest_path = args.out_dir / "cover-batch-manifest.json"
    qa_path = args.out_dir / "cover-manifest-derivation-qa.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    qa_path.write_text(json.dumps(qa_doc, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({"status": qa_doc["status"], "items": len(items), "warnings": qa_doc["title_mismatch_warnings"], "manifest": str(manifest_path), "qa": str(qa_path)}, ensure_ascii=False))
    return 0 if qa_doc["status"] == "READY" else 2


if __name__ == "__main__":
    sys.exit(main())
