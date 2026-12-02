from __future__ import annotations

import argparse
import json
import re
import unicodedata
from dataclasses import dataclass
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont, ImageOps


CANVAS = (1200, 1600)
DEFAULT_TEMPLATE_ROOT = Path(__file__).resolve().parents[1] / "assets" / "avatar-cover-templates" / "20261120-v2-variable-top"
DEFAULT_FONT = Path(r"C:\Windows\Fonts\msyhbd.ttc")
PRODUCTION_FIELDS = {"account_id", "business_state", "cover_path", "project_name", "points"}
ALLOWED_MODE = "avatar_cover_prototype"
PRODUCTION_MODE = "avatar_cover_rotation_v1"
ALLOWED_MODES = {ALLOWED_MODE, PRODUCTION_MODE}
MAX_TITLE_UNITS = 12.0
ROTATION_ORDER = ("guide", "case", "scene")
PROTECTED_TOKENS = (
    "围手术期", "并发症", "导尿管", "新生儿", "静脉", "输液", "外渗", "患者", "跌倒", "风险", "评估",
    "护理", "预防", "临床", "夜班", "血压", "骤降", "血氧", "低于", "病例", "复盘", "手术", "术后",
    "急救", "查房", "管理", "指南", "教学", "康复", "感染", "疼痛", "治疗", "安全", "老年", "儿童",
)
LATIN_MEDICAL_TOKEN_RE = re.compile(r"[A-Za-z0-9₀-₉]+(?:[./%][A-Za-z0-9₀-₉]+)*%?")
TIME_TOKEN_RE = re.compile(r"[0-9]{1,2}:[0-9]{2}")
TITLE_TRANSLATION = str.maketrans({
    "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4",
    "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9",
    "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4",
    "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9",
    "＜": "<", "＞": ">", "＋": "+",
})
CANNOT_START_LINE = "，。？！：；、)]）】》”’"
CANNOT_END_LINE = "([（【《“‘"


class CoverInputError(ValueError):
    def __init__(self, code: str, message: str):
        super().__init__(f"{code}: {message}")
        self.code = code


@dataclass(frozen=True)
class TemplateSpec:
    filename: str
    title_box: tuple[int, int, int, int]
    fill: tuple[int, int, int, int]
    max_font: int
    min_font: int
    line_spacing: int
    person_guard_box: tuple[int, int, int, int]
    issue_prefix: str
    issue_box: tuple[int, int, int, int]
    issue_fill: tuple[int, int, int, int]
    issue_bg_fill: tuple[int, int, int, int]
    footer_label: str
    footer_box: tuple[int, int, int, int]
    footer_fill: tuple[int, int, int, int]
    footer_text_fill: tuple[int, int, int, int]
    footer_subtitle: str = ""
    reserved_boxes: tuple[tuple[int, int, int, int], ...] = ()
    force_two_lines_after: float = 6.5
    stroke_width: int = 0
    stroke_fill: tuple[int, int, int, int] = (255, 255, 255, 0)
    shadow_offset: tuple[int, int] = (0, 0)
    shadow_fill: tuple[int, int, int, int] = (0, 0, 0, 0)


TEMPLATES = {
    "guide": TemplateSpec(
        "guide.png", (60, 40, 885, 305), (250, 244, 231, 255), 114, 70, 14, (285, 315, 1200, 1600),
        "VOL.", (915, 48, 1135, 150), (255, 248, 235, 255), (245, 124, 23, 248),
        "护理专题", (42, 1440, 275, 1538), (245, 124, 23, 248), (255, 248, 235, 255),
        reserved_boxes=((900, 35, 1160, 170), (995, 175, 1175, 355)),
        stroke_width=3, stroke_fill=(247, 126, 24, 255),
        shadow_offset=(6, 7), shadow_fill=(3, 23, 43, 255),
    ),
    "case": TemplateSpec(
        "case.png", (175, 50, 890, 325), (8, 42, 76, 255), 104, 66, 12, (610, 330, 1200, 1600),
        "CASE", (740, 42, 920, 125), (255, 248, 235, 255), (8, 42, 76, 248),
        "病例复盘", (65, 1425, 385, 1533), (8, 42, 76, 248), (255, 248, 235, 255),
        reserved_boxes=((45, 15, 175, 220), (720, 25, 940, 140), (900, 95, 1160, 275)),
        stroke_width=8, stroke_fill=(255, 247, 233, 255),
        shadow_offset=(5, 6), shadow_fill=(242, 112, 8, 255),
    ),
    "scene": TemplateSpec(
        "scene.png", (48, 12, 830, 242), (8, 42, 76, 255), 106, 60, 12, (455, 245, 1200, 1600),
        "SCENE", (865, 42, 1135, 130), (255, 248, 235, 255), (242, 112, 8, 248),
        "临床情景课", (42, 1375, 340, 1515), (242, 112, 8, 248), (255, 248, 235, 255),
        footer_subtitle="你会怎么处理？",
        reserved_boxes=((840, 25, 1165, 390),),
        stroke_width=8, stroke_fill=(255, 247, 233, 255),
        shadow_offset=(5, 6), shadow_fill=(242, 112, 8, 255),
    ),
}


