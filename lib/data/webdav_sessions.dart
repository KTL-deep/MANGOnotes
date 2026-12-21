import 'dart:async';
import 'dart:io';

/// One idle, exclusive client for the *currently saved* Android V2 profile.
/// No redirects, security policy, WebDAV writes or retry rules are changed.
class DavSessions {
  DavSessions({this.idle = const Duration(seconds: 20)});
  final Duration idle;
  HttpClient? _cached;
  Timer? _timer;
  int _epoch = 0;
  bool _disposed = false;

  DavSession take({required bool eligible, required Duration timeout}) {
    final reusable = eligible && !_disposed;
    final epoch = _epoch;
    final cached = reusable ? _cached : null;
    if (reusable) {
      _timer?.cancel();
      _cached = null;
    }
    final client = cached ?? HttpClient();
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
