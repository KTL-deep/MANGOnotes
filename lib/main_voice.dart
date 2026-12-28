// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';
import 'package:flutter/material.dart';
import 'main.dart' as app;
import 'ui/optional_transcription.dart';
import 'ui/voice_transcription.dart';

/// This separate entry point links the optional GPL recognition component.
/// The ordinary Android and Windows entry point is lib/main.dart.
void main(List<String> args) {
  const enabled = bool.fromEnvironment('MANGO_TINYASR_ENABLED');
  const speechFlavor = bool.fromEnvironment('MANGO_ANDROID_SPEECH_FLAVOR');
  if (enabled && (Platform.isWindows || (Platform.isAndroid && speechFlavor))) {
    openTranscription = (context, loadAudio, allowed, translate) =>
      showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => VoiceTranscriptionDialog(
          loadData: loadAudio, isAllowed: allowed, translate: translate,
        ),
      );
  }
  app.main(args);
}
