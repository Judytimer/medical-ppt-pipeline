#!/usr/bin/env python3
"""Render an original preview deck from cached content.json.

This intentionally creates PNG previews only. It never creates or edits PPTX files.
Each slide is deterministic and cached by the hash of its structured slide spec.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import time
from pathlib import Path
from typing import Iterable

from PIL import Image, ImageDraw, ImageFont


W, H = 1600, 900
RENDERER_VERSION = "c2-critical-editorial-1.2"


def hex_color(value: str) -> tuple[int, int, int]:
    value = value.lstrip("#")
    return tuple(int(value[i : i + 2], 16) for i in (0, 2, 4))


FONT_REGULAR = Path(r"C:\Windows\Fonts\msyh.ttc")
FONT_BOLD = Path(r"C:\Windows\Fonts\msyhbd.ttc")
FONT_NUMERIC = FONT_BOLD


def font(size: int, bold: bool = False, numeric: bool = False) -> ImageFont.FreeTypeFont:
    path = FONT_NUMERIC if numeric else (FONT_BOLD if bold else FONT_REGULAR)
    return ImageFont.truetype(str(path), size=size)


def text_size(draw: ImageDraw.ImageDraw, value: str, f: ImageFont.FreeTypeFont) -> tuple[int, int]:
    box = draw.textbbox((0, 0), value, font=f)
    return box[2] - box[0], box[3] - box[1]


def wrap_text(draw: ImageDraw.ImageDraw, value: str, f: ImageFont.FreeTypeFont, max_width: int) -> list[str]:
    lines: list[str] = []
    for paragraph in str(value).splitlines() or [""]:
        current = ""
        for ch in paragraph:
            candidate = current + ch
            if current and text_size(draw, candidate, f)[0] > max_width:
                lines.append(current)
                current = ch
            else:
                current = candidate
        lines.append(current)
    return lines


def draw_wrapped(
    draw: ImageDraw.ImageDraw,
    xy: tuple[int, int],
    value: str,
    f: ImageFont.FreeTypeFont,
    fill: tuple[int, int, int],
    max_width: int,
    line_gap: int = 10,
    max_lines: int | None = None,
) -> int:
    x, y = xy
    lines = wrap_text(draw, value, f, max_width)
    if max_lines and len(lines) > max_lines:
        lines = lines[:max_lines]
        lines[-1] = lines[-1][:-1] + "…"
    line_h = text_size(draw, "国A", f)[1]
    for line in lines:
        draw.text((x, y), line, font=f, fill=fill)
        y += line_h + line_gap
    return y


def rounded_rect(draw: ImageDraw.ImageDraw, box, radius: int, fill, outline=None, width: int = 1):
    draw.rounded_rectangle(box, radius=radius, fill=fill, outline=outline, width=width)


def line(draw: ImageDraw.ImageDraw, points, fill, width=4):
    draw.line(points, fill=fill, width=width, joint="curve")


def arrow(draw: ImageDraw.ImageDraw, p1, p2, fill, width=5, head=16):
    draw.line([p1, p2], fill=fill, width=width)
    angle = math.atan2(p2[1] - p1[1], p2[0] - p1[0])
    left = (p2[0] - head * math.cos(angle - 0.55), p2[1] - head * math.sin(angle - 0.55))
    right = (p2[0] - head * math.cos(angle + 0.55), p2[1] - head * math.sin(angle + 0.55))
    draw.polygon([p2, left, right], fill=fill)


class Theme:
    def __init__(self, palette: dict[str, str]):
        self.charcoal = hex_color(palette["charcoal"])
        self.bone = hex_color(palette["bone"])
        self.red = hex_color(palette["warning_red"])
        self.cyan = hex_color(palette["oxygen_cyan"])
        self.amber = hex_color(palette["renal_amber"])
        self.muted = hex_color(palette["muted_ink"])
        self.white = (255, 255, 255)
        self.pale = (231, 228, 218)
        self.dark2 = (28, 48, 61)
        self.green = (105, 154, 133)


def add_grain(img: Image.Image, strength: int = 8) -> None:
    """Add deterministic sparse paper grain without external assets."""
    px = img.load()
    for y in range(0, H, 8):
        for x in range((y // 8) % 2 * 4, W, 12):
            r, g, b = px[x, y]
            delta = ((x * 17 + y * 13) % (strength * 2 + 1)) - strength
            px[x, y] = tuple(max(0, min(255, c + delta)) for c in (r, g, b))


def header(draw: ImageDraw.ImageDraw, slide: dict, theme: Theme, page_no: int, dark=False) -> None:
    ink = theme.bone if dark else theme.charcoal
    muted = (181, 190, 194) if dark else theme.muted
    draw.text((72, 48), f"{page_no:02d}", font=font(26, bold=True, numeric=True), fill=theme.red)
    draw.text((126, 47), "CRITICAL CARE / ORIGINAL REMIX", font=font(19, bold=True), fill=muted)
    draw.line((72, 84, 1528, 84), fill=(*muted,), width=2)
    draw.text((1450, 48), "C2", font=font(22, bold=True, numeric=True), fill=ink)


def footer(draw: ImageDraw.ImageDraw, slide: dict, theme: Theme, dark=False) -> None:
    ink = (184, 192, 196) if dark else theme.muted
    pages = "、".join(str(x) for x in slide.get("source_pages", []))
    draw.text((72, 847), f"依据原稿第 {pages} 页重组", font=font(17), fill=ink)
    note = "医学内容需人工核验 · 非诊疗建议"
    tw, _ = text_size(draw, note, font(17))
    draw.text((1528 - tw, 847), note, font=font(17), fill=ink)


def organ_node(draw, center, radius, label, color, theme, dark=False):
    cx, cy = center
    draw.ellipse((cx - radius, cy - radius, cx + radius, cy + radius), fill=color)
    draw.ellipse((cx - radius + 12, cy - radius + 12, cx + radius - 12, cy + radius - 12), outline=theme.bone if dark else theme.charcoal, width=3)
    tw, th = text_size(draw, label, font(radius - 10, bold=True))
    draw.text((cx - tw / 2, cy - th / 2 - 4), label, font=font(radius - 10, bold=True), fill=theme.charcoal)


def render_cover(slide: dict, theme: Theme) -> Image.Image:
    img = Image.new("RGB", (W, H), theme.charcoal)
    draw = ImageDraw.Draw(img)
    header(draw, slide, theme, 1, dark=True)
    # Oversized orbital system on the right.
    draw.arc((890, 105, 1710, 920), start=130, end=335, fill=(54, 78, 90), width=3)
    draw.arc((1010, 190, 1600, 780), start=25, end=250, fill=theme.red, width=8)
    organ_node(draw, (1180, 280), 86, "脑", theme.red, theme, dark=True)
    organ_node(draw, (1430, 500), 76, "肺", theme.cyan, theme, dark=True)
    organ_node(draw, (1110, 690), 72, "肾", theme.amber, theme, dark=True)
    arrow(draw, (1255, 325), (1370, 440), theme.red, width=5, head=18)
    arrow(draw, (1388, 560), (1175, 660), theme.cyan, width=5, head=18)
    arrow(draw, (1080, 620), (1138, 355), theme.amber, width=5, head=18)
    draw.text((72, 145), slide["content"]["kicker"], font=font(22, bold=True), fill=theme.cyan)
    draw.text((72, 220), "脑·肺·肾", font=font(104, bold=True), fill=theme.bone)
    draw.text((72, 345), "失衡危机", font=font(104, bold=True), fill=theme.red)
    draw_wrapped(draw, (80, 515), slide["subtitle"], font(38, bold=True), theme.bone, 720, line_gap=8)
    draw.line((80, 626, 650, 626), fill=theme.amber, width=5)
    draw_wrapped(draw, (80, 660), slide["content"]["lead"], font(28), (197, 209, 214), 680, line_gap=8)
    footer(draw, slide, theme, dark=True)
    return img


def render_case(slide: dict, theme: Theme) -> Image.Image:
    img = Image.new("RGB", (W, H), theme.bone)
    draw = ImageDraw.Draw(img)
    header(draw, slide, theme, 2)
    draw.text((72, 115), "从普通病房开始的", font=font(42, bold=True), fill=theme.charcoal)
    draw.text((72, 172), "高风险病例", font=font(70, bold=True), fill=theme.red)
    # Identity block, intentionally editorial rather than a card grid.
    draw.text((82, 310), "51", font=font(170, bold=True, numeric=True), fill=theme.charcoal)
    draw.text((305, 353), "岁 / 男", font=font(38, bold=True), fill=theme.muted)
    draw.text((82, 507), "高处坠落", font=font(41, bold=True), fill=theme.charcoal)
    draw.text((82, 562), "伤后 15 小时入院", font=font(30), fill=theme.muted)
    draw.text((82, 613), "2 型糖尿病 10 年", font=font(30), fill=theme.muted)
    draw.line((525, 118, 525, 790), fill=theme.charcoal, width=3)
    # Vitals run as a single diagnostic strip.
    vitals = slide["content"]["vitals"]
    x = 580
    for i, value in enumerate(vitals):
        color = theme.red if i == 3 else theme.charcoal
        draw.text((x, 130), value, font=font(25, bold=True), fill=color)
        x += [195, 215, 215, 0][i]
    draw.line((580, 174, 1500, 174), fill=theme.pale, width=3)
    # Human outline and a descending injury chain.
    cx = 880
    draw.ellipse((cx - 45, 245, cx + 45, 335), outline=theme.charcoal, width=5)
    line(draw, [(cx, 335), (cx, 600)], theme.charcoal, 6)
    line(draw, [(cx, 390), (cx - 100, 490)], theme.charcoal, 6)
    line(draw, [(cx, 390), (cx + 105, 490)], theme.charcoal, 6)
    line(draw, [(cx, 600), (cx - 85, 745)], theme.charcoal, 6)
    line(draw, [(cx, 600), (cx + 85, 745)], theme.charcoal, 6)
    diagnoses = slide["content"]["diagnoses"]
    anchors = [(980, 270), (1030, 390), (1050, 495), (1040, 615), (1020, 710)]
    body_points = [(920, 290), (930, 410), (930, 495), (915, 600), (900, 675)]
    for i, (label, pos, body) in enumerate(zip(diagnoses, anchors, body_points)):
        color = [theme.red, theme.cyan, theme.amber, theme.green, theme.red][i]
        draw.line((body[0], body[1], pos[0] - 24, pos[1] + 18), fill=color, width=3)
        draw.ellipse((body[0] - 6, body[1] - 6, body[0] + 6, body[1] + 6), fill=color)
        draw.text(pos, label, font=font(25, bold=True), fill=theme.charcoal)
    footer(draw, slide, theme)
    return img


def render_timeline(slide: dict, theme: Theme) -> Image.Image:
    img = Image.new("RGB", (W, H), theme.charcoal)
    draw = ImageDraw.Draw(img)
    header(draw, slide, theme, 3, dark=True)
    draw.text((72, 118), "36 小时内", font=font(66, bold=True), fill=theme.bone)
    draw.text((405, 127), "病情越过三条红线", font=font(50, bold=True), fill=theme.red)
    points = [(165, 285), (520, 415), (890, 555), (1320, 680)]
    line(draw, points, (98, 118, 128), 12)
    line(draw, points[1:3], theme.red, 12)
    for i, (event, (x, y)) in enumerate(zip(slide["content"]["events"], points)):
        color = theme.red if i == 1 else [theme.cyan, theme.red, theme.amber, theme.green][i]
        draw.ellipse((x - 28, y - 28, x + 28, y + 28), fill=color)
        draw.text((x - 40, y - 120), event["time"], font=font(25, bold=True), fill=color)
        draw.text((x - 40, y + 52), event["label"], font=font(31, bold=True), fill=theme.bone)
        draw_wrapped(draw, (x - 40, y + 98), event["detail"], font(22), (188, 199, 204), 260, line_gap=7, max_lines=2)
    # Crisis lab cluster.
    rounded_rect(draw, (510, 220, 1025, 325), 18, fill=theme.red)
    draw.text((550, 244), "GCS 3  ·  SpO2 70%  ·  pH 7.19", font=font(34, bold=True, numeric=True), fill=theme.bone)
    footer(draw, slide, theme, dark=True)
    return img


def render_system_map(slide: dict, theme: Theme) -> Image.Image:
    img = Image.new("RGB", (W, H), theme.bone)
    draw = ImageDraw.Draw(img)
    header(draw, slide, theme, 4)
    draw.text((72, 118), "不是三种疾病叠加", font=font(48, bold=True), fill=theme.charcoal)
    draw.text((72, 178), "而是一场器官失衡", font=font(62, bold=True), fill=theme.red)
    centers = {"脑": (390, 430), "肺": (1175, 410), "肾": (820, 710)}
    organ_node(draw, centers["脑"], 96, "脑", theme.red, theme)
    organ_node(draw, centers["肺"], 96, "肺", theme.cyan, theme)
    organ_node(draw, centers["肾"], 96, "肾", theme.amber, theme)
    # Directional triangle.
    arrow(draw, (495, 425), (1060, 410), theme.red, 7, 22)
    arrow(draw, (1120, 505), (895, 655), theme.cyan, 7, 22)
    arrow(draw, (730, 655), (450, 510), theme.amber, 7, 22)
    rounded_rect(draw, (650, 390, 925, 530), 70, fill=theme.charcoal)
    draw.text((705, 415), "护理决策", font=font(43, bold=True), fill=theme.bone)
    captions = [
        (610, 335, "缺氧与容量波动\n增加脑负荷", theme.red),
        (1010, 580, "肺部状态改变\n牵动液体策略", theme.cyan),
        (360, 625, "代谢与容量矛盾\n被肾损伤放大", theme.amber),
    ]
    for x, y, value, color in captions:
        draw_wrapped(draw, (x, y), value, font(22, bold=True), color, 265, line_gap=5)
    footer(draw, slide, theme)
    return img


def render_priorities(slide: dict, theme: Theme) -> Image.Image:
    img = Image.new("RGB", (W, H), theme.bone)
    draw = ImageDraw.Draw(img)
    header(draw, slide, theme, 5)
    draw.text((72, 120), "先稳住", font=font(62, bold=True), fill=theme.charcoal)
    draw.text((300, 120), "最危险的变量", font=font(62, bold=True), fill=theme.red)
    metrics = slide["content"]["hero_metrics"]
    sizes = [118, 104, 86, 78]
    colors = [theme.red, theme.red, theme.amber, theme.charcoal]
    positions = [(85, 265), (470, 335), (880, 430), (1190, 545)]
    for i, (value, pos, size, color) in enumerate(zip(metrics, positions, sizes, colors)):
        draw.text(pos, value, font=font(size, bold=True, numeric=True), fill=color)
        if i < 3:
            draw.line((pos[0] + 190, pos[1] + size * 0.85, positions[i + 1][0] - 25, positions[i + 1][1] + 25), fill=theme.pale, width=6)
    labels = ["意识", "氧合", "电解质", "肾功能"]
    for label, pos in zip(labels, positions):
        draw.text((pos[0] + 5, pos[1] - 35), label, font=font(21, bold=True), fill=theme.muted)
    # Safety rail at bottom.
    draw.line((80, 742, 1515, 742), fill=theme.charcoal, width=3)
    x = 80
    for i, item in enumerate(slide["key_points"]):
        color = [theme.red, theme.cyan, theme.amber, theme.green][i]
        draw.ellipse((x, 774, x + 14, 788), fill=color)
        draw.text((x + 25, 765), item, font=font(22, bold=True), fill=theme.charcoal)
        x += [320, 320, 350, 0][i]
    footer(draw, slide, theme)
    return img


def render_brain(slide: dict, theme: Theme) -> Image.Image:
    img = Image.new("RGB", (W, H), theme.charcoal)
    draw = ImageDraw.Draw(img)
    header(draw, slide, theme, 6, dark=True)
    draw.text((72, 118), "脑", font=font(92, bold=True), fill=theme.red)
    draw.text((215, 145), "把二次损伤风险压到最低", font=font(48, bold=True), fill=theme.bone)
    # GCS curve.
    origin = (110, 730)
    top = 280
    draw.line((origin[0], top, origin[0], origin[1]), fill=(103, 124, 134), width=3)
    draw.line((origin[0], origin[1], 1040, origin[1]), fill=(103, 124, 134), width=3)
    pts = [(180, 660), (510, 495), (870, 330)]
    line(draw, pts, theme.red, 14)
    labels = [("GCS 3", "转入时"), ("GCS 14", "第9日"), ("GCS 15", "出院时")]
    for (x, y), (big, small) in zip(pts, labels):
        draw.ellipse((x - 18, y - 18, x + 18, y + 18), fill=theme.bone)
        draw.text((x - 45, y - 82), big, font=font(30, bold=True, numeric=True), fill=theme.red)
        draw.text((x - 35, y + 30), small, font=font(21), fill=(182, 194, 200))
    # Actions in the right margin, aligned to the curve instead of equal cards.
    draw.line((1110, 250, 1110, 745), fill=theme.red, width=4)
    y = 260
    for i, item in enumerate(slide["key_points"]):
        draw.text((1150, y), f"0{i + 1}", font=font(22, bold=True, numeric=True), fill=theme.red)
        y = draw_wrapped(draw, (1210, y - 2), item, font(24, bold=True), theme.bone, 315, line_gap=5) + 36
    footer(draw, slide, theme, dark=True)
    return img


def render_lung(slide: dict, theme: Theme) -> Image.Image:
    img = Image.new("RGB", (W, H), theme.bone)
    draw = ImageDraw.Draw(img)
    header(draw, slide, theme, 7)
    draw.text((72, 118), "肺", font=font(92, bold=True), fill=theme.cyan)
    draw.text((210, 145), "在氧合、液体与气道之间找平衡", font=font(48, bold=True), fill=theme.charcoal)
    # Oxygen waveform, deliberately dominant.
    pts = []
    for x in range(70, 1530, 8):
        t = (x - 70) / 1460
        amp = 34 + 45 * math.exp(-((t - 0.5) / 0.16) ** 2)
        y = 470 + math.sin(t * math.pi * 15) * amp
        pts.append((x, int(y)))
    line(draw, pts, theme.cyan, 7)
    draw.line((70, 470, 1530, 470), fill=theme.pale, width=2)
    # Four interventions sit above/below distinct waveform sections.
    placements = [(95, 265), (500, 610), (890, 265), (1180, 610)]
    for i, (item, (x, y)) in enumerate(zip(slide["key_points"], placements)):
        draw.text((x, y), f"0{i + 1}", font=font(22, bold=True, numeric=True), fill=theme.cyan)
        draw_wrapped(draw, (x, y + 40), item, font(25, bold=True), theme.charcoal, 300, line_gap=6, max_lines=3)
        draw.line((x, y + (132 if y < 400 else -18), x + 220, 470), fill=theme.cyan, width=2)
    rounded_rect(draw, (340, 740, 1260, 805), 28, fill=theme.charcoal)
    draw.text((397, 754), slide["content"]["focus"], font=font(23, bold=True), fill=theme.bone)
    footer(draw, slide, theme)
    return img


def render_kidney(slide: dict, theme: Theme) -> Image.Image:
    img = Image.new("RGB", (W, H), theme.bone)
    draw = ImageDraw.Draw(img)
    header(draw, slide, theme, 8)
    draw.text((72, 118), "肾", font=font(92, bold=True), fill=theme.amber)
    draw.text((210, 145), "CRRT不是终点，精细平衡才是", font=font(48, bold=True), fill=theme.charcoal)
    # A large balance scale: capacity tension, not a list.
    pivot = (795, 555)
    draw.polygon([(pivot[0], pivot[1] - 20), (pivot[0] - 70, 735), (pivot[0] + 70, 735)], fill=theme.charcoal)
    draw.ellipse((pivot[0] - 32, pivot[1] - 32, pivot[0] + 32, pivot[1] + 32), fill=theme.amber)
    draw.line((330, 420, 1260, 610), fill=theme.charcoal, width=15)
    # Two pans.
    draw.line((390, 432, 320, 650), fill=theme.muted, width=4)
    draw.line((390, 432, 540, 650), fill=theme.muted, width=4)
    draw.arc((270, 610, 590, 755), 0, 180, fill=theme.cyan, width=8)
    draw.line((1170, 590, 1060, 705), fill=theme.muted, width=4)
    draw.line((1170, 590, 1320, 705), fill=theme.muted, width=4)
    draw.arc((1010, 670, 1370, 815), 0, 180, fill=theme.amber, width=8)
    draw.text((300, 640), "容量 / 肺水肿", font=font(31, bold=True), fill=theme.cyan)
    draw.text((1065, 700), "净化 / 肾灌注", font=font(31, bold=True), fill=theme.amber)
    # Lab values as measuring ticks.
    labs = slide["content"]["labs"]
    y = 285
    for value in labs:
        draw.line((855, y + 22, 900, y + 22), fill=theme.amber, width=4)
        draw.text((925, y), value, font=font(27, bold=True, numeric=True), fill=theme.charcoal)
        y += 68
    draw_wrapped(draw, (80, 300), "24小时出入量\n动态电解质\n床旁血液净化", font(31, bold=True), theme.charcoal, 320, line_gap=16)
    footer(draw, slide, theme)
    return img


def render_support(slide: dict, theme: Theme) -> Image.Image:
    img = Image.new("RGB", (W, H), theme.charcoal)
    draw = ImageDraw.Draw(img)
    header(draw, slide, theme, 9, dark=True)
    draw.text((72, 118), "全周期支持", font=font(72, bold=True), fill=theme.bone)
    draw.text((480, 140), "让器官治疗真正落地", font=font(43, bold=True), fill=theme.cyan)
    # Recovery spine.
    spine = [(150, 680), (380, 585), (650, 500), (960, 385), (1390, 265)]
    line(draw, spine, (88, 108, 118), 18)
    line(draw, spine, theme.green, 6)
    labels = slide["key_points"]
    colors = [theme.red, theme.amber, theme.cyan, theme.red, theme.green]
    for i, (pt, label, color) in enumerate(zip(spine, labels, colors)):
        x, y = pt
        draw.ellipse((x - 28, y - 28, x + 28, y + 28), fill=color)
        if i % 2 == 0:
            draw.text((x - 38, y - 98), f"0{i + 1}", font=font(22, bold=True, numeric=True), fill=color)
            draw.text((x - 38, y - 62), label, font=font(27, bold=True), fill=theme.bone)
        else:
            draw.text((x - 38, y + 42), f"0{i + 1}  {label}", font=font(25, bold=True), fill=theme.bone)
    # A clear nutrition pathway, secondary but useful.
    rounded_rect(draw, (180, 245, 1125, 330), 34, fill=(28, 48, 61))
    draw.text((220, 263), slide["content"]["nutrition_path"], font=font(25, bold=True), fill=theme.amber)
    draw.text((1180, 575), "连续护理", font=font(32, bold=True), fill=theme.green)
    draw.text((1180, 620), "不是零散任务", font=font(27), fill=(188, 199, 204))
    footer(draw, slide, theme, dark=True)
    return img


def render_summary(slide: dict, theme: Theme) -> Image.Image:
    img = Image.new("RGB", (W, H), theme.bone)
    draw = ImageDraw.Draw(img)
    header(draw, slide, theme, 10)
    draw.text((72, 128), "真正的难点", font=font(72, bold=True), fill=theme.charcoal)
    draw.text((72, 223), "是同时守住", font=font(72, bold=True), fill=theme.charcoal)
    draw.text((72, 318), "三个器官", font=font(102, bold=True), fill=theme.red)
    # Orbit closes on the right.
    draw.arc((900, 160, 1530, 790), 15, 330, fill=theme.charcoal, width=5)
    nodes = [((1135, 230), "脑", theme.red), ((1420, 495), "肺", theme.cyan), ((1110, 710), "肾", theme.amber)]
    for center, label, color in nodes:
        organ_node(draw, center, 62, label, color, theme)
    rounded_rect(draw, (850, 410, 1280, 555), 68, fill=theme.charcoal)
    draw.text((894, 443), slide["content"]["closing"], font=font(30, bold=True), fill=theme.bone)
    # Five principles as one manifesto line, not equal cards.
    x = 80
    y = 650
    for i, item in enumerate(slide["key_points"]):
        color = [theme.red, theme.cyan, theme.amber, theme.green, theme.charcoal][i]
        draw.text((x, y), item, font=font(29, bold=True), fill=color)
        x += text_size(draw, item, font(29, bold=True))[0] + 60
        if i < 4:
            draw.ellipse((x - 33, y + 15, x - 23, y + 25), fill=theme.pale)
    draw_wrapped(draw, (80, 755), slide["content"]["review_note"], font(19), theme.muted, 1420, line_gap=4)
    footer(draw, slide, theme)
    return img


RENDERERS = {
    "slide_01": render_cover,
    "slide_02": render_case,
    "slide_03": render_timeline,
    "slide_04": render_system_map,
    "slide_05": render_priorities,
    "slide_06": render_brain,
    "slide_07": render_lung,
    "slide_08": render_kidney,
    "slide_09": render_support,
    "slide_10": render_summary,
}


def build_overview(slide_paths: Iterable[Path], output: Path, theme: Theme) -> None:
    paths = list(slide_paths)
    thumb_w, thumb_h = 704, 396
    gap, margin, label_h = 24, 28, 42
    cols = 2
    rows = math.ceil(len(paths) / cols)
    canvas = Image.new("RGB", (margin * 2 + cols * thumb_w + gap, margin * 2 + rows * (thumb_h + label_h + gap)), theme.charcoal)
    draw = ImageDraw.Draw(canvas)
    for i, path in enumerate(paths):
        row, col = divmod(i, cols)
        x = margin + col * (thumb_w + gap)
        y = margin + row * (thumb_h + label_h + gap)
        with Image.open(path) as im:
            canvas.paste(im.convert("RGB").resize((thumb_w, thumb_h), Image.Resampling.LANCZOS), (x, y + label_h))
        draw.text((x, y), f"{i + 1:02d}  ORIGINAL REMIX", font=font(20, bold=True), fill=theme.bone)
    canvas.save(output, quality=93)


def build_collages(slide_paths: Iterable[Path], output_dir: Path, theme: Theme) -> list[Path]:
    output_dir.mkdir(parents=True, exist_ok=True)
    paths = list(slide_paths)
    results = []
    target_w, target_h = 1160, 653
    for batch_index in range(0, len(paths), 2):
        pair = paths[batch_index : batch_index + 2]
        canvas = Image.new("RGB", (1200, 1500), theme.charcoal)
        draw = ImageDraw.Draw(canvas)
        draw.text((30, 22), "ORIGINAL REMIX / 临床决策纪实", font=font(22, bold=True), fill=theme.bone)
        draw.text((1080, 22), f"{batch_index // 2 + 1:02d}", font=font(22, bold=True, numeric=True), fill=theme.red)
        placements = [(20, 70), (20, 777)]
        for i, (path, pos) in enumerate(zip(pair, placements)):
            with Image.open(path) as im:
                resized = im.convert("RGB").resize((target_w, target_h), Image.Resampling.LANCZOS)
                canvas.paste(resized, pos)
            if i == 0:
                draw.line((120, 750, 1080, 750), fill=theme.red, width=3)
        out = output_dir / f"collage_{batch_index // 2 + 1:02d}.jpg"
        canvas.save(out, quality=94, subsampling=0)
        results.append(out)
    return results


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--content", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    args = parser.parse_args()

    started = time.perf_counter()
    content = json.loads(args.content.read_text(encoding="utf-8"))
    theme = Theme(content["design_mother"]["palette"])
    slides_dir = args.output_dir / "preview-slides"
    collages_dir = args.output_dir / "collages"
    slides_dir.mkdir(parents=True, exist_ok=True)
    manifest_path = args.output_dir / "render-manifest.json"
    old_manifest = json.loads(manifest_path.read_text(encoding="utf-8")) if manifest_path.exists() else {"slides": {}}
    new_manifest = {"renderer_version": RENDERER_VERSION, "slides": {}}
    rendered, reused = 0, 0
    slide_paths: list[Path] = []

    for index, slide in enumerate(content["slides"], start=1):
        slide_id = slide["id"]
        payload = json.dumps({"renderer": RENDERER_VERSION, "slide": slide, "mother": content["design_mother"]}, ensure_ascii=False, sort_keys=True).encode("utf-8")
        spec_hash = hashlib.sha256(payload).hexdigest()
        output = slides_dir / f"{index:02d}_{slide_id}.png"
        old = old_manifest.get("slides", {}).get(slide_id, {})
        if output.exists() and old.get("spec_hash") == spec_hash:
            reused += 1
        else:
            img = RENDERERS[slide_id](slide, theme)
            add_grain(img, strength=3)
            img.save(output, optimize=True)
            rendered += 1
        new_manifest["slides"][slide_id] = {"spec_hash": spec_hash, "file": str(output.name)}
        slide_paths.append(output)

    overview = args.output_dir / "overview.jpg"
    build_overview(slide_paths, overview, theme)
    collage_paths = build_collages(slide_paths, collages_dir, theme)
    elapsed_seconds = round(time.perf_counter() - started, 3)
    new_manifest.update(
        {
            "content": str(args.content),
            "rendered": rendered,
            "reused": reused,
            "overview": str(overview.name),
            "collages": [str(p.relative_to(args.output_dir)) for p in collage_paths],
            "elapsed_seconds": elapsed_seconds,
            "last_full_render_seconds": elapsed_seconds if rendered else old_manifest.get("last_full_render_seconds"),
        }
    )
    manifest_path.write_text(json.dumps(new_manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(new_manifest, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
