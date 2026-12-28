# Voice notes UX

The goal is to preserve a compact, offline-first note editor rather than make a separate voice application.

## Comparable workflows

- [Apple Notes](https://support.apple.com/en-euro/guide/iphone/iphbe11247b5/ios): insert audio recording inside an existing note and replay it without leaving the document. Useful for keeping typed notes and audio together. Transcription is a separate capability.
- [Google Keep](https://support.google.com/keep/answer/2888246?co=GENIE.Platform%3DAndroid&hl=en-NL): quick capture from the note, with a playback control. Useful for reducing the number of taps.
- [Microsoft OneNote](https://support.microsoft.com/en-us/onenote/onenote-help-and-learning/record-audio-or-video-notes): insert an audio clip at the location of interest, then stop and play it. Useful for meetings/lectures but its recording ribbon is heavier than Mango needs.

In Mango 1.12.6, hold the new-note button to start recording; a short tap still creates an ordinary note. Release to save, swipe upward to lock the recording, or swipe left to cancel. A compact, theme-colored wave of 14 rounded dots/capsules reflects microphone amplitude over a 75% darkened workspace; a locked session provides an explicit stop/save action. The Android Voice note widget opens the same explicit recording flow. Audio is saved before optional automatic local TinyASR transcription, so a missing model or recognition failure does not lose the recording. No recording is made silently or in the background.

Mango uses its existing attachment button: **Attachments → Voice note → Record → Stop and save**. No additional permanent toolbar panel. The recording is inserted after the active document block as an ordinary `.m4a` attachment with a compact player (play/pause, elapsed and total time, seek). Cancel does not edit the note. Existing keyboard shortcut to attach a file remains direct; the existing file picker stays under Attachments. Recording, playback and optional seeking are entirely local. Optional local TinyASR transcription is available in both release builds starting with 1.12.0; see [TinyASR](tinyasr.md). No cloud transcription or continuous background capture. Locked notes use their existing protected-attachment behavior rather than this feature.

Android uses the platform `MediaRecorder` and `MediaPlayer`. Windows uses WinRT `MediaCapture` and `MediaPlayer` via the existing native .NET host; standard Flutter audio plugins cannot be registered automatically by this custom host. Only explicit recording asks for microphone access, the native host stops microphone capture when leaving the foreground, and unfinished sessions are cleaned up. A 20-minute / 25-MB clip bound is compatible with the existing attachment size limit. Stored files and the usual synchronization/backup/export paths use the existing file attachment schema. No separate database or remote audio endpoint is needed.
