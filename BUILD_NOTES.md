# Apple Notes fidelity revision — build and verification

The three supplied images in ../attachments were opened and inspected. The UI now follows their large phone headings, neutral grouped backgrounds, rounded folder groups, date sections, bottom compose control and editor formatting sheet. Apple's iPhone and Mac guides were consulted:
- https://support.apple.com/en-ie/guide/iphone/iph1ac0b3a2/ios
- https://support.apple.com/guide/notes/view-your-notes-apd8b73d28be/mac

Phone: Folders → Notes → Editor, animated transitions, system back, back button, swipe back, swipe to pin/delete, long-press note menus. Tablet: two columns. Wide Windows: three columns. Both English and Russian; light/dark/system appearance. No sample notes are inserted into a normal library. There is no iCloud connection or simulated collaboration feature.

The native rich-text editor supports title/heading/subheading/body, monospaced text, bold/italic/underline/strike/highlight, formatting before typing, composing-text underlines, bullets/numbers/indentation, Return to continue lists, document undo/redo and keyboard shortcuts. Checklists, editable tables, image/file attachments and drawing use the persisted local document. Undo history is session-local and resets when changing notes. Separate text paragraphs use separate native text fields; selecting one continuous range across multiple blocks is not implemented. This remains a behavioral difference from Apple Notes.

## Craft Anything project detection fix

`Folio.csproj` at the application root exposes the existing native Flutter app
to project detection. `dotnet build` compiles the Flutter payload and Windows
host, then copies the engine, fonts and payload beside the generated executable.
The original direct Windows build and Android source remain available.
An obsolete, standalone `build/portable-launcher.exe` was removed: it lacked its
runtime bundle and was being selected instead of the application for capture.

The Craft Anything CLI `rebuild-check` now reports both checks passed:
`dotnet build --nologo -v q` and application screenshot (1635 x 1012), with
evidence in `../checks/round-0/screenshot.png`. A separate launch of
`bin/Debug/net10.0-windows/Folio.exe --screenshot` also exited with code 0;
`shots/root-build.png` was opened and inspected. Exact Apple Notes parity and
the Android/device/service comparisons listed below remain unverified.

## Windows evidence

- Product compilation succeeds using build-windows.ps1: direct Flutter frontend/AOT compilation plus the Win32 engine host. This avoids managed-workspace denial of Dart child-process named pipes. The script now checks frontend exit status to prevent using a stale build on compiler failure.
- test-windows.ps1 -RunName qa-notes-final: **58 checks passed, 0 failed, 0 Flutter exceptions**, inside the real Flutter Windows engine and a separate SQLite library.
- Coverage: persistence/reopening, automatic save and failure/retry, folders, search, Cyrillic tags, pin/trash/restore, backup validation, merge precedence, encryption output, formatting ranges and future typing, undo/redo, table-cell editing and reopening, checklist input, lists/indentation, image attachment preview/close, drawing, Russian UI, phone navigation/context menus, formatting sheet and phone/tablet/desktop layouts.
- Evidence: shots/qa-notes-final/results.json and editor.png, phone.png, phone-list.png, phone-folders.png, phone-formatting.png, tablet.png, compact.png. Images were opened and visually inspected.
- Deliverables: build/windows/x64/runner/Release/Folio.exe and packages/Folio-Windows/Folio.exe (portable launcher with bundled runtime), packages/Folio-Windows-x64.zip. Keep each executable with its adjacent files.

## Remaining technical blockers

**Android APK has not been produced or tested.** This workspace has no Android platforms (android.jar), build-tools (aapt/aapt2), or accepted SDK licenses. toolchain/android contains no usable platform/build-tools. The configured download proxy is unreachable, preventing installation here. JDK tools were found in the JetBrains runtime, but cannot substitute for the Android SDK.

Standard flutter.bat additionally rejects the copied toolchain because it lacks Flutter Git metadata. Direct flutter_tools.snapshot invocations were attempted and fail with Windows CreateFile error 5 when launching child commands (where aapt or git). Logs: build/android-build.log, build/android-direct.log, build/android-build-configured.log. A complete writable Flutter checkout plus Android SDK and normal child-process permissions are needed. build-android.ps1 checks the SDK/checkout prerequisites and provides an actionable failure; on a provisioned machine it runs the official ARM64 release APK build.

The overall requested Android-and-Windows delivery is **unfinished**. Desktop tests do not certify Android installation, keyboard/IME behavior or physical touch gestures. Pixel-perfect Apple Notes parity has not been certified. Windows Hello consent, physical stylus pressure and live WebDAV service interoperability also remain device/service checks; availability, encryption output and local merge behavior are tested.

Packaged release verification: packages/Folio-Windows/Folio.exe launched with --screenshot, returned exit code 0, and produced shots/release-notes.png. The image was opened and inspected; it shows the empty three-column production application without seeded notes.
