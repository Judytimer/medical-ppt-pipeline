import argparse
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont, ImageOps


parser = argparse.ArgumentParser()
parser.add_argument("source", nargs="?", type=Path, default=Path(r"F:\医疗\医护资料\assets\cover-backgrounds\20261024-v1"))
parser.add_argument("--output", type=Path)
args = parser.parse_args()

source = args.source
paths = sorted(source.glob("*.png"))
if not paths:
    raise SystemExit(f"No PNG files found in {source}")
thumb_w, thumb_h, label_h, cols = 285, 380, 44, 4
rows = (len(paths) + cols - 1) // cols
sheet = Image.new("RGB", (cols * 300, rows * (thumb_h + label_h)), "white")
draw = ImageDraw.Draw(sheet)
font = ImageFont.truetype(r"C:\Windows\Fonts\msyh.ttc", 20)

for idx, path in enumerate(paths):
    row, col = divmod(idx, cols)
    x, y = col * 300 + 7, row * (thumb_h + label_h)
    image = Image.open(path).convert("RGB")
    image = ImageOps.fit(image, (thumb_w, thumb_h), method=Image.Resampling.LANCZOS)
    sheet.paste(image, (x, y))
    label = path.stem
    box = draw.textbbox((0, 0), label, font=font)
    draw.text((col * 300 + (300 - (box[2] - box[0])) / 2, y + thumb_h + 8), label, font=font, fill=(18, 73, 128))

out = args.output or (source / "底图库总览.jpg")
out.parent.mkdir(parents=True, exist_ok=True)
sheet.save(out, quality=92)
print(out)
