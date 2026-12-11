import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'editor/link_utils.dart';

class Native {
  static int _interactive = 0;
  static bool get busy => _interactive > 0;
  static const channel = BasicMessageChannel<String>(
    'folio/native',
    StringCodec(),
  );
  static Future<dynamic> call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {
    final interactive = [
      'pick',
      'pickMultiple',
      'scanDocument',
      'export',
      'authenticate',
      'unprotect',
    ].contains(method);
    if (interactive) _interactive++;
    String? response;
    try {
      response = await channel.send(
        jsonEncode({'method': method, 'args': args}),
      );
    } finally {
      if (interactive) _interactive--;
    }
    if (response == null) {
      throw StateError('The native service is unavailable.');
    }
    final decoded = jsonDecode(response) as Map<String, dynamic>;
    if (decoded['error'] != null) throw StateError(decoded['error']);
    return decoded['value'];
  }

  static Future<dynamic> tryCall(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {
    try {
      return await call(method, args);
    } catch (_) {
      return null;
    }
  }

  static Future<String> directory() async {
    if (Platform.isWindows) {
      final hostDir = await tryCall('directory');
      if (hostDir is String && hostDir.isNotEmpty) return hostDir;
      return '${Platform.environment['APPDATA']}\\Folio';
    }
    return await call('directory') as String;
  }

  static Future<bool> isPortable() async {
    if (!Platform.isWindows) return false;
    return await tryCall('isPortable') == true;
  }

  static Future<String?> portableDirectory() async {
    if (!Platform.isWindows) return null;
    final res = await tryCall('portableDirectory');
    return res is String && res.isNotEmpty ? res : null;
  }

  static Future<Map<String, dynamic>?> pick() async {
    final value = await call('pick');
    return value == null ? null : Map<String, dynamic>.from(value);
  }

  static Future<List<Map<String, dynamic>>> pickMultiple() async {
    final value = await call('pickMultiple');
    if (value is! List) return const [];
    return value
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  static Future<Map<String, dynamic>?> scanDocument() async {
    final value = await call('scanDocument');
    return value == null ? null : Map<String, dynamic>.from(value);
  }

  static Future<Map<String, dynamic>> pdfInfo(String base64Data) async {
    final value = await call('pdfInfo', {'data': base64Data});
    return Map<String, dynamic>.from(value as Map);
  }

  static Future<Map<String, dynamic>> pdfRenderPage(
    String base64Data,
    int page, {
    int width = 1200,
  }) async {
    final value = await call('pdfRenderPage', {
      'data': base64Data,
      'page': page,
      'width': width,
    });
    return Map<String, dynamic>.from(value as Map);
  }

  static Future<void> open(String name, String data) async =>
      await call('open', {'name': name, 'data': data});

  static Future<bool> export(String name, String data) async =>
      await call('export', {'name': name, 'data': data}) == true;
  static Future<String?> saveToDownloads(String name, String data) async {
    if (Platform.isWindows) {
      final res = await call('saveToDownloads', {'name': name, 'data': data});
      return res is String ? res : null;
    }
    final ok = await export(name, data);
    return ok ? name : null;
  }

  static Future<String> protect(String data) async =>
      await call('protect', {'data': data}) as String;

  static Future<String> unprotect(String data) async =>
      await call('unprotect', {'data': data}) as String;

  /// Hardware-backed device encryption for app credentials (e.g. WebDAV App
  /// Password) that can be unlocked silently at startup without prompting for
  /// biometric verification on every launch.
  static Future<String> protectSecret(String data) async =>
      await call('protect', {'data': data}) as String;

  static Future<String?> unprotectSecret(String data) async {
    final res = await tryCall('unprotectSecret', {'data': data});
    return res is String ? res : null;
  }

  static Future<void> setTitle(String title) async {
    if (Platform.isWindows) await tryCall('setTitle', {'title': title});
  }

  static Future<void> setWindowTheme({required bool dark}) async {
    if (Platform.isWindows) await tryCall('setWindowTheme', {'dark': dark});
  }

  static Future<bool> toggleFullscreen({bool? enabled}) async {
    if (!Platform.isWindows) return false;
    final res = await tryCall(
      'toggleFullscreen',
      enabled == null ? const {} : {'enabled': enabled},
    );
    return res == true;
  }

  static Future<int> openNoteWindow(String noteId, {String? title}) async {
    if (!Platform.isWindows) return 1;
    final res = await call('openNoteWindow', {
      'noteId': noteId,
      if (title != null) 'title': title,
    });
    return (res as num?)?.toInt() ?? 1;
  }

  static Future<bool> closeNoteWindow(String noteId) async {
    if (!Platform.isWindows) return false;
    return await tryCall('closeNoteWindow', {'noteId': noteId}) == true;
  }

  static Future<void> focusMainWindow({String? noteId}) async {
    if (Platform.isWindows) {
      await tryCall('focusMainWindow', {if (noteId != null) 'noteId': noteId});
    }
  }

  static Future<bool> openUrl(String url) async {
    if (!Platform.isWindows && !Platform.isAndroid) return false;
    return await call('openUrl', {'url': url}) == true;
  }

  static Future<Map<String, dynamic>> fetchLinkPreview(String url) async {
    if (Platform.isWindows) {
      final res = await tryCall('fetchLinkPreview', {'url': url});
      if (res is Map && (res['title'] as String?)?.trim().isNotEmpty == true) {
        return Map<String, dynamic>.from(res);
      }
    }
    return LinkMetadataFetcher.fetch(url);
  }

  static Future<Map<String, dynamic>?> consumePendingAndroidIntent() async {
    if (!Platform.isAndroid) return null;
    final res = await tryCall('consumePendingIntent');
    return res is Map ? Map<String, dynamic>.from(res) : null;
  }

  static Future<int> openQuickNote({
    bool? forceNew,
    bool captureClipboard = false,
    String? uri,
  }) async {
    if (!Platform.isWindows) return 1;
    final res = await call('openQuickNote', {
      if (forceNew != null) 'forceNew': forceNew,
      'captureClipboard': captureClipboard,
      if (uri != null) 'uri': uri,
    });
    return (res as num?)?.toInt() ?? 1;
  }

  static Future<bool> hideQuickNote() async {
    if (!Platform.isWindows) return false;
    return await tryCall('hideQuickNote') == true;
  }

  static Future<bool> closeQuickNote() async {
    if (!Platform.isWindows) return false;
    return await tryCall('closeQuickNote') == true;
  }

  static Future<bool> setQuickNoteTopMost(bool topMost) async {
    if (!Platform.isWindows) return false;
    return await tryCall('setQuickNoteTopMost', {'topMost': topMost}) == true;
  }

  static Future<bool> configureQuickNote({
    String? hotkey,
    String? hotCorner,
    bool? alwaysOnTop,
    bool? trayEnabled,
  }) async {
    if (!Platform.isWindows) return false;
    return await tryCall('configureQuickNote', {
          if (hotkey != null) 'hotkey': hotkey,
          if (hotCorner != null) 'hotCorner': hotCorner,
          if (alwaysOnTop != null) 'alwaysOnTop': alwaysOnTop,
          if (trayEnabled != null) 'trayEnabled': trayEnabled,
        }) ==
        true;
  }

  static Future<Map<String, dynamic>?> getQuickNoteInfo() async {
    if (!Platform.isWindows) return null;
    final res = await tryCall('getQuickNoteInfo');
    return res == null ? null : Map<String, dynamic>.from(res);
  }

  static Future<Map<String, dynamic>> captureBrowserContext() async {
    if (!Platform.isWindows) {
      return const {'sourceWindow': '', 'url': '', 'text': ''};
    }
    final res = await tryCall('captureBrowserContext');
    if (res is Map) return Map<String, dynamic>.from(res);
    return const {'sourceWindow': '', 'url': '', 'text': ''};
  }

  static Future<Map<String, dynamic>?> readClipboardAttachment({
    bool imageOnly = false,
  }) async {
    if (!Platform.isWindows) return null;
    final res = await tryCall('readClipboardAttachment', {
      'imageOnly': imageOnly,
    });
    return res == null ? null : Map<String, dynamic>.from(res);
  }

  static Future<bool> writeClipboardImage(String base64Png) async {
    if (!Platform.isWindows) return false;
    return await tryCall('writeClipboardImage', {'data': base64Png}) == true;
  }

  static Future<bool> registerUriProtocol(bool enabled) async {
    if (!Platform.isWindows) return false;
    return await tryCall('registerUriProtocol', {'enabled': enabled}) == true;
  }

  static Future<void> notifyChanged({String? noteId}) async {
    if (Platform.isWindows) {
      await tryCall('notifyChanged', {if (noteId != null) 'noteId': noteId});
    }
  }

  static Future<void> saveWindowState() async {
    if (Platform.isWindows) await tryCall('saveWindowState');
  }

  static Future<Map<String, dynamic>?> getWindowInfo() async {
    if (!Platform.isWindows) return null;
    final res = await tryCall('getWindowInfo');
    return res == null ? null : Map<String, dynamic>.from(res);
  }

  static Future<void> closeWindow() async {
    if (Platform.isWindows) await tryCall('closeWindow');
  }

  static Future<List<Map<String, dynamic>>> spellCheck(
    String text, {
    String? lang,
    List<String> dictionary = const [],
  }) async {
    if (!Platform.isWindows) return const [];
    final res = await tryCall('spellCheck', {
      'text': text,
      if (lang != null) 'lang': lang,
      'dictionary': dictionary,
    });
    if (res is! List) return const [];
    return res.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  static Future<bool> addDictionaryWord(String word, {String lang = 'en-US'}) async {
    if (!Platform.isWindows) return false;
    return await tryCall('addDictionaryWord', {'word': word, 'lang': lang}) == true;
  }

  static Future<bool> startDictation() async {
    if (!Platform.isWindows) return false;
    return await tryCall('startDictation') == true;
  }

  static Future<({String text, String? html})> readClipboardRich() async {
    if (!Platform.isWindows) {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      return (text: clip?.text ?? '', html: null);
    }
    final res = await tryCall('readClipboardRich');
    if (res is Map) {
      return (
        text: (res['text'] as String?) ?? '',
        html: res['html'] as String?,
      );
    }
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    return (text: clip?.text ?? '', html: null);
  }

  static Future<bool> writeClipboardRich(String text, {String? html}) async {
    if (!Platform.isWindows) {
      await Clipboard.setData(ClipboardData(text: text));
      return true;
    }
    return await tryCall('writeClipboardRich', {
          'text': text,
          if (html != null) 'html': html,
        }) ==
        true;
  }
}
