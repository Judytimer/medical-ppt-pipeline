from __future__ import annotations

import argparse
import json
import shutil
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

from build_avatar_covers import CoverInputError, DEFAULT_FONT, make_cover


ROOT = Path(__file__).resolve().parents[1]
TEMPLATE_ROOT = ROOT / "assets" / "avatar-cover-templates" / "20261120-v2-variable-top"


VALID_CASES = [
    {
        "id": "short_two_chars",
        "template": "guide",
        "title": "压疮",
        "issue_no": 1,
        "filename": "01_短标题_压疮.png",
        "expect_lines": 1,
        "expect_issue_label": "VOL. 01",
    },
    {
        "id": "boundary_forced_wrap",
        "template": "guide",
        "title": "静脉输液外渗",
        "issue_no": "09",
        "filename": "02_七字边界_静脉输液外渗.png",
        "expect_lines": 1,
        "expect_token_intact": "输液",
    },
    {
        "id": "ascii_token",
        "template": "guide",
        "title": "VTE预防与护理",
        "issue_no": 10,
        "filename": "03_中英混排_VTE预防与护理.png",
        "expect_lines": 2,
    },
    {
        "id": "punctuation_break",
        "template": "scene",
        "title": "夜班突发：患者血压骤降",
        "issue_no": 7,
        "filename": "04_冒号断句_夜班突发.png",
        "expect_lines": 2,
        "expect_first_suffix": "：",
    },
    {
        "id": "near_limit",
        "template": "case",
        "title": "老年患者跌倒风险评估",
        "issue_no": 99,
        "filename": "05_近上限_跌倒风险评估.png",
        "expect_lines": 2,
        "expect_token_intact": "跌倒",
    },
    {
        "id": "whitespace_normalization",
        "template": "case",
        "title": "  静脉输液\n外渗  ",
        "issue_no": 100,
        "filename": "06_空白归一化_静脉输液外渗.png",
        "expect_display": "静脉输液外渗",
        "expect_lines": 1,
    },
    {
        "id": "short_title_fallback",
        "template": "scene",
        "title": "围手术期多学科协作加速康复护理管理实践",
        "short_title": "ERAS协作护理",
        "issue_no": 999,
        "filename": "07_超长回退_ERAS协作护理.png",
        "expect_display": "ERAS协作护理",
        "expect_short": True,
    },
    {
        "id": "digits_and_percent",
        "template": "scene",
        "title": "CCU患者血氧低于90%",
        "issue_no": 3,
        "filename": "08_数字混排_CCU血氧.png",
        "expect_lines": 2,
    },
]


INVALID_CASES = [
    ({"template": "guide", "title": "   ", "filename": "bad.png"}, "TITLE_EMPTY"),
    ({"template": "guide", "title": "2026.11.19", "filename": "bad.png"}, "TITLE_NUMERIC_ONLY"),
    ({"template": "guide", "title": "#0641C3", "filename": "bad.png"}, "TITLE_COLOR_CODE"),
    ({"template": "guide", "title": "压疮🩺护理", "filename": "bad.png"}, "TITLE_EMOJI_UNSUPPORTED"),
    (
        {"template": "guide", "title": "围手术期多学科协作加速康复护理管理实践", "filename": "bad.png"},
        "TITLE_TOO_LONG",
    ),
    ({"template": "unknown", "title": "静脉炎护理", "filename": "bad.png"}, "TEMPLATE_UNKNOWN"),
    ({"template": "guide", "title": "静脉炎护理", "filename": "..\\bad.png"}, "FILENAME_INVALID"),
    (
        {"template": "guide", "title": "静脉炎护理", "filename": "bad.png", "business_state": "pending"},
        "PROTOTYPE_ONLY",
    ),
    ({"template": "guide", "title": "静脉炎护理", "filename": "bad.png"}, "ISSUE_MISSING"),
    ({"template": "guide", "title": "静脉炎护理", "issue_no": "A7", "filename": "bad.png"}, "ISSUE_INVALID"),
    ({"template": "guide", "title": "静脉炎护理", "issue_no": 0, "filename": "bad.png"}, "ISSUE_OUT_OF_RANGE"),
]


