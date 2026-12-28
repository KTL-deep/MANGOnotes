# Android home-screen widgets

Four widgets use Android RemoteViews and the existing Mango library:
- **Quick actions** (4×1) opens a new note, the checklist-filtered list, or global search. Only the explicit New note action creates a note. The previous Quick Note component remains registered; narrow old placements retain the new-note action.
- **Pinned note** (4×2) displays its title, bounded plain-text preview and last-modified date. Choose a note during installation or with the gear.
- **Checklist** (4×3) displays completion count and as many rows as the current size permits. Tap a row to change its checkbox; tap the title to open the full note. Gear changes the selected note.
- **Voice note** (resizable compact launcher) opens Mango directly in its explicit voice-recording flow, without exposing note text in the launcher. Cold and warm starts use the existing library and the normal microphone permission/recording lifecycle. Resize it to check the icon-only and wider forms.

Android 9+; system/app day-night palette and Mango accent. Widget state stores only local widget-to-note IDs and fail-closed invalidation flags. No note content is stored in widget preferences. Android's launcher necessarily receives the bounded visible text of eligible public notes; do not pin information you don't want on the home screen. Protected notes (even unlocked in Mango), trash, purged records, and inaccessible folders are excluded. The renderer never decrypts note bodies or includes attachments. A change to a protected/deleted state clears visible contents before save and remains hidden until a subsequent eligible commit. The provider rechecks access/IDs on every tap. No widget intent contains title or body. Android 9+ supports read-only SQLite access and immutable PendingIntents.

## Interaction and lifetime

When the existing Flutter engine is alive, the private NoDisplay action activity sends a toggle to it without opening the Mango editing UI. The library compares stable note/block IDs and previous checkbox state, changes the live object (through the active editor for undo/autosort where applicable), awaits the existing SQLite save queue, and schedules ordinary configured edit-sync. No optimistic checked state is rendered. Duplicate/stale taps are rejected.

If Android has destroyed the engine, the widget opens Mango and applies the same command after library startup; after a successful cold toggle it opens that note. A true cold headless service is **not** included: the current bridge owns the SQLite connection, crypto, platform channels and Activity-dependent operations in MainActivity, and the Library owns an in-memory note mirror, an async attachment/write queue, and sync state. A second independently started headless Library could race the primary renderer's startup, save a stale whole-note JSON snapshot, or sync simultaneously. A single reusable process-wide engine/service with Activity-independent repository bridge, serialized initialization/teardown, and an explicit cold-service lifetime would need separate migration/testing. This fallback does not claim cold-process desktop-only interactivity.

## QA gate

- Dart unit tests exercise current-state mutation, duplicate/stale IDs, preservation of concurrent other edits, access restrictions, autosort and editor callback.
- Android instrumentation verifies projection privacy and the three RemoteViews layouts.
- Before a production release, test real launcher placement, resize and configuration on an API 28 and API 35 emulator/device; tap all actions, verify warm and cold checklist mutations actually reach SQLite and update the host; test lock/trash/restore, note deletion, same item changed elsewhere, app restart, and offline sync retry on synthetic data. Existing GitHub Actions Android native QA runs the instrumentation tests. A physical ARM64 device and configured Nextcloud are not covered by local tests.
- Windows must be unchanged (platform-specific gate in Native). No data format migration.

## Manual launcher verification (after successful candidate build)

Use a fresh emulator or spare device; never uninstall an existing release to install an incompatible debug-signed APK. Create a synthetic note with three checkboxes and another plain note. Long-press an empty area on the Android home screen, choose Widgets → MANGOnotes and place all four widgets. Resize the pinned note to 4×2 and 4×3, and the checklist to 4×3. Check title, preview, modification date and count, both light/dark/system and the app accent. Choose the exact note with the gear.
1. Tap Search and Checklists: global search/filter should open without a new note. New note should create exactly one.
2. With Mango previously opened, return Home and tap an unchecked checklist row. No editing screen should open, the completion count should update after save, and opening that note should show the same state and other unchanged text.
3. Remove Mango from recents (or kill its cached process on an emulator without using Force stop, because Android 15 force-stop can cancel widget PendingIntents). The next row tap should open Mango, validate the row, save and update the widget. No premature completion count.
4. Protect a synthetic pinned note, even while unlocked inside Mango; it must disappear from the widget and chooser. Repeat for trash/purge, restore and reconfiguration. A stale tap should not edit a hidden/deleted note.
5. Turn off network using only the isolated test device. Repeat checklist changes; local results must persist after relaunch. If an isolated test WebDAV account is configured, re-enable network and verify the standard edit-sync catches up. Do not use a real user's library in QA.

Responsive layout uses a conservative minimum-size budget so title, completion count, date and action targets fit when the launcher changes width/height independently. At very compact sizes the quick icons retain accessible labels even when visible captions must be hidden; at large system fonts, text increases up to the space-safe limit and preview/checklist rows are shortened rather than clipped. A custom #RRGGBB Mango accent is used with a minimal light/dark contrast correction (4.5:1 against the widget surface). The native layout test applies actual RemoteViews at 11 sizes × 5 font scales × 3 display densities (165 cases), checking visible text/view containment and sibling overlap. The real AppWidgetHost integration test resizes the bound checklist in both dimensions, toggles it, restarts the host, disposes the first Flutter Activity and tests a new cold startup.

### Why a true cold headless service is deferred (not an Android impossibility)

Flutter permits a process-wide cached engine:
https://api.flutter.dev/javadoc/io/flutter/embedding/android/FlutterActivity.html
and https://api.flutter.dev/javadoc/io/flutter/embedding/engine/FlutterEngineCache.html.
A widget tap can even be an eligible exception to background foreground-service restrictions:
https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start.
A broadcast receiver by itself has a short lifetime:
https://developer.android.com/develop/ui/views/appwidgets/advanced.

The blocker is Mango's own architecture. Native SQLite/crypto/channel ownership lives in MainActivity.configureFlutterEngine. Dart Library.open creates an in-memory mirror, _queue serializes complete JSON note snapshots and attachment transactions, and the same Library tracks the running sync and local/remote revision. A separate cold engine with a second Library is not just a UI optimization: UI startup and a cold widget action can both read old versions, then write incompatible whole-note snapshots. Even a transparent temporary Activity destroyed after local flush would cancel its engine's delayed edit-sync. To truly eliminate the cold UI, a future implementation must separate the repository bridge from the Activity; bootstrap exactly one process-wide engine/library under a serialized startup coordinator; explicitly attach/detach activity-only plugins; and use a bounded, lifecycle-aware service to keep flush and configured sync alive without an independent writer. That is a repository/lifecycle migration needing new restart, concurrent-edit, sync and upgrade tests. This candidate intentionally retains the single ordinary Mango Library and never reports a queued checkbox as done.