def _font(path: Path, size: int) -> ImageFont.FreeTypeFont:
    if not path.is_file():
        raise FileNotFoundError(f"Missing title font: {path}")
    return ImageFont.truetype(str(path), size=size)


def title_units(value: str) -> float:
    units = 0.0
    for char in value:
        if char.isspace():
            continue
        if unicodedata.east_asian_width(char) in {"W", "F", "A"}:
            units += 1.0
        elif char.isalnum():
            units += 0.58
        else:
            units += 0.5
    return units


def normalize_title(value: object) -> str:
    text = re.sub(r"\s+", " ", str(value or "").translate(TITLE_TRANSLATION)).strip()
    # A pasted/manual newline inside a Chinese phrase should not become a
    # visible word gap. Keep spaces around Latin words, but remove CJK-CJK gaps.
    text = re.sub(r"(?<=[\u4e00-\u9fff]) (?=[\u4e00-\u9fff])", "", text)
    if not text:
        raise CoverInputError("TITLE_EMPTY", "title is empty after whitespace normalization")
    if re.fullmatch(r"[0-9０-９.．/\-—年月日 ]+", text):
        raise CoverInputError("TITLE_NUMERIC_ONLY", f"numeric/date-only title is not allowed: {text!r}")
    if re.fullmatch(r"#[0-9A-Fa-f]{6}", text):
        raise CoverInputError("TITLE_COLOR_CODE", f"color code is not a title: {text!r}")
    if any(0x1F000 <= ord(char) <= 0x1FAFF for char in text):
        raise CoverInputError("TITLE_EMOJI_UNSUPPORTED", "emoji is not supported by the fixed cover font")
    if sum(1 for char in text if char.isalnum() or "\u4e00" <= char <= "\u9fff") < 2:
        raise CoverInputError("TITLE_TOO_WEAK", f"title needs at least two meaningful characters: {text!r}")
    return text


def resolve_display_title(item: dict) -> tuple[str, str, bool]:
    source = normalize_title(item.get("title"))
    short_value = item.get("short_title")
    source_units = title_units(source)
    if source_units <= MAX_TITLE_UNITS:
        return source, source, False
    if short_value is None:
        raise CoverInputError(
            "TITLE_TOO_LONG",
            f"title uses {source_units:.1f} units; provide a deterministic short_title no longer than {MAX_TITLE_UNITS:g} units",
        )
    short = normalize_title(short_value)
    short_units = title_units(short)
    if short_units > MAX_TITLE_UNITS:
        raise CoverInputError("SHORT_TITLE_TOO_LONG", f"short_title uses {short_units:.1f} units")
    return source, short, True


def _text_bbox(draw: ImageDraw.ImageDraw, value: str, fnt: ImageFont.FreeTypeFont) -> tuple[int, int, int, int]:
    return draw.textbbox((0, 0), value, font=fnt, stroke_width=0)


def _text_width(draw: ImageDraw.ImageDraw, value: str, fnt: ImageFont.FreeTypeFont) -> int:
    box = _text_bbox(draw, value, fnt)
    return box[2] - box[0]


