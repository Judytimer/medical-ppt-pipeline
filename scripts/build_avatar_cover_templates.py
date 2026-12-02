from __future__ import annotations

import argparse
import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps


CANVAS = (1200, 1600)
NAVY = (8, 42, 76, 255)
NAVY_2 = (13, 61, 104, 255)
IVORY = (250, 244, 231, 255)
PAPER = (255, 249, 238, 255)
MINT = (112, 207, 176, 255)
ORANGE = (255, 132, 27, 255)
CORAL = (217, 76, 45, 255)
FONT_BOLD = Path(r"C:\Windows\Fonts\msyhbd.ttc")
FONT_REGULAR = Path(r"C:\Windows\Fonts\msyh.ttc")


def _font(path: Path, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(str(path), size=size)


def _vertical_gradient(top: tuple[int, int, int], bottom: tuple[int, int, int]) -> Image.Image:
    image = Image.new("RGBA", CANVAS, top + (255,))
    draw = ImageDraw.Draw(image)
    for y in range(CANVAS[1]):
        t = y / max(CANVAS[1] - 1, 1)
        color = tuple(int(a * (1 - t) + b * t) for a, b in zip(top, bottom)) + (255,)
        draw.line((0, y, CANVAS[0], y), fill=color)
    return image


def _paste_masked(
    base: Image.Image,
    source: Image.Image,
    box: tuple[int, int, int, int],
    *,
    shape: str,
    border: int = 10,
    border_color: tuple[int, int, int, int] = ORANGE,
    centering: tuple[float, float] = (0.5, 0.38),
) -> None:
    x1, y1, x2, y2 = box
    size = (x2 - x1, y2 - y1)
    fitted = ImageOps.fit(source.convert("RGB"), size, Image.Resampling.LANCZOS, centering=centering).convert("RGBA")
    mask = Image.new("L", size, 0)
    md = ImageDraw.Draw(mask)
    if shape == "circle":
        md.ellipse((0, 0, size[0] - 1, size[1] - 1), fill=255)
    elif shape == "arch":
        radius = min(size[0] // 2, 190)
        md.rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), radius=radius, fill=255)
        md.rectangle((0, radius, size[0] - 1, size[1] - 1), fill=255)
    else:
        md.rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), radius=54, fill=255)

    shadow = Image.new("RGBA", CANVAS, (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    if shape == "circle":
        sd.ellipse((x1 + 10, y1 + 18, x2 + 10, y2 + 18), fill=(0, 0, 0, 88))
    else:
        sd.rounded_rectangle((x1 + 10, y1 + 18, x2 + 10, y2 + 18), radius=60, fill=(0, 0, 0, 75))
    base.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(20)))

    if border:
        bd = ImageDraw.Draw(base)
        outer = (x1 - border, y1 - border, x2 + border, y2 + border)
        if shape == "circle":
            bd.ellipse(outer, fill=border_color)
        else:
            bd.rounded_rectangle(outer, radius=64, fill=border_color)
    base.paste(fitted, (x1, y1), mask)


def _label(draw: ImageDraw.ImageDraw, box: tuple[int, int, int, int], text: str, *, fill=ORANGE) -> None:
    draw.rounded_rectangle(box, radius=30, fill=fill)
    fnt = _font(FONT_BOLD, 34)
    draw.text(((box[0] + box[2]) / 2, (box[1] + box[3]) / 2 - 1), text, font=fnt, fill="white", anchor="mm")


def build_guide(avatar: Image.Image) -> Image.Image:
    base = _vertical_gradient((13, 63, 106), (5, 35, 67))
    draw = ImageDraw.Draw(base)
    draw.polygon([(0, 1070), (1200, 780), (1200, 1600), (0, 1600)], fill=IVORY)
    draw.polygon([(0, 1180), (1200, 890), (1200, 970), (0, 1260)], fill=ORANGE)
    draw.polygon([(0, 1260), (1200, 970), (1200, 1600), (0, 1600)], fill=PAPER)
    draw.arc((430, 410, 1380, 1360), 195, 342, fill=ORANGE, width=26)
    _label(draw, (68, 88, 318, 160), "护理专题")
    issue_font = _font(FONT_REGULAR, 28)
    draw.text((1080, 110), "VOL. 01", font=issue_font, fill=(255, 255, 255, 210), anchor="rm")
    _paste_masked(base, avatar, (620, 650, 1125, 1155), shape="circle", border=13)
    draw = ImageDraw.Draw(base)
    draw.line((68, 825, 278, 825), fill=ORANGE, width=14)
    draw.ellipse((1015, 1350, 1125, 1460), fill=ORANGE)
    # Draw the bolt geometrically. The fixed CJK font does not contain the
    # emoji glyph and would otherwise render a tofu square on some machines.
    draw.polygon(
        [(1060, 1368), (1090, 1368), (1076, 1398), (1100, 1398), (1053, 1443), (1064, 1410), (1042, 1410)],
        fill="white",
    )
    return base


