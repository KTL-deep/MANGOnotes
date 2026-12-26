import 'package:folio/ui/compact_settings_switch.dart';
import 'package:folio/library.dart';
import 'package:folio/ui/webdav_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Library extends Library {
  int verified = 0;
  bool fail = false;
  bool failCheck = false;
  bool strong = true;

  @override
  Future<WebDavCheckResult> testWebDavConnection(
    String endpoint,
    String user,
    String password,
  ) async {
    verified++;
    if (failCheck) throw StateError('synthetic check failed');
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
  for (final filename in ['sync.folio', 'sync-v2.folio']) {
    testWidgets(
      'fresh $filename defaults both on, saved only after successful connection',
      (tester) async {
        final lib = _Library()..webDavSyncOnStartup = false;
        addTearDown(lib.dispose);
        await tester.pumpWidget(panel(lib));
        final startup = button('webdav-sync-startup'),
            edit = button('webdav-sync-edit');
        bool checked(Finder target) =>
            tester.widget<CompactSettingsSwitch>(target).value;
        expect(checked(startup), true);
        expect(checked(edit), true);
        expect(lib.webDavSyncOnStartup, false);
        expect(lib.webDavSyncOnEdit, false);
        expect(lib.writes, 0);
        expect(lib.called, isEmpty);
        await tester.enterText(
          button('webdav-url-input'),
          'https://cloud.example/notes/$filename',
        );
        await tester.enterText(button('webdav-user-input'), 'me');
        await tester.enterText(button('webdav-password-input'), 'test');
        await tester.pumpAndSettle();
        lib.failCheck = true;
        await tap(tester, button('webdav-test-btn'));
        expect(
          tester.widget<FilledButton>(button('webdav-connect')).onPressed,
          isNull,
        );
        expect(checked(startup), true);
        expect(checked(edit), true);
        expect(lib.writes, 0);
        expect(lib.called, isEmpty);
        lib.failCheck = false;
        await tap(tester, button('webdav-test-btn'));
        expect(lib.writes, 0);
        expect(lib.called, isEmpty);
        lib.fail = true;
        await tap(tester, button('webdav-connect'));
        expect(lib.webDavUrl, isEmpty);
        expect(lib.webDavSyncOnStartup, false);
        expect(lib.webDavSyncOnEdit, false);
        expect(lib.writes, 0);
        lib.fail = false;
        await tap(tester, button('webdav-connect'));
        expect(lib.webDavUrl, endsWith(filename));
        expect(lib.webDavSyncOnStartup, true);
        expect(lib.webDavSyncOnEdit, true);
        expect(lib.writes, 1);
        expect(lib.called.length, 2);
        await tap(tester, startup);
        await tap(tester, edit);
        expect(lib.webDavSyncOnStartup, false);
        expect(lib.webDavSyncOnEdit, false);
        expect(lib.called.length, 2);
        await tap(tester, button('webdav-test-btn'));
        expect(checked(startup), false);
        expect(checked(edit), false);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(panel(lib));
        expect(checked(startup), false);
        expect(checked(edit), false);
        await tester.enterText(button('webdav-password-input'), 'new-secret');
        await tester.pumpAndSettle();
        expect(checked(startup), false);
        expect(checked(edit), false);
        await tap(tester, button('webdav-test-btn'));
        await tap(tester, button('webdav-connect'));
        expect(lib.webDavPassword, 'new-secret');
        expect(lib.webDavSyncOnStartup, false);
        expect(lib.webDavSyncOnEdit, false);
        expect(lib.called.length, 3);
      },
    );
  }

  testWidgets('an explicit opt-out on a fresh draft is not overwritten', (
    tester,
  ) async {
    final lib = _Library();
    addTearDown(lib.dispose);
    await tester.pumpWidget(panel(lib));
    await tap(tester, button('webdav-sync-startup'));
    await tap(tester, button('webdav-sync-edit'));
    await tester.enterText(
      button('webdav-url-input'),
      'https://cloud.example/notes/sync.folio',
    );
    await tester.enterText(button('webdav-user-input'), 'me');
    await tester.enterText(button('webdav-password-input'), 'test');
    await tester.pumpAndSettle();
    await tap(tester, button('webdav-test-btn'));
    expect(lib.writes, 0);
    await tap(tester, button('webdav-connect'));
    expect(lib.webDavSyncOnStartup, false);
    expect(lib.webDavSyncOnEdit, false);
    expect(lib.writes, 1);
    expect(lib.called.length, 1);
  });

  testWidgets('a changed credential keeps automatic sync choices draft-only', (
    tester,
  ) async {
    final lib = _Library()
      ..webDavUrl = 'https://cloud.example/notes/sync-v2.folio'
      ..webDavUser = 'saved'
      ..webDavPassword = 'saved-pass';
    addTearDown(lib.dispose);
    await tester.pumpWidget(panel(lib));
    final edit = button('webdav-sync-edit');
    await tester.enterText(button('webdav-password-input'), 'draft-pass');
    await tester.pumpAndSettle();
    await tap(tester, edit);
    expect(tester.widget<CompactSettingsSwitch>(edit).value, true);
    expect(lib.webDavSyncOnEdit, false);
    expect(lib.writes, 0);
    await tester.enterText(button('webdav-password-input'), 'saved-pass');
    await tester.pumpAndSettle();
    expect(tester.widget<CompactSettingsSwitch>(edit).value, false);
    expect(lib.webDavPassword, 'saved-pass');
    expect(lib.writes, 0);
    expect(lib.verified, 0);
    expect(lib.called, isEmpty);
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
