import 'dart:async';

import 'package:flutter/material.dart';

import '../models.dart';
import 'voice_note.dart';
import 'theme.dart';

enum VoiceCapturePhase {
  idle,
  starting,
  recording,
  locked,
  ready,
  saving,
  error,
}

/// One deliberate, foreground capture. Gesture ownership and persistence stay
/// with the caller; this controller never creates a note or saves a clip itself.
class VoiceCaptureController extends ChangeNotifier {
  VoiceCaptureController({required this.backend, required this.isAllowed});

  final VoiceAudioBackend backend;
  final bool Function() isAllowed;

  VoiceCapturePhase _phase = VoiceCapturePhase.idle;
  VoiceCapturePhase get phase => _phase;
  int _durationMs = 0;
  int get durationMs => _durationMs;
  static const int maxLevels = 8;
  final List<double> _levels = [];
  List<double> get levels => List.unmodifiable(_levels);
  bool get hasSignalLevel => _levels.isNotEmpty;

  void _sampleLevel() {
    final amplitude = backend.captureAmplitude;
    if (amplitude == null || !amplitude.isFinite) {
      _levels.clear();
      return;
    }
    _levels.add(amplitude.clamp(0, 1).toDouble());
    if (_levels.length > maxLevels) _levels.removeAt(0);
  }
  bool _locked = false;
  bool get isLocked => _locked;
  bool get active => _session != null;
  bool get canFinish =>
      _phase == VoiceCapturePhase.recording ||
      _phase == VoiceCapturePhase.locked ||
      _phase == VoiceCapturePhase.ready;
  String? _error;
  String? get error => _error;

  String? _session;
  int _generation = 0;
  Timer? _timer;
  bool _polling = false;
  bool _disposed = false;
  Future<void>? _cleanup;

  bool _allowed() => !_disposed && isAllowed();
  bool _owns(String session, int generation) =>
      !_disposed && _session == session && _generation == generation;

  void _publish(VoiceCapturePhase next, {String? error}) {
    if (_disposed) return;
    _phase = next;
    _error = error;
    notifyListeners();
  }

  Future<void> _discard(String session) async {
    try {
      await backend.cancelCapture(session);
    } catch (_) {
      // A stale token cannot affect the next session. Native closes on exit.
    }
  }

  Future<void> _end({String? error}) async {
    final session = _session;
    _session = null;
    ++_generation;
    _timer?.cancel();
    _timer = null;
    _polling = false;
    _locked = false;
    _durationMs = 0;
    _levels.clear();
    if (session != null) {
      final cleanup = _discard(session);
      _cleanup = cleanup;
      _publish(
        error == null ? VoiceCapturePhase.idle : VoiceCapturePhase.error,
        error: error,
      );
      await cleanup;
      if (identical(_cleanup, cleanup)) _cleanup = null;
    } else {
      _publish(
        error == null ? VoiceCapturePhase.idle : VoiceCapturePhase.error,
        error: error,
      );
    }
  }

