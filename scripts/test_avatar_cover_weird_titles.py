from __future__ import annotations

import argparse
import json
import shutil
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

from build_avatar_covers import CoverInputError, DEFAULT_FONT, DEFAULT_TEMPLATE_ROOT, make_cover


ROOT = Path(__file__).resolve().parents[1]


VALID_CASES = [
    {"id": "quoted_question", "template": "guide", "title": "“零压疮”真的可行吗？", "issue_no": 11, "filename": "01_引号加问号.png"},
    {"id": "subscript_percent", "template": "scene", "title": "SpO₂＜90%：先做什么？", "issue_no": 12, "filename": "02_上下标百分比.png", "expect_tokens": ["SpO2", "90%"]},
    {"id": "acronym_exclaim", "template": "case", "title": "PICC堵管？别急着冲！", "issue_no": 13, "filename": "03_缩写问号叹号.png", "expect_tokens": ["PICC"]},
    {"id": "odd_time", "template": "scene", "title": "夜班3:17，血压掉了", "issue_no": 17, "filename": "04_奇怪时间.png", "expect_tokens": ["3:17"]},
    {"id": "roman_not_equal", "template": "guide", "title": "Ⅰ期压疮≠皮肤发红", "issue_no": 18, "filename": "05_罗马数字不等号.png"},
    {"id": "slash_sequence", "template": "case", "title": "术后D1/D2/D3怎么管？", "issue_no": 19, "filename": "06_斜杠序列.png", "expect_tokens": ["D1/D2/D3"]},
    {"id": "quote_mixed", "template": "scene", "title": "“阿姨说没事”但SpO₂82%", "short_title": "没事？SpO₂只有82%", "issue_no": 20, "filename": "07_口语混合血氧.png", "expect_tokens": ["SpO2", "82%"]},
    {"id": "sbar_sentence", "template": "guide", "title": "SBAR交班：一句话讲不清", "issue_no": 21, "filename": "08_SBAR冒号.png", "expect_tokens": ["SBAR"]},
    {"id": "decimal_saline", "template": "case", "title": "0.9%NaCl到底怎么用", "issue_no": 22, "filename": "09_小数浓度.png", "expect_tokens": ["0.9%NaCl"]},
    {"id": "dual_acronym", "template": "scene", "title": "ECMO＋CRRT：谁先报警？", "issue_no": 101, "filename": "10_双缩写全角加号.png", "expect_tokens": ["ECMO", "CRRT"]},
    {"id": "triple_cross", "template": "guide", "title": "跌倒×谵妄×低血压", "issue_no": 202, "filename": "11_三个乘号主题.png"},
    {"id": "frequency_mix", "template": "case", "title": "Q6h翻身，Q2h还是Q4h？", "issue_no": 999, "filename": "12_频次混排.png", "expect_tokens": ["Q6h", "Q2h", "Q4h"]},
]


INVALID_CASES = [
    ({"template": "guide", "title": "？？？", "issue_no": 1, "filename": "bad01.png"}, "TITLE_TOO_WEAK"),
    ({"template": "guide", "title": "２０２６/１１/２０", "issue_no": 1, "filename": "bad02.png"}, "TITLE_NUMERIC_ONLY"),
    ({"template": "guide", "title": "PICC🩺护理", "issue_no": 1, "filename": "bad03.png"}, "TITLE_EMOJI_UNSUPPORTED"),
    ({"template": "guide", "title": "围手术期多学科协作加速康复护理管理实践", "issue_no": 1, "filename": "bad04.png"}, "TITLE_TOO_LONG"),
    ({"template": "guide", "title": "围手术期多学科协作加速康复护理管理实践", "short_title": "围手术期多学科协作加速康复护理", "issue_no": 1, "filename": "bad05.png"}, "SHORT_TITLE_TOO_LONG"),
    ({"template": "guide", "title": "静脉炎护理", "issue_no": "1e2", "filename": "bad06.png"}, "ISSUE_INVALID"),
    ({"template": "guide", "title": "静脉炎护理", "issue_no": "１２", "filename": "bad07.png"}, "ISSUE_INVALID"),
    ({"template": "guide", "title": "静脉炎护理", "issue_no": 1000, "filename": "bad08.png"}, "ISSUE_INVALID"),
]


