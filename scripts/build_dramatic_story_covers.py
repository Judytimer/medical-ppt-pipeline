from __future__ import annotations

import argparse
import hashlib
import json
import re
import unicodedata
from pathlib import Path

from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageFont, ImageOps


CANVAS = (1200, 1600)
SCHEMA = "dramatic_story_cover_v1"
DEFAULT_BACKGROUND = (
    Path(__file__).resolve().parents[1]
    / "assets"
    / "dramatic-story-cover"
    / "20261124-v1"
    / "hospital-drama-textless-master.png"
)
DEFAULT_FONT = Path(r"C:\Windows\Fonts\msyhbd.ttc")
MAX_LINE_UNITS = 13.0


class CoverInputError(ValueError):
    pass


def _load_font(path: Path, size: int) -> ImageFont.FreeTypeFont:
    if not path.is_file():
        raise FileNotFoundError(f"Missing cover font: {path}")
    return ImageFont.truetype(str(path), size=size)


def _units(value: str) -> float:
    total = 0.0
    for char in value:
        if char.isspace():
            continue
        if unicodedata.east_asian_width(char) in {"W", "F", "A"}:
            total += 1.0
        elif char.isalnum():
            total += 0.58
        else:
            total += 0.5
    return total


def _clean_text(value: object, label: str) -> str:
    text = re.sub(r"\s+", " ", str(value or "")).strip()
    if not text:
        raise CoverInputError(f"{label} is empty")
    if any(ord(char) < 32 for char in text):
        raise CoverInputError(f"{label} contains a control character")
    return text


def _validate_leaf(value: object, label: str) -> str:
    text = _clean_text(value, label)
    if Path(text).name != text or text in {".", ".."}:
        raise CoverInputError(f"{label} must be a filename leaf: {text!r}")
    return text


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest().upper()


def _prepare_background(path: Path) -> Image.Image:
    if not path.is_file():
        raise FileNotFoundError(f"Missing dramatic cover background: {path}")
    with Image.open(path) as source:
        image = ImageOps.exif_transpose(source).convert("RGB")
    image = ImageOps.fit(image, CANVAS, method=Image.Resampling.LANCZOS, centering=(0.5, 0.5))
    image = ImageEnhance.Contrast(image).enhance(1.04)
    image = ImageEnhance.Color(image).enhance(1.03)
    return image


def _fit_font(
    draw: ImageDraw.ImageDraw,
    text: str,
    font_path: Path,
    preferred: int,
    minimum: int,
    max_width: int,
) -> tuple[ImageFont.FreeTypeFont, tuple[int, int, int, int]]:
    for size in range(preferred, minimum - 1, -2):
        font = _load_font(font_path, size)
        box = draw.textbbox((0, 0), text, font=font, stroke_width=0)
        if box[2] - box[0] <= max_width:
            return font, box
    raise CoverInputError(f"headline line does not fit at {minimum}px: {text!r}")


