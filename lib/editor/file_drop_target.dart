import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform.dart';

typedef DroppedAttachment = ({String name, String data});

/// A drop target owns one visible editor and its native hit-test rectangle.
/// Its token changes when the editor/route is replaced or stops accepting drops.
class NoteFileDropTarget extends StatefulWidget {
  static const channel = BasicMessageChannel<String>(
    'folio/file-drop',
    StringCodec(),
  );

  final Object document;
  final bool enabled;
  final bool russian;
  final bool Function() canReceive;
  final ValueChanged<List<DroppedAttachment>> insert;
  final Widget child;

  const NoteFileDropTarget({
    super.key,
    required this.document,
    required this.enabled,
    required this.russian,
    required this.canReceive,
    required this.insert,
    required this.child,
  });

  @override
  State<NoteFileDropTarget> createState() => _NoteFileDropTargetState();
}

class _NoteFileDropTargetState extends State<NoteFileDropTarget> {
  static const _fileLimit = 25 * 1024 * 1024;
  static const _batchLimit = 40 * 1024 * 1024;
  static const _itemLimit = 10;
  static int _nextToken = 0;
  static _NoteFileDropTargetState? _armed;

  String? _token;
  Rect? _bounds;
  String? _busyToken;
  bool _hovering = false;
  bool _reportQueued = false;

  bool get _eligible =>
      mounted &&
      widget.enabled &&
      widget.canReceive() &&
      ModalRoute.isCurrentOf(context) != false;

  String _text(String english, String russian) =>
      widget.russian ? russian : english;