def _font(size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(str(DEFAULT_FONT), size=size)


def _write_contact_sheet(paths: list[Path], reports: list[dict], output: Path) -> None:
    columns = 4
    thumb_w, thumb_h = 270, 360
    cell_w, cell_h = 295, 430
    rows = (len(paths) + columns - 1) // columns
    sheet = Image.new("RGB", (columns * cell_w + 20, rows * cell_h + 30), "#F4F1EA")
    draw = ImageDraw.Draw(sheet)
    title_font = _font(22)
    meta_font = _font(16)
    for index, (path, report) in enumerate(zip(paths, reports)):
        row, col = divmod(index, columns)
        x = 20 + col * cell_w
        y = 18 + row * cell_h
        image = Image.open(path).convert("RGB")
        image.thumbnail((thumb_w, thumb_h), Image.Resampling.LANCZOS)
        sheet.paste(image, (x, y))
        caption = report["display_title"]
        draw.text((x, y + thumb_h + 10), caption, font=title_font, fill="#082A4C")
        meta = f"{report['template']} · {report['issue_label']} · {len(report['lines'])}行 · {report['font_size']}px"
        draw.text((x, y + thumb_h + 42), meta, font=meta_font, fill="#536577")
    sheet.save(output, quality=94)


def _write_three_up(paths: list[Path], reports: list[dict], output: Path) -> None:
    selected = [1, 4, 3]
    cell_w, cell_h = 390, 570
    thumb_w, thumb_h = 360, 480
    sheet = Image.new("RGB", (cell_w * 3 + 30, cell_h + 20), "#F4F1EA")
    draw = ImageDraw.Draw(sheet)
    title_font = _font(24)
    meta_font = _font(17)
    for column, index in enumerate(selected):
        path, report = paths[index], reports[index]
        x, y = 15 + column * cell_w, 15
        image = Image.open(path).convert("RGB")
        image.thumbnail((thumb_w, thumb_h), Image.Resampling.LANCZOS)
        sheet.paste(image, (x, y))
        draw.text((x, y + thumb_h + 12), report["display_title"], font=title_font, fill="#082A4C")
        meta = f"{report['template']} · {report['issue_label']} · 描边{report['title_stroke_width']}px"
        draw.text((x, y + thumb_h + 48), meta, font=meta_font, fill="#536577")
    sheet.save(output, quality=95)


def run(run_dir: Path) -> dict:
    resolved_run = run_dir.resolve()
    resolved_runs_root = (ROOT / "runs").resolve()
    if resolved_run == resolved_runs_root or resolved_runs_root not in resolved_run.parents:
        raise ValueError(f"Test run directory must be a child of {resolved_runs_root}: {resolved_run}")
    if resolved_run.exists():
        shutil.rmtree(resolved_run)
    run_dir = resolved_run
    covers_dir = run_dir / "covers"
    rejected_dir = run_dir / "rejected"
    covers_dir.mkdir(parents=True)
    rejected_dir.mkdir(parents=True)
    missing_templates = [name for name in ("guide.png", "case.png", "scene.png") if not (TEMPLATE_ROOT / name).is_file()]
    if missing_templates:
        raise FileNotFoundError(f"Missing combined prototype masters: {missing_templates}")

    rendered_paths: list[Path] = []
    reports: list[dict] = []
    valid_results: list[dict] = []
    for case in VALID_CASES:
        item = {key: value for key, value in case.items() if key != "id" and not key.startswith("expect_")}
        path = make_cover(item, covers_dir, TEMPLATE_ROOT)
        report = json.loads(path.with_suffix(".layout.json").read_text(encoding="utf-8"))
        checks = {
            "canvas": Image.open(path).size == (1200, 1600),
            "status": report["status"] == "PASS",
            "text_inside_box": all(
                report["title_box"][0] <= box[0] <= box[2] <= report["title_box"][2]
                and report["title_box"][1] <= box[1] <= box[3] <= report["title_box"][3]
                for box in report["rendered_boxes"]
            ),
            "person_overlap": report.get("person_overlap") is False,
            "static_overlap": report.get("static_overlap") is False,
            "issue_person_overlap": report.get("issue_person_overlap") is False,
            "footer_person_overlap": report.get("footer_person_overlap") is False,
            "line_count": len(report["lines"]) == case.get("expect_lines", len(report["lines"])),
            "display_title": report["display_title"] == case.get("expect_display", report["display_title"]),
            "short_title": report["short_title_used"] == case.get("expect_short", report["short_title_used"]),
            "preferred_break": report["lines"][0].endswith(case["expect_first_suffix"]) if case.get("expect_first_suffix") else True,
            "ascii_token_intact": not (
                case["id"] == "ascii_token"
                and any(line in {"V", "VT"} for line in report["lines"])
            ),
            "protected_token_intact": any(case["expect_token_intact"] in line for line in report["lines"])
            if case.get("expect_token_intact")
            else True,
            "issue_number": report["issue_number"] == int(case["issue_no"]),
            "issue_label": report["issue_label"] == case.get(
                "expect_issue_label",
                f"{ {'guide': 'VOL.', 'case': 'CASE', 'scene': 'SCENE'}[case['template']] } {int(case['issue_no']):02d}",
            ),
            "footer_label": report["footer_label"] == {
                "guide": "护理专题",
                "case": "病例复盘",
                "scene": "临床情景课",
            }[case["template"]],
            "title_emphasis": report.get("title_style") == "outlined_sticker"
            and report.get("title_stroke_width", 0) >= 3,
            "issue_capsule": report.get("issue_style") == "solid_capsule",
        }
        valid_results.append({"id": case["id"], "status": "PASS" if all(checks.values()) else "FAIL", "checks": checks, "report": str(path.with_suffix('.layout.json'))})
        rendered_paths.append(path)
        reports.append(report)

    invalid_results: list[dict] = []
    for index, (item, expected_code) in enumerate(INVALID_CASES, start=1):
        try:
            make_cover(item, rejected_dir, TEMPLATE_ROOT)
        except CoverInputError as exc:
            invalid_results.append(
                {
                    "id": f"reject_{index:02d}",
                    "status": "PASS" if exc.code == expected_code else "FAIL",
                    "expected_code": expected_code,
                    "actual_code": exc.code,
                    "message": str(exc),
                }
            )
        else:
            invalid_results.append(
                {
                    "id": f"reject_{index:02d}",
                    "status": "FAIL",
                    "expected_code": expected_code,
                    "actual_code": None,
                    "message": "invalid item unexpectedly rendered",
                }
            )

    contact_sheet = run_dir / "边界测试封面总览.jpg"
    _write_contact_sheet(rendered_paths, reports, contact_sheet)
    prototype_sheet = run_dir / "三款描边样张.jpg"
    _write_three_up(rendered_paths, reports, prototype_sheet)
    manifest = {"mode": "avatar_cover_prototype", "items": [{key: value for key, value in case.items() if not key.startswith("expect_") and key != "id"} for case in VALID_CASES]}
    (run_dir / "test-manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    all_rows = valid_results + invalid_results
    summary = {
        "schema_version": 1,
        "status": "PASS" if all(row["status"] == "PASS" for row in all_rows) else "FAIL",
        "valid_case_count": len(valid_results),
        "invalid_case_count": len(invalid_results),
        "passed": sum(row["status"] == "PASS" for row in all_rows),
        "failed": sum(row["status"] != "PASS" for row in all_rows),
        "contact_sheet": str(contact_sheet),
        "prototype_sheet": str(prototype_sheet),
        "valid_results": valid_results,
        "invalid_results": invalid_results,
    }
    (run_dir / "edge-case-results.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description="Render and verify high-risk edge cases for avatar cover prototypes.")
    parser.add_argument("--run-dir", type=Path, default=ROOT / "runs" / "20261120-avatar-cover-variable-top-edge-cases")
    args = parser.parse_args()
    result = run(args.run_dir)
    print(json.dumps({key: result[key] for key in ("status", "valid_case_count", "invalid_case_count", "passed", "failed", "contact_sheet")}, ensure_ascii=True))
    if result["status"] != "PASS":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
