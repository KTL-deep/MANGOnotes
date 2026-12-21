import 'package:folio/library.dart';
import 'package:folio/ui/webdav_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Library extends Library {
  int verified = 0;
  bool fail = false;
  bool strong = true;

  @override
  Future<WebDavCheckResult> testWebDavConnection(
    String endpoint,
    String user,
    String password,
  ) async {
    verified++;
    return WebDavCheckResult(
      ok: true,
      statusCode: 200,
      latencyMs: 1,
      fileExists: true,
      supportsEtag: strong,
      message: 'Checked $endpoint',
    );
  }

  int writes = 0;
  final List<String> called = [];

  @override
  Future<void> sync(String endpoint, String user, String password) async {
    called.add(endpoint);
    if (fail) {
      lastSyncError = 'test connection interrupted';
      throw StateError(lastSyncError);
    }
  }

  @override
  Future<void> saveWebDavConfig({
    String? url,
    String? user,
    String? password,
    bool? syncOnStartup,
    bool? syncOnEdit,
  }) async {
    writes++;
    webDavUrl = url ?? webDavUrl;
    webDavUser = user ?? webDavUser;
    webDavPassword = password ?? webDavPassword;
    webDavSyncOnStartup = syncOnStartup ?? webDavSyncOnStartup;
    webDavSyncOnEdit = syncOnEdit ?? webDavSyncOnEdit;
    notifyListeners();
  }
}

Finder button(String key) => find.byKey(ValueKey(key));

Future<void> tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Widget panel(Library lib) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(child: WebDavSettings(library: lib)),
  ),
);