def _bad_ascii_split(value: str, index: int) -> bool:
    return value[index - 1].isascii() and value[index].isascii() and value[index - 1].isalnum() and value[index].isalnum()


def _breaks_protected_token(value: str, index: int) -> bool:
    for token in PROTECTED_TOKENS:
        start = value.find(token)
        while start >= 0:
            if start < index < start + len(token):
                return True
            start = value.find(token, start + 1)
    for pattern in (LATIN_MEDICAL_TOKEN_RE, TIME_TOKEN_RE):
        for match in pattern.finditer(value):
            if match.start() < index < match.end():
                return True
    return False


def _split_penalty(value: str, index: int, width_a: int, width_b: int) -> float:
    first, second = value[:index], value[index:]
    score = abs(width_a - width_b) / max(width_a, width_b, 1)
    if _bad_ascii_split(value, index):
        score += 10.0
    if _breaks_protected_token(value, index):
        score += 12.0
    if second[:1] in CANNOT_START_LINE:
        score += 8.0
    if first[-1:] in CANNOT_END_LINE:
        score += 8.0
    if first[-1:] in "，。？！：；、:—-·/":
        score -= 1.2
    if title_units(first) < 2.0 or title_units(second) < 2.0:
        score += 4.0
    return score


def _title_height_fits(
    draw: ImageDraw.ImageDraw,
    lines: list[str],
    fnt: ImageFont.FreeTypeFont,
    spec: TemplateSpec,
) -> bool:
    top_pad = spec.stroke_width
    bottom_pad = max(spec.stroke_width, spec.shadow_offset[1] + spec.stroke_width)
    available = (spec.title_box[3] - spec.title_box[1]) - top_pad - bottom_pad
    line_heights = [(_text_bbox(draw, line, fnt)[3] - _text_bbox(draw, line, fnt)[1]) for line in lines]
    needed = sum(line_heights) + spec.line_spacing * (len(lines) - 1)
    return needed <= available


def _title_lines_clear_reserved(
    draw: ImageDraw.ImageDraw,
    lines: list[str],
    fnt: ImageFont.FreeTypeFont,
    spec: TemplateSpec,
) -> bool:
    left_pad = spec.stroke_width
    right_pad = max(spec.stroke_width, spec.shadow_offset[0] + spec.stroke_width)
    bottom_pad = max(spec.stroke_width, spec.shadow_offset[1] + spec.stroke_width)
    raw_boxes = [_text_bbox(draw, line, fnt) for line in lines]
    heights = [box[3] - box[1] for box in raw_boxes]
    total_height = sum(heights) + spec.line_spacing * (len(lines) - 1)
    content_height = (
        spec.title_box[3]
        - spec.title_box[1]
        - spec.stroke_width
        - bottom_pad
    )
    cursor_y = spec.title_box[1] + spec.stroke_width + (content_height - total_height) / 2
    x = spec.title_box[0] + left_pad
    for raw_box, height in zip(raw_boxes, heights):
        width = raw_box[2] - raw_box[0]
        rendered = (
            round(x - spec.stroke_width),
            round(cursor_y - spec.stroke_width),
            round(x + width + right_pad),
            round(cursor_y + height + bottom_pad),
        )
        if any(_intersects(rendered, reserved) for reserved in spec.reserved_boxes):
            return False
        cursor_y += height + spec.line_spacing
    return True


