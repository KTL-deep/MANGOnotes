import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/widgets.dart';

/// LRU cache for decoded base64 attachment bytes and stable [MemoryImage]
/// providers so typing in notes with images never re-decodes images per frame.
class ImageByteCache {
  static const int _maxEntries = 128;
  static final LinkedHashMap<String, ({Uint8List bytes, MemoryImage provider})>
      _cache = LinkedHashMap();

  static String _keyFor(String base64Data, {String? idHint}) {
    final len = base64Data.length;
    final prefix = len > 24 ? base64Data.substring(0, 24) : base64Data;
    final suffix = len > 24 ? base64Data.substring(len - 24) : '';
    return '${idHint ?? ''}:$len:$prefix:$suffix';
  }

  static ({Uint8List bytes, MemoryImage provider}) _entryFor(
    String base64Data, {
    String? idHint,
  }) {
    final key = _keyFor(base64Data, idHint: idHint);
    final existing = _cache.remove(key);
    if (existing != null) {
      _cache[key] = existing;
      return existing;
    }
    final bytes = base64Decode(base64Data);
    final entry = (bytes: bytes, provider: MemoryImage(bytes));
    _cache[key] = entry;
    while (_cache.length > _maxEntries) {
      _cache.remove(_cache.keys.first);
    }
    return entry;
  }

  static Uint8List bytesFor(String base64Data, {String? idHint}) =>
      _entryFor(base64Data, idHint: idHint).bytes;

  static MemoryImage providerFor(String base64Data, {String? idHint}) =>
      _entryFor(base64Data, idHint: idHint).provider;
}
