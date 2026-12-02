from __future__ import annotations

import argparse
import csv
import hashlib
import json
import re
import unicodedata
import zipfile
from collections import Counter, defaultdict
from datetime import datetime
from pathlib import Path
from xml.etree import ElementTree as ET


SOURCE_ROOT = Path(r"F:\医疗\10.14\1014更新")
ARCHIVE_DIR_NAME = "【已归档-勿重复加工】"
ACTIVE_DIR_NAME = "QQ新下载解压-20261022"


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def semantic_package_part(name: str, data: bytes) -> bytes:
    """Remove known non-content identifiers from semantic XML comparisons."""
    if name.lower().startswith("ppt/charts/") and name.lower().endswith(".xml"):
        text = data.decode("utf-8", errors="replace")
        text = re.sub(r'(\bchartId=")[^"]*(")', r"\1{VOLATILE-ID}\2", text)
        return text.encode("utf-8")
    return data


def normalize_name_key(name: str) -> str:
    return unicodedata.normalize("NFC", name).strip().casefold()


def natural_slide_key(name: str) -> tuple[int, str]:
    match = re.search(r"slide(\d+)\.xml$", name, re.IGNORECASE)
    return (int(match.group(1)) if match else 10**9, name)


def pptx_fingerprints(path: Path) -> dict[str, object]:
    result: dict[str, object] = {
        "package_hash": "",
        "semantic_hash": "",
        "slide_count": None,
        "text_hash": "",
        "media_hash": "",
        "notes_hash": "",
        "error": "",
    }
    try:
        with zipfile.ZipFile(path, "r") as archive:
            entries = [item.filename for item in archive.infolist() if not item.is_dir()]

            package_digest = hashlib.sha256()
            for name in sorted(entries):
                normalized = name.replace("\\", "/")
                if normalized.startswith("docProps/"):
                    continue
                package_digest.update(normalized.encode("utf-8", errors="surrogatepass"))
                package_digest.update(b"\0")
                package_digest.update(archive.read(name))
                package_digest.update(b"\0")
            result["package_hash"] = package_digest.hexdigest()

            slide_names = sorted(
                [name for name in entries if re.fullmatch(r"ppt/slides/slide\d+\.xml", name, re.IGNORECASE)],
                key=natural_slide_key,
            )
            result["slide_count"] = len(slide_names)

            slide_texts: list[str] = []
            for name in slide_names:
                root = ET.fromstring(archive.read(name))
                texts = []
                for node in root.iter():
                    if node.tag.endswith("}t") and node.text:
                        value = re.sub(r"\s+", " ", node.text).strip()
                        if value:
                            texts.append(value)
                slide_texts.append("\u241f".join(texts))
            text_blob = "\u241e".join(slide_texts).encode("utf-8")
            result["text_hash"] = sha256_bytes(text_blob)

            media_items = []
            for name in entries:
                if name.lower().startswith("ppt/media/"):
                    data = archive.read(name)
                    media_items.append((len(data), sha256_bytes(data)))
            media_items.sort()
            result["media_hash"] = sha256_bytes(json.dumps(media_items, ensure_ascii=False).encode("utf-8"))

            notes_texts: list[str] = []
            note_names = sorted(
                [name for name in entries if re.fullmatch(r"ppt/notesSlides/notesSlide\d+\.xml", name, re.IGNORECASE)],
                key=lambda value: int(re.search(r"(\d+)", Path(value).stem).group(1)),
            )
            for name in note_names:
                root = ET.fromstring(archive.read(name))
                texts = []
                for node in root.iter():
                    if node.tag.endswith("}t") and node.text:
                        value = re.sub(r"\s+", " ", node.text).strip()
                        if value:
                            texts.append(value)
                notes_texts.append("\u241f".join(texts))
            result["notes_hash"] = sha256_bytes("\u241e".join(notes_texts).encode("utf-8"))

            chart_and_embed = []
            for name in entries:
                lower = name.lower()
                if lower.startswith("ppt/charts/") or lower.startswith("ppt/embeddings/"):
                    data = archive.read(name)
                    normalized_data = semantic_package_part(name, data)
                    chart_and_embed.append((lower, len(normalized_data), sha256_bytes(normalized_data)))
            chart_and_embed.sort()

            semantic_payload = {
                "slide_count": result["slide_count"],
                "slide_texts": slide_texts,
                "media": media_items,
                "notes": notes_texts,
                "charts_embeddings": chart_and_embed,
            }
            result["semantic_hash"] = sha256_bytes(
                json.dumps(semantic_payload, ensure_ascii=False, sort_keys=True).encode("utf-8")
            )
    except Exception as exc:  # noqa: BLE001
        result["error"] = f"{type(exc).__name__}: {exc}"
    return result