def choose_title_layout(
    draw: ImageDraw.ImageDraw,
    value: str,
    spec: TemplateSpec,
    font_path: Path,
) -> tuple[ImageFont.FreeTypeFont, list[str]]:
    left_pad = spec.stroke_width
    right_pad = max(spec.stroke_width, spec.shadow_offset[0] + spec.stroke_width)
    box_width = spec.title_box[2] - spec.title_box[0] - left_pad - right_pad
    units = title_units(value)
    prefer_one = units <= spec.force_two_lines_after
    if prefer_one:
        # Follow the fixed production rule: 2-6 Chinese-width units should
        # shrink before they wrap. This avoids splitting common words merely
        # to preserve the maximum font size.
        for size in range(spec.max_font, spec.min_font - 1, -2):
            fnt = _font(font_path, size)
            if _text_width(draw, value, fnt) <= box_width and _title_height_fits(draw, [value], fnt, spec):
                return fnt, [value]
    # First search all font sizes for a two-line split that keeps protected
    # medical terms and ASCII tokens intact. Do not stop at a larger font if
    # its only balanced split damages a word such as “输液” or “跌倒”.
    for size in range(spec.max_font, spec.min_font - 1, -2):
        fnt = _font(font_path, size)
        candidates: list[tuple[float, list[str]]] = []
        for split in range(1, len(value)):
            if _bad_ascii_split(value, split) or _breaks_protected_token(value, split):
                continue
            first, second = value[:split], value[split:]
            if second[:1] in CANNOT_START_LINE or first[-1:] in CANNOT_END_LINE:
                continue
            width_a = _text_width(draw, first, fnt)
            width_b = _text_width(draw, second, fnt)
            if (
                width_a <= box_width
                and width_b <= box_width
                and _title_height_fits(draw, [first, second], fnt, spec)
                and _title_lines_clear_reserved(draw, [first, second], fnt, spec)
            ):
                candidates.append((_split_penalty(value, split, width_a, width_b), [first, second]))
        if candidates:
            return fnt, min(candidates, key=lambda row: row[0])[1]
    # Last-resort layout: still bounded to two lines, but may split a protected
    # term. Titles that reach this branch should normally be replaced upstream
    # with a supplied short_title.
    for size in range(spec.max_font, spec.min_font - 1, -2):
        fnt = _font(font_path, size)
        candidates = []
        for split in range(1, len(value)):
            first, second = value[:split], value[split:]
            if second[:1] in CANNOT_START_LINE or first[-1:] in CANNOT_END_LINE:
                continue
            width_a = _text_width(draw, first, fnt)
            width_b = _text_width(draw, second, fnt)
            if (
                width_a <= box_width
                and width_b <= box_width
                and _title_height_fits(draw, [first, second], fnt, spec)
                and _title_lines_clear_reserved(draw, [first, second], fnt, spec)
            ):
                candidates.append((_split_penalty(value, split, width_a, width_b), [first, second]))
        if candidates:
            return fnt, min(candidates, key=lambda row: row[0])[1]
    raise CoverInputError("TITLE_CANNOT_FIT", f"title cannot fit the fixed two-line box: {value!r}")


def _validate_filename(value: object) -> str:
    filename = str(value or "").strip()
    path = Path(filename)
    if not filename or path.name != filename or path.suffix.lower() != ".png":
        raise CoverInputError("FILENAME_INVALID", f"filename must be a plain .png name: {filename!r}")
    return filename


def normalize_issue_number(value: object) -> int:
    if isinstance(value, bool):
        raise CoverInputError("ISSUE_INVALID", "issue_no must be an integer from 1 to 999")
    text = str(value if value is not None else "").strip()
    if not text:
        raise CoverInputError("ISSUE_MISSING", "issue_no is required so the changing number stays script-controlled")
    if not re.fullmatch(r"[0-9]{1,3}", text):
        raise CoverInputError("ISSUE_INVALID", f"issue_no must contain only 1 to 3 ASCII digits: {text!r}")
    number = int(text)
    if not 1 <= number <= 999:
        raise CoverInputError("ISSUE_OUT_OF_RANGE", f"issue_no must be between 1 and 999: {number}")
    return number


def resolve_template_name(value: object, issue_no: int) -> tuple[str, str]:
    requested = str(value or "").strip().lower()
    if requested and requested != "auto" and requested not in TEMPLATES:
        allowed = ["auto", *ROTATION_ORDER]
        raise CoverInputError("TEMPLATE_UNKNOWN", f"template must be one of {allowed}: {requested!r}")
    if requested in TEMPLATES:
        return requested, "explicit"
    return ROTATION_ORDER[(issue_no - 1) % len(ROTATION_ORDER)], "auto_by_issue"


def _intersects(a: tuple[int, int, int, int], b: tuple[int, int, int, int]) -> bool:
    return a[0] < b[2] and a[2] > b[0] and a[1] < b[3] and a[3] > b[1]


