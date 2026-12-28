// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import '../platform.dart';
import 'tinyasr_model.dart';

const tinyAsrLanguages = ['ru', 'en', 'uk'];
const _maxSamples = 16000 * 60 * 20;

class TinyAsrWorker {
  static Future<String> recognize({
    required String library,
    required String modelDirectory,
    required String wav,
    required String language,
    required void Function(double) progress,
    required bool Function() cancelled,
  }) async {
    if (!tinyAsrLanguages.contains(language)) throw ArgumentError('Unsupported language.');
    final results = ReceivePort();
    final errors = ReceivePort();
    final exits = ReceivePort();
    final completer = Completer<String>();
    SendPort? cancellation;
    final timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (cancelled()) cancellation?.send(true);
    });
    final messages = results.listen((dynamic message) {
      if (message is SendPort) {
        cancellation = message;
        if (cancelled()) cancellation!.send(true);
      } else if (message is double) {
        progress(message);
      } else if (message is String && !completer.isCompleted) {
        if (cancelled()) {
          completer.completeError(StateError('Cancelled'));
        } else {
          completer.complete(message);
        }
      } else if (message == false && !completer.isCompleted) {
        completer.completeError(StateError('Transcription failed.'));
      }
    });
    final errorSubscription = errors.listen((_) {
      if (!completer.isCompleted) completer.completeError(StateError('Transcription unavailable.'));
    });
    final exitSubscription = exits.listen((_) {
      // The worker has already sent its terminal result; leave time for
      // distinct isolate ports to be delivered in either order.
      Timer(const Duration(milliseconds: 150), () {
        if (!completer.isCompleted) completer.completeError(StateError('Transcription interrupted.'));
      });
    });
    try {
      await Isolate.spawn(_recognize, (results.sendPort, library, modelDirectory, wav, language),
          onError: errors.sendPort, onExit: exits.sendPort, errorsAreFatal: true);
      return await completer.future;
    } finally {
      timer.cancel();
      await messages.cancel();
      await errorSubscription.cancel();
      await exitSubscription.cancel();
      results.close();
      errors.close();
      exits.close();
    }
  }

  static Future<void> _recognize((SendPort, String, String, String, String) a) async {
    final (reply, library, modelDirectory, wav, language) = a;
    final stop = ReceivePort();
    bool cancelled = false;
    final sub = stop.listen((_) => cancelled = true);
    reply.send(stop.sendPort);
    Pointer<Void> model = nullptr, session = nullptr;
    Pointer<Utf8>? modelPath, vadPath, lang;
    final err = calloc<Uint8>(512);
    final pcm = calloc<Float>(16000);
    RandomAccessFile? file;
    DynamicLibrary? lib;
    String? result;
    try {
      lib = DynamicLibrary.open(library);
      final version = lib.lookupFunction<Uint32 Function(), int Function()>('tinyasr_version');
      if (version() != 10) throw StateError('Unsupported ASR engine version.');
      final load = lib.lookupFunction<Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, Size),
          Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, int)>('tinyasr_load_file');
      final threads = lib.lookupFunction<Void Function(Pointer<Void>, Uint32), void Function(Pointer<Void>, int)>('tinyasr_set_threads');
      final create = lib.lookupFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>, Uint32, Pointer<Uint8>, Size),
          Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>, int, Pointer<Uint8>, int)>('tinyasr_file_new');
      final push = lib.lookupFunction<Void Function(Pointer<Void>, Pointer<Float>, Size),
          void Function(Pointer<Void>, Pointer<Float>, int)>('tinyasr_file_push');
      final next = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>), Pointer<Utf8> Function(Pointer<Void>)>('tinyasr_file_next');
      final finish = lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('tinyasr_file_finish');
      modelPath = '$modelDirectory${Platform.pathSeparator}en-ru-uk.tzf'.toNativeUtf8();
      vadPath = '$modelDirectory${Platform.pathSeparator}silero_vad.onnx'.toNativeUtf8();
      model = load(modelPath, vadPath, err, 512);
      if (model == nullptr) throw StateError('Unable to load ASR model.');
      threads(model, Platform.numberOfProcessors.clamp(1, 4).toInt());
      lang = language.toNativeUtf8();
      session = create(model, lang, 4, err, 512);
      if (session == nullptr) throw StateError('Unable to initialize ASR.');
      file = File(wav).openSync();
      final wave = _waveData(file);
      final buf = pcm.asTypedList(16000);
      final text = StringBuffer();
      void drain() {
        while (true) {
          final p = next(session);
          if (p == nullptr) return;
          final value = jsonDecode(p.toDartString()) as List<dynamic>;
          for (final item in value) {
            final word = item as Map<String, dynamic>;
            final part = word['text'] as String;
            if (text.isNotEmpty && word['join'] != true) text.write(' ');
            text.write(part);
            if (text.length > 200000) throw const FormatException('Transcription exceeds bounds.');
          }
        }
      }
      file.setPositionSync(wave.$1);
      int consumed = 0;
      while (consumed < wave.$2) {
        await Future<void>.delayed(Duration.zero);
        if (cancelled) throw StateError('Cancelled');
        final count = (wave.$2 - consumed).clamp(0, 16000).toInt();
        final bytes = file.readSync(count * 2);
        if (bytes.length != count * 2) throw const FormatException('Truncated WAV.');
        final data = ByteData.sublistView(bytes);
        for (int i = 0; i < count; ++i) {
          buf[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
        }
        push(session, pcm, count);
        drain();
        consumed += count;
        reply.send((consumed / wave.$2 * .98).toDouble());
      }
      if (cancelled) throw StateError('Cancelled');
      finish(session);
      drain();
      await Future<void>.delayed(Duration.zero);
      if (cancelled) throw StateError('Cancelled');
      reply.send(1.0);
      result = text.toString().trim();
    } catch (_) {
      result = null;
    } finally {
      if (session != nullptr) {
        lib!.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('tinyasr_file_free')(session);
      }
      if (model != nullptr) {
        lib!.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('tinyasr_free')(model);
      }
      if (modelPath != null) malloc.free(modelPath);
      if (vadPath != null) malloc.free(vadPath);
      if (lang != null) malloc.free(lang);
      calloc.free(pcm);
      calloc.free(err);
      file?.closeSync();
      await sub.cancel();
      stop.close();
    }
    // Only signal completion after the native handles and WAV are closed.
    reply.send(result ?? false);
  }

  /// Parse RIFF safely; require the explicitly requested 16-kHz mono PCM
  /// signed 16-bit decoder output. Unknown chunks are skipped, not loaded.
  static (int, int) _waveData(RandomAccessFile f) {
    final length = f.lengthSync();
    if (length <= 44 || length > _maxSamples * 2 + 65536) {
      throw const FormatException('Invalid WAV size.');
    }
    final header = f.readSync(12);
    if (header.length != 12 || ascii.decode(header.sublist(0, 4)) != 'RIFF' ||
        ascii.decode(header.sublist(8, 12)) != 'WAVE') {
      throw const FormatException('Invalid WAV header.');
    }
    bool fmt = false;
    int? dataOffset, dataSize;
    while (f.positionSync() + 8 <= length) {
      final chunk = f.readSync(8);
      final id = ascii.decode(chunk.sublist(0, 4), allowInvalid: true);
      final n = ByteData.sublistView(chunk).getUint32(4, Endian.little);
      final offset = f.positionSync(), end = offset + n;
      if (end > length) throw const FormatException('Invalid chunk length.');
      if (id == 'fmt ') {
        if (n < 16 || n > 1024) throw const FormatException('Invalid format.');
        final bytes = f.readSync(n);
        final d = ByteData.sublistView(bytes);
        final code = d.getUint16(0, Endian.little);
        final pcm = code == 1 || (code == 0xfffe && n >= 40 &&
            d.getUint16(18, Endian.little) == 16 &&
            d.getUint32(24, Endian.little) == 1 &&
            d.getUint32(28, Endian.little) == 0x00100000 &&
            d.getUint32(32, Endian.little) == 0xaa000080 &&
            d.getUint32(36, Endian.little) == 0x719b3800);
        fmt = pcm && d.getUint16(2, Endian.little) == 1 &&
            d.getUint32(4, Endian.little) == 16000 &&
            d.getUint16(12, Endian.little) == 2 &&
            d.getUint16(14, Endian.little) == 16;
      } else if (id == 'data') {
        dataOffset = offset; dataSize = n;
      }
      f.setPositionSync(end + (n.isOdd ? 1 : 0));
      if (fmt && dataOffset != null) break;
    }
    if (!fmt || dataOffset == null || dataSize == null || dataSize <= 0 ||
        dataSize.isOdd || dataSize ~/ 2 > _maxSamples) {
      throw const FormatException('Decoder did not return valid mono PCM.');
    }
    return (dataOffset, dataSize ~/ 2);
  }
}

