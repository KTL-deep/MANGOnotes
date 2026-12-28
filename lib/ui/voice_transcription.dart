// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'package:flutter/material.dart';
import '../data/tinyasr_engine.dart';
import '../models.dart';

typedef TranscriptionRunner = Future<String> Function({
  required String Function() locale,
  required Future<String> Function() loadData,
  required bool Function() allowed,
  required void Function(String, double?) progress,
  required Future<bool> Function() confirmDownload,
});

class VoiceTranscriptionDialog extends StatefulWidget {
  final Future<String> Function() loadData;
  final bool Function() isAllowed;
  final String Function(String, String) translate;
  // Injection for deterministic UI tests. Production uses TinyAsrRequest.
  final TranscriptionRunner? runner;
  final VoidCallback? cancelRunner;
  final bool automatic;
  const VoiceTranscriptionDialog({super.key, required this.loadData,
    required this.isAllowed, required this.translate,
    this.runner, this.cancelRunner, this.automatic = false});
  @override
  State<VoiceTranscriptionDialog> createState() => _VoiceTranscriptionDialogState();
}

class _VoiceTranscriptionDialogState extends State<VoiceTranscriptionDialog>
    with WidgetsBindingObserver {
  TinyAsrRequest? _request;
  final controller = TextEditingController();
  Timer? _guard;
  BuildContext? _confirmationContext;
  String language = 'ru';
  bool _initial = true, _running = false, _ready = false, _cancelled = false;
  String? _error, _stage;
  double? _progress;
  ModalRoute<String>? _autoRoute;
  bool _modelUnavailable = false, _closing = false;

  bool get _foreground {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }
  bool get _autoAllowed => !_closing && !_cancelled && _foreground &&
      _autoRoute?.isCurrent == true && widget.isAllowed();
  bool get _allowed => widget.automatic ? _autoAllowed : widget.isAllowed();

  void _closeAutomatic([String? result]) {
    if (!mounted || _closing) return;
    _closing = true;
    final route = _autoRoute;
    if (route == null || !route.isActive) return;
    final navigator = route.navigator;
    if (navigator == null) return;
    if (route.isCurrent) {
      navigator.pop(result);
    } else {
      // Never pop an unrelated route that covered the recording dialog.
      navigator.removeRoute(route, result);
    }
  }
  String t(String en, String ru) => widget.translate(en, ru);

  @override
  void initState() {
    super.initState();
    if (widget.automatic) WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.automatic && state != AppLifecycleState.resumed) {
      _abortAutomatic();
    }
  }

  void _abortAutomatic() {
    if (!mounted || _closing) return;
    if (!_cancelled) {
      setState(_cancelWork);
    }
    if (!_running) _closeAutomatic();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initial) {
      final code = Localizations.localeOf(context).languageCode;
      language = tinyAsrLanguages.contains(code) ? code : 'en';
      _initial = false;
      if (widget.automatic) {
        _autoRoute = ModalRoute.of<String>(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_autoAllowed) {
            unawaited(_start());
          } else {
            _abortAutomatic();
          }
        });
      }
      _guard = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (!mounted) return;
        if (widget.automatic) {
          if (!_autoAllowed) _abortAutomatic();
          return;
        }
        if (widget.isAllowed()) return;
        controller.clear();
        final confirmation = _confirmationContext;
        _confirmationContext = null;
        if (confirmation != null && confirmation.mounted) {
          Navigator.of(confirmation).pop(false);
        }
        if (_running) {
          _cancelWork();
        } else if (!_cancelled) {
          _cancelled = true;
          Navigator.pop(context);
        }
      });
    }
  }

  Future<bool> _confirmDownload() async {
    if (widget.automatic) {
      _modelUnavailable = true;
      return false; // Automatic recognition is strictly offline.
    }
    if (!mounted || _cancelled || !widget.isAllowed()) return false;
    return await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        _confirmationContext = context;
        return AlertDialog(
        title: Text(t('Download recognition model?', 'Загрузить модель распознавания?')),
        content: Text(t('About 35 MB from the official model repository. Voice recordings and text stay on this device. Internet is not needed after installation.',
          'Около 35 МБ из официального репозитория модели. Записи и текст остаются на устройстве. После установки интернет не нужен.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t('Cancel', 'Отмена'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(t('Download', 'Загрузить'))),
        ],
      );
      },
    ).whenComplete(() => _confirmationContext = null) ?? false;
  }

  void _cancelWork() {
    _cancelled = true;
    if (widget.cancelRunner != null) {
      widget.cancelRunner!();
    } else {
      _request?.cancel();
    }
  }

  Future<void> _start() async {
    if (_running || !_allowed || _cancelled) return;
    setState(() { _running = true; _ready = false; _error = null; _stage = 'prepare'; _progress = null; });
    final request = TinyAsrRequest(uid());
    _request = request;
    try {
      final text = await (widget.runner ?? request.run)(
        locale: () => language,
        loadData: widget.loadData,
        allowed: () => mounted && !_cancelled && _allowed,
        progress: (stage, progress) {
          if (mounted && !_cancelled && _allowed) setState(() { _stage = stage; _progress = progress; });
        },
        confirmDownload: _confirmDownload,
      );
      if (!mounted) return;
      if (_cancelled || !_allowed) return;
      if (widget.automatic) {
        if (_modelUnavailable) {
          setState(() => _error = _missingModelMessage());
        } else if (text.trim().isNotEmpty) {
          _closeAutomatic(text.trim());
        } else {
          setState(() => _error = t('Audio saved. No speech recognized.',
            'Аудио сохранено. Речь не распознана.'));
        }
        return;
      }
      controller.text = text;
      setState(() {
        _ready = true;
        if (text.isEmpty) _error = t('No speech recognized.', 'Речь не распознана.');
      });
    } catch (_) {
      if (widget.automatic) {
        if (mounted && !_cancelled && _allowed) setState(() {
          _error = _modelUnavailable ? _missingModelMessage() : t(
            'Audio saved. Could not recognize speech. Try again from the audio menu.',
            'Аудио сохранено. Не удалось распознать речь. Повторите из меню аудио.');
        });
      } else if (mounted && !_cancelled) setState(() {
        _error = t('Unable to transcribe. Check the recording and model installation.',
          'Не удалось расшифровать. Проверьте запись и установку модели.');
      });
    } finally {
      _request = null;
      if (mounted) {
        setState(() => _running = false);
        if (widget.automatic) {
          if (!_closing && (_cancelled || !_allowed)) _closeAutomatic();
        } else if (_cancelled || !widget.isAllowed()) {
          Navigator.pop(context);
        }
      }
    }
  }

  String _missingModelMessage() => t(
    'Audio saved. Install the offline recognition model from the audio menu.',
    'Аудио сохранено. Установите офлайн-модель через меню аудио.');

  String _status() => switch (_stage) {
    'download' => t('Downloading and verifying…', 'Загрузка и проверка модели…'),
    'decode' => t('Preparing audio…', 'Подготовка аудио…'),
    'recognize' => t('Recognizing speech…', 'Распознавание речи…'),
    _ => t('Preparing…', 'Подготовка…'),
  };

  @override
  void dispose() {
    if (widget.automatic) WidgetsBinding.instance.removeObserver(this);
    _guard?.cancel();
    if (_running) _cancelWork();
    controller.dispose();
    super.dispose();
  }

  Widget _automaticDialog() => PopScope(
    canPop: !_running,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _running) _abortAutomatic();
    },
    child: AlertDialog(
      key: const ValueKey('asr-automatic'),
      semanticLabel: t('Recognizing speech', 'Распознавание речи'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      constraints: const BoxConstraints(maxWidth: 320),
      content: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_error ?? (_cancelled ? t('Cancelling…', 'Отмена…') :
            t('Recognizing…', 'Распознавание…'))),
          if (_error == null) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(key: const ValueKey('asr-progress'),
              value: _cancelled ? null : _progress),
          ],
        ],
      )),
      actions: [TextButton(
        key: const ValueKey('asr-cancel'),
        onPressed: _cancelled ? null : _abortAutomatic,
        child: Text(_error == null ? t('Cancel', 'Отмена') : t('Close', 'Закрыть')),
      )],
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.automatic) return _automaticDialog();
    return PopScope(
      canPop: !_running,
      child: AlertDialog(
        title: Text(t('Transcribe recording', 'Расшифровать запись')),
        content: SizedBox(
          width: 400,
          child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!_ready) Text(t('Local recognition · TinyASR',
                'Локальное распознавание · TinyASR'), style: Theme.of(context).textTheme.bodySmall),
              if (!_ready) DropdownButton<String>(
                key: const ValueKey('asr-language'),
                value: language, isExpanded: true,
                items: const [
                  DropdownMenuItem(value: 'ru', child: Text('Русский')),
                  DropdownMenuItem(value: 'en', child: Text('English')),
                  DropdownMenuItem(value: 'uk', child: Text('Українська')),
                ],
                onChanged: _running ? null : (value) => setState(() => language = value!),
              ),
              if (_running) ...[
                const SizedBox(height: 8),
                Text(_cancelled ? t('Cancelling…', 'Отмена…') : _status()),
                const SizedBox(height: 8),
                LinearProgressIndicator(key: const ValueKey('asr-progress'), value: _cancelled ? null : _progress),
              ],
              if (_ready) TextField(
                key: const ValueKey('asr-preview'),
                controller: controller, minLines: 3, maxLines: 10,
                decoration: InputDecoration(labelText: t('Edit before inserting', 'Исправьте перед вставкой')),
                onChanged: (_) => setState(() {}),
              ),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            ],
          )),
        ),
        actions: [
          TextButton(
            key: const ValueKey('asr-cancel'),
            onPressed: _cancelled ? null : () {
              if (_running) {
                setState(_cancelWork);
              } else {
                Navigator.pop(context);
              }
            },
            child: Text(t('Cancel', 'Отмена')),
          ),
          if (!_ready) FilledButton(
            key: const ValueKey('asr-start'),
            onPressed: _running ? null : _start,
            child: Text(t('Recognize', 'Распознать')),
          ),
          if (_ready) FilledButton(
            key: const ValueKey('asr-insert'),
            onPressed: controller.text.trim().isEmpty || !widget.isAllowed() ? null :
                () => Navigator.pop(context, controller.text.trim()),
            child: Text(t('Insert text', 'Вставить текст')),
          ),
        ],
      ),
    );
  }
}