void main() {
  testWidgets('a changed credential keeps automatic sync choices draft-only', (tester) async {
    final lib = _Library()..webDavUrl = 'https://cloud.example/notes/sync-v2.folio'
      ..webDavUser = 'saved' ..webDavPassword = 'saved-pass';
    addTearDown(lib.dispose);
    await tester.pumpWidget(panel(lib));
    final edit = button('webdav-sync-edit');
    await tester.enterText(button('webdav-password-input'), 'draft-pass');
    await tester.pumpAndSettle();
    await tap(tester, edit);
    expect(tester.widget<SwitchListTile>(edit).value, true);
    expect(lib.webDavSyncOnEdit, false);
    expect(lib.writes, 0);
    await tester.enterText(button('webdav-password-input'), 'saved-pass');
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(edit).value, false);
    expect(lib.webDavPassword, 'saved-pass');
    expect(lib.writes, 0);
    expect(lib.verified, 0);
    expect(lib.called, isEmpty);
  });

  testWidgets('separate note mode remains a read-only draft until explicit connection', (tester) async {
    const current = 'https://cloud.example/dav/MANGOnotes/sync-v2.folio';
    const separated = 'https://cloud.example/dav/MANGOnotes-sharded/stamp.json';
    final lib = _Library()
      ..webDavUrl = current
      ..webDavUser = 'saved'
      ..webDavPassword = 'saved-pass';
    addTearDown(lib.dispose);
    await tester.pumpWidget(panel(lib));
    await tap(tester, button('webdav-sharded-prepare'));
    await tap(tester, find.widgetWithText(FilledButton, 'Prepare draft'));
    expect(lib.webDavUrl, current);
    expect(lib.verified, 1);
    expect(lib.called, isEmpty);
    expect(lib.writes, 0);
    expect(find.textContaining(separated), findsWidgets);
    await tap(tester, button('webdav-connect'));
    await tap(tester, find.widgetWithText(FilledButton, 'Connect and sync').last);
    expect(lib.webDavUrl, separated);
    expect(lib.called, [separated]);
  });

  testWidgets('separate mode checks at idle and respects foreground and preferences', (tester) async {
    const marker = 'https://cloud.example/dav/MANGOnotes-sharded/stamp.json';
    final lib = _Library()..webDavUrl = marker
      ..webDavUser = 'saved' ..webDavPassword = 'saved-pass';
    try {
      lib.setShardedSyncForeground(true);
      await tester.pump(const Duration(seconds: 59));
      expect(lib.called, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(lib.called, [marker]);

      lib.syncing = true;
      await lib.syncSilent();
      expect(lib.syncPending, false); // A poll is not a pending local edit.
      lib.syncing = false;
      lib.setShardedSyncForeground(false);
      await tester.pump(const Duration(minutes: 2));
      expect(lib.called, [marker]);

      lib.webDavSyncOnStartup = false;
      lib.setShardedSyncForeground(true);
      await tester.pump(const Duration(minutes: 2));
      expect(lib.called, [marker]);
    } finally {
      lib.dispose();
    }
  });

  test('mode selection preserves normalized legacy and custom filenames', () {
    const nextcloud = 'https://cloud.example/remote.php/dav/files/me/';
    const legacy = '${nextcloud}MANGOnotes/sync.folio';
    final normalized = Library.normalizeWebDavEndpoint(nextcloud, 'me');
    expect(normalized, legacy);
    expect(Library.isIncrementalWebDavEndpoint(normalized), false);
    expect(
      Library.incrementalWebDavEndpoint(normalized),
      '${nextcloud}MANGOnotes/sync-v2.folio',
    );
    expect(
      Library.incrementalWebDavEndpoint('https://cloud.example/custom.folio'),
      isNull,
    );
  });

  testWidgets('a fresh V2 recommendation requires a read-only check', (
    tester,
  ) async {
    final lib = _Library();
    addTearDown(lib.dispose);
    await tester.pumpWidget(panel(lib));
    await tester.enterText(
      button('webdav-url-input'),
      'https://cloud.example/notes/',
    );
    await tester.enterText(button('webdav-user-input'), 'me');
    await tester.enterText(button('webdav-password-input'), 'test');
    await tester.pumpAndSettle();
    expect(button('webdav-v2-recommended'), findsNothing);
    expect(
      tester.widget<FilledButton>(button('webdav-connect')).onPressed,
      isNull,
    );
    lib.strong = false;
    await tap(tester, button('webdav-v2-prepare'));
    expect(lib.verified, 1);
    expect(lib.webDavUrl, isEmpty);
    expect(button('webdav-v2-recommended'), findsNothing);
    expect(
      tester.widget<FilledButton>(button('webdav-connect')).onPressed,
      isNull,
    );
    lib.strong = true;
    await tap(tester, button('webdav-test-btn'));
    expect(button('webdav-v2-recommended'), findsOneWidget);
    expect(lib.webDavUrl, isEmpty);
    expect(lib.writes, 0);
    await tap(tester, button('webdav-connect'));
    expect(lib.webDavUrl, 'https://cloud.example/notes/sync-v2.folio');
    expect(button('webdav-active-mode'), findsOneWidget);
    expect(lib.writes, 1);
  });

  testWidgets('migration is a draft until an explicit successful connection', (
    tester,
  ) async {
    const legacy = 'https://cloud.example/notes/sync.folio';
    final lib = _Library()
      ..webDavUrl = legacy
      ..webDavUser = 'me'
      ..webDavPassword = 'test'
      ..fail = true;
    addTearDown(lib.dispose);
    await tester.pumpWidget(panel(lib));
    await tap(tester, button('webdav-v2-prepare'));
    await tap(tester, find.text('Prepare draft'));
    expect(lib.webDavUrl, legacy);
    expect(lib.verified, 1);
    expect(button('webdav-v2-recommended'), findsNothing);
    await tap(tester, button('webdav-connect'));
    await tap(
      tester,
      find.widgetWithText(FilledButton, 'Connect and sync').last,
    );
    expect(button('webdav-setup-error'), findsOneWidget);
    expect(lib.webDavUrl, legacy);
    expect(lib.lastSyncError, isEmpty);
    expect(lib.writes, 0);
    expect(lib.called.single, endsWith('sync-v2.folio'));
    await tester.pumpWidget(const SizedBox());
    expect(lib.webDavUrl, legacy);
    await tester.pumpWidget(panel(lib));
    expect(
      tester.widget<TextField>(button('webdav-url-input')).controller?.text,
      legacy,
    );
  });
}