def clean_title(filename: str) -> str:
    title = Path(filename).stem
    title = unicodedata.normalize("NFC", title)
    title = re.sub(r"^~\$", "", title)
    title = re.sub(r"【(?:最新|更新版)】", "", title)
    title = re.sub(r"^20\d{2}(?:最新|更新版)", "", title)
    title = re.sub(r"[（(]\s*\d+\s*[)）]$", "", title)
    title = re.sub(r"[_\-]?\d{6,12}$", "", title)
    title = re.sub(r"[_\-]?\d+页$", "", title, flags=re.IGNORECASE)
    title = re.sub(r"[（(]\d+页[)）]$", "", title, flags=re.IGNORECASE)
    title = re.sub(r"(?i)(pptx?|课件|带参考文献|最终版|动画版|bg)$", "", title)
    title = re.sub(r"(?:蓝色|红色|绿色|紫色|简约商务风)$", "", title)
    title = re.sub(r"[_\s]+", " ", title).strip(" _-—｜|，,。.")
    return title


VISUAL_RULES: list[tuple[str, str]] = [
    ("妇产与生殖", r"妇科|产科|孕|妊娠|分娩|产后|胎儿|胎膜|子宫|卵巢|宫颈|乳腺|备孕|盆底"),
    ("儿科与新生儿", r"患儿|儿童|小儿|儿科|新生儿|婴儿|早产儿|幼儿|宝宝"),
    ("眼耳鼻喉与口腔", r"眼|角膜|视网膜|耳|鼻|咽|喉|口腔|牙|听力|眩晕|扁桃体"),
    ("呼吸与胸部", r"肺|呼吸|气道|气管|支气管|哮喘|氧疗|低氧|胸腔|胸膜|咳嗽|咳痰|ARDS|COPD|慢阻肺|机械通气|呼吸机|NPPV|俯卧位通气|血气"),
    ("心血管与循环", r"心脏|心衰|心力衰竭|心电|心律|冠心|心肌|心梗|二尖瓣|室间隔|瓣膜|主动脉|高血压|低血压|血压|降压|血栓|静脉|动脉|循环|房颤|CCU|起搏器|PCI|高脂血症"),
    ("神经系统", r"脑|神经|卒中|偏瘫|癫痫|帕金森|意识障碍|蛛网膜|颅|脊髓|腰大池|肌无力|面瘫|面神经"),
    ("消化与肝胆胰", r"胃|肠|肝|胆|胰|脾|消化|食管|肛|直肠|结肠|十二指肠|幽门|腹膜|腹痛|急腹症|阑尾|便秘|腹股沟疝|ERCP|ESD"),
    ("泌尿与肾脏", r"肾|泌尿|尿路|膀胱|输尿管|前列腺|透析|血液净化|尿失禁|尿潴留|导尿|留置尿管"),
    ("骨科与运动康复", r"骨|关节|腰椎|颈椎|脊柱|髋|膝|肩|踝|足|手外科|骨折|韧带|运动|康复|腰痛|颈痛|疼痛管理"),
    ("内分泌与代谢", r"糖尿病|血糖|甲状腺|代谢|肥胖|痛风|尿酸|酮症|胰岛素|低血糖|高钾血症"),
    ("皮肤、伤口与造口", r"皮肤|压疮|压力性损伤|创面|伤口|造口|烧伤|烫伤|溃疡|皮炎|皮疹|疱疹|毛囊炎|臁疮|湿疹|坏死性筋膜炎|VSD负压"),
    ("血液、免疫与风湿", r"白血病|贫血|血友病|血小板|淋巴瘤|骨髓|风湿|类风湿|红斑狼疮|免疫|血液病|紫癜|cSLE|SAPHO|炎症性肌病"),
    ("肿瘤综合", r"肿瘤|癌|化疗|放疗|姑息|缓和医疗"),
    ("感染、急诊与重症", r"感染|脓毒症|休克|急诊|急救|重症|ICU|多器官|创伤|中毒|抢救|复苏|发热|AED|海姆立克|误吸|除颤|传染病|耐药|院感|职业暴露|破伤风"),
    ("精神与心理", r"精神分裂|焦虑|抑郁|心理|精神科|睡眠障碍"),
    ("中医护理", r"中医|针灸|艾灸|耳穴|火龙罐|拔罐|经络|穴位|中药|辨证|不寐|痹症|喘症"),
    ("护理技术与患者安全", r"导管|置管|输液|输血|注射|采血|护理技术|护理操作|跌倒|坠床|不良事件|患者安全|消毒|隔离|手卫生|约束|气囊|引流|PICC|CVC|留置针|外渗|回血|管道滑脱|围手术期|连续输注"),
    ("护理管理、教学与汇报", r"护士长|工作总结|工作计划|进修汇报|结业汇报|教学|带教|说课|比赛|竞赛|质量改进|品管圈|QCC|管理|科研|论文|文献检索|职称|法律|法规|专科护士|优质护理|一科一品|责任制整体护理|人文关怀|护患沟通|护理服务|病房巡视|护理工作|暖心护理|护理个案和护理专案"),
]