def _font(size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(str(DEFAULT_FONT), size=size)


def _write_contact_sheet(paths: list[Path], reports: list[dict], output: Path) -> None:
    columns = 4
    thumb_w, thumb_h = 270, 360
    cell_w, cell_h = 295, 440
    rows = (len(paths) + columns - 1) // columns
    sheet = Image.new("RGB", (columns * cell_w + 20, rows * cell_h + 25), "#F4F1EA")
    draw = ImageDraw.Draw(sheet)
    title_font = _font(19)
    meta_font = _font(14)
    for index, (path, report) in enumerate(zip(paths, reports)):
        row, col = divmod(index, columns)
        x = 20 + col * cell_w
        y = 15 + row * cell_h
        image = Image.open(path).convert("RGB")
        image.thumbnail((thumb_w, thumb_h), Image.Resampling.LANCZOS)
        sheet.paste(image, (x, y))
        draw.text((x, y + thumb_h + 9), report["display_title"], font=title_font, fill="#082A4C")
        meta = f"{report['template']} · {len(report['lines'])}行 · {report['font_size']}px"
        draw.text((x, y + thumb_h + 39), meta, font=meta_font, fill="#536577")
    sheet.save(output, quality=95)


def run(run_dir: Path) -> dict:
    resolved_run = run_dir.resolve()
    runs_root = (ROOT / "runs").resolve()
    if resolved_run == runs_root or runs_root not in resolved_run.parents:
        raise ValueError(f"Run directory must be a child of {runs_root}: {resolved_run}")
    if resolved_run.exists():
        shutil.rmtree(resolved_run)
    covers_dir = resolved_run / "covers"
    rejected_dir = resolved_run / "rejected"
    covers_dir.mkdir(parents=True)
    rejected_dir.mkdir(parents=True)

    valid_rows: list[dict] = []
    paths: list[Path] = []
    reports: list[dict] = []
    for case in VALID_CASES:
        item = {key: value for key, value in case.items() if key not in {"id", "expect_tokens"}}
        try:
            output = make_cover(item, covers_dir, DEFAULT_TEMPLATE_ROOT)
        except Exception as exc:
            valid_rows.append({"id": case["id"], "status": "FAIL", "error": str(exc)})
            continue
        report = json.loads(output.with_suffix(".layout.json").read_text(encoding="utf-8"))
        tokens = case.get("expect_tokens", [])
        checks = {
            "canvas": Image.open(output).size == (1200, 1600),
            "line_limit": 1 <= len(report["lines"]) <= 2,
            "title_inside_box": all(
                report["title_box"][0] <= box[0] <= box[2] <= report["title_box"][2]
                and report["title_box"][1] <= box[1] <= box[3] <= report["title_box"][3]
                for box in report["rendered_boxes"]
            ),
            "person_clear": report["person_overlap"] is False,
            "static_clear": report["static_overlap"] is False,
            "outline_present": report["title_style"] == "outlined_sticker" and report["title_stroke_width"] >= 3,
            "issue_capsule": report["issue_style"] == "solid_capsule",
            "tokens_intact": all(any(token in line for line in report["lines"]) for token in tokens),
            "clean_line_heads": all(not line.startswith(tuple("，。？！：；、)]）】》”’")) for line in report["lines"][1:]),
        }
        status = "PASS" if all(checks.values()) else "FAIL"
        valid_rows.append({"id": case["id"], "status": status, "checks": checks, "report": str(output.with_suffix('.layout.json'))})
        paths.append(output)
        reports.append(report)

    invalid_rows: list[dict] = []
    for index, (item, expected) in enumerate(INVALID_CASES, start=1):
        try:
            make_cover(item, rejected_dir, DEFAULT_TEMPLATE_ROOT)
        except CoverInputError as exc:
            invalid_rows.append({
                "id": f"reject_{index:02d}",
                "status": "PASS" if exc.code == expected else "FAIL",
                "expected_code": expected,
                "actual_code": exc.code,
                "message": str(exc),
            })
        else:
            invalid_rows.append({"id": f"reject_{index:02d}", "status": "FAIL", "expected_code": expected, "actual_code": None})

    contact_sheet = resolved_run / "奇葩标题压力测试总览.jpg"
    _write_contact_sheet(paths, reports, contact_sheet)
    manifest = {
        "mode": "avatar_cover_prototype",
        "items": [{key: value for key, value in case.items() if key not in {"id", "expect_tokens"}} for case in VALID_CASES],
    }
    (resolved_run / "weird-title-manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    rows = valid_rows + invalid_rows
    summary = {
        "schema_version": 1,
        "status": "PASS" if all(row["status"] == "PASS" for row in rows) else "FAIL",
        "valid_count": len(valid_rows),
        "invalid_count": len(invalid_rows),
        "passed": sum(row["status"] == "PASS" for row in rows),
        "failed": sum(row["status"] != "PASS" for row in rows),
        "contact_sheet": str(contact_sheet),
        "valid_results": valid_rows,
        "invalid_results": invalid_rows,
    }
    (resolved_run / "weird-title-results.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description="Stress-test deterministic avatar covers with unusual but plausible medical titles.")
    parser.add_argument("--run-dir", type=Path, default=ROOT / "runs" / "20261120-avatar-cover-weird-titles")
    args = parser.parse_args()
    result = run(args.run_dir)
    print(json.dumps({key: result[key] for key in ("status", "valid_count", "invalid_count", "passed", "failed", "contact_sheet")}, ensure_ascii=True))
    if result["status"] != "PASS":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
