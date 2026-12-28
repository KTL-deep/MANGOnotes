import 'package:flutter/widgets.dart';

/// Optional product extension boundary. The ordinary entry point registers
/// nothing and never imports any recognition implementation.
typedef OpenTranscription = Future<String?> Function(
  BuildContext context,
  Future<String> Function() loadAudio,
  bool Function() allowed,
  String Function(String, String) translate,
);

OpenTranscription? openTranscription;

/// Optional implementation-provided legal notices, shown only in that build.
typedef RecognitionLegalNotice = Widget Function(
  BuildContext context,
  String Function(String, String) translate,
);

RecognitionLegalNotice? recognitionLegalNotice;
