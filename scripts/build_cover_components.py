from pathlib import Path

from PIL import Image, ImageDraw, ImageFont, ImageFilter

from build_medical_covers import (
    CANVAS,
    LAYOUTS,
    NAV_BOX,
    PILL_BOX,
    YELLOW,
    gradient_pill,
    rounded_shadow,
)


ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "assets" / "cover-components" / "20261024-v1"
BOLD = r"C:\Windows\Fonts\msyhbd.ttc"


def make_component(count: int) -> Path:
    canvas = Image.new("RGBA", CANVAS, (0, 0, 0, 0))
    rounded_shadow(canvas, PILL_BOX, 44, opacity=70, blur=16)
    canvas.alpha_composite(gradient_pill(CANVAS, *PILL_BOX, radius=44))

    rounded_shadow(canvas, NAV_BOX, 36, opacity=45, blur=14)
    draw = ImageDraw.Draw(canvas)
    draw.rounded_rectangle(NAV_BOX, radius=36, fill=(255, 255, 255, 232), outline=(225, 240, 252, 245), width=2)

    segment_w = (NAV_BOX[2] - NAV_BOX[0]) / count
    metrics = LAYOUTS[count]
    for idx in range(count):
        sx = NAV_BOX[0] + idx * segment_w
        if idx:
            draw.line((sx, 408, sx, 461), fill=(118, 169, 212, 165), width=2)
        cx, cy = sx + metrics["badge_offset"], 434
        outer, inner = metrics["outer"], metrics["inner"]
        draw.ellipse((cx - outer, cy - outer, cx + outer, cy + outer), fill=(210, 235, 254, 255))
        draw.ellipse((cx - inner, cy - inner, cx + inner, cy + inner), fill=(65, 153, 232, 255))

    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / f"sections_{count}.png"
    canvas.save(path)
    return path


def add_preview_text(canvas: Image.Image, count: int):
    draw = ImageDraw.Draw(canvas)
    sub_font = ImageFont.truetype(BOLD, 45)
    count_font = ImageFont.truetype(BOLD, 54)
    segments = ["重点梳理", str(count), "部分内容"]
    fonts = [sub_font, count_font, sub_font]
    colors = [(255, 255, 255, 255), YELLOW, (255, 255, 255, 255)]
    widths = [draw.textbbox((0, 0), text, font=fnt)[2] for text, fnt in zip(segments, fonts)]
    x = (CANVAS[0] - sum(widths)) / 2
    for text, fnt, color, width in zip(segments, fonts, colors, widths):
        draw.text((x, 277), text, font=fnt, fill=color)
        x += width

    metrics = LAYOUTS[count]
    segment_w = (NAV_BOX[2] - NAV_BOX[0]) / count
    for idx in range(count):
        sx = NAV_BOX[0] + idx * segment_w
        cx, cy = sx + metrics["badge_offset"], 434
        number_font = ImageFont.truetype(BOLD, metrics["number_size"])
        point_font = ImageFont.truetype(BOLD, metrics["point_size"])
        draw.text((cx, cy - 1), str(idx + 1), font=number_font, fill="white", anchor="mm")
        draw.text((sx + metrics["text_offset"], cy - 1), f"栏目{idx + 1}", font=point_font, fill=(17, 83, 150, 255), anchor="lm")


def make_preview(paths: list[Path]):
    preview = Image.new("RGB", (1200, 780), (239, 248, 255))
    draw = ImageDraw.Draw(preview)
    label_font = ImageFont.truetype(BOLD, 28)
    for idx, path in enumerate(paths):
        count = idx + 3
        component = Image.open(path).convert("RGBA")
        demonstration = Image.new("RGBA", CANVAS, (241, 249, 255, 255))
        demonstration.alpha_composite(component)
        add_preview_text(demonstration, count)
        crop = demonstration.crop((0, 235, 1200, 520)).resize((570, 135), Image.Resampling.LANCZOS)
        col, row = idx % 2, idx // 2
        x, y = 15 + col * 600, 70 + row * 350
        preview.paste(crop.convert("RGB"), (x, y + 50))
        draw.text((x, y), f"{count}部分组件", font=label_font, fill=(4, 65, 139))
    preview.save(OUT / "组件总览.png")


if __name__ == "__main__":
    generated = [make_component(count) for count in range(3, 7)]
    make_preview(generated)
    for path in generated:
        print(path)
