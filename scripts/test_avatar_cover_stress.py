from __future__ import annotations

import argparse
import json
import random
import shutil
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

from build_avatar_covers import CANNOT_START_LINE, DEFAULT_FONT, DEFAULT_TEMPLATE_ROOT, make_cover


ROOT = Path(__file__).resolve().parents[1]
TEMPLATES = ("guide", "case", "scene")
ISSUE_BOUNDARIES = (1, 2, 3, 9, 10, 11, 98, 99, 100, 101, 998, 999)

# These titles deliberately mix Chinese, Latin medical tokens, decimal values,
# time expressions, slashes, brackets and punctuation.  Every title is rendered
# on every template so a layout fix cannot accidentally help only one theme.
TITLE_CASES = (
    {"title": "压疮"},
    {"title": "静脉输液外渗"},
    {"title": "VTE预防与护理"},
    {"title": "夜班突发：血压骤降"},
    {"title": "老年跌倒风险评估"},
    {"title": "CCU血氧低于90%"},
    {"title": "“零压疮”真的可行吗？"},
    {"title": "SpO₂＜90%：先做什么？"},
    {"title": "PICC堵管？别急着冲！"},
    {"title": "夜班3:17，血压掉了"},
    {"title": "Ⅰ期压疮≠皮肤发红"},
    {"title": "术后D1/D2/D3怎么管？"},
    {"title": "SBAR交班：一句话讲不清"},
    {"title": "0.9%NaCl怎么用"},
    {"title": "ECMO＋CRRT：谁先报警？"},
    {"title": "跌倒×谵妄×低血压"},
    {"title": "Q6h翻身，Q2h还是Q4h？"},
    {"title": "GCS≤8，先插管吗？"},
    {"title": "高钾6.8mmol/L怎么办", "short_title": "高钾6.8：怎么办"},
    {"title": "血糖2.1mmol/L先处理", "short_title": "血糖2.1：先处理"},
    {"title": "术后第1天发热：感染？"},
    {"title": "NEWS2评分突然升高"},
    {"title": "AED到位前先做什么"},
    {"title": "气管插管后EtCO2为0"},
    {"title": "PaO2/FiO2低于150", "short_title": "氧合指数低于150"},
    {"title": "MAP＜65：液体还是升压？", "short_title": "MAP＜65怎么办"},
    {"title": "PCT↑就等于感染吗？"},
    {"title": "D-二聚体升高怎么办"},
    {"title": "输血15min出现寒战"},
    {"title": "胸痛＋冷汗：先做ECG"},
    {"title": "导管滑脱：先夹闭吗？"},
    {"title": "镇静RASS−4是否过深"},
    {"title": "尿量＜0.5mL/kg/h", "short_title": "少尿：先看什么"},
    {"title": "双人核对≠机械签字"},
    {"title": "交班遗漏1项会怎样"},
    {"title": "术后24h疼痛仍8分"},
)


