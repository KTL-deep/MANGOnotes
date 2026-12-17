import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'smart_folder_rules.dart';

/// Stable IDs saved to local preferences. Keep IDs unchanged when changing
/// the display labels or tuning the light and dark shades.
enum TagTone {
  amber,
  coral,
  sage,
  teal,
  denim,
  lavender,
  rose,
  slate;

  static TagTone? fromId(String id) =>
      values.where((tone) => tone.name == id).firstOrNull;

  static const preferencePrefix = 'tagColor:';

  static String? preferenceKey(String raw) {
    final tag = TagUtils.normalize(raw);
    if (tag.isEmpty) return null;
    // Do not store an extra plaintext copy of the label in settings.
    return '$preferencePrefix${sha256.convert(utf8.encode(tag))}';
  }
}
