import 'dart:async';
import 'dart:io';

enum DavMode { legacy, v2 }

enum DavFlow { check, sync, probe }

enum DavProbeFlag { proxySkipped, noAddress }

enum DavStage { open, headers, body, localSave, localApply, dns, tcp4, tcp6, tls4, tls6 }

/// Opt-in, in-memory timings. Never store URI, credentials, exception text,
/// response data or request headers.
class WebDavDiagnostics {
  static const buildLabel = 'Android WebDAV R3';
  static const _limit = 80;
  static const _methods = {'HEAD', 'GET', 'PUT', 'MKCOL', 'OPTIONS'};

  bool _enabled = false;
  int _epoch = 0;
  int _nextRun = 0;
  final List<String> _entries = [];

  bool get enabled => _enabled;
  String get report => _entries.join('\n');
  String get labeledReport => '$buildLabel\n$report';

  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    _epoch++;
    _entries.clear();
  }

  DavTrace? start(DavFlow flow, DavMode mode) =>
      !_enabled ? null : DavTrace._(this, _epoch, ++_nextRun, flow, mode);

  void _append(int epoch, String line) {
    if (!_enabled || epoch != _epoch) return;
    if (_entries.length == _limit) _entries.removeAt(0);
    _entries.add(line);
  }
}

class DavTrace {
  DavTrace._(this._owner, this._epoch, this._id, this._flow, this._mode);
  final WebDavDiagnostics _owner;
  final int _epoch, _id;
  final DavFlow _flow;
  final DavMode _mode;

  void probeFlag(DavProbeFlag flag) =>
      _owner._append(_epoch, '$_id ${_flow.name} ${_mode.name} ${flag.name}');

  void retryAvailability(bool available) => _owner._append(
    _epoch, '$_id ${_flow.name} ${_mode.name} ${available ? "readRetryReady" : "readRetryOff"}',
  );

  void nativeHttps(String outcome, int elapsed, int? status) {
    final safeOutcome = switch (outcome) {
      'ok' when status != null && status >= 100 && status <= 599 => 'HTTP $status',
      'timeout' || 'tls' || 'socket' || 'busy' => outcome,
      _ => 'unavailable',
    };
    _owner._append(_epoch,
      '$_id ${_flow.name} ${_mode.name} - nativeHttps ${elapsed.clamp(0, 120000)}ms $safeOutcome');
  }

  void readOpenRetry() =>
      _owner._append(_epoch, '$_id ${_flow.name} ${_mode.name} freshClientRetry');

  void clientKind(bool reusedClient) =>
      _owner._append(_epoch, '$_id ${_flow.name} ${_mode.name} ${reusedClient ? "pooledClient" : "freshClient"}');

  void _record(DavStage stage, String? method, int elapsed, String result) {
    final safeMethod = WebDavDiagnostics._methods.contains(method)
        ? method
        : '-';
    _owner._append(
      _epoch,
      '$_id ${_flow.name} ${_mode.name} $safeMethod ${stage.name} ${elapsed}ms $result',
    );
  }

  Future<T> measure<T>(
    DavStage stage,
    String? method,
    Future<T> Function() work, {
    int Function(T)? status,
  }) async {
    final watch = Stopwatch()..start();
    try {
      final result = await work();
      final code = status?.call(result);
      _record(
        stage,
        method,
        watch.elapsedMilliseconds,
        code == null ? 'ok' : 'HTTP $code',
      );
      return result;
    } catch (e) {
      final kind = switch (e) {
        TimeoutException() => 'timeout',
        HandshakeException() => 'tls',
        SocketException() => 'socket',
        HttpException() => 'http',
        FormatException() => 'format',
        _ => 'other',
      };
      _record(stage, method, watch.elapsedMilliseconds, kind);
      rethrow;
    }
  }
}

Future<T> measureDav<T>(
  DavTrace? trace,
  DavStage stage,
  String? method,
  Future<T> Function() work, {
  int Function(T)? status,
}) =>
    trace == null ? work() : trace.measure(stage, method, work, status: status);
