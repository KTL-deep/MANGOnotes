"""Small self-hosted MANGOnotes collaboration API (Python 3.11+)."""

import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


MAX_BODY = 1024 * 1024
NOTE_PATH = re.compile(r"/v1/notes/([A-Za-z0-9_-]+)\Z")
TOKEN = re.compile(r"[A-Za-z0-9_-]+\Z")
LANDING_PAGE = """<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>MANGOnotes · Shared note</title>
<h1>MANGOnotes · Shared note</h1>
<p>Copy the full invitation URL from the address bar. In MANGOnotes, choose
<strong>Open shared note</strong> and paste the link.</p>
<p lang="ru">Скопируйте полную ссылку из адресной строки. В MANGOnotes выберите
<strong>Открыть общую заметку</strong> и вставьте ссылку.</p>
</html>
""".encode("utf-8")


def digest(value):
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate JSON key")
        result[key] = value
    return result


def invalid_constant(value):
    raise ValueError("invalid JSON constant")


def validate_content(content):
    return (
        isinstance(content, dict)
        and isinstance(content.get("title"), str)
        and isinstance(content.get("tags"), str)
        and isinstance(content.get("blocks"), list)
        and all(isinstance(block, dict) for block in content["blocks"])
    )


class APIError(Exception):
    def __init__(self, status, message):
        self.status = status
        self.message = message


