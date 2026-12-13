# Self-hosted collaboration API

Requires Python 3.11+; no third-party packages. Set a strong `MANGO_COLLAB_CREATE_KEY`
and run `python server/collaboration.py`. By default it listens on
`127.0.0.1:8765` and stores data in `server/collaboration.sqlite`.
Optional environment variables: `MANGO_COLLAB_HOST`, `MANGO_COLLAB_PORT`,
`MANGO_COLLAB_DB`. Keep the database and creation key private; back up the
database to retain notes. Expose the service through an **HTTPS reverse proxy**
(HTTP on loopback is intended only for local development). Do not expose the
creation key to people who should not be allowed to create notes.

For example, point a DNS hostname at your server and configure Caddy:

```caddyfile
notes.example.com {
    reverse_proxy 127.0.0.1:8765
}
```

In the note's **More → Collaborate** menu, enter the HTTPS address and creation
key, then choose **Copy invitation**. The recipient chooses **Open shared note**
in MANGOnotes and pastes the full URL. The fragment after `#` contains the
invitation credential and is not sent to the browser landing page. Anyone
with the invitation can edit; no account or creation key is required to join.
The owner can choose **Stop sharing** to revoke the invitation for everyone.

The app checks for updates approximately every three seconds while running.
Text, lists, checklists and dividers are supported. Images, files, drawings,
tables and internal note links are not currently shared. Offline edits are
saved locally; edits to separate blocks can merge, and a conflicting edit
to the same block is saved as a separate local note. The server stores note
content in SQLite; HTTPS protects data in transit.

## API

All requests use `Authorization: Bearer <token>`; write requests use
`Content-Type: application/json`. JSON request bodies are limited to 1 MiB.
`content` must have a string `title`, string `tags`, and array of object
`blocks`; other formatting fields are preserved without interpretation.
Clients should validate their supported shared text/check block format.

| Request | Token | Success |
| --- | --- | --- |
| `POST /v1/notes` with `{"content":{...}}` | creation key | `201 {"id","ownerToken","editToken","revision":1,"content"}` |
| `GET /v1/notes/<id>` | owner or edit | `200 {"revision","content"}` |
| `PUT /v1/notes/<id>` with `{"revision":n,"content":{...}}` | owner or edit | `200 {"revision":n+1,"content"}` |
| `DELETE /v1/notes/<id>` | owner only | `204` (revokes both tokens) |

`PUT` uses an atomic revision comparison: stale updates receive `409` with
the current `{"revision","content"}`. Missing/invalid Bearer credentials
receive `401`; an unknown note or token not belonging to that note receives
`404`; an edit token cannot delete (`403`). Invalid requests receive `400`,
unsupported JSON content type `415`, and oversized bodies `413`. Tokens are
random URL-safe strings, persisted only as SHA-256 hashes; requests and tokens
are not logged by the service. Treat returned tokens like passwords.
