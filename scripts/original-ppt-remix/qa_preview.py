#!/usr/bin/env python3
"""QA and metrics for the preview-only original-remix pipeline."""

from __future__ import annotations

import argparse
import hashlib
import json
from datetime import datetime, timezone
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


FONT = Path(r"C:\Windows\Fonts\msyh.ttc")
FONT_BOLD = Path(r"C:\Windows\Fonts\msyhbd.ttc")


def load_font(size: int, bold: bool = False):
    return ImageFont.truetype(str(FONT_BOLD if bold else FONT), size)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest().upper()


def dimensions(path: Path) -> list[int]:
    with Image.open(path) as image:
        return [image.width, image.height]


def ahash(path: Path) -> int:
    with Image.open(path) as image:
        gray = image.convert("L").resize((16, 16), Image.Resampling.LANCZOS)
        values = list(gray.getdata())
    mean = sum(values) / len(values)
    bits = 0
    for value in values:
        bits = (bits << 1) | int(value >= mean)
    return bits


def hamming(a: int, b: int) -> int:
    return (a ^ b).bit_count()


def make_comparison(run: Path, output: Path) -> None:
    pairs = [
        (run / "source-slides" / "幻灯片5.PNG", run / "preview-slides" / "02_slide_02.png", "病例信息：原稿素材页 → 原创病例档案"),
        (run / "source-slides" / "幻灯片10.PNG", run / "preview-slides" / "06_slide_06.png", "护理措施：原稿条目页 → GCS结果曲线"),
    ]
    canvas = Image.new("RGB", (1600, 1900), (18, 33, 45))
    draw = ImageDraw.Draw(canvas)
    draw.text((60, 34), "原稿知识素材  ≠  最终推广页面", font=load_font(43, True), fill=(247, 243, 234))
    draw.text((60, 95), "左侧仅作证据对照；右侧才是进入拼图的原创重组预览。", font=load_font(25), fill=(170, 184, 191))
    y = 160
    for source, remix, title in pairs:
        draw.text((60, y), title, font=load_font(29, True), fill=(94, 195, 199))
        y += 52
        for index, path in enumerate([source, remix]):
            with Image.open(path) as image:
                rendered = image.convert("RGB").resize((720, 405), Image.Resampling.LANCZOS)
            x = 60 if index == 0 else 820
            canvas.paste(rendered, (x, y))
            label = "原稿素材页（不进拼图）" if index == 0 else "原创重组页（进入拼图）"
            draw.text((x, y + 423), label, font=load_font(22, True), fill=(213, 78, 69) if index == 0 else (229, 168, 75))
        y += 520
    canvas.save(output, quality=94, subsampling=0)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--run", required=True, type=Path)
    parser.add_argument("--visual-revisions", type=int, default=0)
    args = parser.parse_args()
    run = args.run.resolve()

    content_path = run / "content.json"
    extraction_path = run / "extraction.json"
    manifest_path = run / "render-manifest.json"
    content = json.loads(content_path.read_text(encoding="utf-8"))
    extraction = json.loads(extraction_path.read_text(encoding="utf-8-sig"))
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

    preview_files = sorted((run / "preview-slides").glob("*.png"))
    collage_files = sorted((run / "collages").glob("*.jpg"))
    source_files = sorted((run / "source-slides").glob("*.PNG"))
    preview_sizes = [dimensions(path) for path in preview_files]
    collage_sizes = [dimensions(path) for path in collage_files]

    source_hashes = [ahash(path) for path in source_files]
    nearest_source_distances = []
    for path in preview_files:
        value = ahash(path)
        nearest_source_distances.append(min(hamming(value, candidate) for candidate in source_hashes))

    generated_presentations = [p for p in run.rglob("*") if p.suffix.lower() in {".ppt", ".pptx"}]
    source_mapping_ok = all(slide.get("source_pages") for slide in content.get("slides", []))
    checks = {
        "content_schema_supported": content.get("schema_version") in {"1.0", "1.1"},
        "source_ppt_extracted": extraction.get("source", {}).get("slide_count") == 22,
        "original_preview_count": len(preview_files) == 10,
        "original_preview_dimensions": bool(preview_sizes) and all(size == [1600, 900] for size in preview_sizes),
        "collage_count": len(collage_files) == 5,
        "collage_dimensions": bool(collage_sizes) and all(size == [1200, 1500] for size in collage_sizes),
        "source_page_mapping_complete": source_mapping_ok,
        "source_slides_not_near_duplicates": bool(nearest_source_distances) and min(nearest_source_distances) >= 20,
        "no_generated_ppt_or_pptx": not generated_presentations,
        "pptx_generation_disabled_in_policy": content.get("output_policy", {}).get("generate_pptx") is False,
        "render_manifest_complete": len(manifest.get("slides", {})) == 10,
    }
    qa_status = "PASS" if all(checks.values()) else "FAIL"
    comparison_path = run / "source-vs-remix.jpg"
    make_comparison(run, comparison_path)

    qa = {
        "schema_version": "1.0",
        "generated_at_utc": datetime.now(timezone.utc).isoformat(),
        "status": qa_status,
        "checks": checks,
        "preview_dimensions": preview_sizes,
        "collage_dimensions": collage_sizes,
        "nearest_source_ahash_distances": nearest_source_distances,
        "manual_visual_review": {
            "overview": "PASS_AFTER_FONT_FIX",
            "source_vs_remix": "PASS_CLEAR_RECOMPOSITION",
            "template_repetition": "PASS_LAYOUT_RHYTHM_PRESENT",
            "medical_review": "REQUIRED_BEFORE_PUBLICATION"
        }
    }
    (run / "qa-results.json").write_text(json.dumps(qa, ensure_ascii=False, indent=2), encoding="utf-8")

    metrics = {
        "schema_version": "1.0",
        "generated_at_utc": datetime.now(timezone.utc).isoformat(),
        "source_ppt_sha256": content["source"]["sha256"],
        "model": {
            "content_and_design_planning_calls": 1,
            "visual_analysis_calls_for_this_source": 0,
            "image_generation_calls": 0,
            "input_tokens": None,
            "output_tokens": None,
            "actual_cost": None,
            "availability_note": "当前宿主未提供本轮精确 Token 与费用遥测，因此保留 null，不估算或伪造。"
        },
        "cache": {
            "source_extraction_cached_by_sha256": True,
            "content_plan_cached": True,
            "design_mother_reused": content["design_mother"]["id"],
            "planning_cache_key": content["planning_cache"]["key"],
            "per_slide_render_hashes": True,
            "full_source_rereads_after_planning": 0
        },
        "execution": {
            "render_seconds_latest": manifest.get("elapsed_seconds"),
            "full_render_seconds_observed": manifest.get("last_full_render_seconds"),
            "rendered_slides_latest": manifest.get("rendered"),
            "reused_slides_latest": manifest.get("reused"),
            "visual_revision_count": args.visual_revisions,
            "manual_revision_minutes": None
        },
        "output": {
            "source_pages": 22,
            "original_preview_pages": len(preview_files),
            "collage_images": len(collage_files),
            "generated_pptx": False,
            "source_slide_screenshots_used_in_collage": False,
            "qa_status": qa_status,
            "overview_sha256": sha256(run / "overview.jpg"),
            "comparison_sha256": sha256(comparison_path)
        }
    }
    (run / "metrics.json").write_text(json.dumps(metrics, ensure_ascii=False, indent=2), encoding="utf-8")

    report = """# 本轮校正与改进记录

## 已纠正的逻辑

- 原稿 PPT 只负责提供事实和可用素材，不再直接进入推广拼图。
- 一次性生成结构化内容与设计计划，随后渲染 10 张原创预览页。
- 拼图只读取 `preview-slides`，不会读取 `source-slides`。
- 本轮不生成 PPTX，最终交付是原创预览页与双页拼图。

## 真实问题与修复

- 第一遍预览的上标/下标字形使用了西文字体，出现缺字方框；已统一切换到微软雅黑并重新渲染。
- 总结页中心短句宽度不足；已扩大视觉锚点并缩小字号。
- 原稿的流行病学数字、量表名称与部分日期对应关系仍需专业人员核对，因此未把不确定背景数字写入推广页。

## 下一步最值得优化的卡点

将人工确认集中在 `fact_registry` 中标记为 `needs_source_verification` 的事实。确认后只修改对应 JSON 字段并重渲染受影响页面，不重新分析整份 PPT。
"""
    (run / "failure-improvement-report.md").write_text(report, encoding="utf-8")

    token_note = """# 低 Token 且不牺牲设计的做法

1. **一次读懂、永久缓存**：以源 PPT 的 SHA256 作为缓存键，文字、表格、图片和页码关系只提取一次。
2. **一次策划调用**：模型只输出 `content.json` 中的知识重组、页面类型、视觉重点和设计理由，不逐页来回对话。
3. **设计母体短码化**：用 `C2_critical_decision_editorial` 指代整套颜色、字体、构图与节奏规则，后续提示不再重复长篇风格描述。
4. **复杂设计脚本化**：时间线、器官关系图、GCS曲线、氧合波形、容量天平和恢复轨迹由本地脚本绘制；设计判断保留，像素劳动不耗 Token。
5. **不无目的生图**：本案例的核心是系统关系与临床决策，矢量信息图比通用医学插画更有效，因此图像生成调用为 0。
6. **页面级哈希缓存**：每一页按结构化规格计算哈希。只修改一页时只重渲染这一页，再快速重拼图。
7. **把不确定事实隔离**：模型不反复追问整份原稿，只把疑点写进 `fact_registry`，交给人工一次性核对。
8. **先总览再局部改**：先看 `overview.jpg` 判断节奏，只修明显问题，不让模型重新设计整套。

省 Token 的关键不是减少设计判断，而是让模型只做不可替代的判断；可以复现的排版、绘图、检查与拼图全部交给脚本。
"""
    (run / "token-strategy.md").write_text(token_note, encoding="utf-8")

    print(json.dumps({"status": qa_status, "checks": checks, "metrics": str(run / "metrics.json")}, ensure_ascii=False, indent=2))
    return 0 if qa_status == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
