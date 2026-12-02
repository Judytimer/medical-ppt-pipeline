from __future__ import annotations

import argparse
import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps


CANVAS = (1200, 1600)
NAVY = (4, 65, 139, 255)
ACCENT = (25, 119, 235, 255)
PALE_BLUE = (222, 241, 255, 255)
YELLOW = (255, 225, 75, 255)
PILL_BOX = (255, 264, 945, 352)
NAV_BOX = (30, 382, 1170, 487)
DEFAULT_COMPONENT_DIR = Path(__file__).resolve().parents[1] / "assets" / "cover-components" / "20261024-v1"


LAYOUTS = {
    3: {"badge_offset": 54, "outer": 27, "inner": 20, "text_offset": 96, "point_size": 31, "number_size": 25},
    4: {"badge_offset": 52, "outer": 27, "inner": 20, "text_offset": 91, "point_size": 28, "number_size": 25},
    5: {"badge_offset": 39, "outer": 24, "inner": 18, "text_offset": 72, "point_size": 24, "number_size": 22},
    6: {"badge_offset": 31, "outer": 22, "inner": 17, "text_offset": 59, "point_size": 21, "number_size": 20},
    7: {"badge_offset": 28, "outer": 19, "inner": 14, "text_offset": 62, "point_size": 19, "number_size": 19},
    8: {"badge_offset": 25, "outer": 18, "inner": 13, "text_offset": 57, "point_size": 18, "number_size": 18},
    9: {"badge_offset": 22, "outer": 17, "inner": 12, "text_offset": 53, "point_size": 17, "number_size": 17},
}

MIN_POINT_SIZES = {3: 24, 4: 21, 5: 18, 6: 16, 7: 14, 8: 13, 9: 12}


def font(path: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size=size)


def text_width(draw: ImageDraw.ImageDraw, value: str, fnt: ImageFont.FreeTypeFont) -> float:
    box = draw.textbbox((0, 0), value, font=fnt, stroke_width=0)
    return box[2] - box[0]


def fit_title(draw: ImageDraw.ImageDraw, body: str, font_path: str, max_width: int = 1080):
    suffix = "PPT"
    for size in range(78, 49, -2):
        fnt = font(font_path, size)
        full = body + suffix
        if text_width(draw, full, fnt) <= max_width:
            return fnt, [(body, suffix)]

        candidates = []
        for split in range(1, len(body)):
            first, second = body[:split], body[split:]
            w1 = text_width(draw, first, fnt)
            w2 = text_width(draw, second + suffix, fnt)
            if w1 <= max_width and w2 <= max_width:
                candidates.append((abs(w1 - w2), first, second))
        if candidates:
            _, first, second = min(candidates, key=lambda x: x[0])
            return fnt, [(first, ""), (second, suffix)]

    fnt = font(font_path, 48)
    midpoint = len(body) // 2
    return fnt, [(body[:midpoint], ""), (body[midpoint:], suffix)]


def fit_manual_title(draw: ImageDraw.ImageDraw, title_lines: list[str], font_path: str, max_width: int = 1080):
    for size in range(78, 49, -2):
        fnt = font(font_path, size)
        rendered = []
        for idx, line in enumerate(title_lines):
            suffix = "PPT" if idx == len(title_lines) - 1 else ""
            rendered.append((line, suffix))
        if all(text_width(draw, body + suffix, fnt) <= max_width for body, suffix in rendered):
            return fnt, rendered
    fnt = font(font_path, 48)
    return fnt, [(line, "PPT" if idx == len(title_lines) - 1 else "") for idx, line in enumerate(title_lines)]


def rounded_shadow(base: Image.Image, box, radius: int, opacity: int = 85, blur: int = 18):
    shadow = Image.new("RGBA", base.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(shadow)
    x1, y1, x2, y2 = box
    d.rounded_rectangle((x1, y1 + 7, x2, y2 + 11), radius=radius, fill=(23, 92, 160, opacity))
    base.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(blur)))


def gradient_pill(size, left, top, right, bottom, radius):
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    grad = Image.new("RGBA", (right - left, bottom - top), (0, 0, 0, 0))
    gd = ImageDraw.Draw(grad)
    width = right - left
    for x in range(width):
        t = x / max(width - 1, 1)
        color = (
            int(76 * (1 - t) + 26 * t),
            int(168 * (1 - t) + 124 * t),
            int(246 * (1 - t) + 236 * t),
            248,
        )
        gd.line((x, 0, x, bottom - top), fill=color)
    mask = Image.new("L", grad.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, grad.width, grad.height), radius=radius, fill=255)
    layer.paste(grad, (left, top), mask)
    return layer