  @override
  void didUpdateWidget(covariant NoteFileDropTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.document, widget.document) || !widget.enabled) {
      _invalidate();
    }
  }

  @override
  void dispose() {
    _invalidate();
    super.dispose();
  }

  void _invalidate() {
    final token = _token;
    _token = null;
    _bounds = null;
    _busyToken = null;
    _hovering = false;
    if (identical(_armed, this)) _armed = null;
    if (token != null) {
      unawaited(Native.tryCall('clearFileDropTarget', {'token': token}));
    }
  }

  void _updateNativeBounds() {
    if (_reportQueued) return;
    _reportQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportQueued = false;
      if (!mounted) return;
      if (!_eligible) {
        final repaint = _hovering || _busyToken != null;
        _invalidate();
        if (repaint) setState(() {});
        return;
      }
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (!rect.isFinite || rect.isEmpty || rect == _bounds) return;
      _bounds = rect;
      final token = _token ??= 'note-file-drop-${++_nextToken}';
      _armed = this;
      NoteFileDropTarget.channel.setMessageHandler(_handleNativeMessage);
      unawaited(
        Native.tryCall('setFileDropTarget', {
          'token': token,
          'left': rect.left,
          'top': rect.top,
          'right': rect.right,
          'bottom': rect.bottom,
        }),
      );
    });
  }

  static Future<String> _handleNativeMessage(String? message) async {
    if (message == null) return '';
    final target = _armed;
    if (target == null) return '';
    try {
      final event = jsonDecode(message);
      if (event is! Map<String, dynamic>) return '';
      await target._receive(event);
    } catch (_) {
      // Invalid native messages must never modify the note or strand a drag UI.
    }
    return '';
  }

  bool _sameTarget(String token) =>
      identical(_armed, this) && token == _token && _eligible;

  Future<void> _receive(Map<String, dynamic> event) async {
    final token = event['token'];
    if (token is! String || !_sameTarget(token)) return;
    if (event['event'] == 'hover') {
      final over = event['over'] == true && _busyToken == null;
      if (over != _hovering) setState(() => _hovering = over);
      return;
    }
    if (event['event'] != 'drop' || _busyToken != null) return;
    setState(() {
      _hovering = false;
      _busyToken = token;
    });

    try {
      final attachments = <DroppedAttachment>[];
      var remaining = _batchLimit;
      final rejectedByHost = event['skipped'];
      var skipped = rejectedByHost is int && rejectedByHost > 0
          ? rejectedByHost
          : 0;
      final paths = event['paths'];
      final files = event['files'];
      if (paths is List) {
        skipped += (paths.length - _itemLimit).clamp(0, paths.length);
        for (final path in paths.take(_itemLimit)) {
          if (!_sameTarget(token)) return;
          final loaded = path is String
              ? await _readPath(path, remaining)
              : null;
          if (!_sameTarget(token)) return;
          if (loaded == null) {
            skipped++;
            continue;
          }
          attachments.add((name: loaded.name, data: loaded.data));
          remaining -= loaded.bytes;
        }
      } else if (files is List) {
        skipped += (files.length - _itemLimit).clamp(0, files.length);
        for (final file in files.take(_itemLimit)) {
          final payload = _checkNativeFile(file, remaining);
          if (payload == null) {
            skipped++;
            continue;
          }
          attachments.add((name: payload.name, data: payload.data));
          remaining -= payload.bytes;
        }
      }

      if (!_sameTarget(token)) return;
      if (attachments.isNotEmpty) widget.insert(attachments);
      if (skipped > 0 || attachments.isEmpty) {
        final message = attachments.isEmpty
            ? _text(
                'No files attached. Drop up to 10 readable files, up to 25 MB each and 40 MB in total.',
                'Файлы не прикреплены. Можно перетащить до 10 доступных файлов: до 25 МБ каждый и 40 МБ всего.',
              )
            : _text(
                'Files not attached: $skipped. Check file access and size.',
                'Не прикреплено файлов: $skipped. Проверьте доступ и размер файлов.',
              );
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted && _busyToken == token) setState(() => _busyToken = null);
    }
  }

  static bool _validName(String name) =>
      name.trim().isNotEmpty &&
      name != '.' &&
      name != '..' &&
      !name.contains(RegExp(r'[/\\\x00-\x1f]'));

  static Future<({String name, String data, int bytes})?> _readPath(
    String path,
    int remaining,
  ) async {
    try {
      final file = File(path);
      if (!file.isAbsolute ||
          await FileSystemEntity.type(path) != FileSystemEntityType.file) {
        return null;
      }
      final name = file.uri.pathSegments.last;
      if (!_validName(name)) return null;
      final limit = remaining < _fileLimit ? remaining : _fileLimit;
      if (await file.length() > limit) return null;
      final data = BytesBuilder(copy: false);
      // Bound the actual read too: the file may grow after the size check.
      await for (final chunk in file.openRead(0, limit + 1)) {
        data.add(chunk);
        if (data.length > limit) return null;
      }
      final size = data.length;
      return (name: name, data: base64Encode(data.takeBytes()), bytes: size);
    } on FileSystemException {
      return null;
    } on ArgumentError {
      return null;
    } on FormatException {
      return null;
    }
  }

  static ({String name, String data, int bytes})? _checkNativeFile(
    Object? file,
    int remaining,
  ) {
    if (file is! Map) return null;
    final name = file['name'];
    final data = file['data'];
    if (name is! String || !_validName(name) || data is! String) return null;
    final limit = remaining < _fileLimit ? remaining : _fileLimit;
    if (data.length > ((limit + 2) ~/ 3) * 4) return null;
    try {
      final size = base64Decode(data).length;
      return size <= limit ? (name: name, data: data, bytes: size) : null;
    } on FormatException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Listen to ModalRoute visibility changes even when layout is unchanged.
    final routeCurrent = ModalRoute.isCurrentOf(context) != false;
    _updateNativeBounds();
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, _) {
        _updateNativeBounds();
        return Stack(
          fit: StackFit.passthrough,
          children: [
            widget.child,
            if (routeCurrent &&
                widget.enabled &&
                (_hovering || _busyToken != null))
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('note-file-drop-feedback'),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: .07),
                      border: Border.all(color: colors.primary, width: 2),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Material(
                          color: colors.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(14),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 9,
                            ),
                            child: Text(
                              _busyToken == null
                                  ? _text(
                                      'Drop files to attach',
                                      'Отпустите, чтобы прикрепить файлы',
                                    )
                                  : _text(
                                      'Attaching files…',
                                      'Прикрепление файлов…',
                                    ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
