from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import zipfile
from datetime import datetime, timezone
from pathlib import Path

from PIL import Image


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest().upper()


def image_size(path: Path) -> list[int]:
    with Image.open(path) as image:
        return [image.width, image.height]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--run", required=True, type=Path)
    parser.add_argument("--script-seconds", required=True, type=float)
    parser.add_argument("--retries", required=True, type=int)
    args = parser.parse_args()

    run = args.run.resolve()
    deliverables = run / "deliverables"
    pptx = deliverables / "静脉炎的识别与护理_原创重组_v1.pptx"
    content_path = run / "content.json"
    extraction_path = run / "extraction.json"
    validation_path = run / ".build" / "静脉炎的识别与护理_原创重组_v1.pptx.validation.json"
    article_dir = deliverables / "article"
    collage_a = article_dir / "collages" / "A_long-scroll.png"
    collage_d = article_dir / "collages" / "D_nine-grid-index.png"
    html_path = article_dir / "article-preview.html"
    slides_dir = deliverables / "powerpoint-render"
    provenance_path = article_dir / "collages" / "provenance-manifest.json"

    required = [pptx, content_path, extraction_path, validation_path, collage_a, collage_d, html_path, provenance_path]
    missing = [str(path) for path in required if not path.exists()]
    content = json.loads(content_path.read_text(encoding="utf-8-sig"))
    extraction = json.loads(extraction_path.read_text(encoding="utf-8-sig"))
    validation = json.loads(validation_path.read_text(encoding="utf-8-sig"))
    provenance = json.loads(provenance_path.read_text(encoding="utf-8-sig"))

    slide_files = sorted(slides_dir.glob("*.PNG"))
    slide_sizes = [image_size(path) for path in slide_files]
    html_text = html_path.read_text(encoding="utf-8")
    html_assets_ok = all((article_dir / rel).exists() for rel in ["collages/A_long-scroll.png", "collages/D_nine-grid-index.png"])

    with zipfile.ZipFile(pptx) as archive:
        package_slides = [name for name in archive.namelist() if name.startswith("ppt/slides/slide") and name.endswith(".xml")]
        package_tables = 0
        for name in package_slides:
            package_tables += archive.read(name).count(b"<a:tbl>")

    checks = {
        "required_files_present": not missing,
        "content_schema_version": content.get("schema_version") == "1.0",
        "content_slide_count": len(content.get("slides", [])) == 9,
        "source_slide_count": extraction.get("source", {}).get("slide_count") == 8,
        "pptx_package_slide_count": len(package_slides) == 9,
        "pptx_native_table_count": package_tables == 5,
        "powerpoint_render_count": len(slide_files) == 9,
        "powerpoint_render_dimensions": bool(slide_sizes) and all(size == [1600, 900] for size in slide_sizes),
        "mode_a_dimensions": image_size(collage_a) == [1200, 4833],
        "mode_d_dimensions": image_size(collage_d) == [1200, 1600],
        "html_asset_references": html_assets_ok and "collages/A_long-scroll.png" in html_text and "collages/D_nine-grid-index.png" in html_text,
        "title_candidate_count": len(content.get("title_candidates", [])) == 3,
        "provenance_tags_verified": provenance.get("count") == 2 and all(item.get("found") for item in provenance.get("items", [])),
        "layout_validator_passed": validation.get("presentationLayout", {}).get("finding_count") == 0,
        "first_party_import_passed": validation.get("firstPartyImport", {}).get("passed") is True,
    }
    qa_status = "PASS" if all(checks.values()) else "FAIL"
    qa = {
        "schema_version": "1.0",
        "status": qa_status,
        "generated_at_utc": datetime.now(timezone.utc).isoformat(),
        "checks": checks,
        "missing": missing,
        "slide_sizes": slide_sizes,
        "manual_visual_review": {
            "artifact_tool_previews": "PASS_9_OF_9",
            "powerpoint_spot_check": "PASS_SLIDES_1_5_9",
            "collage_a": "PASS",
            "collage_d": "PASS"
        },
        "medical_review": {
            "status": "REQUIRED_BEFORE_USE",
            "items": [
                "原稿分级未注明标准版次或参考文献",
                "冷热敷在原稿第1页与第7页存在冲突，且缺少参数与禁忌证"
            ]
        }
    }
    (deliverables / "qa-results.json").write_text(json.dumps(qa, ensure_ascii=False, indent=2), encoding="utf-8")

    metrics = {
        "schema_version": "1.0",
        "generated_at_utc": datetime.now(timezone.utc).isoformat(),
        "source_ppt_sha256": content["source"]["sha256"],
        "model": {
            "ai_calls": 1,
            "input_tokens": None,
            "output_tokens": None,
            "actual_cost": None,
            "currency": None,
            "availability_note": "The host did not expose per-turn token or price telemetry; values were left null instead of estimated."
        },
        "execution": {
            "script_wall_time_seconds_observed": args.script_seconds,
            "failure_retry_count": args.retries,
            "manual_revision_minutes": None,
            "manual_revision_status": "NOT_ENTERED",
            "cache": {
                "extraction_cached": True,
                "content_plan_cached": True,
                "planning_cache_key": content["planning"]["planning_cache_key"],
                "gif_ttl_days": 15,
                "gif_status": "NOT_CONFIGURED"
            }
        },
        "output": {
            "final_ppt_pages": 9,
            "source_ppt_pages": 8,
            "native_table_count": package_tables,
            "editable_text_and_tables": True,
            "full_slide_screenshots_used_as_ppt_pages": False,
            "powerpoint_open_and_export": True,
            "powerpoint_rendered_pages": len(slide_files),
            "overflow_findings": validation.get("presentationLayout", {}).get("finding_count"),
            "missing_pages": 9 - len(slide_files),
            "qa_status": qa_status,
            "pptx_sha256": sha256(pptx),
            "pptx_bytes": pptx.stat().st_size
        }
    }
    (deliverables / "metrics.json").write_text(json.dumps(metrics, ensure_ascii=False, indent=2), encoding="utf-8")
    shutil.copy2(content_path, deliverables / "content.json")

    report = """# 首轮失败与改进报告

## 真实失败与限制

- 源内容抽取首次调用使用了错误参数名，随后改为现有脚本的 `InputPath/OutputJson` 参数并成功生成缓存。
- PPTX 第一次最终检查发现原生表格继承 Arial，已改为整份演示文稿主题字体“微软雅黑”。
- 第二次最终检查缺少运行时模块环境变量，补齐后通过首方导入。前两次失败均未伪装为成功，重试次数计入 `metrics.json`。
- 仓库没有 A/D 文章工艺、公众号文章 HTML 或账号品牌 GIF 配置。MVP 新增了轻量 A/D 适配层；GIF 仅保留 15 天 TTL 接口，没有伪造品牌素材。
- 医学内容仍有两个实质性待确认项：原稿分级标准版次缺失，冷热敷表述内部冲突。课件、HTML 和 QA 均保留显式提示。

## 下一轮具体改进

最值得优化的是“来源事实冲突的医学核对入口”：让人工只审核 `content.json` 中 `needs_medical_verification` 与 `conflict_needs_medical_verification` 的字段，确认后只重建受影响页面，不重新抽取整份 PPT，也不重跑其他页面。
"""
    (deliverables / "failure-improvement-report.md").write_text(report, encoding="utf-8")
    print(json.dumps({"status": qa_status, "checks": checks, "metrics": str(deliverables / "metrics.json")}, ensure_ascii=False))


if __name__ == "__main__":
    main()