/// One explicit request. No audio or transcript is sent over HTTP; the
/// platform bridge receives the existing local attachment and a session.
class TinyAsrRequest {
  final String session;
  TinyAsrModels? models;
  bool cancelled = false;
  TinyAsrRequest(this.session);
  void cancel() {
    cancelled = true;
    models?.cancel();
    unawaited(Native.tryCall('asrCancel', {'session': session}));
  }
  Future<String> run({
    required String Function() locale,
    required Future<String> Function() loadData,
    required bool Function() allowed,
    required void Function(String, double?) progress,
    required Future<bool> Function() confirmDownload,
  }) async {
    void check() {
      if (cancelled || !allowed()) throw StateError('Cancelled');
    }
    check();
    final library = await Native.call('asrLibraryPath') as String?;
    if (library == null || library.isEmpty) throw StateError('ASR unavailable.');
    final model = TinyAsrModels(await Native.directory());
    models = model;
    check();
    if (!await model.ready()) {
      if (!await confirmDownload()) { cancel(); throw StateError('Cancelled'); }
      check();
      await model.install((p) => progress('download', p));
    }
    check();
    progress('decode', null);
    final data = await loadData();
    check();
    if (data.isEmpty || data.length > 35 * 1024 * 1024) throw const FormatException('Audio unavailable.');
    try {
      final decoded = await Native.call('asrDecode', {'session': session, 'data': data}) as Map;
      check();
      final path = decoded['path'] as String;
      progress('recognize', 0);
      return await TinyAsrWorker.recognize(
        library: library, modelDirectory: model.directory.path,
        wav: path, language: locale(), progress: (p) => progress('recognize', p),
        cancelled: () => cancelled || !allowed(),
      );
    } finally {
      await Native.tryCall('asrRelease', {'session': session});
    }
  }
}
