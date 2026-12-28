# Google Drive synchronization (Drive v1)

> **Archived since v1.12.0.** Historical reference for the v1.11.0 implementation, not instructions for configuring current builds. Google Drive login and sync are disabled on Android and Windows. Do not register credentials for this release. See [migration and data preservation](../archive/google-drive/README.md).

Google Drive is an alternative to Nextcloud / WebDAV, not an automatic migration,
bridge, backup import, or second simultaneous sync. The library stores one
active provider. Existing installations retain their saved WebDAV settings.
Explicitly choosing an authenticated Google account, confirming the actual
account and library merge, and verifying its application-owned folder are
required before activation. Switching back to a different provider is also an
explicit user decision; finish synchronization on other devices and export a
backup before changing provider.

The feature requires an owner-controlled Google OAuth project and clients for
Windows and Android in the same project (see GOOGLE_DRIVE_OAUTH.md). Until valid
build configuration is supplied, the Google Drive connection is unavailable.
The application requests only `drive.file`; it does not request full access to
Google Drive, browse arbitrary personal documents or store credentials in notes,
backups, sync files, or logs.

## Folder and account identity

- The app creates a visible, privately owned `MANGOnotes` directory in My Drive.
- The protocol marker is in private `appProperties`, not in a name match. An
  ordinary same-name directory is ignored. The authenticated stable Drive
  `permissionId` and exact folder ID bind the local profile and its causal
  baseline. A renamed but valid marked folder remains identifiable.
- A generated Drive ID is saved locally before directory creation so an
  interrupted reply can be retried with that same ID. Existing marked directories
  are found automatically. The bound directory must still be privately owned,
  in the expected root and not trashed. If the marked directory is missing,
  moved, shared, trashed, or there are multiple marked directories, the app
  stops rather than guessing or silently creating a new library.
- Drive offers no atomic uniqueness constraint on folder names/appProperties.
  Simultaneous first connections can race. A subsequent verification detects
  ambiguous roots and refuses to publish further data; it does not erase or
  combine either directory. Resolve the duplicate explicitly after checking
  its contents. No Drive file is automatically deleted or modified.

## Immutable records and conflict handling

Drive v1 stores immutable binary objects with SHA-256 content hashes, and
append-only JSON commit files containing causal per-record revisions. Objects
may contain portable note JSON, folder JSON, manually selected tag tone
preferences (tag identity is hashed), and attachment bytes. File identities
and markers are checked, and downloaded bytes must match the hash. Attachments
are uploaded and verified before the commit that references them.

Each revision ID hashes its record key, its content hash, and sorted parent
revision IDs. Parents refer to the exact prior revision acknowledged by the
device. A commit can publish a set of revisions only after referenced objects
are available. Concurrent writes create siblings rather than overwriting the
same manifest. A later sync merges safe independent note/block changes or
selects a deterministic canonical record and creates a deterministic conflict
copy of competing note contents (or folder metadata). An explicit permanent
tombstone wins over a concurrent edit of the same original ID, while the
conflicting edited text is retained under a separate ID. Deleted conflict
copies are not resurrected. Concurrent folder moves that would form a cycle
detach one deterministic folder to the root, retaining the original revisions.
Concurrent conflicting color choices use the latest update, then a stable hash
tie-break; color resets are explicit tombstones.

Lost responses and retries do not duplicate logical revisions. Large binary
uploads may resume from a server-confirmed range. Missing causal parents,
corrupted bytes, incomplete Drive listings, or missing previously acknowledged
revisions are errors; sync does not interpret them as deletions. The account-
and-folder-scoped baseline is saved only after local SQLite import. A record
edited locally during network IO keeps its earlier baseline for a future
conflict-safe merge. Old WebDAV sync baselines are never used by Drive.
During an application session, a bounded cache of commit metadata can avoid
re-downloading known commits only if Drive's returned SHA-256 checksum
still matches every corresponding file. On restart or omitted checksum,
the commits are read/verified again.

## Protection, deletion, and retention

MANGOnotes protection remains device-local. New protected notes, encrypted
bodies, protected attachments, and unprotected remote data with an ID belonging
to a locally protected note are never uploaded/imported by this provider.
Protection applied in the middle of a sync stops further publication.
Previously uploaded revisions of a note that was unprotected at the time
may remain in Google Drive. Removing a note creates a tombstone; it prevents
normal restoration of that original ID by stale peers but does not erase
immutable history. This version deliberately has no automatic history pruning,
secure remote erase, revocation of a Google account's authorization across
devices, or deletion of arbitrary cloud files. The app warns about retained
history before protecting or permanently deleting a note. Export a backup and
plan any deliberate cloud deletion outside automatic sync.

## Test status

Offline synthetic Drive v3 HTTP contract tests cover generated IDs, root
discovery and ambiguity, account mismatch, pagination, immutable create retry,
resumable chunks, invalid redirects, integrity checks, and conflict-safe
publication. Causal protocol and local SQLite integration tests use synthetic
accounts, notes (including audio attachments), color preferences, and
concurrent edits. They do not use a real user's Drive. A signed production
build configured with legitimate Google clients must still pass real account
consent and cross-platform two-device sync/reauth/offline validation before
this feature is described as production-ready. No user passwords or OAuth
client secrets belong in Git.
