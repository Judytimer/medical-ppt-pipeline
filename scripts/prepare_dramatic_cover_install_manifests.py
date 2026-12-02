from __future__ import annotations

import argparse
import json
from pathlib import Path

from PIL import Image


def main() -> int:
    parser = argparse.ArgumentParser(description="Prepare exact-batch install manifests for dramatic covers.")
    parser.add_argument("titles_manifest", type=Path)
    parser.add_argument("--covers-dir", required=True, type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--business-root", type=Path, default=Path(r"F:\医疗\医疗拼图"))
    parser.add_argument("--account", default="ppt赶稿库")
    args = parser.parse_args()

    source_manifest = args.titles_manifest.resolve()
    covers_dir = args.covers_dir.resolve()
    out_dir = args.out_dir.resolve()
    business_root = args.business_root.resolve()
    data = json.loads(source_manifest.read_text(encoding="utf-8-sig"))
    items = data.get("items", [])
    if not items:
        raise SystemExit("titles manifest has no items")

    grouped: dict[tuple[str, str], list[dict]] = {}
    seen_targets: set[str] = set()
    for item in items:
        batch = str(item.get("batch", "")).strip()
        state = str(item.get("business_state", "")).strip().lower()
        project = str(item.get("project_name", "")).strip()
        filename = str(item.get("filename", "")).strip()
        display_title = str(item.get("display_title", "")).strip()
        source_ppt = Path(str(item.get("source_ppt", ""))).resolve()
        if state not in {"pending", "archive"}:
            raise SystemExit(f"invalid business_state for {project}: {state}")
        if not batch or Path(batch).name != batch:
            raise SystemExit(f"invalid batch for {project}: {batch}")
        if not project or Path(project).name != project:
            raise SystemExit(f"invalid project_name: {project!r}")
        if not source_ppt.is_file():
            raise SystemExit(f"source PPT missing for {project}: {source_ppt}")
        if source_ppt.stem != project:
            raise SystemExit(f"project/source mismatch: {project!r} != {source_ppt.stem!r}")
        cover_path = covers_dir / filename
        if not cover_path.is_file():
            raise SystemExit(f"generated cover missing for {project}: {cover_path}")
        with Image.open(cover_path) as cover:
            if cover.size != (1200, 1600):
                raise SystemExit(f"bad cover dimensions for {project}: {cover.size}")

        state_dir = "待发布" if state == "pending" else "归档"
        batch_root = business_root / state_dir / args.account / batch
        project_dir = batch_root / project
        if not project_dir.is_dir():
            raise SystemExit(f"exact target project missing: {project_dir}")
        target_key = str(project_dir).casefold()
        if target_key in seen_targets:
            raise SystemExit(f"duplicate target project: {project_dir}")
        seen_targets.add(target_key)
        current_cover = project_dir / "成品封面图.png"
        if not current_cover.is_file():
            raise SystemExit(f"project no longer has a cover: {current_cover}")

        grouped.setdefault((batch, state), []).append(
            {
                "account_id": args.account,
                "project_name": project,
                "display_title": display_title,
                "business_state": state,
                "source_ppt": str(source_ppt),
                "cover_path": str(cover_path),
                "expected_collage_count": len(list(project_dir.glob("拼图_*.png"))),
            }
        )

    out_dir.mkdir(parents=True, exist_ok=True)
    outputs: list[dict] = []
    for (batch, state), rows in sorted(grouped.items()):
        output = out_dir / f"install-{batch}-{state}.json"
        payload = {
            "schema": "dramatic-story-cover-install-v1",
            "account": args.account,
            "batch": batch,
            "business_state": state,
            "items": rows,
        }
        output.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        outputs.append({"batch": batch, "state": state, "count": len(rows), "manifest": str(output)})

    report = {
        "status": "PASS",
        "source_manifest": str(source_manifest),
        "count": sum(row["count"] for row in outputs),
        "outputs": outputs,
    }
    report_path = out_dir / "install-manifest-preparation.json"
    report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({**report, "report": str(report_path)}, ensure_ascii=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
