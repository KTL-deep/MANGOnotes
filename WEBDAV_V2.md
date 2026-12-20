# Nextcloud / WebDAV: compatibility or incremental sync

MANGOnotes works offline without an account. Nextcloud sync sends your personal library between your own devices; it is not the same as a backup or an invitation to edit one shared note.

## New connection

1. Use your HTTPS Nextcloud/WebDAV address and an app password in **Settings → Nextcloud / WebDAV**. For a folder address the draft initially resolves to `sync.folio` (compatibility mode).
2. For a new library, choose **Check an incremental (V2) address** to prepare a separate `sync-v2.folio` draft. The connection test reads the address; it does not save credentials, write to the server, or activate background sync. An existing V2 file must expose a strong ETag. If the file does not exist, the test only verifies that the address responds. The first sync attempts creation and verifies the new index has a strong ETag before activating the connection. A failed creation check can leave the separate file on the server.
3. Choose **Connect and sync** explicitly. To keep using compatibility mode, test and connect to the legacy address instead. With compatibility mode, devices exchange whole snapshots: edits by two devices to the same note may replace one another.
4. Save the same exact endpoint on all your devices. Settings distinguishes local saving, network sync, edits waiting to sync, errors, and conflict copies. Unsent changes and last success are reported for the current app session; after restarting, sync to confirm the remote state.

## Existing compatibility connection: migrate deliberately

1. Update all devices, finish syncing on the old address, and export a local backup. Stop editing until the migration is verified.
2. In WebDAV settings choose **Plan migration to V2…**, confirm the checklist, and test the draft address. This does not change the old connection. For custom legacy filenames, export and import the old backup locally first, then set the full new `sync-v2.folio` address manually.
3. On one device only, explicitly choose **Connect and sync** and confirm the change of address. The V2 client reads a sibling `sync.folio` only if a V2 manifest does not exist, and never writes to the original. An existing V2 manifest takes precedence over the legacy file.
4. On a second device, use the same new address and verify old and recent notes, folders, and attachment bytes. Make a small test edit on each device and ensure it reaches the other. Configure every device before resuming work: later edits by a client on the legacy address will not propagate to V2.
5. If verification fails, stop editing on both addresses; keep the local backup and both remote files. Do not copy one index file over the other. Compare the libraries and restore copies instead of overwriting newer notes.

## Data handling

V2 conditionally commits a small index of note and folder revisions using the server's strong ETag. No-op sync reads only the index. It merges safe non-overlapping edits by stable block ID, and retains competing edits as separate notes otherwise. A stale conditional write fails safely; sync again when convenient. Failed writes may leave unreferenced objects, which are not deleted automatically. Back up the entire remote directory, not just the index.

Protected notes are not uploaded and protected copies are not overwritten from remote data. Protection is **not retroactive**: an earlier unprotected sync/backup may already contain that content. Immutable revisions and tombstones are not secure-erasure mechanisms. Do not select this mode for a library that requires remote revision erasure.

HTTP 401/403 suspends automatic attempts within the running app until credentials change or manual sync succeeds. HTTP 429 honors Retry-After or waits five minutes (both manual and automatic retries). Existing sync addresses keep using the legacy format unless explicitly changed.

## Release verification checklist

- Run the local two-client fixture: separate offline edits, conflict copy, a rejected conditional commit, an interrupted commit followed by retry, legacy read-only migration, and attachment bytes.
- On a disposable Nextcloud account or test collection, repeat with Windows and Android, including an offline edit in the same and a different paragraph, and compare the files and attachment bytes before allowing the old address to fall out of use. This requires actual Nextcloud credentials; the local fixture is not a substitute for this compatibility test.
