#!/usr/bin/env python3
"""A reproducible, synthetic note and attachment for CI upgrade checks."""
from __future__ import annotations

import argparse
import base64
import hashlib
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
# Synthetic previous-release WebDAV profile. Loopback port 9 cannot reach
# an external server; auto-start disabled for the real installer smoke.
DAV_URL = "https://127.0.0.1:9/remote.php/dav/files/qa/Mango/sync-v2.folio"
DAV_USER = "mango-release-qa"
DAV_PASSWORD = "synthetic-webdav-upgrade-only"
DAV_BASELINE_KEY = "webDavV2:" + hashlib.sha256(
    json.dumps([DAV_URL, DAV_USER], separators=(",", ":")).encode()
).hexdigest()
DAV_BASELINE = json.dumps({"n:" + NOTE_ID: "a" * 64}, separators=(",", ":"))
TAG_COLOR_KEY = "tagColor:" + hashlib.sha256(b"#upgrade").hexdigest()


def legacy_settings(cipher: str, edit_sync: bool) -> dict[str, str]:
    if not cipher or cipher == DAV_PASSWORD:
        raise ValueError("The synthetic credential must be encrypted by the previous platform")
    return {
        "webDavUrl": DAV_URL, "webDavUser": DAV_USER,
        "webDavPassCipher": cipher, "webDavSyncOnStartup": "false",
        "webDavSyncOnEdit": "true" if edit_sync else "false",
        DAV_BASELINE_KEY: DAV_BASELINE, TAG_COLOR_KEY: "sage",
    }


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


def seed(database: Path, cipher: str, edit_sync: bool) -> None:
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
        # No syncProvider key exists in 1.9.5. Keep that legacy shape.
        if db.execute("SELECT value FROM settings WHERE id='syncProvider'").fetchone():
            raise ValueError("The previous library is not a legacy provider profile")
        db.executemany("INSERT OR REPLACE INTO settings (id,value) VALUES (?,?)",
                       legacy_settings(cipher, edit_sync).items())
        db.commit()
        # Android transfers the stopped, checkpointed database back as one file.
        db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchall()
        db.execute("PRAGMA journal_mode=DELETE").fetchall()


def check(database: Path, cipher: str, edit_sync: bool) -> list[str]:
    with closing(access(database)) as db:
        row = db.execute("SELECT payload FROM records WHERE id=? AND kind='note'",
                         (NOTE_ID,)).fetchone()
        for key, expected in legacy_settings(cipher, edit_sync).items():
            setting = db.execute("SELECT value FROM settings WHERE id=?", (key,)).fetchone()
            if setting is None or setting[0] != expected:
                # Never print credential or state payloads, even synthetic.
                raise ValueError("Previous WebDAV setting, tag color or baseline changed: " +
                                 ("credential" if key == "webDavPassCipher" else key))
        provider = db.execute("SELECT value FROM settings WHERE id='syncProvider'").fetchone()
        if provider is not None and provider[0] != "webdav":
            raise ValueError("Legacy configured profile switched away from WebDAV")
        if db.execute("SELECT value FROM settings WHERE id='googleDriveAccountId' AND value<>''").fetchone():
            raise ValueError("Upgrade unexpectedly configured Google Drive")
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
    parser.add_argument("--webdav-cipher")
    parser.add_argument("--sync-on-edit", action="store_true")
    args = parser.parse_args()
    if args.action == "ready":
        raise SystemExit(0 if ready(args.database) else 1)
    if not args.webdav_cipher:
        parser.error("--webdav-cipher is required for seed/check")
    if args.action == "seed":
        seed(args.database, args.webdav_cipher, args.sync_on_edit)
    else:
        for path in check(args.database, args.webdav_cipher, args.sync_on_edit):
            if (args.database.parent / path).read_bytes() != FILE:
                raise ValueError("stored attachment bytes changed after upgrade")
        print("Previous note, attachment, WebDAV credential/path/preferences/baseline and tag color preserved")


if __name__ == "__main__":
    main()
