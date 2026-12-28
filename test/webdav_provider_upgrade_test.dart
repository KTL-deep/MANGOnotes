import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/google_drive_api.dart';
import 'package:folio/data/google_drive_sync.dart';
import 'package:folio/data/tag_tone.dart';
import 'package:folio/data/webdav_incremental.dart' as dav;
import 'package:folio/database.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';
import 'package:folio/sync/google_drive_auth.dart';

import 'google_drive_sync_test.dart' show MemoryDrive,run;

const _url = 'https://cloud.example.test/remote.php/dav/files/fixture/MANGOnotes/sync-v2.folio';
const _user = 'fixture';
const _password = 'synthetic-app-password';
const _cipher = 'synthetic-sealed-fixture';

class _AuthStore implements DriveAuthStore {
  String? saved;
  @override
  Future<String?> read() async => saved;
  @override
  Future<void> write(String value) async { saved = value; }
  @override
  Future<void> clear() async { saved = null; }
}

class _Backend implements DriveAuthBackend {
  bool cancelChooser = false;
  int requests = 0;
  int clears = 0;
  @override
  bool get usesRefreshToken => false;
  @override
  Future<DriveAuthAvailability> availability() async =>
      const DriveAuthAvailability(DriveAuthAvailabilityReason.ready);
  @override
  Future<void> clearCachedToken(String accessToken) async { clears++; }
  @override
  Future<DriveTokens?> request({
    required bool interactive,
    required bool chooseAccount,
    String? email,
    String? refreshToken,
    String? previousAccessToken,
  }) async {
    requests++;
    if (interactive && cancelChooser) return null;
    return DriveTokens(
      accessToken:'synthetic-google-token',
      scopes:{driveFileScope},
      expiresAt:DateTime.now().add(const Duration(hours:1)),
    );
  }
}

class _TrackedDrive extends MemoryDrive {
  int calls = 0;
  bool offline = false;
  @override
  Future<String> ensureRoot({String? expectedFolderId}) async {
    calls++;
    if (offline) throw const DriveApiException(0,'Synthetic offline fixture.');
    return super.ensureRoot(expectedFolderId:expectedFolderId);
  }
  @override
  Future<List<DriveStoredFile>> listFiles(String folderId,String kind) async {
    calls++;
    return super.listFiles(folderId,kind);
  }
  @override
  Future<List<int>> readFile(DriveStoredFile file) async {
    calls++;
    return super.readFile(file);
  }
  @override
  Future<void> putImmutable(String folderId,{required String kind,
      required String hash,required List<int> bytes}) async {
    calls++;
    return super.putImmutable(folderId,kind:kind,hash:hash,bytes:bytes);
  }
}

class _UpgradeLibrary extends Library {
  final bool legacy;
  @override
  bool get googleDriveAvailable => legacy && !androidSpeechFlavor ? true : super.googleDriveAvailable;
  _UpgradeLibrary(GoogleDriveAuth auth,_TrackedDrive drive,{bool speech=false,this.legacy=true})
      :super(driveAuth:auth,driveStoreFactory:(_)=>drive,androidSpeechFlavor:speech);
  int webDavCalls = 0;
  bool offline = false;
  String? baselineKey;
  String? expectedBaseline;
  @override
  Future<void> sync(String endpoint,String user,String password) async {
    // All calls use the originally saved credentials unchanged. This test
    // intercepts the dispatch entry point; no live Nextcloud server exists.
    expect((endpoint,user,password),(_url,_user,_password));
    expect(syncProvider,'webdav');
    expect(await db.getSetting(baselineKey!),expectedBaseline);
    webDavCalls++;
    if (offline) throw StateError('Synthetic offline fixture.');
  }
}

