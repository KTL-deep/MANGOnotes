import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import '../data/search_query.dart';
import '../models.dart';
import '../platform.dart';
import 'icons.dart';

typedef VoiceCaptureStatus = ({bool recording, bool ready, int durationMs});
typedef VoicePlaybackStatus = ({
  bool loaded,
  bool playing,
  int positionMs,
  int durationMs,
});
typedef VoiceClip = ({String data, int durationMs});

/// Shared, local-only audio transport. Tokens prevent stale widgets from
/// stopping another note's recording or player after navigation.
abstract class VoiceAudioBackend {
  bool get supported;
  /// Most recent real microphone level (0..1), or null when unavailable.
  double? get captureAmplitude => null;
  Future<bool> startCapture(String session);
  Future<VoiceCaptureStatus> captureStatus(String session);
  Future<VoiceClip?> finishCapture(String session);
  Future<void> cancelCapture(String session);
  Future<VoicePlaybackStatus> loadPlayback(
    String session,
    String data,
    String name,
  );
  Future<VoicePlaybackStatus> playbackStatus(String session);
  Future<VoicePlaybackStatus> setPlaying(String session, bool playing);
  Future<VoicePlaybackStatus> seek(String session, int positionMs);
  Future<void> releasePlayback(String session);
}

class NativeVoiceAudio extends VoiceAudioBackend {
  double? _captureAmplitude;
  @override
  double? get captureAmplitude => _captureAmplitude;
  @override
  bool get supported => Platform.isAndroid || Platform.isWindows;
  Future<Map<String, dynamic>> _map(
    String method,
    String session, [
    Map<String, dynamic> args = const {},
  ]) async => Map<String, dynamic>.from(
    await Native.call(method, {'session': session, ...args}) as Map,
  );
  VoicePlaybackStatus _playback(Map<String, dynamic> m) => (
    loaded: m['loaded'] == true,
    playing: m['playing'] == true,
    positionMs: (m['positionMs'] as num?)?.toInt() ?? 0,
    durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
  );
  @override
  Future<bool> startCapture(String session) async {
    _captureAmplitude = null;
    return await Native.call('voiceStartCapture', {'session': session}) == true;
  }
  @override
  Future<VoiceCaptureStatus> captureStatus(String session) async {
    _captureAmplitude = null;
    final m = await _map('voiceCaptureStatus', session);
    final recording = m['recording'] == true;
    final level = m['amplitude'];
    if (recording && level is num && level.isFinite) {
      _captureAmplitude = level.clamp(0, 1).toDouble();
    }
    return (
      recording: recording,
      ready: m['ready'] == true,
      durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<VoiceClip?> finishCapture(String session) async {
    _captureAmplitude = null;
    final result = await Native.call('voiceFinishCapture', {
      'session': session,
    });
    if (result == null) return null;
    final m = Map<String, dynamic>.from(result as Map);
    final data = m['data'] as String?;
    if (data == null || data.isEmpty || data.length > 35 * 1024 * 1024) {
      throw const FormatException('Invalid voice recording.');
    }
    return (data: data, durationMs: (m['durationMs'] as num).toInt());
  }

  @override
  Future<void> cancelCapture(String session) async {
    _captureAmplitude = null;
    await Native.tryCall('voiceCancelCapture', {'session': session});
  }
  @override
  Future<VoicePlaybackStatus> loadPlayback(
    String session,
    String data,
    String name,
  ) async => _playback(
    await _map('voiceLoadPlayback', session, {'data': data, 'name': name}),
  );
  @override
  Future<VoicePlaybackStatus> playbackStatus(String session) async =>
      _playback(await _map('voicePlaybackStatus', session));
  @override
  Future<VoicePlaybackStatus> setPlaying(String session, bool playing) async =>
      _playback(await _map('voiceSetPlaying', session, {'playing': playing}));
  @override
  Future<VoicePlaybackStatus> seek(String session, int positionMs) async =>
      _playback(await _map('voiceSeek', session, {'positionMs': positionMs}));
  @override
  Future<void> releasePlayback(String session) async =>
      await Native.tryCall('voiceReleasePlayback', {'session': session});
}

String voiceTime(int durationMs) {
  final seconds = durationMs.clamp(0, 24 * 60 * 60 * 1000) ~/ 1000;
  final hours = seconds ~/ 3600;
  final minutes = ((seconds ~/ 60) % 60).toString().padLeft(2, '0');
  final sec = (seconds % 60).toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$minutes:$sec' : '$minutes:$sec';
}

/// Explicit foreground-only recording. No speech processing, no network, no
/// background recording. Interrupted native captures may be saved by the user.
class VoiceRecorderDialog extends StatefulWidget {
  const VoiceRecorderDialog({
    super.key,
    required this.backend,
    required this.translate,
    required this.isAllowed,
  });
  final VoiceAudioBackend backend;
  final String Function(String, String) translate;
  final bool Function() isAllowed;

  @override
  State<VoiceRecorderDialog> createState() => _VoiceRecorderDialogState();
}

class _VoiceRecorderDialogState extends State<VoiceRecorderDialog> {
  final String _session = uid();
  Timer? _timer;
  bool _busy = false, _recording = false, _ready = false, _complete = false;
  String? _error;
  int _duration = 0;
  bool _polling = false;
  String t(String en, String ru) => widget.translate(en, ru);

  Future<void> _start() async {
    if (_busy || !widget.isAllowed()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final started = await widget.backend.startCapture(_session);
      if (!mounted || !widget.isAllowed()) {
        await widget.backend.cancelCapture(_session);
        if (mounted) Navigator.pop(context);
        return;
      }
      if (!started) {
        setState(
          () => _error = t(
            'Microphone access was not granted.',
            'Доступ к микрофону не предоставлен.',
          ),
        );
        return;
      }
      setState(() {
        _recording = true;
        _duration = 0;
      });
      _timer?.cancel();
      _timer = Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _poll(),
      );
      await _poll();
    } catch (_) {
      await widget.backend.cancelCapture(_session);
      if (mounted)
        setState(
          () => _error = t(
            'Could not start recording. Check microphone access.',
            'Не удалось начать запись. Проверьте доступ к микрофону.',
          ),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _poll() async {
    if (_polling || !mounted || _complete) return;
    _polling = true;
    try {
      if (!widget.isAllowed()) {
        await widget.backend.cancelCapture(_session);
        if (mounted) Navigator.pop(context);
        return;
      }
      final status = await widget.backend.captureStatus(_session);
      if (!mounted || _complete) return;
      setState(() {
        _recording = status.recording;
        _ready = status.ready;
        _duration = status.durationMs;
        if (!_recording && !_ready) {
          _error = t('The recording was interrupted.', 'Запись прервана.');
        }
      });
      if (!status.recording) _timer?.cancel();
    } catch (_) {
      if (!mounted || _complete) return;
      await widget.backend.cancelCapture(_session);
      if (!mounted || _complete) return;
      _timer?.cancel();
      setState(() {
        _recording = _ready = false;
        _error = t('The recording was interrupted.', 'Запись прервана.');
      });
    } finally {
      _polling = false;
    }
  }

  Future<void> _finish() async {
    if (_busy || !widget.isAllowed()) return;
    setState(() => _busy = true);
    _timer?.cancel();
    _complete = true;
    try {
      final clip = await widget.backend.finishCapture(_session);
      if (!mounted) return;
      if (clip == null || !widget.isAllowed()) {
        setState(() {
          _busy = _recording = _ready = false;
          _error = t('No recording was saved.', 'Запись не сохранена.');
        });
        _complete = false;
        return;
      }
      Navigator.pop(context, clip);
    } catch (_) {
      await widget.backend.cancelCapture(_session);
      if (!mounted) return;
      _complete = false;
      setState(() {
        _busy = _recording = _ready = false;
        _error = t(
          'Could not save this recording.',
          'Не удалось сохранить запись.',
        );
      });
    }
  }

  Future<void> _cancel() async {
    if (_busy) return;
    setState(() => _busy = true);
    _timer?.cancel();
    _complete = true;
    await widget.backend.cancelCapture(_session);
    if (mounted) Navigator.pop(context);
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (!_complete) unawaited(widget.backend.cancelCapture(_session));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_busy && !_recording && !_ready,
      child: AlertDialog(
        key: const ValueKey('voice-recorder-dialog'),
        semanticLabel: t('Voice note', 'Голосовая заметка'),
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        constraints: const BoxConstraints(maxWidth: 300),
        contentPadding: const EdgeInsets.all(8),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                key: const ValueKey('voice-recorder-controls'),
                children: [
                  Icon(
                    _recording ? Icons.mic : Icons.mic_none,
                    semanticLabel: _recording
                        ? t('Recording', 'Идёт запись')
                        : _ready
                        ? t('Recording stopped', 'Запись остановлена')
                        : t('Ready to record', 'Готово к записи'),
                    color: _recording ? cs.error : cs.onSurfaceVariant,
                    size: 20,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Semantics(
                      label: t('Recording time', 'Время записи'),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            voiceTime(_duration),
                            key: const ValueKey('voice-capture-time'),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('voice-cancel'),
                    tooltip: t('Cancel', 'Отмена'),
                    onPressed: _busy ? null : _cancel,
                    icon: const Icon(Icons.close),
                  ),
                  IconButton.filled(
                    key: ValueKey(
                      _recording || _ready ? 'voice-save' : 'voice-start',
                    ),
                    tooltip: _recording
                        ? t('Stop and save', 'Стоп и сохранить')
                        : _ready
                        ? t('Save', 'Сохранить')
                        : t('Record', 'Записать'),
                    onPressed: _busy
                        ? null
                        : _recording || _ready
                        ? _finish
                        : _start,
                    icon: Icon(
                      _recording
                          ? Icons.stop
                          : _ready
                          ? Icons.check
                          : Icons.mic,
                    ),
                  ),
                ],
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                  child: Text(
                    _error!,
                    key: const ValueKey('voice-error'),
                    style: TextStyle(color: cs.error),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A file attachment is never decoded or copied for playback before an
/// explicit tap. Only one native player per app window is active at a time.
class VoiceAttachmentPlayer extends StatefulWidget {
  const VoiceAttachmentPlayer({
    super.key,
    required this.backend,
    required this.name,
    required this.loadData,
    required this.translate,
    required this.isAllowed,
    required this.durationMs,
    this.globalSearch,
    this.onOpen,
    this.onSave,
    this.onTranscribe,
    this.onDelete,
  });
  final VoiceAudioBackend backend;
  final String name;
  final Future<String> Function() loadData;
  final String Function(String, String) translate;
  final bool Function() isAllowed;
  final int durationMs;
  final SearchQuery? globalSearch;
  final Future<void> Function()? onOpen, onSave, onTranscribe;
  final VoidCallback? onDelete;

  @override
  State<VoiceAttachmentPlayer> createState() => _VoiceAttachmentPlayerState();
}

class _VoiceAttachmentPlayerState extends State<VoiceAttachmentPlayer> {
  final String _session = uid();
  VoicePlaybackStatus _status = (
    loaded: false,
    playing: false,
    positionMs: 0,
    durationMs: 0,
  );
  Timer? _timer;
  bool _busy = false, _polling = false;
  String? _error;
  double? _scrub;
  String t(String en, String ru) => widget.translate(en, ru);
  int get _duration =>
      _status.durationMs > 0 ? _status.durationMs : widget.durationMs;

  Future<void> _action(Future<VoicePlaybackStatus> Function() run) async {
    if (_busy || !widget.isAllowed()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final s = await run();
      if (!mounted || !widget.isAllowed()) {
        await widget.backend.releasePlayback(_session);
        return;
      }
      setState(() => _status = s);
      _timer?.cancel();
      if (s.loaded)
        _timer = Timer.periodic(
          const Duration(milliseconds: 300),
          (_) => _poll(),
        );
    } catch (_) {
      await widget.backend.releasePlayback(_session);
      if (mounted)
        setState(() {
          _status = (
            loaded: false,
            playing: false,
            positionMs: 0,
            durationMs: 0,
          );
          _error = t(
            'Unable to play this audio.',
            'Не удалось воспроизвести запись.',
          );
        });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggle() => _action(() async {
    if (_status.loaded) {
      final fresh = await widget.backend.playbackStatus(_session);
      if (fresh.loaded)
        return widget.backend.setPlaying(_session, !fresh.playing);
    }
    final data = await widget.loadData();
    if (!mounted ||
        !widget.isAllowed() ||
        data.isEmpty ||
        data.length > 35 * 1024 * 1024) {
      throw const FormatException('Audio attachment unavailable.');
    }
    return widget.backend.loadPlayback(_session, data, widget.name);
  });

  Future<void> _poll() async {
    if (_busy || _polling || !mounted) return;
    _polling = true;
    try {
      if (!widget.isAllowed()) {
        await widget.backend.releasePlayback(_session);
        _timer?.cancel();
        return;
      }
      final status = await widget.backend.playbackStatus(_session);
      if (mounted && !_busy) setState(() => _status = status);
      if (!status.loaded) _timer?.cancel();
    } catch (_) {
      _timer?.cancel();
      if (mounted)
        setState(() {
          _status = (
            loaded: false,
            playing: false,
            positionMs: 0,
            durationMs: 0,
          );
          _error = t(
            'Unable to play this audio.',
            'Не удалось воспроизвести запись.',
          );
        });
    } finally {
      _polling = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_status.loaded || _busy)
      unawaited(widget.backend.releasePlayback(_session));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final duration = _duration.clamp(0, 24 * 60 * 60 * 1000);
    final value = (_scrub ?? _status.positionMs.toDouble()).clamp(
      0.0,
      duration.toDouble(),
    );
    final time =
        '${voiceTime(value.toInt())} / ${duration > 0 ? voiceTime(duration) : '–:––'}';
    final timeStyle = Theme.of(context).textTheme.bodySmall;
    final hasActions =
        widget.onOpen != null ||
        widget.onSave != null ||
        widget.onTranscribe != null ||
        widget.onDelete != null;
    // Keep an accessible attachment name and search-hit outline without adding
    // a lengthy timestamp or file name to the visible audio controls.
    final matched =
        widget.globalSearch?.ranges(widget.name).isNotEmpty ?? false;
    final timePainter = TextPainter(
      text: TextSpan(text: time, style: timeStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final timeWidth = timePainter.width;
    timePainter.dispose();
    final timeline = SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 3,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      ),
      child: Slider(
        key: const ValueKey('voice-seek'),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        min: 0,
        max: duration > 0 ? duration.toDouble() : 1,
        value: value,
        onChanged: duration > 0 && _status.loaded && !_busy
            ? (v) => setState(() => _scrub = v)
            : null,
        onChangeEnd: (v) {
          setState(() => _scrub = null);
          unawaited(_action(() => widget.backend.seek(_session, v.round())));
        },
      ),
    );
    final timeLabel = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        time,
        key: const ValueKey('voice-play-time'),
        style: timeStyle,
      ),
    );
    return Semantics(
      container: true,
      label: '${t('Audio attachment', 'Аудиовложение')}: ${widget.name}',
      child: Container(
        key: const ValueKey('voice-player-card'),
        decoration: BoxDecoration(
          border: Border.all(color: matched ? cs.primary : cs.outlineVariant),
          borderRadius: BorderRadius.circular(10),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LayoutBuilder(
              builder: (context, box) {
                // At 320dp / 2x, keep the full slider hit area and put only its
                // time label below it. On wider layouts the player is one row.
                final inlineTime =
                    box.maxWidth >= timeWidth + (hasActions ? 96 : 48) + 80;
                return Row(
                  children: [
                    IconButton(
                      key: const ValueKey('voice-play'),
                      onPressed: _busy ? null : _toggle,
                      tooltip: _status.playing
                          ? t('Pause', 'Пауза')
                          : t('Play', 'Воспроизвести'),
                      icon: Icon(
                        _status.playing
                            ? Icons.pause_circle_filled
                            : Icons.play_circle_fill,
                        color: cs.primary,
                        size: 26,
                      ),
                    ),
                    Expanded(
                      child: inlineTime
                          ? Row(
                              children: [
                                Expanded(child: timeline),
                                const SizedBox(width: 4),
                                timeLabel,
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                timeline,
                                Padding(
                                  padding: const EdgeInsets.only(
                                    left: 6,
                                    bottom: 4,
                                  ),
                                  child: timeLabel,
                                ),
                              ],
                            ),
                    ),
                    if (hasActions)
                      PopupMenuButton<String>(
                        key: const ValueKey('voice-attachment-actions'),
                        icon: const Icon(AppIcons.more),
                        tooltip: t('Recording actions', 'Действия с записью'),
                        padding: EdgeInsets.zero,
                        onSelected: (action) {
                          if (!widget.isAllowed()) return;
                          switch (action) {
                            case 'open':
                              widget.onOpen?.call();
                              break;
                            case 'save':
                              widget.onSave?.call();
                              break;
                            case 'transcribe':
                              widget.onTranscribe?.call();
                              break;
                            case 'delete':
                              widget.onDelete?.call();
                              break;
                          }
                        },
                        itemBuilder: (_) => [
                          if (widget.onOpen != null)
                            PopupMenuItem(
                              value: 'open',
                              child: Text(t('Open file', 'Открыть файл')),
                            ),
                          if (widget.onSave != null)
                            PopupMenuItem(
                              value: 'save',
                              child: Text(
                                t('Save to Downloads', 'Скачать в Загрузки'),
                              ),
                            ),
                          if (widget.onTranscribe != null)
                            PopupMenuItem(
                              value: 'transcribe',
                              child: Text(t('Transcribe', 'Расшифровать')),
                            ),
                          if (widget.onDelete != null)
                            PopupMenuItem(
                              value: 'delete',
                              child: Text(t('Delete', 'Удалить')),
                            ),
                        ],
                      ),
                  ],
                );
              },
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: Text(_error!, style: TextStyle(color: cs.error)),
              ),
          ],
        ),
      ),
    );
  }
}