class Handler(BaseHTTPRequestHandler):
    server_version = "MANGOnotesCollaboration"
    sys_version = ""
    timeout = 12

    def log_message(self, format, *args):
        # In particular, never log URLs or headers containing credentials.
        pass

    def respond(self, status, data=None):
        payload = b"" if data is None else json.dumps(
            data, ensure_ascii=False, separators=(",", ":"), allow_nan=False
        ).encode("utf-8")
        self.send_response(status)
        if data is not None:
            self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if payload:
            self.wfile.write(payload)

    def bearer(self):
        values = self.headers.get_all("Authorization", [])
        if len(values) != 1 or not values[0].startswith("Bearer ") or not values[0][7:]:
            raise APIError(401, "Bearer token required")
        return values[0][7:]

    def body_length(self, required=False):
        if self.headers.get_all("Transfer-Encoding", []):
            raise APIError(400, "Transfer-Encoding is not supported")
        values = self.headers.get_all("Content-Length", [])
        if len(values) > 1 or (required and not values):
            raise APIError(400, "one Content-Length is required")
        if not values:
            return 0
        if not re.fullmatch(r"[0-9]+", values[0]):
            raise APIError(400, "invalid Content-Length")
        if len(values[0]) > 7:
            raise APIError(413, "request body too large")
        length = int(values[0])
        if length > MAX_BODY:
            raise APIError(413, "request body too large")
        return length

    def json_body(self):
        content_type = self.headers.get("Content-Type", "").lower()
        if content_type not in ("application/json", "application/json; charset=utf-8"):
            raise APIError(415, "application/json required")
        length = self.body_length(required=True)
        if not length:
            raise APIError(400, "empty request body")
        data = self.rfile.read(length)
        if len(data) != length:
            raise APIError(400, "incomplete request body")
        try:
            value = json.loads(
                data.decode("utf-8"), object_pairs_hook=unique_object,
                parse_constant=invalid_constant,
            )
            json.dumps(value, ensure_ascii=False, allow_nan=False).encode("utf-8")
        except (UnicodeError, ValueError, RecursionError):
            raise APIError(400, "invalid JSON") from None
        if not isinstance(value, dict):
            raise APIError(400, "JSON object required")
        return value

    def route(self, method):
        if self.path == "/v1/notes" and method == "POST":
            token = self.bearer()
            if not hmac.compare_digest(digest(token), digest(self.server.create_key)):
                raise APIError(401, "invalid creation key")
            body = self.json_body()
            if set(body) != {"content"} or not validate_content(body["content"]):
                raise APIError(400, "invalid content")
            content = body["content"]
            note_id = secrets.token_urlsafe(24)
            owner = secrets.token_urlsafe(32)
            edit = secrets.token_urlsafe(32)
            with closing(sqlite3.connect(self.server.db_path, timeout=10)) as db, db:
                db.execute(
                    "INSERT INTO notes VALUES (?, ?, ?, 1, ?)",
                    (note_id, digest(owner), digest(edit),
                     json.dumps(content, ensure_ascii=False, separators=(",", ":"))),
                )
            self.respond(201, {
                "id": note_id, "ownerToken": owner, "editToken": edit,
                "revision": 1, "content": content,
            })
            return

        match = NOTE_PATH.fullmatch(self.path)
        if not match or method not in ("GET", "PUT", "DELETE"):
            raise APIError(404, "not found")
        note_id = match.group(1)
        token = self.bearer()
        if not TOKEN.fullmatch(token):
            raise APIError(404, "not found")
        if method != "PUT" and self.body_length():
            raise APIError(400, "unexpected request body")
        # Parse a PUT before taking a write lock, while authorization is still
        # checked against the note itself inside the transaction.
        if method == "PUT":
            body = self.json_body()
            if (set(body) != {"revision", "content"}
                    or type(body["revision"]) is not int
                    or body["revision"] < 1
                    or not validate_content(body["content"])):
                raise APIError(400, "invalid update")
        with closing(sqlite3.connect(self.server.db_path, timeout=10)) as db, db:
            if method != "GET":
                db.execute("BEGIN IMMEDIATE")
            row = db.execute(
                "SELECT owner_hash, edit_hash, revision, content FROM notes WHERE id = ?",
                (note_id,),
            ).fetchone()
            if row is None:
                raise APIError(404, "not found")
            owner_hash, edit_hash, revision, saved = row
            token_hash = digest(token)
            is_owner = hmac.compare_digest(token_hash, owner_hash)
            is_editor = hmac.compare_digest(token_hash, edit_hash)
            if not (is_owner or is_editor):
                raise APIError(404, "not found")
            if method == "DELETE":
                if not is_owner:
                    raise APIError(403, "owner token required")
                db.execute("DELETE FROM notes WHERE id = ?", (note_id,))
                response = (204, None)
            elif method == "PUT":
                if body["revision"] != revision:
                    response = (409, {"revision": revision, "content": json.loads(saved)})
                else:
                    revision += 1
                    db.execute(
                        "UPDATE notes SET revision = ?, content = ? WHERE id = ?",
                        (revision, json.dumps(body["content"], ensure_ascii=False,
                                              separators=(",", ":")), note_id),
                    )
                    response = (200, {"revision": revision, "content": body["content"]})
            else:
                response = (200, {"revision": revision, "content": json.loads(saved)})
        self.respond(*response)

    def handle_method(self, method):
        try:
            self.route(method)
        except APIError as error:
            self.respond(error.status, {"error": error.message})
        except sqlite3.Error:
            self.respond(500, {"error": "database error"})

    def do_POST(self):
        self.handle_method("POST")

    def do_GET(self):
        if self.path != "/":
            self.handle_method("GET")
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(LANDING_PAGE)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(LANDING_PAGE)

    def do_PUT(self):
        self.handle_method("PUT")

    def do_DELETE(self):
        self.handle_method("DELETE")


def main():
    key = os.environ.get("MANGO_COLLAB_CREATE_KEY")
    if not key:
        raise SystemExit("Set MANGO_COLLAB_CREATE_KEY before starting the server")
    db_path = os.environ.get("MANGO_COLLAB_DB", str(Path(__file__).with_name("collaboration.sqlite")))
    port = int(os.environ.get("MANGO_COLLAB_PORT", "8765"))
    with closing(sqlite3.connect(db_path, timeout=10)) as db, db:
        db.execute(
            "CREATE TABLE IF NOT EXISTS notes ("
            "id TEXT PRIMARY KEY, owner_hash TEXT NOT NULL, edit_hash TEXT NOT NULL, "
            "revision INTEGER NOT NULL, content TEXT NOT NULL)"
        )
    with ThreadingHTTPServer((os.environ.get("MANGO_COLLAB_HOST", "127.0.0.1"), port), Handler) as server:
        server.create_key = key
        server.db_path = db_path
        server.serve_forever()


if __name__ == "__main__":
    main()
