from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageFont, ImageOps


CANVAS = (1200, 510)
NAVY = (19, 48, 84, 255)
BLUE = (35, 112, 195, 255)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest().upper()


def font(path: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size=size)


def text_width(draw: ImageDraw.ImageDraw, value: str, fnt: ImageFont.FreeTypeFont) -> int:
    box = draw.textbbox((0, 0), value, font=fnt)
    return int(box[2] - box[0])


def wrap_title(draw: ImageDraw.ImageDraw, value: str, fnt: ImageFont.FreeTypeFont, max_width: int) -> list[str]:
    lines: list[str] = []
    current = ""
    for character in value.strip():
        candidate = current + character
        if current and text_width(draw, candidate, fnt) > max_width:
            lines.append(current)
            current = character
        else:
            current = candidate
    if current:
        lines.append(current)
    return lines


def fit_title(draw: ImageDraw.ImageDraw, value: str, font_path: str) -> tuple[ImageFont.FreeTypeFont, list[str]]:
    for size in range(72, 43, -2):
        candidate = font(font_path, size)
        lines = wrap_title(draw, value, candidate, 520)
        if len(lines) <= 3:
            return candidate, lines
    candidate = font(font_path, 42)
    lines = wrap_title(draw, value, candidate, 520)
    if len(lines) > 3:
        raise ValueError(f"Landscape title cannot fit without truncation: {value}")
    return candidate, lines


def average_color(image: Image.Image) -> tuple[int, int, int]:
    sample = image.crop((0, 0, image.width, max(1, int(image.height * 0.32)))).resize((1, 1), Image.Resampling.LANCZOS)
    return tuple(int(v) for v in sample.getpixel((0, 0))[:3])


def make_cover(item: dict, out_dir: Path, bold_font_path: str, regular_font_path: str) -> Path:
    display_title = str(item.get("display_title") or item.get("title") or "").strip()
    if not display_title:
        raise ValueError("Each cover item requires display_title (or legacy title).")
    background_path = Path(str(item["background"]))
    source = Image.open(background_path).convert("RGB")
    base_color = average_color(source)

    # Recompose the approved portrait artwork for a wide cover instead of
    # stretching it.  The lower-centred crop keeps the account character and
    # specialty illustration, while the left veil creates a stable title zone.
    artwork = ImageOps.fit(
        source,
        (760, CANVAS[1]),
        method=Image.Resampling.LANCZOS,
        centering=(0.52, 0.70),
    )
    artwork = ImageEnhance.Contrast(artwork).enhance(1.03)
    canvas = Image.new("RGBA", CANVAS, (*base_color, 255))
    blurred = ImageOps.fit(source, CANVAS, method=Image.Resampling.LANCZOS, centering=(0.5, 0.64)).filter(
        ImageFilter.GaussianBlur(26)
    )
    canvas.alpha_composite(blurred.convert("RGBA"))
    canvas.alpha_composite(artwork.convert("RGBA"), (440, 0))

    veil = Image.new("RGBA", CANVAS, (0, 0, 0, 0))
    veil_draw = ImageDraw.Draw(veil)
    for x in range(0, 760):
        if x <= 430:
            alpha = 244
        else:
            alpha = max(0, int(244 * (1 - (x - 430) / 330)))
        veil_draw.line((x, 0, x, CANVAS[1]), fill=(255, 255, 255, alpha))
    canvas.alpha_composite(veil)

    draw = ImageDraw.Draw(canvas)
    account_id = str(item.get("account_id") or "护理课件").strip()
    label_font = font(regular_font_path, 25)
    label_text = f"{account_id} · 临床护理课件"
    label_w = text_width(draw, label_text, label_font)
    draw.rounded_rectangle((48, 42, 48 + label_w + 36, 88), radius=22, fill=(255, 255, 255, 220), outline=(35, 112, 195, 80), width=2)
    draw.text((66, 51), label_text, font=label_font, fill=BLUE)

    title_font, title_lines = fit_title(draw, display_title, bold_font_path)
    line_gap = 8
    line_height = title_font.size + line_gap
    title_y = 126 if len(title_lines) <= 2 else 104
    for index, line in enumerate(title_lines):
        y = title_y + index * line_height
        draw.text((51, y + 3), line, font=title_font, fill=(255, 255, 255, 210), stroke_width=4, stroke_fill=(255, 255, 255, 190))
        draw.text((48, y), line, font=title_font, fill=NAVY)

    suffix_font = font(bold_font_path, 27)
    point_count = len(item.get("points") or [])
    footer = f"PPT  ·  重点梳理 {point_count} 部分内容"
    footer_y = 433
    draw.rounded_rectangle((48, footer_y - 8, 420, footer_y + 43), radius=18, fill=(19, 48, 84, 224))
    draw.text((68, footer_y), footer, font=suffix_font, fill=(255, 255, 255, 255))
    draw.rectangle((48, 101, 128, 108), fill=BLUE)

    out_dir.mkdir(parents=True, exist_ok=True)
    out_path = out_dir / str(item["filename"])
    canvas.convert("RGB").save(out_path, quality=96, dpi=(144, 144))
    report = {
        "schema": "medical_landscape_cover_v1",
        "status": "PASS",
        "project_name": str(item.get("project_name") or display_title),
        "display_title": display_title,
        "title_lines": title_lines,
        "title_font_size": title_font.size,
        "account_id": account_id,
        "point_count": point_count,
        "canvas": list(CANVAS),
        "source_background": str(background_path.resolve()),
        "source_background_sha256": sha256(background_path),
        "output_sha256": sha256(out_path),
        "layout_mode": "left_title_right_recomposed_artwork",
        "truncated": False,
    }
    out_path.with_suffix(".layout.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    return out_path


def main() -> int:
    parser = argparse.ArgumentParser(description="Build 1200x510 companions for approved medical portrait cover masters.")
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--bold-font", default=r"C:\Windows\Fonts\msyhbd.ttc")
    parser.add_argument("--regular-font", default=r"C:\Windows\Fonts\msyh.ttc")
    args = parser.parse_args()

    payload = json.loads(args.manifest.read_text(encoding="utf-8-sig"))
    items = payload.get("items", payload if isinstance(payload, list) else [])
    if not items:
        raise ValueError("Manifest has no cover items.")
    outputs = [make_cover(item, args.out_dir, args.bold_font, args.regular_font) for item in items]
    print(json.dumps({"status": "PASS", "count": len(outputs), "out_dir": str(args.out_dir.resolve())}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
