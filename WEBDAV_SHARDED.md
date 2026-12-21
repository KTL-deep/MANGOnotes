# Separate-note WebDAV preview

This independent implementation is inspired by the documented behavior of
[Bramble Notes](https://github.com/bramble-apps/bramble-office/tree/5ec7477466f8ea82a17fabda685be9b7f8fb4700).
MANGOnotes is MIT licensed; Bramble Office at that revision is GPLv3. No portion
of the upstream implementation was imported. This is not a wire-compatible
Bramble client: MANGOnotes keeps its own rich-note schemas, protected-note policy,
database, and conditional writes.

Use a separate `MANGOnotes-sharded/stamp.json` namespace. An older MANGOnotes
or a Bramble client must not be pointed at the new store. The existing address
and mode are not changed by an upgrade, or by preparing and testing a draft.
Stop editing on other devices while making a cutover. Keep an original backup
and the old store, and verify on two devices before resuming edits.

* `notes/<id-hash>-<revision>.json` holds one independently versioned note.
  `folders/` stores folder and smart-folder revisions.
* `files/<sha256>` holds immutable attachment content. Equal attachments
  are shared. Content is verified before upload and whenever fetched.
* Separate immutable folder metadata lives under `meta/`. `stamp.json`
  is the authoritative commit point for visible notes and metadata. No
  listing is treated as evidence of deletion.
* Files referenced by the marker are uploaded first. Immutable creation
  uses `If-None-Match: *`, and changing the marker requires a strong
  `If-Match` ETag. A crash or rejected write can leave harmless, unreachable
  objects; it cannot expose a partial visible update. A marker missing after a
  previous successful sync is a hard stop, not an instruction to reinitialize.
  No bulk deletion or
  garbage collection is implemented. A later sync always re-reads the
  marker before deciding whether to write.
* Without changes, only the marker is fetched. SQLite stores the last
  acknowledged index per profile; immutable revisions provide merge bases.
  Trash, purge tombstones, conflict copies and smart folders are preserved.
  Protected Mango notes are never uploaded; versions sent while previously
  unprotected are not silently erased from existing stores.
* The preview shares the same safe Flutter flow on Android and Windows.
  Startup/foreground checks and a minute of idle polling use the startup
  preference. Edits use a five-second debounce under the edit preference.
  An Android foreground data-sync service keeps an already-started exchange
  visible while the app moves into the background. It holds no credentials,
  neither schedules work nor restarts a killed app, and stops when the job
  ends or when Android imposes its execution limit.
* Read-only transient requests may retry once. Mutations never replay after
  an ambiguous transport failure, and server throttling remains in force.
  Immutable attachment downloads can resume using a private local `.part`
  and a validated HTTP Range response (maximum 128 MiB per attachment in
  this preview). A server that sends a full response starts from byte zero;
  a staged file is never applied until its complete checksum matches.

## Migration from an existing Mango backup

Run the following on the computer with the backup and authorized access to
the new destination. Keep the original .folio unchanged; don't post private
notes or credentials in chat.

```sh
dart run tool/migrate_webdav_sharded.dart notes-backup.folio
```

This validates the archive and prints only counts; no network request. It
recognizes Mango JSON `format: folio`, `version: 1`, checks IDs and attachment
bytes, and excludes protected records. Verify the counts before choosing a
new, empty namespace:

```sh
dart run tool/migrate_webdav_sharded.dart notes-backup.folio --upload https://server/.../MANGOnotes-sharded/stamp.json
```

This operation asks for explicit initialization and local app credentials,
creates only a missing marker, then reads the store back with a fresh engine
and verifies the index, revisions and attachment checksums. If existing
marker or ambiguous connection outcome prevents confirmation, the tool
refuses to overwrite. Inspect before doing anything further; the original
backup remains unchanged.


## Disposable Nextcloud acceptance

With Docker and this repository's Flutter SDK, run the following. The
container uses an empty SQLite database, fresh synthetic credentials and
a dynamic loopback-only port. It is not your existing Nextcloud.

```sh
flutter pub get
bash .github/scripts/test-sharded-nextcloud.sh
```

The test seeds and reads back a synthetic Mango backup, rejects both a
stale ETag and a second initialization, requires a true `206` with the
correct Range, and reconstructs and byte-verifies a staged attachment.
It does not establish TLS/vpn performance or exercise a user's production
instance. App and migration HTTPS certificate checks are not weakened.