  Future<bool> start({bool locked = false}) async {
    if (!_allowed() || !backend.supported || active || _cleanup != null)
      return false;
    final session = uid();
    final generation = ++_generation;
    _session = session;
    _locked = locked;
    _durationMs = 0;
    _levels.clear();
    _publish(VoiceCapturePhase.starting);
    // A listener can cancel synchronously on the starting notification.
    if (!_owns(session, generation)) return false;
    try {
      final started = await backend.startCapture(session);
      if (!_owns(session, generation)) {
        // Permission/start can complete after the pointer was released.
        // Discard the late capture by its original, unique token.
        await _discard(session);
        return false;
      }
      if (!_allowed()) {
        await _end();
        return false;
      }
      if (!started) {
        await _end(error: 'permission');
        return false;
      }
      _publish(
        _locked ? VoiceCapturePhase.locked : VoiceCapturePhase.recording,
      );
      if (!_owns(session, generation)) return false;
      _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        unawaited(_poll(session, generation));
      });
      await _poll(session, generation);
      return _owns(session, generation) && canFinish;
    } catch (_) {
      if (_owns(session, generation)) {
        await _end(error: 'start');
      } else {
        await _discard(session);
      }
      return false;
    }
  }

  void lock() {
    if (!_allowed() ||
        !active ||
        _locked ||
        (_phase != VoiceCapturePhase.starting &&
            _phase != VoiceCapturePhase.recording))
      return;
    _locked = true;
    _publish(
      _phase == VoiceCapturePhase.starting
          ? VoiceCapturePhase.starting
          : VoiceCapturePhase.locked,
    );
  }

  Future<void> _poll(String session, int generation) async {
    if (!_owns(session, generation) ||
        _polling ||
        _phase == VoiceCapturePhase.saving)
      return;
    _polling = true;
    try {
      if (!_allowed()) {
        await _end();
        return;
      }
      final status = await backend.captureStatus(session);
      if (!_owns(session, generation) || _phase == VoiceCapturePhase.saving)
        return;
      if (!_allowed()) {
        await _end();
        return;
      }
      _durationMs = status.durationMs.clamp(0, 20 * 60 * 1000);
      if (status.recording) {
        _sampleLevel();
        _publish(
          _locked ? VoiceCapturePhase.locked : VoiceCapturePhase.recording,
        );
      } else if (status.ready && _durationMs > 0) {
        _levels.clear();
        _timer?.cancel();
        // Native safety limit or interruption: retain only for explicit finish.
        _publish(VoiceCapturePhase.ready);
      } else {
        await _end(error: 'interrupted');
      }
    } catch (_) {
      if (_owns(session, generation) && _phase != VoiceCapturePhase.saving) {
        await _end(error: 'interrupted');
      }
    } finally {
      if (_owns(session, generation)) _polling = false;
    }
  }

  /// Release while permission/start is pending means cancellation, never a
  /// background/autonomous recording once consent eventually returns.
  Future<VoiceClip?> finish() async {
    final session = _session;
    if (session == null || _phase == VoiceCapturePhase.saving) return null;
    if (!_allowed() || _phase == VoiceCapturePhase.starting || !canFinish) {
      await cancel();
      return null;
    }
    final generation = _generation;
    _timer?.cancel();
    _levels.clear();
    _publish(VoiceCapturePhase.saving);
    if (!_owns(session, generation)) return null;
    try {
      final clip = await backend.finishCapture(session);
      if (!_owns(session, generation)) {
        await _discard(session);
        return null;
      }
      if (!_allowed()) {
        await _end();
        return null;
      }
      if (clip == null ||
          clip.durationMs <= 0 ||
          clip.data.isEmpty ||
          clip.data.length > 35 * 1024 * 1024) {
        await _end(error: 'empty');
        return null;
      }
      // Native finish already consumes the session. Invalidate before publishing
      // idle so a reentrant listener cannot save the same clip twice.
      _session = null;
      ++_generation;
      _polling = false;
      _locked = false;
      _durationMs = 0;
      _levels.clear();
      _publish(VoiceCapturePhase.idle);
      return _allowed() ? clip : null;
    } catch (_) {
      if (_owns(session, generation)) await _end(error: 'save');
      return null;
    }
  }

  /// Call on gesture cancel, route changes, lock and actual background/hidden
  /// lifecycle states. Cancellation invalidates in-flight finish immediately.
  Future<void> cancel() => _end();

  @override
  void dispose() {
    final session = _session;
    _disposed = true;
    _session = null;
    ++_generation;
    _timer?.cancel();
    _levels.clear();
    if (session != null) unawaited(_discard(session));
    super.dispose();
  }
}

/// Inline feedback without opening a new route (the hold pointer stays owned
/// by the caller). No filename, no audio is persisted by this surface.
class VoiceCapturePanel extends StatelessWidget {
  const VoiceCapturePanel({
    super.key,
    required this.controller,
    required this.translate,
    required this.onCancel,
    required this.onStop,
  });

  final VoiceCaptureController controller;
  final String Function(String, String) translate;
  final VoidCallback onCancel;
  final VoidCallback onStop;