def _font(size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(str(DEFAULT_FONT), size=size)


def _contact_sheet(paths: list[Path], reports: list[dict], output: Path) -> None:
    # A deterministic sample keeps the visual review sheet compact while the
    # JSON report still covers every generated image.
    # Cases are stored as guide/case/scene triplets, so a contiguous sample
    # preserves all three themes instead of accidentally sampling one stride.
    selected = list(range(min(18, len(paths))))
    columns = 6
    thumb_w, thumb_h = 180, 240
    cell_w, cell_h = 198, 300
    rows = (len(selected) + columns - 1) // columns
    sheet = Image.new("RGB", (columns * cell_w + 20, rows * cell_h + 20), "#F4F1EA")
    draw = ImageDraw.Draw(sheet)
    meta_font = _font(14)
    for slot, index in enumerate(selected):
        row, col = divmod(slot, columns)
        x, y = 10 + col * cell_w, 10 + row * cell_h
        image = Image.open(paths[index]).convert("RGB")
        image.thumbnail((thumb_w, thumb_h), Image.Resampling.LANCZOS)
        sheet.paste(image, (x, y))
        report = reports[index]
        caption = f"{report['template']} / {report['issue_label']} / {len(report['lines'])}行"
        draw.text((x, y + thumb_h + 8), caption, font=meta_font, fill="#163451")
        draw.text((x, y + thumb_h + 30), report["display_title"], font=meta_font, fill="#536577")
    sheet.save(output, quality=94)


def run(run_dir: Path) -> dict:
    runs_root = (ROOT / "runs").resolve()
    run_dir = run_dir.resolve()
    if run_dir == runs_root or runs_root not in run_dir.parents:
        raise ValueError(f"Stress-test output must be a child of {runs_root}: {run_dir}")
    if run_dir.exists():
        shutil.rmtree(run_dir)
    covers_dir = run_dir / "covers"
    covers_dir.mkdir(parents=True)

    rng = random.Random(20261120)
    shuffled_issues = list(ISSUE_BOUNDARIES)
    rng.shuffle(shuffled_issues)
    issues_by_template = {
        template: [
            issue for issue in shuffled_issues
            if TEMPLATES[(issue - 1) % len(TEMPLATES)] == template
        ]
        for template in TEMPLATES
    }
    rows: list[dict] = []
    paths: list[Path] = []
    reports: list[dict] = []
    counter = 0
    for title_index, title_case in enumerate(TITLE_CASES, start=1):
        for template in TEMPLATES:
            counter += 1
            template_issues = issues_by_template[template]
            issue_no = template_issues[(title_index - 1) % len(template_issues)]
            item = {
                "template": "auto",
                "title": title_case["title"],
                "issue_no": issue_no,
                "filename": f"{counter:03d}_{template}_{title_index:02d}.png",
            }
            if title_case.get("short_title"):
                item["short_title"] = title_case["short_title"]
            try:
                path = make_cover(item, covers_dir, DEFAULT_TEMPLATE_ROOT)
                report = json.loads(path.with_suffix(".layout.json").read_text(encoding="utf-8"))
                line_heads_clean = all(not line or line[0] not in CANNOT_START_LINE for line in report["lines"])
                title_inside = all(
                    report["title_box"][0] <= box[0] <= box[2] <= report["title_box"][2]
                    and report["title_box"][1] <= box[1] <= box[3] <= report["title_box"][3]
                    for box in report["rendered_boxes"]
                )
                checks = {
                    "canvas": Image.open(path).size == (1200, 1600),
                    "template": report["template"] == template,
                    "auto_selection": report.get("template_selection") == "auto_by_issue",
                    "issue": report["issue_number"] == issue_no,
                    "one_or_two_lines": 1 <= len(report["lines"]) <= 2,
                    "line_heads_clean": line_heads_clean,
                    "title_inside": title_inside,
                    "person_clear": report["person_overlap"] is False,
                    "static_clear": report["static_overlap"] is False,
                    "chrome_clear": report["issue_person_overlap"] is False
                    and report["footer_person_overlap"] is False,
                    "outlined_title": report["title_style"] == "outlined_sticker"
                    and report["title_stroke_width"] >= 3,
                    "solid_issue": report["issue_style"] == "solid_capsule",
                }
                status = "PASS" if all(checks.values()) else "FAIL"
                rows.append({
                    "id": counter,
                    "status": status,
                    "input": item,
                    "expected_template": template,
                    "checks": checks,
                    "layout_report": str(path.with_suffix(".layout.json")),
                })
                paths.append(path)
                reports.append(report)
            except Exception as exc:  # Keep the full matrix running after one failure.
                rows.append({
                    "id": counter,
                    "status": "FAIL",
                    "input": item,
                    "expected_template": template,
                    "error": repr(exc),
                })

    counts = {template: sum(1 for row in rows if row["expected_template"] == template) for template in TEMPLATES}
    issue_coverage = sorted({row["input"]["issue_no"] for row in rows})
    summary = {
        "schema_version": 1,
        "seed": 20261120,
        "status": "PASS" if rows and all(row["status"] == "PASS" for row in rows) else "FAIL",
        "case_count": len(rows),
        "pass_count": sum(row["status"] == "PASS" for row in rows),
        "fail_count": sum(row["status"] == "FAIL" for row in rows),
        "template_counts": counts,
        "issue_boundaries_covered": issue_coverage,
        "rows": rows,
    }
    run_dir.mkdir(parents=True, exist_ok=True)
    report_path = run_dir / "stress-report.json"
    report_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    if paths:
        _contact_sheet(paths, reports, run_dir / "压测抽样总览.jpg")
    print(json.dumps({key: value for key, value in summary.items() if key != "rows"}, ensure_ascii=False))
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description="Stress-test the three deterministic avatar cover templates.")
    parser.add_argument(
        "--run-dir",
        type=Path,
        default=ROOT / "runs" / "20261120-avatar-cover-stress",
    )
    args = parser.parse_args()
    summary = run(args.run_dir)
    raise SystemExit(0 if summary["status"] == "PASS" else 1)


if __name__ == "__main__":
    main()