def _draw_scripted_chrome(
    draw: ImageDraw.ImageDraw,
    spec: TemplateSpec,
    font_path: Path,
    issue_no: int,
) -> dict:
    issue_label = f"{spec.issue_prefix} {issue_no:02d}"
    ix1, iy1, ix2, iy2 = spec.issue_box
    issue_font = _font(font_path, 38)
    issue_bbox = _text_bbox(draw, issue_label, issue_font)
    for size in range(38, 27, -2):
        candidate = _font(font_path, size)
        candidate_bbox = _text_bbox(draw, issue_label, candidate)
        if candidate_bbox[2] - candidate_bbox[0] <= ix2 - ix1 - 24:
            issue_font = candidate
            issue_bbox = candidate_bbox
            break
    issue_width = issue_bbox[2] - issue_bbox[0]
    issue_height = issue_bbox[3] - issue_bbox[1]
    issue_x = ix1 + ((ix2 - ix1) - issue_width) / 2
    issue_y = iy1 + ((iy2 - iy1) - issue_height) / 2 - issue_bbox[1] - 4
    issue_outline = (247, 142, 48, 255) if spec.issue_bg_fill[2] < 100 else (255, 246, 229, 255)
    draw.rounded_rectangle(spec.issue_box, radius=20, fill=spec.issue_bg_fill, outline=issue_outline, width=3)
    draw.text((issue_x, issue_y), issue_label, font=issue_font, fill=spec.issue_fill)

    fx1, fy1, fx2, fy2 = spec.footer_box
    outline = (247, 142, 48, 255) if spec.footer_fill[2] < 100 else (255, 246, 229, 255)
    draw.rounded_rectangle(spec.footer_box, radius=28, fill=spec.footer_fill, outline=outline, width=3)
    if spec.footer_subtitle:
        label_font = _font(font_path, 38)
        subtitle_font = _font(font_path, 23)
        label_bbox = _text_bbox(draw, spec.footer_label, label_font)
        subtitle_bbox = _text_bbox(draw, spec.footer_subtitle, subtitle_font)
        label_width = label_bbox[2] - label_bbox[0]
        subtitle_width = subtitle_bbox[2] - subtitle_bbox[0]
        label_y = fy1 + 23 - label_bbox[1]
        subtitle_y = fy1 + 88 - subtitle_bbox[1]
        draw.text(((fx1 + fx2 - label_width) / 2, label_y), spec.footer_label, font=label_font, fill=spec.footer_text_fill)
        draw.text(((fx1 + fx2 - subtitle_width) / 2, subtitle_y), spec.footer_subtitle, font=subtitle_font, fill=spec.footer_text_fill)
    else:
        label_font = _font(font_path, 44)
        label_bbox = _text_bbox(draw, spec.footer_label, label_font)
        label_width = label_bbox[2] - label_bbox[0]
        label_height = label_bbox[3] - label_bbox[1]
        label_x = (fx1 + fx2 - label_width) / 2
        label_y = fy1 + ((fy2 - fy1) - label_height) / 2 - label_bbox[1]
        draw.text((label_x, label_y), spec.footer_label, font=label_font, fill=spec.footer_text_fill)

    return {
        "issue_number": issue_no,
        "issue_label": issue_label,
        "issue_font_size": issue_font.size,
        "issue_style": "solid_capsule",
        "issue_box": list(spec.issue_box),
        "footer_label": spec.footer_label,
        "footer_subtitle": spec.footer_subtitle,
        "footer_box": list(spec.footer_box),
    }


