# TinyASR Windows QA (opt-in)

**Not a stable release.** This branch is an experimental direct linking build.
Windows enables the feature with `MANGO_TINYASR_ENABLED=true`
when running the existing build script. The ordinary entry point is
`lib/main.dart`, which imports no recognition implementation. The TinyASR
build selects the separate `lib/main_voice.dart` entrypoint. Android "Mango"
omits TinyASR and retains Nextcloud + Google Drive. "Mango Voice" omits the
Google Play Services SDK and provides Nextcloud + TinyASR. These are separate
binaries, not a runtime setting. A previously selected but unavailable Drive
profile requires explicit user choice before sync; stored configurations and
note data remain intact.

## Usage and privacy
Open an existing M4A voice recording in an unlocked note and select Transcribe
recording from its menu. Pick Russian, English or Ukrainian. The first use
requires permission to download about 35 MB of model files from Hugging Face.
Every compressed and expanded file is SHA-256 verified. Subsequent use performs
local native decoding and TinyASR inference, with progress and cancellation.
Review and edit the result and explicitly select Insert text. The audio is not
modified. Models and decoded temporary PCM are not note attachments or sync
objects. The temporary PCM is deleted at completion; stale crash remnants are
swept on next use. The inserted text is an ordinary note block, so normal sync
applies *only after insertion*.

## Licensing and corresponding source
Existing MANGOnotes source has the original MIT copyright/license. New
TinyASR-specific implementation source is GPL-3.0-or-later; the combined Windows
and Android Voice builds are offered under GPL-3.0-or-later, subject to existing
third-party notices. The standard build must never include the GPL implementation,
engine or models; the optional interface does not import any of them. The complete corresponding source is this exact branch
revision, including native/tinyasr, build scripts, and this notice. Original
MIT text remains in LICENSE. TinyASR GPL text is native/tinyasr/LICENSE.
Source upstream: https://github.com/dkaraush/tinyasr/tree/39021c5372df3d311c9968583c60331e03ab097b
Model upstream: https://huggingface.co/TelegramMessenger/TinyASR/tree/7a22af6ecb5b28aab96afb92be6b528b079a4d7d
TinyASR model and runtime GPL-3.0-or-later. Silero VAD is MIT per upstream
notices; the exact published MIT notice is preserved in native/tinyasr/SILERO-LICENSE.txt
(from https://github.com/snakers4/silero-vad/blob/446da2ad95fc90d67a3b12e12ea3f5410b9b3ec4/LICENSE). The exact upstream sources,
training materials/model card and third-party notices must remain accessible.
The Android Google Play Services auth libraries are not included in either the
Windows build or Android Voice. Standard Android must be built and verified
separately. Seven Maven POMs resolve to the Android SDK License rather than a
GPL-compatible grant; do not combine those AARs with the GPL native library.
Exact hosted Dart package LICENSE files at the locked versions were reviewed:
35 MIT, BSD or Apache-2.0 packages, including development/test dependencies.
Flutter, Dart and .NET notices and Noto font OFL notices must accompany builds.

## Reproduce
On Windows x64, install Flutter 3.44.1, .NET 10 SDK, MSVC toolchain and Rust
1.91.1. Run `flutter pub get`, `flutter precache --windows`,
`rustup toolchain install 1.91.1 --profile minimal`, then in PowerShell set
`$env:MANGO_TINYASR_ENABLED = 'true'`, run `./build-windows.ps1`. No
model is downloaded at build time. For QA, do not supply user/client credentials.
Use the separate QA workflow for native decode and engine validation.

The English fixture is generated synthetic speech, "Tomorrow we will review
the project notes and agree the schedule.", using FFmpeg flite TTS and AAC:
`ffmpeg -f lavfi -i "flite=text='Tomorrow we will review the project notes and agree the schedule.':voice=slt" -c:a aac -b:a 64k speech.m4a`.
No user recording or data is used.
