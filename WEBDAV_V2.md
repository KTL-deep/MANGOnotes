# Incremental WebDAV (opt-in)

1. Update all devices, finish syncing on the old address, and export a backup.
2. In WebDAV settings choose **Prepare incremental sync address**, then start sync. Alternatively replace the final filename in the normalized HTTPS URL with `sync-v2.folio` (use a directory dedicated to this library).
3. Confirm the notes, folders and attachments on a second device using the same new address. Configure every device to use the new URL before resuming editing.

On first sync the new client reads the sibling `sync.folio`, when present, as a migration source. It never writes to the original. Edits subsequently written by old clients to the legacy file do not propagate to v2. An existing v2 manifest takes precedence over the legacy file. Custom legacy filenames are not imported automatically; export and import the old backup locally before switching.

V2 conditionally commits a small index of note and folder revision hashes using the WebDAV server's strong ETag. Changed note revisions and attachments use immutable SHA-256 objects. No-op sync reads only the index. It merges safe non-overlapping edits by stable block ID, and retains competing edits as a separate note otherwise. A stale conditional write fails safely; sync again when convenient. Failed writes may leave unreferenced objects, which are not deleted automatically. Back up the entire directory, not just the index.

Protected notes are not uploaded and protected copies are not overwritten from remote data. Protection is **not retroactive**: an earlier unprotected sync/backup may already contain that content. Immutable revisions and tombstones are not secure-erasure mechanisms. Do not select this mode for a library that requires remote revision erasure.

HTTP 401/403 suspends automatic attempts within the running app until credentials change or manual sync succeeds. HTTP 429 honors Retry-After or waits five minutes (both manual and automatic retries). Existing sync addresses keep using the legacy format unless explicitly changed.