def build_case(avatar: Image.Image) -> Image.Image:
    base = _vertical_gradient((7, 43, 78), (4, 31, 58))
    layer = Image.new("RGBA", CANVAS, (0, 0, 0, 0))
    ld = ImageDraw.Draw(layer)
    ld.rounded_rectangle((42, 58, 1158, 1540), radius=54, fill=(0, 0, 0, 72))
    layer = layer.filter(ImageFilter.GaussianBlur(18))
    base.alpha_composite(layer)
    draw = ImageDraw.Draw(base)
    draw.rounded_rectangle((32, 38, 1145, 1515), radius=50, fill=PAPER, outline=(233, 218, 190, 255), width=4)
    draw.rounded_rectangle((810, 20, 1080, 82), radius=20, fill=ORANGE)
    draw.rounded_rectangle((72, 92, 425, 205), radius=22, outline=CORAL, width=8)
    stamp_font = _font(FONT_BOLD, 46)
    draw.text((248, 148), "病例复盘", font=stamp_font, fill=CORAL, anchor="mm")
    draw.line((86, 700, 650, 700), fill=(213, 199, 171, 255), width=4)
    ecg = [(88, 760), (185, 760), (215, 720), (250, 825), (294, 662), (335, 760), (410, 760), (448, 718), (492, 802), (530, 760), (650, 760)]
    draw.line(ecg, fill=NAVY_2, width=8, joint="curve")
    _paste_masked(base, avatar, (700, 500, 1090, 1005), shape="rounded", border=9, border_color=(235, 179, 81, 255))
    tab_y = 1275
    tab_font = _font(FONT_BOLD, 26)
    for idx, (x, color, label) in enumerate(
        ((82, MINT, "01 病史资料"), (360, (239, 230, 209, 255), "02 护理评估"), (660, ORANGE, "03 关键问题"))
    ):
        draw.rounded_rectangle((x, tab_y + idx * 2, x + 330, tab_y + 90 + idx * 2), radius=24, fill=color)
        draw.text((x + 165, tab_y + 45 + idx * 2), label, font=tab_font, fill=NAVY, anchor="mm")
    draw.rounded_rectangle((56, 1340, 1125, 1515), radius=32, fill=(244, 228, 198, 255))
    # Deterministic paperclip approximation; no variable content.
    draw.arc((65, 20, 180, 210), 80, 285, fill=(145, 151, 155, 255), width=15)
    draw.arc((90, 45, 155, 170), 80, 285, fill=(188, 193, 196, 255), width=9)
    return base


def build_scene(avatar: Image.Image) -> Image.Image:
    base = Image.new("RGBA", CANVAS, IVORY)
    draw = ImageDraw.Draw(base)
    draw.polygon([(720, 0), (1200, 0), (1200, 1600), (430, 1600)], fill=NAVY)
    # Abstract corridor lights on the dark side.
    for idx, (y, w) in enumerate(((100, 290), (240, 210), (380, 150), (520, 105))):
        x = 945 - w // 2
        glow = Image.new("RGBA", CANVAS, (0, 0, 0, 0))
        gd = ImageDraw.Draw(glow)
        gd.rounded_rectangle((x, y, x + w, y + 28), radius=14, fill=(181, 221, 246, 190 - idx * 20))
        base.alpha_composite(glow.filter(ImageFilter.GaussianBlur(10)))
    draw = ImageDraw.Draw(base)
    _label(draw, (54, 78, 355, 155), "临床情景课", fill=(218, 83, 18, 255))
    # Keep the decorative arc outside the fixed title box (x <= 610).
    draw.arc((640, 410, 1500, 1390), 145, 350, fill=ORANGE, width=28)
    _paste_masked(base, avatar, (650, 510, 1130, 1130), shape="arch", border=11)
    draw = ImageDraw.Draw(base)
    draw.ellipse((930, 185, 1115, 370), fill=ORANGE)
    question = _font(FONT_BOLD, 116)
    draw.text((1022, 275), "?", font=question, fill="white", anchor="mm")
    ecg = [(0, 1110), (95, 1110), (125, 1065), (160, 1170), (208, 965), (245, 1110), (360, 1110), (405, 1060), (450, 1160), (500, 1110), (615, 1110)]
    draw.line(ecg, fill=ORANGE, width=10, joint="curve")
    return base


def build_templates(source_path: Path, out_dir: Path) -> dict[str, Path]:
    if not source_path.is_file():
        raise FileNotFoundError(f"Missing avatar source: {source_path}")
    avatar = Image.open(source_path).convert("RGB")
    out_dir.mkdir(parents=True, exist_ok=True)
    builders = {"guide": build_guide, "case": build_case, "scene": build_scene}
    outputs: dict[str, Path] = {}
    for name, builder in builders.items():
        output = out_dir / f"{name}.png"
        builder(avatar).convert("RGB").save(output, quality=96, dpi=(144, 144))
        outputs[name] = output
    metadata = {
        "schema_version": 1,
        "status": "EXPERIMENTAL_ONLY",
        "source": str(source_path.resolve()),
        "canvas": list(CANVAS),
        "templates": {name: path.name for name, path in outputs.items()},
        "note": "Text-free prototype masters. Not approved for pending/archive installation.",
    }
    (out_dir / "templates.json").write_text(json.dumps(metadata, ensure_ascii=False, indent=2), encoding="utf-8")
    return outputs


def main() -> None:
    parser = argparse.ArgumentParser(description="Build deterministic text-free avatar cover prototype masters.")
    parser.add_argument("--avatar", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()
    outputs = build_templates(args.avatar, args.out_dir)
    print(json.dumps({"status": "PASS", "templates": {k: str(v) for k, v in outputs.items()}}, ensure_ascii=False))


if __name__ == "__main__":
    main()