TYPE_RULES: list[tuple[str, str]] = [
    ("个案与病例讨论", r"个案|病例|疑难病例|案例"),
    ("护理查房", r"查房"),
    ("管理总结与项目汇报", r"工作总结|工作计划|年中总结|年度总结|汇报|竞赛|比赛|品管圈|QCC|质量改进|一科一品|优质护理"),
    ("教学、培训与进修", r"教学|培训|小讲课|授课|说课|进修|操作示范|能力大赛|PBL"),
    ("指南、共识与循证", r"指南|共识|标准|循证|专家共识|规范"),
    ("健康宣教与科普", r"宣教|健康教育|科普|探秘|认识|预防|早期识别|知识"),
    ("专病护理与护理技术", r"护理|管理|评估|处置|技术|康复"),
]


def classify_title(title: str) -> tuple[str, str, list[str]]:
    visual_theme = "综合医学与其他"
    for label, pattern in VISUAL_RULES:
        if re.search(pattern, title, re.IGNORECASE):
            visual_theme = label
            break

    content_type = "其他内容"
    for label, pattern in TYPE_RULES:
        if re.search(pattern, title, re.IGNORECASE):
            content_type = label
            break

    tags = []
    tag_rules = [
        ("中医", r"中医|针灸|艾灸|耳穴|火龙罐|拔罐|经络|穴位|中药|辨证"),
        ("肿瘤", r"肿瘤|癌|化疗|放疗"),
        ("儿科", r"患儿|儿童|小儿|儿科|新生儿|婴儿|早产儿"),
        ("康复", r"康复|训练|功能锻炼"),
        ("急重症", r"急诊|重症|ICU|CCU|休克|抢救|复苏|ARDS"),
    ]
    for tag, pattern in tag_rules:
        if re.search(pattern, title, re.IGNORECASE):
            tags.append(tag)
    return visual_theme, content_type, tags


def bucket_for(path: Path, source_root: Path) -> str:
    relative = path.relative_to(source_root)
    parts = relative.parts
    if parts and parts[0] == ARCHIVE_DIR_NAME:
        return "已归档"
    if parts and parts[0] == ACTIVE_DIR_NAME:
        return "主要素材"
    if len(parts) == 1:
        return "根目录素材"
    return "其他"


