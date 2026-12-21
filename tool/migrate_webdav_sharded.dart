import 'dart:convert';
import 'dart:io';
import 'package:folio/data/webdav_incremental.dart';
import 'package:folio/data/webdav_sharded_migration.dart';

/// Offline preview by default. Upload only an explicitly chosen empty sharded
/// destination. Credentials read securely from a local terminal and never
/// printed or passed as CLI args.
Future<void> main(List<String> args) async {
  if (args.length != 1 && (args.length != 3 || args[1] != '--upload')) {
    stderr.writeln('Usage: dart run tool/migrate_webdav_sharded.dart notes-backup.folio [--upload https://server/.../MANGOnotes-sharded/stamp.json]');
    exitCode = 64;
    return;
  }
  ShardedDavSeed seed;
  try {
    seed = ShardedDavSeed.parse(await File(args[0]).readAsString());
  } catch (_) {
    stderr.writeln('Archive could not be opened or validated. No network request was made.');
    exitCode = 65;
    return;
  }
  stdout.writeln(jsonEncode(seed.counts));
  if (args.length == 1) return;
  final uri = Uri.tryParse(args[2]);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
      uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment ||
      !IncrementalWebDav.isShardedMarker(uri) || !stdin.hasTerminal) {
    stderr.writeln('Use an exact HTTPS sharded marker, no embedded credentials, and a local terminal.');
    exitCode = 64;
    return;
  }
  stdout.write('Type INITIALIZE to confirm this empty destination: ');
  if (stdin.readLineSync() != 'INITIALIZE') return;
  stdout.write('WebDAV username: ');
  final user = stdin.readLineSync() ?? '';
  stdout.write('App password: ');
  final wasEcho = stdin.echoMode;
  String password;
  try {
    stdin.echoMode = false;
    password = stdin.readLineSync() ?? '';
  } finally {
    stdin.echoMode = wasEcho;
    stdout.writeln();
  }
  if (user.isEmpty || password.isEmpty) {
    stderr.writeln('Credentials are required.');
    exitCode = 64;
    return;
  }
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    final auth = 'Basic ${base64Encode(utf8.encode('$user:$password'))}';
    await seed.uploadAndVerify(DavTransport(client, auth, uri));
    stdout.writeln('Published and read back successfully; checksums verified.');
  } catch (_) {
    stderr.writeln('Initial upload or readback could not be confirmed. Do not retry by deleting the marker. Verify the destination first; the source archive was not changed.');
    exitCode = 74;
  } finally {
    client.close(force: true);
  }
}
