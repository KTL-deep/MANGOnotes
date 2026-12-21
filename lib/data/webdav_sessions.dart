import 'dart:async';
import 'dart:io';

import 'webdav_diagnostics.dart';

/// One idle, exclusive client for the *currently saved* Android V2 profile.
/// No redirects, security policy, WebDAV writes or retry rules are changed.
class DavSessions {
  DavSessions({this.idle = const Duration(seconds: 20), HttpClient Function()? newClient})
    : _newClient = newClient ?? HttpClient.new;
  final HttpClient Function() _newClient;
  final Duration idle;
  HttpClient? _cached;
  Timer? _timer;
  int _epoch = 0;
  bool _disposed = false;

  DavSession take({required bool eligible, required Duration timeout, bool fresh = false}) {
    final reusable = eligible && !_disposed;
    final epoch = _epoch;
    final cached = reusable && !fresh ? _cached : null;
    if (reusable && !fresh) {
      _timer?.cancel();
      _cached = null;
    }
    final client = cached ?? _newClient();
    client.connectionTimeout = timeout;
    if (reusable) client.idleTimeout = idle;
    return DavSession._(client, cached != null, (healthy) {
      if (!reusable || !healthy || _disposed || epoch != _epoch ||
          _cached != null) {
        client.close(force: true);
        return;
      }
      _cached = client;
      _timer = Timer(idle, clear);
    });
  }

  void clear() {
    _epoch++;
    _timer?.cancel();
    _timer = null;
    _cached?.close(force: true);
    _cached = null;
  }

  void dispose() {
    _disposed = true;
    clear();
  }
}

class DavSession {
  DavSession._(this.client, this.reusedClient, this._finish);
  final HttpClient client;
  /// A pooled client can still establish a new socket if the server closed it.
  final bool reusedClient;
  void Function(bool)? _finish;
  void finish({required bool healthy}) {
    _finish?.call(healthy);
    _finish = null;
  }
}

typedef DavOpenRequest = Future<HttpClientRequest> Function(
    String method, Uri uri, Duration deadline);

/// A single, bounded fresh-client retry before the caller can send headers.
class DavReadOpen {
  DavReadOpen(this._session, this.trace, {
    this.freshSession,
    this.retryStillAllowed,
    this.firstBudget = const Duration(seconds: 4),
    Future<HttpClientRequest> Function(HttpClient, String, Uri)? open,
  }) : _open = open ?? ((client, method, uri) => client.openUrl(method, uri));

  DavSession _session;
  final DavTrace? trace;
  final DavSession Function()? freshSession;
  final bool Function()? retryStillAllowed;
  final Duration firstBudget;
  final Future<HttpClientRequest> Function(HttpClient, String, Uri) _open;
  bool _retried = false;

  Future<HttpClientRequest> open(String method, Uri uri, Duration deadline) async {
    Future<HttpClientRequest> attempt(Duration limit) => measureDav(
      trace, DavStage.open, method,
      () => _open(_session.client, method, uri).timeout(limit),
    );
    final canRetry = !_retried && freshSession != null &&
        (method == 'GET' || method == 'HEAD') && deadline > firstBudget;
    if (!canRetry) return attempt(deadline);
    final watch = Stopwatch()..start();
    try {
      return await attempt(firstBudget);
    } catch (e) {
      final left = deadline - watch.elapsed;
      // Do not retry TLS/certificate rejection, HTTP failures, or writes.
      // HttpClient.openUrl only acquires the connection and builds the request.
      // No application headers or body have been assigned on this failed open.
      if ((e is! TimeoutException && e is! SocketException) ||
          left <= Duration.zero || retryStillAllowed?.call() == false) {
        rethrow;
      }
      _retried = true;
      _session.finish(healthy: false);
      _session = freshSession!();
      trace?.readOpenRetry();
      return attempt(left);
    }
  }

  void finish({required bool healthy}) => _session.finish(healthy: healthy);
}