def draw_centered_segments(draw, y, segments, fonts, colors, canvas_width=1200):
    widths = [text_width(draw, s, f) for s, f in zip(segments, fonts)]
    x = (canvas_width - sum(widths)) / 2
    for value, fnt, color, width in zip(segments, fonts, colors, widths):
        draw.text((x, y), value, font=fnt, fill=color, stroke_width=1, stroke_fill=(255, 255, 255, 110))
        x += width


def split_label(draw, value: str, fnt: ImageFont.FreeTypeFont, max_width: float):
    if text_width(draw, value, fnt) <= max_width:
        return [value]
    candidates = []
    for split in range(1, len(value)):
        first, second = value[:split], value[split:]
        w1 = text_width(draw, first, fnt)
        w2 = text_width(draw, second, fnt)
        if w1 <= max_width and w2 <= max_width:
            candidates.append((abs(w1 - w2), first, second))
    if not candidates:
        return None
    _, first, second = min(candidates, key=lambda item: item[0])
    return [first, second]


def wrap_label(draw, value: str, fnt: ImageFont.FreeTypeFont, max_width: float, max_lines: int = 3):
    """Greedily wrap a source-derived section label without truncating it."""
    lines: list[str] = []
    current = ""
    for char in value:
        candidate = current + char
        if current and text_width(draw, candidate, fnt) > max_width:
            lines.append(current)
            current = char
        else:
            current = candidate
    if current:
        lines.append(current)
    if not lines or len(lines) > max_lines:
        return None
    if any(text_width(draw, line, fnt) > max_width for line in lines):
        return None
    return lines


def abbreviate_label(draw, value: str, fnt: ImageFont.FreeTypeFont, max_width: float) -> str:
    """Return a one-line, visibly abbreviated navigation label that fits."""
    suffix = "…"
    if text_width(draw, value, fnt) <= max_width:
        return value
    visible = ""
    for char in value:
        candidate = visible + char + suffix
        if visible and text_width(draw, candidate, fnt) > max_width:
            break
        visible += char
    # A CJK glyph at the fallback size is expected to fit, but retain a
    # deterministic last resort instead of failing an otherwise valid cover.
    return (visible or value[:1]) + suffix


def plan_point_layout(draw, points: list[str], font_path: str):
    count = len(points)
    metrics = LAYOUTS[count]
    segment_w = (NAV_BOX[2] - NAV_BOX[0]) / count
    available = segment_w - metrics["text_offset"] - 8
    base_size = metrics["point_size"]
    min_size = MIN_POINT_SIZES[count]

    # Reuse the original transparent component whenever one-line labels fit.
    for size in range(base_size, min_size - 1, -1):
        fnt = font(font_path, size)
        if all(text_width(draw, label, fnt) <= available for label in points):
            return {
                "mode": "component_reuse" if size == base_size else "font_adjusted",
                "font_size": size,
                "lines": [[label] for label in points],
                "nav_box": NAV_BOX,
                "center_y": 434,
                "component_reused": True,
            }

    # If a safe minimum font still overflows, grow the component vertically
    # and wrap to two lines instead of silently clipping the label.
    for size in range(min_size, 13, -1):
        fnt = font(font_path, size)
        lines = [split_label(draw, label, fnt, available) for label in points]
        if all(value is not None and len(value) <= 2 for value in lines):
            nav_box = (NAV_BOX[0], NAV_BOX[1], NAV_BOX[2], NAV_BOX[3] + 48)
            return {
                "mode": "component_resized",
                "font_size": size,
                "lines": lines,
                "nav_box": nav_box,
                "center_y": (nav_box[1] + nav_box[3]) // 2,
                "component_reused": False,
            }

    # Rare directory slides contain a full phrase instead of a short section
    # label. Preserve the real text and allow three compact lines rather than
    # failing the whole account or silently truncating the topic.
    # 7—9 栏本身已经分得很细，再把导航条加高就会压住主视觉，因此只缩字号不加高。
    for size in range(14, 11, -1):
        fnt = font(font_path, size)
        lines = [wrap_label(draw, label, fnt, available, max_lines=3) for label in points]
        if all(value is not None for value in lines):
            nav_box = NAV_BOX if count >= 7 else (NAV_BOX[0], NAV_BOX[1], NAV_BOX[2], NAV_BOX[3] + 96)
            return {
                "mode": "component_resized_3line",
                "font_size": size,
                "lines": lines,
                "nav_box": nav_box,
                "center_y": (nav_box[1] + nav_box[3]) // 2,
                "component_reused": False,
            }

    # LINT_COVER_LABEL_ABBREVIATED: navigation labels are presentation aids,
    # not the source title. Preserve the full source text in the layout report
    # while rendering a compact, explicit ellipsis form so one pathological
    # directory slide cannot block the whole account.
    fallback_size = 12
    fnt = font(font_path, fallback_size)
    abbreviated = [abbreviate_label(draw, label, fnt, available) for label in points]
    return {
        "mode": "label_abbreviated",
        "font_size": fallback_size,
        "lines": [[label] for label in abbreviated],
        "nav_box": NAV_BOX,
        "center_y": 434,
        "component_reused": True,
        "abbreviated_labels": [
            {"source": source, "displayed": displayed}
            for source, displayed in zip(points, abbreviated)
            if source != displayed
        ],
    }


