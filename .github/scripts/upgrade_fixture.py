#!/usr/bin/env python3
"""A reproducible, synthetic note and attachment for CI upgrade checks."""
from __future__ import annotations

import argparse
import base64
from contextlib import closing
import json
from pathlib import Path
import sqlite3

NOTE_ID = "release-qa-fixture-v1"
TITLE = "MANGOnotes synthetic upgrade fixture"
BODY = "A note created in the previous release sandbox."
FILE = b"%MANGOnotes QA\nSynthetic attachment bytes.\n"
FILE64 = base64.b64encode(FILE).decode()
DATABASE = "folio.sqlite"


def access(database: Path) -> sqlite3.Connection:
    return sqlite3.connect(database.resolve().as_uri() + "?mode=rw", uri=True, timeout=1)


def ready(database: Path) -> bool:
    try:
        with closing(access(database)) as db:
            return db.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name='records'"
            ).fetchone() is not None
    except sqlite3.Error:
        return False


def seed(database: Path) -> None:
    note = {
        "id": NOTE_ID, "folder": "notes", "title": TITLE, "tags": "#upgrade",
        "pinned": False, "locked": False, "cipher": "", "purged": False,
        "created": 1735689600000, "updated": 1735689600000, "deleted": None,
        "blocks": [
            {"id": "qa-text", "type": "text", "text": BODY, "marks": []},
            {"id": "qa-file", "type": "file", "name": "upgrade-fixture.txt", "data": FILE64},
        ],
    }
    with closing(access(database)) as db:
        db.execute(
            "INSERT INTO records (id, kind, payload) VALUES (?, 'note', ?)",
            (NOTE_ID, json.dumps(note)),
        )
        db.commit()
        # Android transfers the stopped, checkpointed database back as one file.
        db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchall()
        db.execute("PRAGMA journal_mode=DELETE").fetchall()


def check(database: Path) -> list[str]:
    with closing(access(database)) as db:
        row = db.execute("SELECT payload FROM records WHERE id=? AND kind='note'",
                         (NOTE_ID,)).fetchone()
    if row is None:
        raise ValueError("the previous version's synthetic note is missing")
    note = json.loads(row[0])
    if note["title"] != TITLE or note["tags"] != "#upgrade":
        raise ValueError("the synthetic note title or tags changed after upgrade")
    if not any(block["type"] == "text" and block.get("text") == BODY for block in note["blocks"]):
        raise ValueError("the synthetic note text changed after upgrade")
    blocks = [b for b in note["blocks"] if b["type"] == "file" and b["name"] == "upgrade-fixture.txt"]
    if len(blocks) != 1:
        raise ValueError("the synthetic note's attachment is missing or duplicated")
    block = blocks[0]
    if block.get("data"):
        if base64.b64decode(block["data"], validate=True) != FILE:
            raise ValueError("inline attachment bytes changed after upgrade")
        return []
    relpath = Path(block.get("relPath") or "")
    if len(relpath.parts) != 2 or relpath.parts[0] != "attachments" or relpath.suffix != ".bin":
        raise ValueError("the upgraded attachment has an unexpected path")
    return [relpath.as_posix()]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["ready", "seed", "check"])
    parser.add_argument("database", type=Path)
    args = parser.parse_args()
    if args.action == "ready":
        raise SystemExit(0 if ready(args.database) else 1)
    if args.action == "seed":
        seed(args.database)
    else:
        for path in check(args.database):
            if (args.database.parent / path).read_bytes() != FILE:
                raise ValueError("stored attachment bytes changed after upgrade")
        print("Previous note, tags and attachment preserved")


if __name__ == "__main__":
    main()
