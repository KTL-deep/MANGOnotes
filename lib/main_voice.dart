// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';
import 'package:flutter/material.dart';
import 'main.dart' as app;
import 'platform.dart';
import 'ui/optional_transcription.dart';
import 'ui/voice_transcription.dart';

/// This separate entry point links the optional GPL recognition component.
/// The ordinary Android and Windows entry point is lib/main.dart.
void main(List<String> args) {
  const enabled = bool.fromEnvironment('MANGO_TINYASR_ENABLED');
  const speechFlavor = bool.fromEnvironment('MANGO_ANDROID_SPEECH_FLAVOR');
  if (enabled && (Platform.isWindows || (Platform.isAndroid && speechFlavor))) {
    recognitionLegalNotice = buildVoiceLegalNotice;
    openTranscription = (context, loadAudio, allowed, translate) =>
      showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => VoiceTranscriptionDialog(
          loadData: loadAudio, isAllowed: allowed, translate: translate,
        ),
      );
    openAutomaticTranscription = (context, loadAudio, allowed, translate) =>
      showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => VoiceTranscriptionDialog(
          loadData: loadAudio, isAllowed: allowed, translate: translate,
          automatic: true,
        ),
      );
  }
  app.main(args);
}

/// Appropriate legal notice for the combined GPL build, accessible without
/// any account or network. Source links are opened only by explicit click.
Widget buildVoiceLegalNotice(
  BuildContext context, String Function(String, String) t,
) => TextButton(
  key: const ValueKey('asr-legal-notice'),
  onPressed: () => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(t('Licenses and source', 'Лицензии и исходный код')),
      content: SingleChildScrollView(child: SelectableText(t(
        'MANGOnotes © 2026 Folio contributors. TinyASR: upstream TinyASR contributors; models by TelegramMessenger. This combined build is licensed under GNU GPLv3 or later and comes with no warranty. You may study, modify and redistribute it under the GPL. Original Mango MIT notices and third-party notices are included. Corresponding source, build instructions and all licenses: github.com/KTL-deep/MANGOnotes',
        'MANGOnotes © 2026 Folio contributors. TinyASR: разработчики проекта TinyASR; модели TelegramMessenger. Эта сборка распространяется по GNU GPLv3 или более поздней версии, без гарантий. Вы можете изучать, изменять и распространять её на условиях GPL. Исходные уведомления Mango MIT и лицензии сторонних компонентов сохранены. Исходный код, инструкции сборки и лицензии: github.com/KTL-deep/MANGOnotes',
      ))),
      actions: [
        TextButton(onPressed: () => Native.openUrl(
          'https://github.com/KTL-deep/MANGOnotes/releases/tag/v${app.kAppVersion}'),
          child: Text(t('Source', 'Исходный код'))),
        TextButton(onPressed: () => Native.openUrl(
          'https://www.gnu.org/licenses/gpl-3.0.html'),
          child: Text(t('GPLv3', 'GPLv3'))),
        FilledButton(onPressed: () => Navigator.pop(context),
          child: Text(t('Close','Закрыть'))),
      ],
    ),
  ),
  child: Text(t('Licenses and source', 'Лицензии и исходный код'),
    textAlign: TextAlign.center, style: const TextStyle(fontSize: 11)),
);