def write_csv(path: Path, rows: list[dict[str, object]], fieldnames: list[str]) -> None:
    with path.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fieldnames, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(rows)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, default=SOURCE_ROOT)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--reuse-duplicates", action="store_true")
    args = parser.parse_args()

    source_root = args.source.resolve()
    out_dir = args.out.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    files = sorted(
        [path for path in source_root.rglob("*") if path.is_file() and path.suffix.lower() in {".pptx", ".ppt"}],
        key=lambda value: str(value).casefold(),
    )

    inventory_rows: list[dict[str, object]] = []
    groups: dict[str, list[Path]] = defaultdict(list)
    for path in files:
        relative = str(path.relative_to(source_root))
        bucket = bucket_for(path, source_root)
        inventory_rows.append(
            {
                "filename": path.name,
                "relative_path": relative,
                "bucket": bucket,
                "size_bytes": path.stat().st_size,
                "modified": datetime.fromtimestamp(path.stat().st_mtime).isoformat(timespec="seconds"),
            }
        )
        groups[normalize_name_key(path.name)].append(path)

    duplicate_groups = {key: value for key, value in groups.items() if len(value) > 1}
    duplicate_summary_rows: list[dict[str, object]] = []
    duplicate_detail_rows: list[dict[str, object]] = []
    status_counter: Counter[str] = Counter()

    if args.reuse_duplicates:
        existing_summary = out_dir / "duplicate-name-audit.csv"
        if not existing_summary.exists():
            raise FileNotFoundError(f"Cannot reuse missing report: {existing_summary}")
        with existing_summary.open("r", encoding="utf-8-sig", newline="") as handle:
            duplicate_summary_rows = list(csv.DictReader(handle))
        status_counter.update(row["status"] for row in duplicate_summary_rows)

    for _, group_paths in ([] if args.reuse_duplicates else sorted(duplicate_groups.items(), key=lambda item: item[1][0].name.casefold())):
        file_results = []
        for path in group_paths:
            binary_hash = sha256_file(path)
            fingerprints = pptx_fingerprints(path) if path.suffix.lower() == ".pptx" else {
                "package_hash": "",
                "semantic_hash": "",
                "slide_count": None,
                "text_hash": "",
                "media_hash": "",
                "notes_hash": "",
                "error": "旧版 .ppt 暂不解析内部包",
            }
            item = {
                "filename": path.name,
                "relative_path": str(path.relative_to(source_root)),
                "bucket": bucket_for(path, source_root),
                "size_bytes": path.stat().st_size,
                "binary_sha256": binary_hash,
                **fingerprints,
            }
            file_results.append(item)

        binary_values = {item["binary_sha256"] for item in file_results}
        errors = [str(item["error"]) for item in file_results if item["error"]]
        package_values = {item["package_hash"] for item in file_results if item["package_hash"]}
        semantic_values = {item["semantic_hash"] for item in file_results if item["semantic_hash"]}

        if len(binary_values) == 1:
            status = "完全相同（字节级）"
        elif not errors and len(package_values) == 1:
            status = "内容及版式相同（仅容器或元数据不同）"
        elif not errors and len(semantic_values) == 1:
            status = "核心内容相同（版式或内部结构有差异）"
        elif errors:
            status = "无法完整判定"
        else:
            status = "内容不同"

        status_counter[status] += 1
        duplicate_summary_rows.append(
            {
                "filename": group_paths[0].name,
                "copies": len(group_paths),
                "status": status,
                "binary_variants": len(binary_values),
                "package_variants": len(package_values),
                "semantic_variants": len(semantic_values),
                "buckets": " | ".join(sorted({str(item["bucket"]) for item in file_results})),
                "paths": " | ".join(str(path.relative_to(source_root)) for path in group_paths),
                "errors": " | ".join(errors),
            }
        )
        for item in file_results:
            duplicate_detail_rows.append({"group_status": status, **item})

    active_files = [
        path
        for path in files
        if bucket_for(path, source_root) in {"主要素材", "根目录素材"} and not path.name.startswith("~$")
    ]
    normalized_title_groups: dict[str, list[Path]] = defaultdict(list)
    for path in active_files:
        normalized_title_groups[clean_title(path.name).casefold()].append(path)

    classification_rows: list[dict[str, object]] = []
    theme_counter: Counter[str] = Counter()
    type_counter: Counter[str] = Counter()
    for _, title_paths in sorted(normalized_title_groups.items(), key=lambda item: clean_title(item[1][0].name).casefold()):
        title = clean_title(title_paths[0].name)
        theme, content_type, tags = classify_title(title)
        theme_counter[theme] += 1
        type_counter[content_type] += 1
        classification_rows.append(
            {
                "normalized_title": title,
                "visual_theme": theme,
                "content_type": content_type,
                "tags": "、".join(tags),
                "file_occurrences": len(title_paths),
                "example_paths": " | ".join(str(path.relative_to(source_root)) for path in title_paths[:5]),
            }
        )

    write_csv(
        out_dir / "inventory.csv",
        inventory_rows,
        ["filename", "relative_path", "bucket", "size_bytes", "modified"],
    )
    if not args.reuse_duplicates:
        write_csv(
            out_dir / "duplicate-name-audit.csv",
            duplicate_summary_rows,
            ["filename", "copies", "status", "binary_variants", "package_variants", "semantic_variants", "buckets", "paths", "errors"],
        )
        write_csv(
            out_dir / "duplicate-file-details.csv",
            duplicate_detail_rows,
            [
                "filename",
                "group_status",
                "relative_path",
                "bucket",
                "size_bytes",
                "slide_count",
                "binary_sha256",
                "package_hash",
                "semantic_hash",
                "text_hash",
                "media_hash",
                "notes_hash",
                "error",
            ],
        )
    write_csv(
        out_dir / "title-classification.csv",
        classification_rows,
        ["normalized_title", "visual_theme", "content_type", "tags", "file_occurrences", "example_paths"],
    )

    summary = {
        "source_root": str(source_root),
        "generated_at": datetime.now().isoformat(timespec="seconds"),
        "total_files": len(files),
        "office_temp_files": sum(1 for path in files if path.name.startswith("~$")),
        "bucket_counts": dict(Counter(row["bucket"] for row in inventory_rows)),
        "exact_unique_filenames": len(groups),
        "duplicate_filename_groups": len(duplicate_groups),
        "duplicate_filename_files": sum(len(paths) for paths in duplicate_groups.values()),
        "duplicate_status_counts": dict(status_counter),
        "archive_active_same_name_groups": sum(
            1
            for row in duplicate_summary_rows
            if "主要素材" in str(row.get("buckets", "")) and "已归档" in str(row.get("buckets", ""))
        ),
        "active_files": len(active_files),
        "normalized_active_titles": len(normalized_title_groups),
        "visual_theme_counts": dict(theme_counter.most_common()),
        "content_type_counts": dict(type_counter.most_common()),
    }
    (out_dir / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")

    lines = [
        "# 医护PPT源素材题名与同名文件审计",
        "",
        f"- 源目录：`{source_root}`",
        f"- PPT/PPTX总数：{summary['total_files']}",
        f"- 其中Office临时占位文件：{summary['office_temp_files']}",
        f"- 主要素材：{summary['bucket_counts'].get('主要素材', 0)}",
        f"- 根目录素材：{summary['bucket_counts'].get('根目录素材', 0)}",
        f"- 已归档：{summary['bucket_counts'].get('已归档', 0)}",
        f"- 不同的原始文件名数：{summary['exact_unique_filenames']}",
        f"- 出现重复的文件名组：{summary['duplicate_filename_groups']}",
        f"- 重复文件名涉及文件数：{summary['duplicate_filename_files']}",
        f"- 有效活跃PPT：{summary['active_files']}",
        f"- 活跃素材清洗后题名数：{summary['normalized_active_titles']}",
        "",
        "## 同名文件判定",
        "",
    ]
    for status, count in status_counter.most_common():
        lines.append(f"- {status}：{count}组")
    lines.append(f"- 已归档目录与主要素材之间再次出现的同名题目：{summary['archive_active_same_name_groups']}组")
    lines.extend(["", "## 非字节级完全相同的同名文件", ""])
    for row in duplicate_summary_rows:
        if row["status"] != "完全相同（字节级）":
            lines.append(f"- `{row['filename']}`：{row['copies']}份，{row['status']}")
    lines.extend(["", "## 医学视觉主题（按清洗后的活跃题名计）", ""])
    for label, count in theme_counter.most_common():
        lines.append(f"- {label}：{count}")
    lines.extend(["", "## 内容类型（按清洗后的活跃题名计）", ""])
    for label, count in type_counter.most_common():
        lines.append(f"- {label}：{count}")
    lines.extend(
        [
            "",
            "## 判定说明",
            "",
            "- 完全相同：整份文件SHA-256一致。",
            "- 内容及版式相同：PPTX内部除文档属性外的包内容一致，差异只来自容器或元数据。",
            "- 核心内容相同：页数、页面文字、图片媒体、备注、图表和嵌入对象一致，但版式包或内部结构不同。",
            "- 内容不同：同名文件的核心内容指纹不同。",
            "- 分类为文件名规则初筛，用于设计底图库，不代表医学审核。",
        ]
    )
    (out_dir / "report.md").write_text("\n".join(lines) + "\n", encoding="utf-8")

    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
