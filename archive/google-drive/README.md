# Google Drive / OAuth: archived since v1.12.0

The last published implementation is recoverable at Git commit
`26023ce0bd295f33d9a5fa0195714af41207b6b6` (release v1.11.0).
The old [protocol](../../docs/GOOGLE_DRIVE_SYNC.md) and Android GMS bridge in
this directory are reference material, not active configuration. Production app
code has no backing Drive auth or transport factory. The single Android release build does not depend on Play Services Auth. The Windows build does not use or request OAuth
configuration. Historical protocol tests inject synthetic clients only.

**Upgrade:** existing Nextcloud profiles keep their destination and switches.
An active Google profile is atomically paused (provider none + pending choice)
before startup/edit/manual sync, not migrated. Closing the prompt stays offline;
only a deliberate selection may activate saved WebDAV. Local notes, attachments,
cloud IDs/history, credentials and remote data are neither removed nor revoked.
An old Google client on another device is not remotely disabled by this change.

**Rollback:** back up first. Do not uninstall or downgrade over live data. To
reactivate the feature, restore/review the pre-archive implementation/build
configuration and run the profile migration suite on a synthetic copy. In
particular, retain the explicit pending-choice on return: never silently resume
Google sync. Use the same package identity and signer and a higher Android
versionCode for an actual release. Do not register replacement OAuth credentials
or touch remote notes as part of this source-only archive.

**Release gates:** test fresh, WebDAV-active and Drive-active upgrades and a
rollback; exercise startup/edit/manual sync, the local/Nextcloud choices, and
existing credentials. Inspect the final APK class tables and merged manifests in
the single Android release APK for zero GMS, plus run the speech engine and Windows regression
checks. Since v1.12.2 only MANGOnotes-Android-arm64-v8a.apk is distributed. Application ID and release certificate remain compatible with both official v1.11.0 editions. Former Mango Voice users should switch their updater filter to the canonical filename.