def make_component_layer(count: int, nav_box, center_y: int):
    canvas = Image.new("RGBA", CANVAS, (0, 0, 0, 0))
    rounded_shadow(canvas, PILL_BOX, 44, opacity=70, blur=16)
    canvas.alpha_composite(gradient_pill(CANVAS, *PILL_BOX, radius=44))

    rounded_shadow(canvas, nav_box, 36, opacity=45, blur=14)
    draw = ImageDraw.Draw(canvas)
    draw.rounded_rectangle(nav_box, radius=36, fill=(255, 255, 255, 232), outline=(225, 240, 252, 245), width=2)
    segment_w = (nav_box[2] - nav_box[0]) / count
    metrics = LAYOUTS[count]
    separator_top = nav_box[1] + 26
    separator_bottom = nav_box[3] - 26
    for idx in range(count):
        sx = nav_box[0] + idx * segment_w
        if idx:
            draw.line((sx, separator_top, sx, separator_bottom), fill=(118, 169, 212, 165), width=2)
        cx = sx + metrics["badge_offset"]
        outer, inner = metrics["outer"], metrics["inner"]
        draw.ellipse((cx - outer, center_y - outer, cx + outer, center_y + outer), fill=(210, 235, 254, 255))
        draw.ellipse((cx - inner, center_y - inner, cx + inner, center_y + inner), fill=(65, 153, 232, 255))
    return canvas