  String _message(String? error) => switch (error) {
    'permission' => translate(
      'Microphone access was not granted.',
      'Доступ к микрофону не предоставлен.',
    ),
    'start' => translate(
      'Could not start recording.',
      'Не удалось начать запись.',
    ),
    'interrupted' => translate(
      'The recording was interrupted.',
      'Запись прервана.',
    ),
    'empty' => translate('No recording was saved.', 'Запись не сохранена.'),
    'save' => translate(
      'Could not save this recording.',
      'Не удалось сохранить запись.',
    ),
    _ => '',
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final phase = controller.phase;
      if (phase == VoiceCapturePhase.idle) return const SizedBox.shrink();
      final cs = Theme.of(context).colorScheme;
      final accent = FolioTheme.accentStrokeColor(Theme.of(context), cs.surfaceContainerHigh);
      final recording =
          phase == VoiceCapturePhase.recording ||
          phase == VoiceCapturePhase.locked;
      final showStop =
          phase == VoiceCapturePhase.locked || phase == VoiceCapturePhase.ready;
      final label = phase == VoiceCapturePhase.starting
          ? translate('Waiting for microphone…', 'Ожидание микрофона…')
          : phase == VoiceCapturePhase.saving
          ? translate('Saving…', 'Сохранение…')
          : phase == VoiceCapturePhase.error
          ? _message(controller.error)
          : voiceTime(controller.durationMs);
      return Material(
        key: const ValueKey('voice-capture-panel'),
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                label: recording ? translate('Microphone active', 'Микрофон включён') : null,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 150),
                  child: Icon(
                    recording ? Icons.mic : Icons.mic_none,
                    key: ValueKey(recording),
                    color: recording ? accent : cs.onSurfaceVariant,
                    size: 20,
                  ),
                ),
              ),
              if (recording && controller.hasSignalLevel) ...[
                const SizedBox(width: 3),
                VoiceSignalWave(levels: controller.levels, color: accent),
              ],
              const SizedBox(width: 6),
              Flexible(
                child: Semantics(
                  label: recording || phase == VoiceCapturePhase.ready
                      ? translate('Recording time', 'Время записи') : null,
                  child: recording || phase == VoiceCapturePhase.ready
                      ? FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(label, key: const ValueKey('voice-hold-time'),
                            style: Theme.of(context).textTheme.labelLarge),
                        )
                      : Text(label, key: const ValueKey('voice-hold-time'),
                          maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelLarge),
                ),
              ),
              if (controller.isLocked &&
                  (recording || phase == VoiceCapturePhase.starting))
                Icon(Icons.lock_rounded, size: 15, color: cs.onSurfaceVariant)
              else if (recording || phase == VoiceCapturePhase.starting)
                Tooltip(
                  message: translate(
                    'Slide up to lock',
                    'Смахните вверх, чтобы закрепить',
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.keyboard_arrow_up,
                        size: 19,
                        color: cs.onSurfaceVariant,
                      ),
                      Icon(
                        Icons.lock_open_rounded,
                        size: 15,
                        color: cs.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              IconButton(
                key: const ValueKey('voice-hold-cancel'),
                tooltip: translate('Cancel', 'Отмена'),
                onPressed: onCancel,
                icon: const Icon(Icons.close),
                iconSize: 20,
              ),
              if (showStop)
                IconButton.filled(
                  key: const ValueKey('voice-hold-stop'),
                  tooltip: translate('Stop and save', 'Стоп и сохранить'),
                  onPressed: onStop,
                  icon: const Icon(Icons.stop),
                  iconSize: 20,
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Recent measured peak levels only; absent backends show no fabricated wave.
class VoiceSignalWave extends StatelessWidget {
  const VoiceSignalWave({super.key, required this.levels, required this.color});
  final List<double> levels;
  final Color color;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      key: const ValueKey('voice-signal-wave'),
      width: 3.0 * VoiceCaptureController.maxLevels,
      height: 20,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (int i = 0; i < levels.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: .5),
              child: AnimatedContainer(
                key: ValueKey('voice-level-$i'),
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                width: 2,
                height: 3 + 15 * levels[i],
                decoration: BoxDecoration(color: color,
                    borderRadius: BorderRadius.circular(1)),
              ),
            ),
        ],
      ),
    ),
  );
}