/// Test profiles use the real SQLite FFI bridge against an attached disk
/// database. Native secret unsealing is replaced only for the synthetic
/// fixture; the existing Windows/Android upgrade checks cover the real
/// platform credential backend. The persisted database is closed and opened
/// again between app instances, not kept alive as an in-memory fake.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (bool? startup,bool? edit) in <(bool?,bool?)>[
    (null,null), (true,true), (true,false), (false,true), (false,false),
  ]) {
    final expectedStartup = startup ?? true;
    final expectedEdit = edit ?? false;
    test('v1.9.5 profile keeps Nextcloud settings and baseline across provider changes: startup=$startup/edit=$edit', () async {
      final directory = await Directory.systemTemp.createTemp('folio-webdav-upgrade-');
      final path = '${directory.path}/folio.sqlite';
      late NoteDatabase sqlite;
      bool dbOpen = false;
      _UpgradeLibrary? lib;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final storage = _AuthStore(), backend = _Backend(), drive = _TrackedDrive();
      final tagKey = TagTone.preferenceKey('#Проекты')!;
      final nextcloudKey = 'webDavV2:${dav.davDigest(utf8.encode(jsonEncode([Library.normalizeWebDavEndpoint(_url,_user),_user])))}';
      final otherKey = 'webDavV2:${dav.davDigest(utf8.encode(jsonEncode(['https://other.example.test/sync-v2.folio','other'])))}';
      final local = Note(id:'legacy-note',title:'Legacy fixture',tags:'#проекты',
        folder:'project-folder',created:1000,updated:2000,blocks:[
          {'id':'paragraph','type':'text','text':'Pre-existing Nextcloud content','marks':<dynamic>[]},
        ]);
      final locked = Note(id:'legacy-locked',locked:true,cipher:'sealed-note-fixture',
        created:1000,updated:2000);
      final tombstone = Note(id:'legacy-tombstone',purged:true,deleted:2000,
        created:1000,updated:3000,blocks:[]);
      final root = Folder(id:'notes',name:'Notes',order:-1000,updated:1000);
      final project = Folder(id:'project-folder',name:'Project',parent:'notes',order:2,updated:2000);
      final expectedRecords = <String,String>{
        local.id:jsonEncode(local.json()),
        locked.id:jsonEncode(locked.json()),
        tombstone.id:jsonEncode(tombstone.json()),
        root.id:jsonEncode(root.json()),
        project.id:jsonEncode(project.json()),
      };
      final legacyBaseline = jsonEncode({
        'n:${local.id}':driveHash(dav.portableNote(local.json())),
        'n:${tombstone.id}':driveHash(dav.portableNote(tombstone.json())),
        'f:${root.id}':driveHash(root.json()),
        'f:${project.id}':driveHash(project.json()),
      });
      final otherBaseline = jsonEncode({'n:old-other-note':'a'*64});
      final legacySettings = <String,String>{
        'webDavUrl':_url,
        'webDavUser':_user,
        'webDavPassCipher':_cipher,
        if(startup!=null)'webDavSyncOnStartup':startup.toString(),
        if(edit!=null)'webDavSyncOnEdit':edit.toString(),
        nextcloudKey:legacyBaseline,
        otherKey:otherBaseline,
        tagKey:TagTone.sage.name,
      };
      final originalProtectedSettings = {
        ...legacySettings,
        if(startup==null)'webDavSyncOnStartup':null,
        if(edit==null)'webDavSyncOnEdit':null,
      };
      final secretsUnsealed = <String>[];
      Future<void> openDisk({bool seed=false}) async {
        sqlite=NoteDatabase();
        await sqlite.open(directory.path,searchOnly:true);
        dbOpen=true;
        await sqlite.execute('ATTACH DATABASE ${NoteDatabase.quote(path)} AS disk');
        if(!seed)return;
        // Match the existing v1.9.5 schema (version 2) without a provider
        // selector or any Google-specific settings.
        await sqlite.execute('PRAGMA disk.user_version=2');
        await sqlite.execute('CREATE TABLE disk.records (id TEXT PRIMARY KEY, kind TEXT NOT NULL, payload TEXT NOT NULL)');
        await sqlite.execute('CREATE TABLE disk.settings (id TEXT PRIMARY KEY, value TEXT NOT NULL)');
        await sqlite.execute('CREATE TABLE disk.attachments (id TEXT PRIMARY KEY, note_id TEXT NOT NULL, name TEXT NOT NULL, mime TEXT NOT NULL, size_bytes INTEGER NOT NULL, rel_path TEXT NOT NULL, sha256 TEXT NOT NULL, created_at INTEGER NOT NULL)');
        await sqlite.execute('CREATE TABLE disk.recent_notes (note_id TEXT PRIMARY KEY, opened_at INTEGER NOT NULL)');
        await sqlite.execute('CREATE TABLE disk.attachment_cleanup (rel_path TEXT PRIMARY KEY)');
        await sqlite.execute('CREATE TABLE disk.schema_migrations (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL, description TEXT NOT NULL)');
        for(final e in legacySettings.entries){await sqlite.setting(e.key,e.value);}
        for(final n in [local,locked,tombstone]) {await sqlite.put(n.id,'note',n.json());}
        for(final f in [root,project]) {await sqlite.put(f.id,'folder',f.json());}
        await sqlite.execute('INSERT INTO disk.recent_notes VALUES (${NoteDatabase.quote(local.id)},4000)');
      }

      messenger.setMockDecodedMessageHandler<String>(Native.channel,(data)async {
        final op=jsonDecode(data!) as Map;
        final args=op['args'] as Map;
        final sql=args['sql'] as String?;
        Object? value=true;
        switch(op['method']){
          case 'dbQuery':
            value=await sqlite.query(sql=='PRAGMA user_version'
                ?'PRAGMA disk.user_version':sql!);
          case 'dbExec':
            await sqlite.execute(sql!.replaceFirst(
              RegExp(r'^CREATE TABLE IF NOT EXISTS '),'CREATE TABLE IF NOT EXISTS disk.'));
          case 'unprotectSecret':
            expect(args['data'],_cipher);
            secretsUnsealed.add(args['data'] as String);
            value=_password;
          case 'protect':
          case 'protectSecret':
            fail('Existing Nextcloud credentials must not be re-sealed.');
        }
        return jsonEncode({'value':value});
      });

      GoogleDriveAuth auth()=>GoogleDriveAuth(backend:backend,store:storage,
        identity:(token)async {
          expect(token,'synthetic-google-token');
          return const DriveAccount('synthetic-account','fixture@example.test');
        });
      Future<_UpgradeLibrary> openApp({bool seed=false,bool speech=false,bool legacy=true}) async {
        await openDisk(seed:seed);
        final result=_UpgradeLibrary(auth(),drive,speech:speech,legacy:legacy)
          ..baselineKey=nextcloudKey..expectedBaseline=legacyBaseline;
        lib=result;
        await result.open(directory:directory.path);
        return result;
      }
      Future<void> closeApp() async {
        if(lib!=null) {
          await lib!.flush();
          lib!.dispose();
          lib=null;
        }
        if(dbOpen){sqlite.close();dbOpen=false;}
      }
      Future<void> checkLegacy(_UpgradeLibrary app,{bool unchangedRecords=true}) async {
        expect(app.schemaVersion,2);
        expect(app.hasWebDavConfig,true);
        expect((app.webDavUrl,app.webDavUser,app.webDavPassword),(_url,_user,_password));
        expect(app.webDavSyncOnStartup,expectedStartup);
        expect(app.webDavSyncOnEdit,expectedEdit);
        expect(app.tagColorFor('#Проекты'),TagTone.sage);
        for(final e in originalProtectedSettings.entries) {
          expect(await sqlite.getSetting(e.key),e.value,reason:'legacy setting ${e.key} unchanged');
        }
        expect(app.notes.where((n)=>n.id==locked.id).single.locked,true);
        expect(app.notes.where((n)=>n.id==locked.id).single.cipher,'sealed-note-fixture');
        expect(app.notes.where((n)=>n.id==tombstone.id).single.purged,true);
        expect(app.folders.where((f)=>f.id==project.id).single.parent,'notes');
        expect(await sqlite.query('SELECT opened_at FROM disk.recent_notes WHERE note_id=${NoteDatabase.quote(local.id)}'),['4000']);
        for(final e in expectedRecords.entries) {
          if(!unchangedRecords&&e.key==local.id)continue;
          expect(await sqlite.query('SELECT payload FROM disk.records WHERE id=${NoteDatabase.quote(e.key)}'),[e.value],
            reason:'pre-existing SQLite row ${e.key} byte-for-byte unchanged');
        }
      }
      Future<void> expectWebDavOnly(_UpgradeLibrary app) async {
        final oldDav=app.webDavCalls, oldDrive=drive.calls;
        await app.syncSilent();
        expect(app.webDavCalls,oldDav+1);
        expect(drive.calls,oldDrive);
      }
      Future<void> expectOffline(_UpgradeLibrary app) async {
        final oldDav=app.webDavCalls, oldDrive=drive.calls;
        expect(app.hasActiveSyncConfig,false);
        await app.syncActiveProvider();
        await app.syncSilent();
        expect(app.webDavCalls,oldDav);
        expect(drive.calls,oldDrive);
      }

      try {
        var app=await openApp(seed:true);
        expect(await sqlite.getSetting('syncProvider'),isNull);
        expect(app.syncProvider,'webdav');
        expect(app.activeSyncOnStartup,expectedStartup);
        expect(app.activeSyncOnEdit,expectedEdit);
        await checkLegacy(app);
        await expectWebDavOnly(app);

        // Cancel both the account chooser and the account confirmation:
        // no OAuth persistence, no cloud folder creation, no config writes.
        backend.cancelChooser=true;
        await app.connectGoogleDrive(confirmAccount:(_) async => throw StateError('Unexpected confirmation.'));
        backend.cancelChooser=false;
        await app.connectGoogleDrive(confirmAccount:(_)async=>false);
        expect(storage.saved,isNull);
        expect(drive.calls,0);
        expect(app.syncProvider,'webdav');
        expect(await sqlite.getSetting('syncProvider'),isNull);
        await checkLegacy(app);

        // One explicit provider only. Google initial exchange is synthetic;
        // Nextcloud credentials, automation preferences, histories stay put.
        final beforeDav=app.webDavCalls;
        await app.connectGoogleDrive(confirmAccount:(a)async=>a.id=='synthetic-account');
        expect(app.syncProvider,'googleDrive');
        expect(app.hasGoogleDriveConfig,true);
        expect(app.hasActiveSyncConfig,true);
        expect(app.webDavCalls,beforeDav);
        expect(drive.writes,greaterThan(0));
        await checkLegacy(app);
        await app.saveGoogleDrivePreferences(syncOnStartup:false,syncOnEdit:false);
        expect(app.activeSyncOnStartup,false);
        expect(app.activeSyncOnEdit,false);
        drive.offline=true;
        final beforeGoogleOffline=drive.calls;
        await app.syncSilent();
        expect(drive.calls,greaterThan(beforeGoogleOffline));
        expect(app.webDavCalls,beforeDav,reason:'offline Drive must not fall back to Nextcloud');
        drive.offline=false;

        await closeApp();
        app=await openApp();
        expect(app.syncProvider,'googleDrive');
        expect(app.activeSyncOnStartup,false);
        expect(app.activeSyncOnEdit,false);
        await checkLegacy(app);

        // Voice flavor is a separate build, without Google auth. Installing
        // it over a Drive-active profile must pause, never migrate to WebDAV,
        // and must retain BOTH providers' credentials/causal baselines verbatim.
        final driveSettings = <String,String?>{
          for (final k in [
            'googleDriveAccountId','googleDriveAccountEmail','googleDriveFolderId',
            'googleDriveHasHistory','googleDriveSyncOnStartup','googleDriveSyncOnEdit',
          ]) k: await sqlite.getSetting(k),
          for (final row in await sqlite.query("SELECT id FROM settings WHERE id GLOB 'driveV1:*' OR id GLOB 'driveRoot:*' OR id GLOB 'drivePendingRoot:*'"))
            row: await sqlite.getSetting(row),
        };
        expect(driveSettings.keys.any((k)=>k.startsWith('driveV1:')),true);
        final oldAuth=storage.saved, oldRequests=backend.requests,
            oldClears=backend.clears, oldDriveCalls=drive.calls;
        await closeApp();
        app=await openApp(speech:expectedStartup,legacy:false);
        expect(app.googleDriveAvailable,false);
        expect(app.androidSpeechFlavor,expectedStartup); // both current flavors must pause identically
        expect(app.syncProviderChoicePending,true);
        expect(await sqlite.getSetting('syncProviderChoicePending'),'true');
        expect(app.syncProvider,'none');
        expect(await sqlite.getSetting('syncProvider'),'none');
        expect(app.hasGoogleDriveConfig,true,reason:'inactive profile is preserved');
        expect(app.activeSyncOnStartup,false);
        expect(app.activeSyncOnEdit,false);
        await expectOffline(app);
        await expectLater(app.connectGoogleDrive(),throwsStateError);
        await expectLater(app.setActiveSyncProvider('googleDrive'),throwsStateError);
        await expectLater(app.disconnectGoogleDrive(),throwsStateError);
        await expectLater(app.saveGoogleDrivePreferences(syncOnStartup:true),throwsStateError);
        final speechNote=app.create();
        speechNote.title='Created in Voice while sync is paused';
        app.changed(speechNote);
        await app.flush();
        expect(app.syncPending,false);
        await expectOffline(app);
        expect(backend.requests,oldRequests);
        expect(backend.clears,oldClears);
        expect(storage.saved,oldAuth);
        expect(drive.calls,oldDriveCalls);
        for(final e in driveSettings.entries) {
          expect(await sqlite.getSetting(e.key),e.value,reason:e.key);
        }
        await checkLegacy(app);

        // A restart must retain the gate, including return to Standard before
        // the user has made a choice. Direct dispatch cannot exchange bytes.
        await closeApp();
        app=await openApp();
        expect(app.syncProviderChoicePending,true);
        expect(app.googleDriveAvailable,true);
        await expectOffline(app);
        expect(app.notes.any((n)=>n.id==speechNote.id),true);
        // Return to speech APK and exercise both choices across fixtures.
        await closeApp();
        app=await openApp(speech:expectedStartup,legacy:false);
        expect(app.syncProviderChoicePending,true);
        if(expectedStartup) {
          await app.setActiveSyncProvider('webdav');
          await expectWebDavOnly(app);
        } else {
          await app.setActiveSyncProvider('none');
          await expectOffline(app);
        }
        expect(app.syncProviderChoicePending,false);
        expect(await sqlite.getSetting('syncProviderChoicePending'),'false');
        expect(backend.requests,oldRequests);
        expect(backend.clears,oldClears);
        expect(storage.saved,oldAuth);
        expect(drive.calls,oldDriveCalls);
        for(final e in driveSettings.entries) {
          expect(await sqlite.getSetting(e.key),e.value,reason:e.key);
        }
        await checkLegacy(app);
        await closeApp();
        app=await openApp();
        expect(app.syncProviderChoicePending,false);
        expect(app.googleDriveAvailable,true);
        expect(app.syncProvider,expectedStartup?'webdav':'none');
        expect(app.hasGoogleDriveConfig,true);
        expect(app.notes.any((n)=>n.id==speechNote.id),true);
        await app.setActiveSyncProvider('googleDrive');
        expect(app.syncProvider,'googleDrive');
        expect(app.hasActiveSyncConfig,true);
        await app.syncSilent();
        expect(drive.calls,greaterThan(oldDriveCalls));
        expect(app.notes.where((n)=>n.id==locked.id).single.cipher,'sealed-note-fixture');
        // Protected notes must still be excluded after the round trip, and
        // their sealed local records remain byte-identical.
        expect((await run(drive,{})).notes.any((n)=>n['id']==locked.id),false);
        await checkLegacy(app);
        await app.setActiveSyncProvider('none');
        await expectOffline(app);
        final existing=app.notes.firstWhere((n)=>n.id==local.id);
        existing.title='Edited while offline';
        app.changed(existing);
        await app.flush();
        expect(app.syncPending,false);
        await expectOffline(app);
        await checkLegacy(app,unchangedRecords:false);

        // Restore the old saved connection without running setup or
        // rewriting its endpoint/user/cipher/baseline.
        await app.setActiveSyncProvider('webdav');
        expect(app.activeSyncOnStartup,expectedStartup);
        expect(app.activeSyncOnEdit,expectedEdit);
        await expectWebDavOnly(app);
        final beforeDriveFailure=drive.calls;
        app.offline=true;
        await app.syncSilent();
        expect(drive.calls,beforeDriveFailure,reason:'offline Nextcloud must not fall back to Drive');
        app.offline=false;

        // Both explicit disconnect contexts: inactive Google leaves the old
        // provider selected; active Google disconnect leaves offline rather
        // than silently transferring data to previously saved Nextcloud.
        if(expectedStartup) {
          await app.disconnectGoogleDrive();
          expect(app.syncProvider,'webdav');
          await expectWebDavOnly(app);
        } else {
          await app.setActiveSyncProvider('googleDrive');
          await app.disconnectGoogleDrive();
          expect(app.syncProvider,'none');
          await expectOffline(app);
          await app.setActiveSyncProvider('webdav');
          await expectWebDavOnly(app);
        }
        expect(app.hasGoogleDriveConfig,false);
        expect(storage.saved,isNull);
        await checkLegacy(app,unchangedRecords:false);

        await closeApp();
        app=await openApp();
        expect(app.syncProvider,'webdav');
        expect(await sqlite.getSetting('syncProvider'),'webdav');
        expect(app.hasActiveSyncConfig,true);
        expect(app.hasGoogleDriveConfig,false);
        expect(app.activeSyncOnStartup,expectedStartup);
        expect(app.activeSyncOnEdit,expectedEdit);
        expect(app.notes.firstWhere((n)=>n.id==local.id).title,'Edited while offline');
        expect(secretsUnsealed,List.filled(7,_cipher));
        await checkLegacy(app,unchangedRecords:false);
        await expectWebDavOnly(app);

        // Verify the old edit-triggered debounce really dispatches only to
        // Nextcloud when that old persisted preference was enabled.
        final beforeAutoDav=app.webDavCalls,beforeAutoDrive=drive.calls;
        final auto=app.create();
        auto.title='Automatic sync fixture';
        app.changed(auto);
        expect(app.syncPending,expectedEdit);
        if(expectedEdit) {
          await Future<void>.delayed(const Duration(seconds:3));
          for(var i=0;i<20&&app.syncing;i++) {
            await Future<void>.delayed(const Duration(milliseconds:25));
          }
          expect(app.webDavCalls,beforeAutoDav+1);
        } else {
          expect(app.webDavCalls,beforeAutoDav);
        }
        expect(drive.calls,beforeAutoDrive);
        await app.flush();
        expect(app.saveFailed,false);
        await checkLegacy(app,unchangedRecords:false);
      }finally {
        await closeApp();
        messenger.setMockDecodedMessageHandler(Native.channel,null);
        await directory.delete(recursive:true);
      }
    },skip:!Platform.isLinux);
  }
}