def _rounded_text_panel(base: Image.Image) -> None:
    overlay = Image.new("RGBA", CANVAS, (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    draw.rounded_rectangle(
        (46, 636, 1154, 1312),
        radius=48,
        fill=(28, 4, 4, 34),
        outline=(255, 179, 46, 92),
        width=2,
    )
    overlay = overlay.filter(ImageFilter.GaussianBlur(radius=1.2))
    base.alpha_composite(overlay)


def _draw_glow_rule(base: Image.Image, y: int) -> None:
    glow = Image.new("RGBA", CANVAS, (0, 0, 0, 0))
    draw = ImageDraw.Draw(glow)
    draw.line((136, y, 1064, y), fill=(255, 89, 10, 185), width=7)
    draw.line((240, y - 3, 960, y - 3), fill=(255, 217, 92, 235), width=3)
    base.alpha_composite(glow.filter(ImageFilter.GaussianBlur(radius=8)))
    base.alpha_composite(glow)


def _draw_centered_text(
    base: Image.Image,
    text: str,
    font: ImageFont.FreeTypeFont,
    y: int,
    fill: tuple[int, int, int, int],
    stroke: tuple[int, int, int, int],
    stroke_width: int,
    shadow: tuple[int, int, int, int],
) -> tuple[int, int, int, int]:
    draw = ImageDraw.Draw(base)
    box = draw.textbbox((0, 0), text, font=font, stroke_width=stroke_width)
    width = box[2] - box[0]
    height = box[3] - box[1]
    x = (CANVAS[0] - width) // 2 - box[0]
    text_y = y - box[1]
    draw.text(
        (x + 8, text_y + 10),
        text,
        font=font,
        fill=shadow,
        stroke_width=stroke_width + 2,
        stroke_fill=(35, 0, 0, 230),
    )
    draw.text(
        (x, text_y),
        text,
        font=font,
        fill=fill,
        stroke_width=stroke_width,
        stroke_fill=stroke,
    )
    return (x + box[0], y, x + box[0] + width, y + height)


def _validate_item(item: dict, font_path: Path) -> dict:
    project_name = _clean_text(item.get("project_name"), "project_name")
    filename = _validate_leaf(item.get("filename"), "filename")
    if Path(filename).suffix.lower() != ".png":
        raise CoverInputError(f"filename must end in .png: {filename}")

    raw_lines = item.get("lines")
    if raw_lines is None:
        fallback = _clean_text(item.get("short_title") or item.get("title"), f"{project_name}.title")
        if _units(fallback) < 5.0:
            fallback = f"今天讲清{fallback}"
        raw_lines = ["这份医护PPT", fallback, "终于把重点讲清了"]
    if not isinstance(raw_lines, list) or len(raw_lines) != 3:
        raise CoverInputError(f"{project_name}: lines must contain exactly three strings")
    lines = [_clean_text(value, f"{project_name}.lines[{index}]") for index, value in enumerate(raw_lines)]
    preferred_sizes = (128, 109, 142)
    minimum_sizes = (88, 82, 92)
    probe = ImageDraw.Draw(Image.new("RGB", (4, 4), "black"))
    for line, preferred, minimum in zip(lines, preferred_sizes, minimum_sizes):
        units = _units(line)
        if units < 5.0 or units > MAX_LINE_UNITS:
            raise CoverInputError(
                f"{project_name}: each line must use 5-{MAX_LINE_UNITS:g} visual units; got {units:.1f}: {line!r}"
            )
        _fit_font(probe, line, font_path, preferred, minimum, 1050)

    topic = _clean_text(item.get("topic") or "护理专题", f"{project_name}.topic")
    if _units(topic) > 9.0:
        raise CoverInputError(f"{project_name}: topic is too long: {topic!r}")
    issue_no = int(item.get("issue_no", 0))
    if issue_no < 1 or issue_no > 999:
        raise CoverInputError(f"{project_name}: issue_no must be 1-999")
    return {**item, "project_name": project_name, "filename": filename, "lines": lines, "topic": topic, "issue_no": issue_no}


def _render_one(
    item: dict,
    base_background: Image.Image,
    out_dir: Path,
    font_path: Path,
) -> dict:
    project_name = str(item["project_name"])
    filename = str(item["filename"])
    lines = list(item["lines"])
    topic = str(item["topic"])
    issue_no = int(item["issue_no"])

    base = base_background.copy().convert("RGBA")
    _rounded_text_panel(base)
    draw = ImageDraw.Draw(base)

    top_font = _load_font(font_path, 41)
    top_text = "〔汇报〕 〔护理〕 〔晋升〕 〔复盘〕"
    draw.text(
        (58, 40),
        top_text,
        font=top_font,
        fill=(255, 229, 159, 255),
        stroke_width=3,
        stroke_fill=(61, 18, 2, 230),
    )

    issue_text = f"NO.{issue_no:02d}"
    issue_font = _load_font(font_path, 34)
    issue_box = draw.textbbox((0, 0), issue_text, font=issue_font)
    issue_width = issue_box[2] - issue_box[0]
    draw.rounded_rectangle((947, 38, 1145, 101), radius=28, fill=(120, 5, 4, 218), outline=(255, 202, 78, 255), width=3)
    draw.text((1046 - issue_width / 2, 49), issue_text, font=issue_font, fill=(255, 231, 163, 255))

    topic_font = _load_font(font_path, 38)
    topic_box = draw.textbbox((0, 0), topic, font=topic_font)
    topic_width = topic_box[2] - topic_box[0]
    capsule_left = max(62, (CANVAS[0] - topic_width) // 2 - 34)
    capsule_right = min(1138, (CANVAS[0] + topic_width) // 2 + 34)
    draw.rounded_rectangle((capsule_left, 633, capsule_right, 699), radius=30, fill=(129, 7, 5, 230), outline=(255, 191, 55, 255), width=3)
    draw.text(((CANVAS[0] - topic_width) / 2, 642), topic, font=topic_font, fill=(255, 229, 157, 255))

    preferred_sizes = (128, 109, 142)
    minimum_sizes = (88, 82, 92)
    y_positions = (731, 902, 1070)
    line_boxes: list[dict] = []
    for index, (line, preferred, minimum, y) in enumerate(zip(lines, preferred_sizes, minimum_sizes, y_positions)):
        font, raw_box = _fit_font(draw, line, font_path, preferred, minimum, 1050)
        if index == 1:
            fill = (255, 249, 236, 255)
            stroke = (73, 10, 5, 255)
            shadow = (255, 80, 7, 165)
            stroke_width = 6
        else:
            fill = (255, 217, 90, 255)
            stroke = (104, 15, 3, 255)
            shadow = (255, 65, 4, 190)
            stroke_width = 7
        rendered_box = _draw_centered_text(base, line, font, y, fill, stroke, stroke_width, shadow)
        line_boxes.append(
            {
                "text": line,
                "font_size": font.size,
                "units": round(_units(line), 2),
                "box": list(rendered_box),
            }
        )

    _draw_glow_rule(base, 1247)
    draw = ImageDraw.Draw(base)
    sub_font = _load_font(font_path, 36)
    subline = "不会做？医护PPT，帮你把专业讲得又稳又漂亮"
    sub_box = draw.textbbox((0, 0), subline, font=sub_font)
    sub_width = sub_box[2] - sub_box[0]
    draw.text(
        ((CANVAS[0] - sub_width) / 2, 1270),
        subline,
        font=sub_font,
        fill=(255, 238, 194, 255),
        stroke_width=2,
        stroke_fill=(75, 7, 3, 230),
    )

    footer_font = _load_font(font_path, 35)
    footer = "护理汇报PPT  |  专题护理  |  病例复盘  |  高效出稿"
    footer_box = draw.textbbox((0, 0), footer, font=footer_font)
    footer_width = footer_box[2] - footer_box[0]
    draw.text(
        ((CANVAS[0] - footer_width) / 2, 1490),
        footer,
        font=footer_font,
        fill=(255, 229, 160, 255),
        stroke_width=2,
        stroke_fill=(72, 5, 1, 240),
    )

    output_path = out_dir / filename
    output_path.parent.mkdir(parents=True, exist_ok=True)
    base.convert("RGB").save(output_path, format="PNG", optimize=True)
    with Image.open(output_path) as check:
        if check.size != CANVAS:
            raise RuntimeError(f"Output is not 1200x1600: {output_path} -> {check.size}")

    layout = {
        "schema": SCHEMA,
        "status": "PASS",
        "project_name": project_name,
        "filename": filename,
        "issue_no": issue_no,
        "topic": topic,
        "lines": line_boxes,
        "canvas": list(CANVAS),
        "output_sha256": _sha256(output_path),
    }
    layout_path = output_path.with_suffix(".layout.json")
    layout_path.write_text(json.dumps(layout, ensure_ascii=False, indent=2), encoding="utf-8")
    return {**layout, "output": str(output_path), "layout_report": str(layout_path)}


def build(manifest_path: Path, out_dir: Path, background: Path, font_path: Path) -> dict:
    data = json.loads(manifest_path.read_text(encoding="utf-8-sig"))
    if data.get("schema") != SCHEMA:
        raise CoverInputError(f"Unsupported schema: {data.get('schema')!r}")
    items = data.get("items")
    if not isinstance(items, list) or not items:
        raise CoverInputError("manifest.items must be a non-empty list")
    project_names: set[str] = set()
    filenames: set[str] = set()
    for item in items:
        project = _clean_text(item.get("project_name"), "project_name")
        filename = _validate_leaf(item.get("filename"), "filename")
        if project in project_names:
            raise CoverInputError(f"Duplicate project_name: {project}")
        if filename.lower() in filenames:
            raise CoverInputError(f"Duplicate filename: {filename}")
        project_names.add(project)
        filenames.add(filename.lower())

    # Validate every title and its final font fit before writing the first PNG,
    # so one malformed late item cannot leave a misleading half-built batch.
    validated_items = [_validate_item(item, font_path) for item in items]
    out_dir.mkdir(parents=True, exist_ok=True)
    prepared = _prepare_background(background)
    rows = [_render_one(item, prepared, out_dir, font_path) for item in validated_items]
    report = {
        "schema": SCHEMA,
        "status": "PASS",
        "count": len(rows),
        "manifest": str(manifest_path.resolve()),
        "background": str(background.resolve()),
        "background_sha256": _sha256(background),
        "canvas": list(CANVAS),
        "rows": rows,
    }
    report_path = out_dir / "dramatic-story-cover-build.json"
    report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"status": "PASS", "count": len(rows), "report": str(report_path.resolve())}


def main() -> int:
    parser = argparse.ArgumentParser(description="Build deterministic dramatic short-story medical PPT covers.")
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--background", type=Path, default=DEFAULT_BACKGROUND)
    parser.add_argument("--font", type=Path, default=DEFAULT_FONT)
    args = parser.parse_args()
    try:
        summary = build(args.manifest.resolve(), args.out_dir.resolve(), args.background.resolve(), args.font.resolve())
    except (CoverInputError, FileNotFoundError, json.JSONDecodeError, OSError, ValueError) as exc:
        print(json.dumps({"status": "FAIL", "error": str(exc)}, ensure_ascii=False))
        return 2
    print(json.dumps(summary, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