def make_cover(
    item: dict,
    out_dir: Path,
    template_root: Path,
    font_path: Path = DEFAULT_FONT,
    mode: str = ALLOWED_MODE,
) -> Path:
    forbidden = sorted(PRODUCTION_FIELDS.intersection(item))
    if forbidden:
        raise CoverInputError("PROTOTYPE_ONLY", f"production fields are forbidden in the prototype renderer: {forbidden}")
    requested_template = str(item.get("template") or "").strip().lower()
    if requested_template and requested_template != "auto" and requested_template not in TEMPLATES:
        allowed = ["auto", *ROTATION_ORDER]
        raise CoverInputError("TEMPLATE_UNKNOWN", f"template must be one of {allowed}: {requested_template!r}")
    filename = _validate_filename(item.get("filename"))
    source_title, display_title, used_short_title = resolve_display_title(item)
    issue_no = normalize_issue_number(item.get("issue_no"))
    template_name, template_selection = resolve_template_name(requested_template, issue_no)
    spec = TEMPLATES[template_name]
    template_path = template_root / spec.filename
    if not template_path.is_file():
        raise FileNotFoundError(f"Missing prototype master: {template_path}")
    cover = Image.open(template_path).convert("RGBA")
    if cover.size != CANVAS:
        cover = ImageOps.fit(cover, CANVAS, Image.Resampling.LANCZOS, centering=(0.5, 0.5)).convert("RGBA")
    draw = ImageDraw.Draw(cover)
    fnt, lines = choose_title_layout(draw, display_title, spec, font_path)
    line_boxes = [_text_bbox(draw, line, fnt) for line in lines]
    line_heights = [box[3] - box[1] for box in line_boxes]
    total_height = sum(line_heights) + spec.line_spacing * (len(lines) - 1)
    x1, y1, x2, y2 = spec.title_box
    left_pad = spec.stroke_width
    top_pad = spec.stroke_width
    right_pad = max(spec.stroke_width, spec.shadow_offset[0] + spec.stroke_width)
    bottom_pad = max(spec.stroke_width, spec.shadow_offset[1] + spec.stroke_width)
    content_height = (y2 - y1) - top_pad - bottom_pad
    cursor_y = y1 + top_pad + (content_height - total_height) / 2

    def provisional_boxes(start_y: float) -> list[list[int]]:
        boxes: list[list[int]] = []
        probe_y = start_y
        for raw_box, height in zip(line_boxes, line_heights):
            width = raw_box[2] - raw_box[0]
            boxes.append([
                round(x1 + left_pad - spec.stroke_width),
                round(probe_y - spec.stroke_width),
                round(x1 + left_pad + width + right_pad),
                round(probe_y + height + bottom_pad),
            ])
            probe_y += height + spec.line_spacing
        return boxes

    # A wider title band can share horizontal space with a top-right badge as
    # long as the actual glyphs do not. If a one-line title just clips that
    # badge, move the whole title group below it while staying inside the fixed
    # title and person-safe regions.
    probe_boxes = provisional_boxes(cursor_y)
    required_shift = 0
    for probe in probe_boxes:
        for reserved in spec.reserved_boxes:
            if _intersects(tuple(probe), reserved):
                required_shift = max(required_shift, reserved[3] - probe[1] + 4)
    if required_shift:
        shifted = provisional_boxes(cursor_y + required_shift)
        if all(box[3] <= y2 for box in shifted) and not any(
            _intersects(tuple(box), reserved)
            for box in shifted
            for reserved in spec.reserved_boxes
        ):
            cursor_y += required_shift

    rendered_boxes: list[list[int]] = []
    for line, raw_box, height in zip(lines, line_boxes, line_heights):
        width = raw_box[2] - raw_box[0]
        x = x1 + left_pad
        y = cursor_y - raw_box[1]
        if spec.shadow_offset != (0, 0):
            draw.text(
                (x + spec.shadow_offset[0], y + spec.shadow_offset[1]),
                line,
                font=fnt,
                fill=spec.shadow_fill,
                stroke_width=spec.stroke_width,
                stroke_fill=spec.shadow_fill,
            )
        draw.text(
            (x, y),
            line,
            font=fnt,
            fill=spec.fill,
            stroke_width=spec.stroke_width,
            stroke_fill=spec.stroke_fill,
        )
        rendered = [
            round(x - spec.stroke_width),
            round(cursor_y - spec.stroke_width),
            round(x + width + right_pad),
            round(cursor_y + height + bottom_pad),
        ]
        if rendered[0] < x1 or rendered[1] < y1 or rendered[2] > x2 or rendered[3] > y2:
            raise RuntimeError(f"TITLE_BOUNDS_BUG: {rendered} is outside {spec.title_box}")
        rendered_boxes.append(rendered)
        cursor_y += height + spec.line_spacing

    gx1, gy1, gx2, gy2 = spec.person_guard_box
    overlapping = [
        box for box in rendered_boxes
        if box[0] < gx2 and box[2] > gx1 and box[1] < gy2 and box[3] > gy1
    ]
    if overlapping:
        raise RuntimeError(f"TITLE_PERSON_OVERLAP: {overlapping} intersects {spec.person_guard_box}")
    reserved_overlaps = []
    for reserved in spec.reserved_boxes:
        rx1, ry1, rx2, ry2 = reserved
        for box in rendered_boxes:
            if box[0] < rx2 and box[2] > rx1 and box[1] < ry2 and box[3] > ry1:
                reserved_overlaps.append({"text_box": box, "reserved_box": list(reserved)})
    if reserved_overlaps:
        raise RuntimeError(f"TITLE_STATIC_OVERLAP: {reserved_overlaps}")

    if _intersects(spec.issue_box, spec.person_guard_box):
        raise RuntimeError(f"ISSUE_PERSON_OVERLAP: {spec.issue_box} intersects {spec.person_guard_box}")
    if _intersects(spec.footer_box, spec.person_guard_box):
        raise RuntimeError(f"FOOTER_PERSON_OVERLAP: {spec.footer_box} intersects {spec.person_guard_box}")
    scripted_chrome = _draw_scripted_chrome(draw, spec, font_path, issue_no)

    out_dir.mkdir(parents=True, exist_ok=True)
    out_path = out_dir / filename
    cover.convert("RGB").save(out_path, quality=96, dpi=(144, 144))
    lints = []
    if used_short_title:
        lints.append("SHORT_TITLE_USED")
    if fnt.size == spec.min_font:
        lints.append("FONT_AT_MINIMUM")
    report = {
        "schema_version": 2,
        "status": "PASS",
        "mode": mode,
        "template": template_name,
        "template_selection": template_selection,
        "rotation_order": list(ROTATION_ORDER),
        "source_title": source_title,
        "display_title": display_title,
        "short_title_used": used_short_title,
        "title_units": round(title_units(display_title), 2),
        "font_size": fnt.size,
        "title_style": "outlined_sticker",
        "title_stroke_width": spec.stroke_width,
        "title_shadow_offset": list(spec.shadow_offset),
        "lines": lines,
        "title_box": list(spec.title_box),
        "rendered_boxes": rendered_boxes,
        "person_guard_box": list(spec.person_guard_box),
        "person_overlap": False,
        "reserved_boxes": [list(box) for box in spec.reserved_boxes],
        "static_overlap": False,
        **scripted_chrome,
        "issue_person_overlap": False,
        "footer_person_overlap": False,
        "canvas": list(CANVAS),
        "lints": lints,
    }
    out_path.with_suffix(".layout.json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return out_path


def _guard_output_dir(out_dir: Path) -> None:
    forbidden_parts = {"待发布", "归档"}
    if any(part in forbidden_parts for part in out_dir.resolve().parts):
        raise CoverInputError("COVER_OUTPUT_FORBIDDEN", "renderer output cannot directly target pending/archive business directories")


def main() -> None:
    parser = argparse.ArgumentParser(description="Render deterministic single-title avatar covers.")
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--template-root", type=Path, default=DEFAULT_TEMPLATE_ROOT)
    parser.add_argument("--font", type=Path, default=DEFAULT_FONT)
    args = parser.parse_args()
    _guard_output_dir(args.out_dir)
    manifest = json.loads(args.manifest.read_text(encoding="utf-8-sig"))
    mode = manifest.get("mode") if isinstance(manifest, dict) else None
    if mode not in ALLOWED_MODES:
        raise CoverInputError("MODE_INVALID", f"manifest mode must be one of {sorted(ALLOWED_MODES)}")
    items = manifest.get("items")
    if not isinstance(items, list) or not items:
        raise CoverInputError("ITEMS_INVALID", "manifest items must be a non-empty array")
    if manifest.get("cover_background_policy"):
        raise CoverInputError("PROTOTYPE_ONLY", "production cover policies are not accepted by the prototype renderer")
    outputs = [make_cover(item, args.out_dir, args.template_root, args.font, mode=mode) for item in items]
    print(json.dumps({"status": "PASS", "count": len(outputs), "outputs": [str(path) for path in outputs]}, ensure_ascii=True))


if __name__ == "__main__":
    main()
