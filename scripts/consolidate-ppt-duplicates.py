from __future__ import annotations

import argparse
import csv
import hashlib
import json
import re
import shutil
import zipfile
from collections import defaultdict
from datetime import datetime
from pathlib import Path


SOURCE_DEFAULT = Path(r"F:\医疗\10.14\1014更新")
BACKUP_NAME_DEFAULT = "【重复文件备份-20261024】"
ARCHIVE_NAME = "【已归档-勿重复加工】"
ACTIVE_NAME = "QQ新下载解压-20261022"

# These two groups were exported by local PowerPoint at 1600x900 and every
# corresponding slide had an identical SHA-256 image hash.
VISUALLY_EQUIVALENT_FILENAMES = {
    "RICU呼吸重症监护室专科护士进修汇报.pptx",
    "三步法+六步法血气分析解读.pptx",
}


def file_hash(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def slide_count(path: Path) -> int:
    try:
        with zipfile.ZipFile(path, "r") as archive:
            return sum(
                1
                for name in archive.namelist()
                if re.fullmatch(r"ppt/slides/slide\d+\.xml", name, re.IGNORECASE)
            )
    except Exception:
        return 0


def is_within(path: Path, parent: Path) -> bool:
    try:
        path.resolve().relative_to(parent.resolve())
        return True
    except ValueError:
        return False


def bucket(path: Path, source: Path) -> str:
    parts = path.relative_to(source).parts
    if parts and parts[0] == ARCHIVE_NAME:
        return "已归档"
    if parts and parts[0] == ACTIVE_NAME:
        return "主要素材"
    if len(parts) == 1:
        return "根目录素材"
    return "其他"


def canonical_rank(path: Path, source: Path) -> tuple[int, int, str]:
    rel = path.relative_to(source)
    kind = bucket(path, source)
    priority = {"已归档": 0, "根目录素材": 1, "主要素材": 2, "其他": 3}[kind]
    return (priority, len(rel.parts), str(rel).casefold())


def source_tag(path: Path, source: Path) -> str:
    for part in reversed(path.relative_to(source).parts[:-1]):
        match = re.search(r"(?<!\d)(\d{3,4})(?:原件|医护)?", part)
        if match:
            return match.group(1)
    return "异版"


def safe_version_name(path: Path, slides: int, digest: str, source: Path) -> Path:
    tag = source_tag(path, source)
    stem = path.stem
    stem = re.sub(r"_\d+页_[^_]+_[0-9a-fA-F]{8}$", "", stem)
    candidate = path.with_name(f"{stem}_{slides}页_{tag}_{digest[:8]}.pptx")
    counter = 2
    while candidate.exists() and candidate != path:
        candidate = path.with_name(f"{stem}_{slides}页_{tag}_{digest[:8]}_v{counter}.pptx")
        counter += 1
    return candidate


def backup_target(path: Path, source: Path, backup: Path, digest: str) -> Path:
    rel = path.relative_to(source)
    candidate = backup / rel
    if not candidate.exists():
        return candidate
    if file_hash(candidate) == digest:
        return candidate.with_name(f"{candidate.stem}_{digest[:8]}{candidate.suffix}")
    return candidate.with_name(f"{candidate.stem}_{digest[:8]}{candidate.suffix}")


def write_csv(path: Path, rows: list[dict[str, object]], fields: list[str]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(rows)


def scan(source: Path, backup: Path) -> list[dict[str, object]]:
    rows = []
    for path in sorted(source.rglob("*.pptx"), key=lambda value: str(value).casefold()):
        if is_within(path, backup) or path.name.startswith("~$"):
            continue
        digest = file_hash(path)
        rows.append(
            {
                "path": path,
                "relative_path": str(path.relative_to(source)),
                "filename": path.name,
                "bucket": bucket(path, source),
                "size_bytes": path.stat().st_size,
                "slide_count": slide_count(path),
                "sha256": digest,
            }
        )
    return rows


def build_plan(rows: list[dict[str, object]], source: Path, backup: Path) -> tuple[list[dict[str, object]], list[dict[str, object]]]:
    actions: list[dict[str, object]] = []
    moved_paths: set[Path] = set()

    by_hash: dict[str, list[dict[str, object]]] = defaultdict(list)
    for row in rows:
        by_hash[str(row["sha256"])].append(row)

    for digest, group in sorted(by_hash.items()):
        if len(group) < 2:
            continue
        ordered = sorted(group, key=lambda row: canonical_rank(Path(row["path"]), source))
        keep = Path(ordered[0]["path"])
        for row in ordered[1:]:
            path = Path(row["path"])
            target = backup_target(path, source, backup, digest)
            actions.append(
                {
                    "action": "MOVE_DUPLICATE",
                    "reason": "SHA256完全相同",
                    "source": str(path),
                    "target": str(target),
                    "canonical": str(keep),
                    "filename": path.name,
                    "slide_count": row["slide_count"],
                    "sha256": digest,
                }
            )
            moved_paths.add(path)

    # Consolidate the two groups that were independently verified by local
    # PowerPoint rendering after the byte-identical copies have been removed.
    for filename in sorted(VISUALLY_EQUIVALENT_FILENAMES):
        group = [row for row in rows if row["filename"] == filename and Path(row["path"]) not in moved_paths]
        if len(group) < 2:
            continue
        ordered = sorted(group, key=lambda row: canonical_rank(Path(row["path"]), source))
        keep = Path(ordered[0]["path"])
        for row in ordered[1:]:
            path = Path(row["path"])
            digest = str(row["sha256"])
            target = backup_target(path, source, backup, digest)
            actions.append(
                {
                    "action": "MOVE_DUPLICATE",
                    "reason": "PowerPoint逐页渲染完全相同",
                    "source": str(path),
                    "target": str(target),
                    "canonical": str(keep),
                    "filename": path.name,
                    "slide_count": row["slide_count"],
                    "sha256": digest,
                }
            )
            moved_paths.add(path)

    remaining = [row for row in rows if Path(row["path"]) not in moved_paths]
    by_name: dict[str, list[dict[str, object]]] = defaultdict(list)
    for row in remaining:
        by_name[str(row["filename"]).casefold()].append(row)

    for _, group in sorted(by_name.items()):
        if len(group) < 2 or len({row["sha256"] for row in group}) < 2:
            continue
        ordered = sorted(group, key=lambda row: canonical_rank(Path(row["path"]), source))
        has_archive = any(row["bucket"] == "已归档" for row in ordered)
        for index, row in enumerate(ordered):
            # Preserve the archived canonical name and version the live variant.
            if has_archive and row["bucket"] == "已归档" and index == 0:
                continue
            path = Path(row["path"])
            target = safe_version_name(path, int(row["slide_count"]), str(row["sha256"]), source)
            actions.append(
                {
                    "action": "RENAME_DISTINCT_VERSION",
                    "reason": "同名但内容指纹不同",
                    "source": str(path),
                    "target": str(target),
                    "canonical": "",
                    "filename": path.name,
                    "slide_count": row["slide_count"],
                    "sha256": row["sha256"],
                }
            )

    return actions, remaining


def apply_plan(actions: list[dict[str, object]], source: Path, backup: Path) -> list[dict[str, object]]:
    results: list[dict[str, object]] = []
    for action in actions:
        src = Path(str(action["source"])).resolve()
        dst = Path(str(action["target"])).resolve()
        if not is_within(src, source):
            raise RuntimeError(f"Unsafe source outside root: {src}")
        if action["action"] == "MOVE_DUPLICATE":
            if not is_within(dst, backup):
                raise RuntimeError(f"Unsafe duplicate target outside backup: {dst}")
        elif action["action"] == "RENAME_DISTINCT_VERSION":
            if src.parent != dst.parent:
                raise RuntimeError(f"Version rename escaped parent directory: {src} -> {dst}")
        if not src.exists():
            raise FileNotFoundError(src)
        if file_hash(src) != action["sha256"]:
            raise RuntimeError(f"Source changed since plan: {src}")
        if dst.exists():
            raise FileExistsError(dst)
        dst.parent.mkdir(parents=True, exist_ok=True)
        if action["action"] == "MOVE_DUPLICATE":
            shutil.move(str(src), str(dst))
        else:
            src.rename(dst)
        results.append({**action, "status": "APPLIED", "applied_at": datetime.now().isoformat(timespec="seconds")})
    return results


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, default=SOURCE_DEFAULT)
    parser.add_argument("--backup-name", default=BACKUP_NAME_DEFAULT)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()

    source = args.source.resolve()
    backup = (source / args.backup_name).resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)

    if not source.exists() or not source.is_dir():
        raise FileNotFoundError(source)
    if not is_within(backup, source) or backup == source:
        raise RuntimeError(f"Unsafe backup path: {backup}")

    rows = scan(source, backup)
    actions, _ = build_plan(rows, source, backup)

    inventory_rows = [{key: value for key, value in row.items() if key != "path"} for row in rows]
    write_csv(
        out / "full-hash-inventory.csv",
        inventory_rows,
        ["filename", "relative_path", "bucket", "size_bytes", "slide_count", "sha256"],
    )
    write_csv(
        out / "consolidation-plan.csv",
        actions,
        ["action", "reason", "source", "target", "canonical", "filename", "slide_count", "sha256"],
    )

    results: list[dict[str, object]] = []
    if args.apply:
        results = apply_plan(actions, source, backup)
        write_csv(
            out / "consolidation-actions.csv",
            results,
            ["action", "reason", "source", "target", "canonical", "filename", "slide_count", "sha256", "status", "applied_at"],
        )

    counts = defaultdict(int)
    for action in actions:
        counts[str(action["action"])] += 1
    summary = {
        "source": str(source),
        "backup": str(backup),
        "mode": "APPLY" if args.apply else "DRY_RUN",
        "scanned_valid_ppts": len(rows),
        "unique_binary_hashes_before": len({row["sha256"] for row in rows}),
        "planned_actions": len(actions),
        "move_duplicate_actions": counts["MOVE_DUPLICATE"],
        "rename_distinct_version_actions": counts["RENAME_DISTINCT_VERSION"],
        "applied_actions": len(results),
        "generated_at": datetime.now().isoformat(timespec="seconds"),
    }
    (out / "consolidation-summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")

    lines = [
        "# PPT重复文件合并报告",
        "",
        f"- 模式：{summary['mode']}",
        f"- 源目录：`{source}`",
        f"- 可恢复备份目录：`{backup}`",
        f"- 扫描有效PPT：{summary['scanned_valid_ppts']}",
        f"- 合并前不同二进制内容：{summary['unique_binary_hashes_before']}",
        f"- 移入重复备份：{summary['move_duplicate_actions']}",
        f"- 同名异版重命名：{summary['rename_distinct_version_actions']}",
        f"- 已执行操作：{summary['applied_actions']}",
        "",
        "## 操作明细",
        "",
    ]
    for action in actions:
        lines.append(
            f"- {action['action']}：`{action['source']}` → `{action['target']}`（{action['reason']}）"
        )
    (out / "consolidation-report.md").write_text("\n".join(lines) + "\n", encoding="utf-8")

    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