def make_cover(item: dict, out_dir: Path, component_dir: Path, bold_font_path: str, regular_font_path: str) -> Path:
    display_title = item.get("display_title") or item.get("title")
    if not display_title:
        raise ValueError("Each cover item requires display_title (or legacy title).")
    project_name = item.get("project_name") or display_title

    background = Image.open(item["background"]).convert("RGB")
    background = ImageOps.fit(background, CANVAS, method=Image.Resampling.LANCZOS, centering=(0.5, 0.5)).convert("RGBA")

    # A very soft veil keeps titles consistently readable across all generated bases.
    veil = Image.new("RGBA", CANVAS, (255, 255, 255, 0))
    vd = ImageDraw.Draw(veil)
    for y in range(0, 550):
        alpha = int(72 * (1 - y / 550))
        vd.line((0, y, CANVAS[0], y), fill=(255, 255, 255, alpha))
    background.alpha_composite(veil)

    draw = ImageDraw.Draw(background)
    if item.get("title_lines"):
        title_font, lines = fit_manual_title(draw, item["title_lines"], bold_font_path)
    else:
        title_font, lines = fit_title(draw, display_title, bold_font_path)
    line_height = title_font.size + 10
    # Keep two-line titles firmly above the subtitle pill; Pillow's glyph box
    # extends below the nominal point size, so visual placement is explicit.
    title_y = 38 if len(lines) == 2 else 112

    for i, (body, suffix) in enumerate(lines):
        y = title_y + i * line_height
        body_w = text_width(draw, body, title_font)
        suffix_w = text_width(draw, suffix, title_font)
        x = (CANVAS[0] - body_w - suffix_w) / 2
        draw.text((x + 2, y + 3), body, font=title_font, fill=(255, 255, 255, 185), stroke_width=5, stroke_fill=(255, 255, 255, 160))
        draw.text((x, y), body, font=title_font, fill=NAVY)
        if suffix:
            sx = x + body_w
            draw.text((sx + 2, y + 3), suffix, font=title_font, fill=(255, 255, 255, 185), stroke_width=5, stroke_fill=(255, 255, 255, 160))
            draw.text((sx, y), suffix, font=title_font, fill=ACCENT)

    points = item["points"]
    count = len(points)
    if count not in LAYOUTS:
        raise ValueError(f"points must contain 3-9 items; got {count}: {display_title}")

    layout = plan_point_layout(draw, points, bold_font_path)
    component_path = component_dir / f"sections_{count}.png"
    # 3—6 栏复用既有透明组件；7—9 栏没有预制组件时按同一套样式现场绘制
    if layout["component_reused"] and component_path.exists():
        component = Image.open(component_path).convert("RGBA")
        if component.size != CANVAS:
            raise ValueError(f"Component must be {CANVAS[0]}x{CANVAS[1]}: {component_path}")
    else:
        component = make_component_layer(count, layout["nav_box"], layout["center_y"])
        layout["component_reused"] = False
    background.alpha_composite(component)

    draw = ImageDraw.Draw(background)
    sub_font = font(bold_font_path, 45)
    count_font = font(bold_font_path, 54)
    draw_centered_segments(
        draw,
        277,
        ["重点梳理", str(count), "部分内容"],
        [sub_font, count_font, sub_font],
        [(255, 255, 255, 255), YELLOW, (255, 255, 255, 255)],
    )

    metrics = LAYOUTS[count]
    nav_box = layout["nav_box"]
    segment_w = (nav_box[2] - nav_box[0]) / count
    number_font = font(bold_font_path, metrics["number_size"])
    point_font = font(bold_font_path, layout["font_size"])
    for idx, label in enumerate(points):
        sx = nav_box[0] + idx * segment_w
        cx, cy = sx + metrics["badge_offset"], layout["center_y"]
        draw.text((cx, cy - 1), str(idx + 1), font=number_font, fill="white", anchor="mm")

        tx = sx + metrics["text_offset"]
        label_lines = layout["lines"][idx]
        if len(label_lines) == 1:
            draw.text((tx, cy - 1), label_lines[0], font=point_font, fill=(17, 83, 150, 255), anchor="lm")
        else:
            value = "\n".join(label_lines)
            box = draw.multiline_textbbox((0, 0), value, font=point_font, spacing=2)
            height = box[3] - box[1]
            draw.multiline_text((tx, cy - height / 2 - box[1]), value, font=point_font, spacing=2, fill=(17, 83, 150, 255))

    out_dir.mkdir(parents=True, exist_ok=True)
    out_path = out_dir / item["filename"]
    background.convert("RGB").save(out_path, quality=96, dpi=(144, 144))
    report = {
        "schema_version": 2,
        "project_name": project_name,
        "display_title": display_title,
        "title": display_title,
        "point_count": count,
        "points": points,
        "displayed_points": ["".join(lines) for lines in layout["lines"]],
        "layout_mode": layout["mode"],
        "component_reused": layout["component_reused"],
        "font_size": layout["font_size"],
        "nav_box": list(layout["nav_box"]),
        "wrapped_labels": [lines for lines in layout["lines"] if len(lines) > 1],
        "lints": ["LINT_COVER_LABEL_ABBREVIATED"] if layout.get("abbreviated_labels") else [],
        "abbreviated_labels": layout.get("abbreviated_labels", []),
    }
    out_path.with_suffix(".layout.json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return out_path


def main():
    parser = argparse.ArgumentParser(description="Build deterministic medical PPT covers from reusable text-free bases.")
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--component-dir", type=Path, default=DEFAULT_COMPONENT_DIR)
    parser.add_argument("--bold-font", default=r"C:\Windows\Fonts\msyhbd.ttc")
    parser.add_argument("--regular-font", default=r"C:\Windows\Fonts\msyh.ttc")
    args = parser.parse_args()

    manifest = json.loads(args.manifest.read_text(encoding="utf-8-sig"))
    if isinstance(manifest, list):
        items = manifest
    elif isinstance(manifest, dict) and isinstance(manifest.get("items"), list):
        items = manifest["items"]
    else:
        raise ValueError("Cover manifest must be a JSON array or an object containing an 'items' array")
    for item in items:
        path = make_cover(item, args.out_dir, args.component_dir, args.bold_font, args.regular_font)
        print(path)


if __name__ == "__main__":
    main()
