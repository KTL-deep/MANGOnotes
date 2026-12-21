import 'dart:async';
import 'dart:io';

import 'webdav_diagnostics.dart';

/// Separate, explicitly requested cold-connection sample. Never substitutes
/// sockets for real WebDAV traffic and never sends HTTP, a path or credentials.
/// First address of each family (in resolver order), not the system's race.
Future<void> probeDavNetwork(
  Uri uri,
  DavTrace trace, {
  Duration timeout = const Duration(seconds: 5),
  String Function(Uri)? proxyFor,
  Future<List<InternetAddress>> Function(String)? lookup,
}) async {
  if (uri.scheme != 'https' || uri.host.isEmpty) return;
  if ((proxyFor ?? (u) => HttpClient.findProxyFromEnvironment(u))(uri)
          .trim().toUpperCase() != 'DIRECT') {
    trace.probeFlag(DavProbeFlag.proxySkipped);
    return;
  }
  List<InternetAddress> addresses;
  try {
    addresses = await trace.measure(DavStage.dns, null,
        () => (lookup ?? (host) => InternetAddress.lookup(host))(uri.host).timeout(timeout));
  } catch (_) {
    return;
  }
  final seen = <InternetAddressType>{};
  for (final addr in addresses) {
    if (!seen.add(addr.type)) continue;
    final isV4 = addr.type == InternetAddressType.IPv4;
    if (!isV4 && addr.type != InternetAddressType.IPv6) continue;
    RawSocket? raw;
    RawSecureSocket? secured;
    var expired = false;
    try {
      final socket = await trace.measure<RawSocket>(
        isV4 ? DavStage.tcp4 : DavStage.tcp6,
        null,
        () => RawSocket.connect(addr, uri.port, timeout: timeout),
      );
      raw = socket;
      await trace.measure(isV4 ? DavStage.tls4 : DavStage.tls6, null, () async {
        final handshake = RawSecureSocket.secure(socket, host: uri.host).then((s) {
          if (expired) unawaited(s.close());
          return s;
        });
        secured = await handshake.timeout(timeout, onTimeout: () {
          expired = true;
          unawaited(socket.close());
          throw TimeoutException('TLS');
        });
      });
    } catch (_) {
      // The stage already recorded only an allow-listed outcome.
    } finally {
      if (secured != null) await secured!.close();
      if (raw != null) await raw.close();
    }
  }
  if (seen.isEmpty) trace.probeFlag(DavProbeFlag.noAddress);
}
