#!/usr/bin/env python3
"""Transactional account/material registry for multi-agent PPT processing."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sqlite3
import sys
import unicodedata
import uuid
from datetime import datetime, timezone
from pathlib import Path


DEFAULT_DB = Path(r"F:\医疗\_pipeline-state\account-material-registry.sqlite3")
ACTIVE = {"CLAIMED", "PROCESSING"}
DONE = {"TECHNICAL_READY", "INSTALLED", "ARCHIVED"}
RETRYABLE = {"REVIEW", "BLOCKED", "RELEASED"}
ALLOWED_TRANSITIONS = {
    "CLAIMED": {"PROCESSING", "REVIEW", "BLOCKED", "RELEASED"},
    "PROCESSING": {"TECHNICAL_READY", "REVIEW", "BLOCKED", "RELEASED"},
    "TECHNICAL_READY": {"INSTALLED", "ARCHIVED", "REVIEW"},
    "INSTALLED": {"ARCHIVED", "REVIEW"},
    "ARCHIVED": {"REVIEW"},
    # A verified local recovery may resume a REVIEW item from its persisted
    # checkpoint.  It must return to PROCESSING first, so the normal
    # PROCESSING -> TECHNICAL_READY -> INSTALLED audit trail is preserved.
    "REVIEW": {"PROCESSING", "RELEASED"},
    "BLOCKED": {"RELEASED"},
    "RELEASED": set(),
}


def now() -> str:
    return datetime.now(timezone.utc).isoformat()


def normalize_title(filename: str) -> str:
    title = Path(filename).stem
    title = unicodedata.normalize("NFKC", title).strip().casefold()
    title = re.sub(r"[_\-\s]*\d{6,}$", "", title)
    title = re.sub(r"\s*\(\d+\)$", "", title)
    return re.sub(r"\s+", " ", title).strip()


def file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest().upper()


def write_json(path: Path | None, payload: dict) -> None:
    text = json.dumps(payload, ensure_ascii=False, indent=2)
    if path:
        path = path.resolve()
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    print(json.dumps(payload, ensure_ascii=False))


def connect(db_path: Path) -> sqlite3.Connection:
    db_path = db_path.resolve()
    db_path.parent.mkdir(parents=True, exist_ok=True)
    connection = sqlite3.connect(str(db_path), timeout=30)
    connection.row_factory = sqlite3.Row
    connection.execute("PRAGMA foreign_keys = ON")
    connection.execute("PRAGMA journal_mode = WAL")
    connection.execute("PRAGMA busy_timeout = 30000")
    return connection


def initialize(connection: sqlite3.Connection) -> None:
    connection.executescript(
        """
        CREATE TABLE IF NOT EXISTS accounts (
            account_id TEXT PRIMARY KEY,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS materials (
            source_sha256 TEXT PRIMARY KEY,
            source_name TEXT NOT NULL,
            normalized_title TEXT NOT NULL,
            bytes INTEGER NOT NULL,
            first_path TEXT NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS material_paths (
            source_sha256 TEXT NOT NULL,
            path TEXT NOT NULL,
            seen_at TEXT NOT NULL,
            PRIMARY KEY (source_sha256, path),
            FOREIGN KEY (source_sha256) REFERENCES materials(source_sha256)
        );
        CREATE TABLE IF NOT EXISTS assignments (
            assignment_id INTEGER PRIMARY KEY AUTOINCREMENT,
            account_id TEXT NOT NULL,
            source_sha256 TEXT NOT NULL,
            operations_json TEXT NOT NULL,
            version_label TEXT NOT NULL DEFAULT '',
            agent_id TEXT NOT NULL,
            run_id TEXT NOT NULL,
            claim_token TEXT NOT NULL,
            status TEXT NOT NULL,
            output_path TEXT,
            executor TEXT,
            notes TEXT,
            claimed_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            UNIQUE (account_id, source_sha256),
            FOREIGN KEY (account_id) REFERENCES accounts(account_id),
            FOREIGN KEY (source_sha256) REFERENCES materials(source_sha256)
        );
        CREATE TABLE IF NOT EXISTS events (
            event_id INTEGER PRIMARY KEY AUTOINCREMENT,
            assignment_id INTEGER NOT NULL,
            event_type TEXT NOT NULL,
            agent_id TEXT NOT NULL,
            run_id TEXT NOT NULL,
            from_status TEXT,
            to_status TEXT,
            detail_json TEXT NOT NULL,
            created_at TEXT NOT NULL,
            FOREIGN KEY (assignment_id) REFERENCES assignments(assignment_id)
        );
        CREATE TABLE IF NOT EXISTS archive_reissues (
            reissue_id TEXT PRIMARY KEY,
            account_id TEXT NOT NULL,
            source_sha256 TEXT NOT NULL,
            sequence INTEGER NOT NULL,
            source_project_name TEXT NOT NULL,
            source_archive_path TEXT NOT NULL,
            display_title TEXT NOT NULL,
            project_name TEXT NOT NULL,
            background_sha256 TEXT,
            agent_id TEXT NOT NULL,
            run_id TEXT NOT NULL,
            claim_token TEXT NOT NULL,
            status TEXT NOT NULL,
            output_path TEXT,
            executor TEXT,
            notes TEXT,
            claimed_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            UNIQUE (account_id, source_sha256, sequence),
            UNIQUE (account_id, project_name),
            FOREIGN KEY (account_id) REFERENCES accounts(account_id),
            FOREIGN KEY (source_sha256) REFERENCES materials(source_sha256)
        );
        CREATE TABLE IF NOT EXISTS archive_reissue_events (
            event_id INTEGER PRIMARY KEY AUTOINCREMENT,
            reissue_id TEXT NOT NULL,
            event_type TEXT NOT NULL,
            agent_id TEXT NOT NULL,
            run_id TEXT NOT NULL,
            from_status TEXT,
            to_status TEXT,
            detail_json TEXT NOT NULL,
            created_at TEXT NOT NULL,
            FOREIGN KEY (reissue_id) REFERENCES archive_reissues(reissue_id)
        );
        CREATE INDEX IF NOT EXISTS idx_material_title
            ON materials(normalized_title);
        CREATE INDEX IF NOT EXISTS idx_assignment_account_status
            ON assignments(account_id, status);
        CREATE INDEX IF NOT EXISTS idx_archive_reissue_account_status
            ON archive_reissues(account_id, status);
        CREATE INDEX IF NOT EXISTS idx_archive_reissue_source
            ON archive_reissues(account_id, source_sha256);
        """
    )
    connection.commit()


def add_event(
    connection: sqlite3.Connection,
    assignment_id: int,
    event_type: str,
    agent_id: str,
    run_id: str,
    from_status: str | None,
    to_status: str | None,
    detail: dict,
) -> None:
    connection.execute(
        """INSERT INTO events
           (assignment_id, event_type, agent_id, run_id, from_status, to_status, detail_json, created_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?)""",
        (
            assignment_id,
            event_type,
            agent_id,
            run_id,
            from_status,
            to_status,
            json.dumps(detail, ensure_ascii=False),
            now(),
        ),
    )


def load_manifest(path: Path, verify_files: bool) -> list[dict]:
    data = json.loads(path.read_text(encoding="utf-8-sig"))
    rows = data.get("files") if isinstance(data, dict) else data
    if not isinstance(rows, list) or not rows:
        raise ValueError("input manifest has no files")
    result: list[dict] = []
    for index, row in enumerate(rows, 1):
        name = str(row.get("name") or "").strip()
        raw_path = str(row.get("path") or row.get("source_path") or "").strip()
        source_hash = str(row.get("sha256") or "").strip().upper()
        size = int(row.get("bytes") or 0)
        if not name or not raw_path or not re.fullmatch(r"[0-9A-F]{64}", source_hash):
            raise ValueError(f"invalid manifest row {index}: name/path/sha256 required")
        source_path = Path(raw_path)
        if verify_files:
            if not source_path.is_file():
                raise FileNotFoundError(f"manifest source is not readable: {source_path}")
            if source_path.name.casefold() != name.casefold():
                raise ValueError(f"manifest filename/path mismatch: {name} != {source_path.name}")
            actual_hash = file_sha256(source_path)
            if actual_hash != source_hash:
                raise ValueError(f"manifest SHA-256 mismatch: {source_path}")
            if size and source_path.stat().st_size != size:
                raise ValueError(f"manifest byte size mismatch: {source_path}")
            size = source_path.stat().st_size
        result.append(
            {
                "name": name,
                "path": str(source_path),
                "sha256": source_hash,
                "bytes": size,
                "normalized_title": normalize_title(name),
            }
        )
    return result


def assignment_dict(connection: sqlite3.Connection, row: sqlite3.Row) -> dict:
    paths = [
        value[0]
        for value in connection.execute(
            "SELECT path FROM material_paths WHERE source_sha256=? ORDER BY path",
            (row["source_sha256"],),
        ).fetchall()
    ]
    history = [
        {
            "event_type": event["event_type"],
            "agent_id": event["agent_id"],
            "run_id": event["run_id"],
            "from_status": event["from_status"],
            "to_status": event["to_status"],
            "detail": json.loads(event["detail_json"]),
            "created_at": event["created_at"],
        }
        for event in connection.execute(
            """SELECT event_type, agent_id, run_id, from_status, to_status,
                      detail_json, created_at
               FROM events WHERE assignment_id=? ORDER BY event_id""",
            (row["assignment_id"],),
        ).fetchall()
    ]
    return {
        "assignment_id": row["assignment_id"],
        "account_id": row["account_id"],
        "source_sha256": row["source_sha256"],
        "source_name": row["source_name"],
        "normalized_title": row["normalized_title"],
        "source_paths": paths,
        "operations": json.loads(row["operations_json"]),
        "version_label": row["version_label"],
        "agent_id": row["agent_id"],
        "run_id": row["run_id"],
        "status": row["status"],
        "output_path": row["output_path"],
        "executor": row["executor"],
        "notes": row["notes"],
        "claimed_at": row["claimed_at"],
        "updated_at": row["updated_at"],
        "history": history,
    }


def account_context(connection: sqlite3.Connection, account_id: str) -> dict:
    rows = connection.execute(
        """SELECT a.*, m.source_name, m.normalized_title
           FROM assignments a JOIN materials m ON m.source_sha256=a.source_sha256
           WHERE a.account_id=? ORDER BY a.updated_at DESC, a.assignment_id""",
        (account_id,),
    ).fetchall()
    assignments = [assignment_dict(connection, row) for row in rows]
    counts: dict[str, int] = {}
    for row in assignments:
        counts[row["status"]] = counts.get(row["status"], 0) + 1
    return {
        "schema_version": 1,
        "generated_at_utc": now(),
        "account_id": account_id,
        "assignment_count": len(assignments),
        "status_counts": counts,
        "assignments": assignments,
        "scope_note": "账号素材协作上下文；原创版权确认沿用，默认跳过内容复核。",
    }


def command_init(args: argparse.Namespace) -> None:
    with connect(args.db) as connection:
        initialize(connection)
    write_json(None, {"status": "READY", "db": str(args.db.resolve())})


def command_claim(args: argparse.Namespace) -> None:
    if args.allow_title_version and not args.version_label.strip():
        raise ValueError("--version-label is required with --allow-title-version")
    files = load_manifest(args.input_manifest, not args.skip_file_verification)
    operations = sorted({value.strip() for value in args.operations.split(",") if value.strip()})
    if not operations:
        raise ValueError("at least one operation is required")
    results: list[dict] = []
    claimed: list[dict] = []

    with connect(args.db) as connection:
        initialize(connection)
        connection.execute("BEGIN IMMEDIATE")
        stamp = now()
        connection.execute(
            """INSERT INTO accounts(account_id, created_at, updated_at) VALUES (?, ?, ?)
               ON CONFLICT(account_id) DO UPDATE SET updated_at=excluded.updated_at""",
            (args.account_id, stamp, stamp),
        )
        for item in files:
            connection.execute(
                """INSERT INTO materials
                   (source_sha256, source_name, normalized_title, bytes, first_path, created_at, updated_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?)
                   ON CONFLICT(source_sha256) DO UPDATE SET updated_at=excluded.updated_at""",
                (
                    item["sha256"],
                    item["name"],
                    item["normalized_title"],
                    item["bytes"],
                    item["path"],
                    stamp,
                    stamp,
                ),
            )
            connection.execute(
                """INSERT OR IGNORE INTO material_paths(source_sha256, path, seen_at)
                   VALUES (?, ?, ?)""",
                (item["sha256"], item["path"], stamp),
            )
            existing = connection.execute(
                "SELECT * FROM assignments WHERE account_id=? AND source_sha256=?",
                (args.account_id, item["sha256"]),
            ).fetchone()
            if existing:
                status = existing["status"]
                if status in ACTIVE and existing["agent_id"] == args.agent_id and existing["run_id"] == args.run_id:
                    code = "RESUME_OWN"
                    token = existing["claim_token"]
                    claimed.append({**item, "claim_token": token, "assignment_status": status})
                elif status in ACTIVE:
                    code = "BUSY"
                    token = None
                elif status in DONE:
                    code = "ALREADY_DONE"
                    token = None
                elif status in RETRYABLE and args.allow_retry:
                    token = uuid.uuid4().hex
                    connection.execute(
                        """UPDATE assignments SET operations_json=?, version_label=?, agent_id=?, run_id=?,
                           claim_token=?, status='CLAIMED', output_path=NULL, executor=NULL, notes=NULL,
                           claimed_at=?, updated_at=? WHERE assignment_id=?""",
                        (
                            json.dumps(operations, ensure_ascii=False),
                            args.version_label.strip(),
                            args.agent_id,
                            args.run_id,
                            token,
                            stamp,
                            stamp,
                            existing["assignment_id"],
                        ),
                    )
                    add_event(
                        connection,
                        existing["assignment_id"],
                        "RECLAIMED",
                        args.agent_id,
                        args.run_id,
                        status,
                        "CLAIMED",
                        {"allow_retry": True},
                    )
                    code = "CLAIMED"
                    claimed.append({**item, "claim_token": token, "assignment_status": "CLAIMED"})
                else:
                    code = "RETRY_REQUIRED"
                    token = None
                results.append(
                    {
                        **item,
                        "result": code,
                        "existing_agent_id": existing["agent_id"],
                        "existing_run_id": existing["run_id"],
                        "existing_status": status,
                        "claim_token": token,
                    }
                )
                continue

            collisions = connection.execute(
                """SELECT a.account_id, a.source_sha256, a.status, a.agent_id, a.run_id,
                          m.source_name, a.version_label
                   FROM assignments a JOIN materials m ON m.source_sha256=a.source_sha256
                   WHERE a.account_id=? AND m.normalized_title=? AND a.source_sha256<>?
                         AND a.status<>'RELEASED'""",
                (args.account_id, item["normalized_title"], item["sha256"]),
            ).fetchall()
            if collisions and not args.allow_title_version:
                results.append(
                    {
                        **item,
                        "result": "REVIEW_TITLE_COLLISION",
                        "collisions": [dict(row) for row in collisions],
                    }
                )
                continue

            token = uuid.uuid4().hex
            cursor = connection.execute(
                """INSERT INTO assignments
                   (account_id, source_sha256, operations_json, version_label, agent_id, run_id,
                    claim_token, status, claimed_at, updated_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?, 'CLAIMED', ?, ?)""",
                (
                    args.account_id,
                    item["sha256"],
                    json.dumps(operations, ensure_ascii=False),
                    args.version_label.strip(),
                    args.agent_id,
                    args.run_id,
                    token,
                    stamp,
                    stamp,
                ),
            )
            assignment_id = int(cursor.lastrowid)
            add_event(
                connection,
                assignment_id,
                "CLAIMED",
                args.agent_id,
                args.run_id,
                None,
                "CLAIMED",
                {"operations": operations, "version_label": args.version_label.strip()},
            )
            code = "CLAIMED_NEW_VERSION" if collisions else "CLAIMED"
            claimed.append({**item, "claim_token": token, "assignment_status": "CLAIMED"})
            results.append({**item, "result": code, "claim_token": token})
        connection.commit()
        snapshot = account_context(connection, args.account_id)

    blockers = [row for row in results if row["result"] not in {"CLAIMED", "CLAIMED_NEW_VERSION", "RESUME_OWN"}]
    payload = {
        "schema_version": 1,
        "status": "READY" if claimed and not blockers else ("PARTIAL" if claimed else "BLOCKED"),
        "generated_at_utc": now(),
        "registry_db": str(args.db.resolve()),
        "account_id": args.account_id,
        "agent_id": args.agent_id,
        "run_id": args.run_id,
        "operations": operations,
        "claims": claimed,
        "results": results,
        "account_snapshot": snapshot,
        "instruction": "Only process claims assigned to this agent. Do not add files outside this context.",
    }
    write_json(args.context_out, payload)


def command_set_status(args: argparse.Namespace) -> None:
    target = args.status.upper()
    if target not in ALLOWED_TRANSITIONS:
        raise ValueError(f"unsupported status: {target}")
    source_hash = args.sha256.upper()
    with connect(args.db) as connection:
        initialize(connection)
        connection.execute("BEGIN IMMEDIATE")
        row = connection.execute(
            "SELECT * FROM assignments WHERE account_id=? AND source_sha256=?",
            (args.account_id, source_hash),
        ).fetchone()
        if not row:
            raise ValueError("assignment not found")
        if row["agent_id"] != args.agent_id or row["claim_token"] != args.claim_token:
            raise PermissionError("agent ID or claim token does not own this assignment")
        current = row["status"]
        if target == current:
            changed = False
        elif target not in ALLOWED_TRANSITIONS.get(current, set()):
            raise ValueError(f"invalid transition: {current} -> {target}")
        else:
            changed = True
            connection.execute(
                """UPDATE assignments SET status=?, output_path=COALESCE(?, output_path),
                   executor=COALESCE(?, executor), notes=COALESCE(?, notes), updated_at=?
                   WHERE assignment_id=?""",
                (target, args.output_path, args.executor, args.notes, now(), row["assignment_id"]),
            )
            add_event(
                connection,
                row["assignment_id"],
                "STATUS_CHANGED",
                args.agent_id,
                row["run_id"],
                current,
                target,
                {
                    "output_path": args.output_path,
                    "executor": args.executor,
                    "notes": args.notes,
                },
            )
        connection.commit()
        updated = connection.execute(
            """SELECT a.*, m.source_name, m.normalized_title
               FROM assignments a JOIN materials m ON m.source_sha256=a.source_sha256
               WHERE a.assignment_id=?""",
            (row["assignment_id"],),
        ).fetchone()
        payload = {
            "status": target,
            "changed": changed,
            "assignment": assignment_dict(connection, updated),
        }
    write_json(None, payload)


def command_context(args: argparse.Namespace) -> None:
    with connect(args.db) as connection:
        initialize(connection)
        payload = account_context(connection, args.account_id)
    write_json(args.output, payload)


def command_audit(args: argparse.Namespace) -> None:
    with connect(args.db) as connection:
        initialize(connection)
        context = account_context(connection, args.account_id)
        missing_outputs = [
            row
            for row in context["assignments"]
            if row["status"] in DONE and not row["output_path"]
        ]
        title_groups: dict[str, set[str]] = {}
        for row in context["assignments"]:
            if row["status"] == "RELEASED":
                continue
            title_groups.setdefault(row["normalized_title"], set()).add(row["source_sha256"])
        title_versions = [
            {"normalized_title": title, "source_sha256": sorted(hashes)}
            for title, hashes in title_groups.items()
            if len(hashes) > 1
        ]
        payload = {
            "schema_version": 1,
            "audited_at_utc": now(),
            "status": "PASS" if not missing_outputs else "REVIEW",
            "account_id": args.account_id,
            "assignment_count": context["assignment_count"],
            "status_counts": context["status_counts"],
            "missing_output_records": missing_outputs,
            "title_version_groups": title_versions,
            "note": "Title versions are informational when explicitly labeled; SHA-256 is the strict duplicate key.",
        }
    write_json(args.output, payload)


def add_reissue_event(
    connection: sqlite3.Connection,
    reissue_id: str,
    event_type: str,
    agent_id: str,
    run_id: str,
    from_status: str | None,
    to_status: str | None,
    detail: dict,
) -> None:
    connection.execute(
        """INSERT INTO archive_reissue_events
           (reissue_id, event_type, agent_id, run_id, from_status, to_status, detail_json, created_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?)""",
        (
            reissue_id,
            event_type,
            agent_id,
            run_id,
            from_status,
            to_status,
            json.dumps(detail, ensure_ascii=False),
            now(),
        ),
    )


def reissue_dict(row: sqlite3.Row) -> dict:
    return {
        "reissue_id": row["reissue_id"],
        "account_id": row["account_id"],
        "source_sha256": row["source_sha256"],
        "sequence": row["sequence"],
        "source_project_name": row["source_project_name"],
        "source_archive_path": row["source_archive_path"],
        "display_title": row["display_title"],
        "project_name": row["project_name"],
        "background_sha256": row["background_sha256"],
        "agent_id": row["agent_id"],
        "run_id": row["run_id"],
        "status": row["status"],
        "output_path": row["output_path"],
        "executor": row["executor"],
        "notes": row["notes"],
        "claimed_at": row["claimed_at"],
        "updated_at": row["updated_at"],
    }


def command_claim_reissue(args: argparse.Namespace) -> None:
    source_hash = args.sha256.upper()
    if args.max_reissues < 1:
        raise ValueError("--max-reissues must be positive")
    with connect(args.db) as connection:
        initialize(connection)
        connection.execute("BEGIN IMMEDIATE")
        stamp = now()
        connection.execute(
            """INSERT INTO accounts(account_id, created_at, updated_at) VALUES (?, ?, ?)
               ON CONFLICT(account_id) DO UPDATE SET updated_at=excluded.updated_at""",
            (args.account_id, stamp, stamp),
        )
        material = connection.execute(
            "SELECT source_sha256 FROM materials WHERE source_sha256=?", (source_hash,)
        ).fetchone()
        material_registration = "EXISTING"
        if not material:
            if not args.source_path:
                raise ValueError("source material is not registered and --source-path was not supplied")
            source_path = args.source_path.resolve()
            if not source_path.is_file():
                raise ValueError(f"archive reissue source path is not a file: {source_path}")
            actual_hash = file_sha256(source_path)
            if actual_hash != source_hash:
                raise ValueError("archive reissue source hash does not match --source-path")
            source_name = source_path.name
            connection.execute(
                """INSERT INTO materials
                   (source_sha256, source_name, normalized_title, bytes, first_path, created_at, updated_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?)""",
                (
                    source_hash,
                    source_name,
                    normalize_title(source_name),
                    source_path.stat().st_size,
                    str(source_path),
                    stamp,
                    stamp,
                ),
            )
            connection.execute(
                """INSERT INTO material_paths(source_sha256, path, seen_at)
                   VALUES (?, ?, ?)""",
                (source_hash, str(source_path), stamp),
            )
            material_registration = "ARCHIVE_DISCOVERED_VERIFIED"
        elif args.source_path:
            source_path = args.source_path.resolve()
            if not source_path.is_file() or file_sha256(source_path) != source_hash:
                raise ValueError("registered archive reissue source path is missing or hash-mismatched")
            connection.execute(
                """INSERT INTO material_paths(source_sha256, path, seen_at) VALUES (?, ?, ?)
                   ON CONFLICT(source_sha256, path) DO UPDATE SET seen_at=excluded.seen_at""",
                (source_hash, str(source_path), stamp),
            )
        rows = connection.execute(
            """SELECT * FROM archive_reissues
               WHERE account_id=? AND source_sha256=? ORDER BY sequence""",
            (args.account_id, source_hash),
        ).fetchall()
        active = next((row for row in reversed(rows) if row["status"] in ACTIVE), None)
        if active:
            if active["agent_id"] == args.agent_id and active["run_id"] == args.run_id:
                payload = {
                    "status": "READY",
                    "result": "RESUME_OWN",
                    "claim_token": active["claim_token"],
                    "reissue": reissue_dict(active),
                }
                connection.commit()
                write_json(args.output, payload)
                return
            raise ValueError("archive reissue is busy")
        retryable = next((row for row in reversed(rows) if row["status"] in RETRYABLE), None)
        if retryable and args.allow_retry:
            token = uuid.uuid4().hex
            connection.execute(
                """UPDATE archive_reissues SET source_project_name=?, source_archive_path=?,
                   display_title=?, project_name=?, background_sha256=NULL, agent_id=?, run_id=?,
                   claim_token=?, status='CLAIMED', output_path=NULL, executor=NULL, notes=NULL,
                   claimed_at=?, updated_at=? WHERE reissue_id=?""",
                (
                    args.source_project_name,
                    args.source_archive_path,
                    args.display_title,
                    args.project_name,
                    args.agent_id,
                    args.run_id,
                    token,
                    stamp,
                    stamp,
                    retryable["reissue_id"],
                ),
            )
            add_reissue_event(
                connection,
                retryable["reissue_id"],
                "RECLAIMED",
                args.agent_id,
                args.run_id,
                retryable["status"],
                "CLAIMED",
                {"allow_retry": True},
            )
            reissue_id = retryable["reissue_id"]
            result = "CLAIMED_RETRY"
        else:
            completed_count = sum(1 for row in rows if row["status"] in DONE)
            if completed_count >= args.max_reissues:
                raise ValueError("archive reissue limit reached for this source")
            project_collision = connection.execute(
                "SELECT reissue_id FROM archive_reissues WHERE account_id=? AND project_name=?",
                (args.account_id, args.project_name),
            ).fetchone()
            if project_collision:
                raise ValueError("archive reissue project name already exists")
            sequence = max((int(row["sequence"]) for row in rows), default=0) + 1
            reissue_id = f"{args.account_id}-{source_hash[:12]}-R{sequence:02d}"
            token = uuid.uuid4().hex
            connection.execute(
                """INSERT INTO archive_reissues
                   (reissue_id, account_id, source_sha256, sequence, source_project_name,
                    source_archive_path, display_title, project_name, agent_id, run_id,
                    claim_token, status, claimed_at, updated_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'CLAIMED', ?, ?)""",
                (
                    reissue_id,
                    args.account_id,
                    source_hash,
                    sequence,
                    args.source_project_name,
                    args.source_archive_path,
                    args.display_title,
                    args.project_name,
                    args.agent_id,
                    args.run_id,
                    token,
                    stamp,
                    stamp,
                ),
            )
            add_reissue_event(
                connection,
                reissue_id,
                "CLAIMED",
                args.agent_id,
                args.run_id,
                None,
                "CLAIMED",
                {"max_reissues": args.max_reissues},
            )
            result = "CLAIMED"
        connection.commit()
        row = connection.execute(
            "SELECT * FROM archive_reissues WHERE reissue_id=?", (reissue_id,)
        ).fetchone()
        payload = {
            "status": "READY",
            "result": result,
            "material_registration": material_registration,
            "claim_token": token,
            "reissue": reissue_dict(row),
        }
    write_json(args.output, payload)


def command_set_reissue_status(args: argparse.Namespace) -> None:
    target = args.status.upper()
    if target not in ALLOWED_TRANSITIONS:
        raise ValueError(f"unsupported status: {target}")
    with connect(args.db) as connection:
        initialize(connection)
        connection.execute("BEGIN IMMEDIATE")
        row = connection.execute(
            "SELECT * FROM archive_reissues WHERE reissue_id=?", (args.reissue_id,)
        ).fetchone()
        if not row:
            raise ValueError("archive reissue not found")
        if row["agent_id"] != args.agent_id or row["claim_token"] != args.claim_token:
            raise PermissionError("agent ID or claim token does not own this archive reissue")
        current = row["status"]
        if target == current:
            changed = False
        elif target not in ALLOWED_TRANSITIONS.get(current, set()):
            raise ValueError(f"invalid transition: {current} -> {target}")
        else:
            changed = True
            connection.execute(
                """UPDATE archive_reissues SET status=?, background_sha256=COALESCE(?, background_sha256),
                   output_path=COALESCE(?, output_path), executor=COALESCE(?, executor),
                   notes=COALESCE(?, notes), updated_at=? WHERE reissue_id=?""",
                (
                    target,
                    args.background_sha256,
                    args.output_path,
                    args.executor,
                    args.notes,
                    now(),
                    args.reissue_id,
                ),
            )
            add_reissue_event(
                connection,
                args.reissue_id,
                "STATUS_CHANGED",
                args.agent_id,
                row["run_id"],
                current,
                target,
                {
                    "background_sha256": args.background_sha256,
                    "output_path": args.output_path,
                    "executor": args.executor,
                    "notes": args.notes,
                },
            )
        connection.commit()
        updated = connection.execute(
            "SELECT * FROM archive_reissues WHERE reissue_id=?", (args.reissue_id,)
        ).fetchone()
    write_json(None, {"status": target, "changed": changed, "reissue": reissue_dict(updated)})


def command_reissue_context(args: argparse.Namespace) -> None:
    with connect(args.db) as connection:
        initialize(connection)
        rows = connection.execute(
            """SELECT * FROM archive_reissues WHERE account_id=?
               ORDER BY updated_at DESC, reissue_id""",
            (args.account_id,),
        ).fetchall()
        payload = {
            "schema_version": 1,
            "generated_at_utc": now(),
            "account_id": args.account_id,
            "reissue_count": len(rows),
            "reissues": [reissue_dict(row) for row in rows],
        }
    write_json(args.output, payload)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", type=Path, default=DEFAULT_DB)
    subparsers = parser.add_subparsers(dest="command", required=True)

    init_parser = subparsers.add_parser("init")
    init_parser.set_defaults(func=command_init)

    claim_parser = subparsers.add_parser("claim")
    claim_parser.add_argument("--account-id", required=True)
    claim_parser.add_argument("--agent-id", required=True)
    claim_parser.add_argument("--run-id", required=True)
    claim_parser.add_argument("--input-manifest", type=Path, required=True)
    claim_parser.add_argument("--context-out", type=Path)
    claim_parser.add_argument("--operations", default="technical_smoke")
    claim_parser.add_argument("--allow-title-version", action="store_true")
    claim_parser.add_argument("--version-label", default="")
    claim_parser.add_argument("--allow-retry", action="store_true")
    claim_parser.add_argument("--skip-file-verification", action="store_true")
    claim_parser.set_defaults(func=command_claim)

    status_parser = subparsers.add_parser("set-status")
    status_parser.add_argument("--account-id", required=True)
    status_parser.add_argument("--sha256", required=True)
    status_parser.add_argument("--agent-id", required=True)
    status_parser.add_argument("--claim-token", required=True)
    status_parser.add_argument("--status", required=True)
    status_parser.add_argument("--output-path")
    status_parser.add_argument("--executor")
    status_parser.add_argument("--notes")
    status_parser.set_defaults(func=command_set_status)

    context_parser = subparsers.add_parser("context")
    context_parser.add_argument("--account-id", required=True)
    context_parser.add_argument("--output", type=Path)
    context_parser.set_defaults(func=command_context)

    audit_parser = subparsers.add_parser("audit")
    audit_parser.add_argument("--account-id", required=True)
    audit_parser.add_argument("--output", type=Path)
    audit_parser.set_defaults(func=command_audit)

    reissue_claim_parser = subparsers.add_parser("claim-reissue")
    reissue_claim_parser.add_argument("--account-id", required=True)
    reissue_claim_parser.add_argument("--sha256", required=True)
    reissue_claim_parser.add_argument("--source-path", type=Path)
    reissue_claim_parser.add_argument("--source-project-name", required=True)
    reissue_claim_parser.add_argument("--source-archive-path", required=True)
    reissue_claim_parser.add_argument("--display-title", required=True)
    reissue_claim_parser.add_argument("--project-name", required=True)
    reissue_claim_parser.add_argument("--agent-id", required=True)
    reissue_claim_parser.add_argument("--run-id", required=True)
    reissue_claim_parser.add_argument("--max-reissues", type=int, default=1)
    reissue_claim_parser.add_argument("--allow-retry", action="store_true")
    reissue_claim_parser.add_argument("--output", type=Path)
    reissue_claim_parser.set_defaults(func=command_claim_reissue)

    reissue_status_parser = subparsers.add_parser("set-reissue-status")
    reissue_status_parser.add_argument("--reissue-id", required=True)
    reissue_status_parser.add_argument("--agent-id", required=True)
    reissue_status_parser.add_argument("--claim-token", required=True)
    reissue_status_parser.add_argument("--status", required=True)
    reissue_status_parser.add_argument("--background-sha256")
    reissue_status_parser.add_argument("--output-path")
    reissue_status_parser.add_argument("--executor")
    reissue_status_parser.add_argument("--notes")
    reissue_status_parser.set_defaults(func=command_set_reissue_status)

    reissue_context_parser = subparsers.add_parser("reissue-context")
    reissue_context_parser.add_argument("--account-id", required=True)
    reissue_context_parser.add_argument("--output", type=Path)
    reissue_context_parser.set_defaults(func=command_reissue_context)
    return parser


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    if hasattr(sys.stderr, "reconfigure"):
        sys.stderr.reconfigure(encoding="utf-8")
    parser = build_parser()
    args = parser.parse_args()
    try:
        args.func(args)
        return 0
    except Exception as error:
        print(json.dumps({"status": "ERROR", "error": f"{type(error).__name__}: {error}"}, ensure_ascii=False), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
