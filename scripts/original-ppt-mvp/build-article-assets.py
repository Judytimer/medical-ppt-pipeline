from __future__ import annotations

import argparse
import html
import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


FONT_REGULAR = Path(r"C:\Windows\Fonts\msyh.ttc")
FONT_BOLD = Path(r"C:\Windows\Fonts\msyhbd.ttc")


def load_font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(str(FONT_BOLD if bold else FONT_REGULAR), size=size)


def load_slides(slide_dir: Path) -> list[Image.Image]:
    files = sorted(slide_dir.glob("*.PNG")) or sorted(slide_dir.glob("*.png"))
    if len(files) != 9:
        raise ValueError(f"Expected 9 rendered slide images, found {len(files)} in {slide_dir}")
    return [Image.open(path).convert("RGB") for path in files]


def build_long_scroll(slides: list[Image.Image], output: Path) -> dict:
    selected = [1, 3, 4, 5, 6, 7, 9]
    width = 1200
    panel_height = 675
    gap = 18
    canvas = Image.new("RGB", (width, len(selected) * panel_height + (len(selected) - 1) * gap), "#EDF6FA")
    y = 0
    for page in selected:
        frame = slides[page - 1].resize((width, panel_height), Image.Resampling.LANCZOS)
        canvas.paste(frame, (0, y))
        y += panel_height + gap
    output.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(output, optimize=True)
    return {"mode": "A", "pages": selected, "width": width, "height": canvas.height, "path": str(output)}


def build_nine_grid(slides: list[Image.Image], titles: list[str], output: Path) -> dict:
    width, height = 1200, 1600
    canvas = Image.new("RGB", (width, height), "#EDF6FA")
    draw = ImageDraw.Draw(canvas)
    draw.text((48, 34), "静脉炎的识别与护理", font=load_font(42, True), fill="#123B5D")
    draw.text((48, 96), "九宫格索引 · 9页可编辑课件", font=load_font(22), fill="#60778A")

    margin_x = 42
    cell_w = 356
    cell_h = 430
    gap_x = 24
    start_y = 160
    thumb_h = 200
    for idx, (slide, title) in enumerate(zip(slides, titles, strict=True)):
        row, col = divmod(idx, 3)
        x = margin_x + col * (cell_w + gap_x)
        y = start_y + row * cell_h
        draw.rounded_rectangle((x, y, x + cell_w, y + 286), radius=18, fill="#FFFFFF", outline="#B8D9E8", width=2)
        thumb = slide.resize((cell_w - 16, thumb_h), Image.Resampling.LANCZOS)
        canvas.paste(thumb, (x + 8, y + 8))
        draw.text((x + 12, y + 222), f"{idx + 1:02d}", font=load_font(22, True), fill="#1477B8")
        safe_title = title if len(title) <= 15 else title[:14] + "…"
        draw.text((x + 66, y + 222), safe_title, font=load_font(19, True), fill="#193247")

    draw.text((48, 1518), "本地预览，不自动发布 · 医学内容需人工确认", font=load_font(20), fill="#60778A")
    output.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(output, optimize=True)
    return {"mode": "D", "pages": list(range(1, 10)), "width": width, "height": height, "path": str(output)}


def write_html(content: dict, output_dir: Path) -> Path:
    titles = content["title_candidates"]
    slides = content["slides"]
    items = "\n".join(
        f'<li><strong>{i + 1:02d}</strong> {html.escape(item["title"])}</li>'
        for i, item in enumerate(slides)
    )
    candidates = "\n".join(f"<li>{html.escape(title)}</li>" for title in titles)
    page = f"""<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>{html.escape(titles[0])} · 本地文章预览</title>
<style>
body{{margin:0;background:#eef6fa;color:#193247;font-family:'Microsoft YaHei',sans-serif;line-height:1.7}}
main{{max-width:980px;margin:0 auto;background:#fff;padding:48px 56px 80px}}
h1{{font-size:38px;color:#123b5d;margin:0 0 12px}}h2{{margin-top:44px;color:#1477b8}}
.meta{{color:#60778a}}.warning{{background:#fff5de;border-left:5px solid #c77700;padding:16px 20px}}
img{{width:100%;height:auto;display:block;margin:18px 0 42px;border:1px solid #b8d9e8}}
ol{{padding-left:26px}}.grid-list{{columns:2}}
</style></head><body><main>
<p class="meta">公众号文章本地预览 · 不上传、不发布</p>
<h1>{html.escape(titles[0])}</h1>
<p>这份课件围绕静脉炎的识别、护理评估与发现异常后的处理重新编排。内容来源于原始课件，分级与冷热敷部分保留人工核对标记。</p>
<div class="warning">医学提示：正式教学或临床使用前，请核对现行机构规范与参考标准。</div>
<h2>标题候选</h2><ol>{candidates}</ol>
<h2>A · 连屏长卷</h2><img src="collages/A_long-scroll.png" alt="连屏长卷预览">
<h2>D · 九宫格索引</h2><img src="collages/D_nine-grid-index.png" alt="九宫格索引预览">
<h2>课件目录</h2><ol class="grid-list">{items}</ol>
<p class="meta">GIF：本轮未找到账号品牌 GIF 配置，因此没有生成或伪造品牌 GIF。接口保留 15 天 TTL。</p>
</main></body></html>"""
    path = output_dir / "article-preview.html"
    path.write_text(page, encoding="utf-8")
    return path


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--slides", required=True, type=Path)
    parser.add_argument("--content", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()

    content = json.loads(args.content.read_text(encoding="utf-8-sig"))
    slides = load_slides(args.slides)
    raw_dir = args.output / "raw"
    raw_dir.mkdir(parents=True, exist_ok=True)
    mode_a = build_long_scroll(slides, raw_dir / "A_long-scroll.png")
    mode_d = build_nine_grid(slides, [item["title"] for item in content["slides"]], raw_dir / "D_nine-grid-index.png")
    html_path = write_html(content, args.output)

    manifest = {
        "schema_version": "1.0",
        "title_candidates": content["title_candidates"],
        "modes_built": [mode_a, mode_d],
        "reserved_modes": {
            "B": "重点页放大，接口保留，MVP未重建",
            "C": "横滑卡片，接口保留，MVP未重建"
        },
        "gif_cache": {
            "ttl_days": 15,
            "status": "NOT_CONFIGURED",
            "account_id": None,
            "reused": False,
            "reason": "No account brand GIF or account profile was present in the current project configuration."
        },
        "html": str(html_path)
    }
    (args.output / "article-assets.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    (args.output / "gif-cache.json").write_text(json.dumps(manifest["gif_cache"], ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({"status": "BUILT", "mode_a": mode_a, "mode_d": mode_d, "html": str(html_path)}, ensure_ascii=False))


if __name__ == "__main__":
    main()
