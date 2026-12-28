# TinyASR Windows QA (opt-in)

**Not a stable release.** This branch is an experimental Windows-only direct
linking build. Android remains unchanged (both WebDAV/Nextcloud and Google Drive
are retained). Windows enables the feature with `MANGO_TINYASR_ENABLED=true`
when running the existing build script. The default build is unchanged.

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
TinyASR-specific integration source is GPL-3.0-or-later; the combined Windows
build with TinyASR is offered under GPL-3.0-or-later, subject to the existing
third-party notices. The complete corresponding source is this exact branch
revision, including native/tinyasr, build scripts, and this notice. Original
MIT text remains in LICENSE. TinyASR GPL text is native/tinyasr/LICENSE.
Source upstream: https://github.com/dkaraush/tinyasr/tree/39021c5372df3d311c9968583c60331e03ab097b
Model upstream: https://huggingface.co/TelegramMessenger/TinyASR/tree/7a22af6ecb5b28aab96afb92be6b528b079a4d7d
TinyASR model and runtime GPL-3.0-or-later. Silero VAD is MIT per upstream
notices; https://github.com/snakers4/silero-vad. The exact upstream sources,
training materials/model card and third-party notices must remain accessible.
The Android Google Play Services auth libraries are not included in this Windows
build. Do not distribute a combined Android build without a verified license
grant/permission or an independent legally reviewed architecture.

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
