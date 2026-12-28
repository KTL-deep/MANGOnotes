import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/google_drive_api.dart';
import 'package:folio/data/tag_tone.dart';
import 'package:folio/database.dart';
import 'package:folio/library.dart';
import 'package:folio/models.dart';
import 'package:folio/platform.dart';
import 'package:folio/sync/google_drive_auth.dart';

import 'google_drive_sync_test.dart' show MemoryDrive,note,run,applied,tone;

class _AuthStore implements DriveAuthStore {
  String? saved;
  @override Future<String?> read()async=>saved;
  @override Future<void> write(String value)async{saved=value;}
  @override Future<void> clear()async{saved=null;}
}

class _Backend implements DriveAuthBackend {
  String chosen='account-a';
  int interactive=0,background=0;
  @override bool get usesRefreshToken=>false;
  @override Future<DriveAuthAvailability> availability()async=>
      const DriveAuthAvailability(DriveAuthAvailabilityReason.ready);
  @override Future<void> clearCachedToken(String accessToken)async{}
  @override
  Future<DriveTokens?> request({required bool interactive,required bool chooseAccount,
    String? email,String? refreshToken,String? previousAccessToken})async{
    if(interactive){this.interactive++;}else{background++;}
    final id=chooseAccount||email==null?chosen:email.split('@').first;
    return DriveTokens(accessToken:'synthetic-$id',scopes:{driveFileScope},
      expiresAt:DateTime.now().add(const Duration(hours:1)));
  }
}

class _TrackingDrive extends MemoryDrive {
  int rootChecks=0;
  @override Future<String> ensureRoot({String? expectedFolderId})async{
    rootChecks++;
    return super.ensureRoot(expectedFolderId:expectedFolderId);
  }
}

class _Library extends Library {
  // Historical protocol tests use only the synthetic injected transport.
  @override
  bool get googleDriveAvailable => true;
  _Library(GoogleDriveAuth auth,DriveSyncStore Function(DriveAccount) factory)
      :super(driveAuth:auth,driveStoreFactory:factory);
  int webDavCalls=0;
  @override
  Future<void> sync(String endpoint,String user,String password)async{
    webDavCalls++;
  }
}

void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  test('SQLite provider/account binding, consent, real library merge, reopen, autosync and isolation',()async{
    final directory=await Directory.systemTemp.createTemp('mango-drive-fixture');
    final sqlite=NoteDatabase();
    await sqlite.open(directory.path,searchOnly:true);
    await sqlite.execute('ATTACH DATABASE ${NoteDatabase.quote('${directory.path}/test.sqlite')} AS disk');
    await sqlite.execute('PRAGMA user_version=2');
    await sqlite.execute('CREATE TABLE IF NOT EXISTS disk.records (id TEXT PRIMARY KEY, kind TEXT, payload TEXT)');
    await sqlite.execute('CREATE TABLE IF NOT EXISTS disk.settings (id TEXT PRIMARY KEY, value TEXT)');
    await sqlite.execute('CREATE TABLE IF NOT EXISTS disk.attachments (id TEXT PRIMARY KEY, note_id TEXT NOT NULL, name TEXT NOT NULL, mime TEXT NOT NULL, size_bytes INTEGER NOT NULL, rel_path TEXT NOT NULL, sha256 TEXT NOT NULL, created_at INTEGER NOT NULL)');
    await sqlite.execute('CREATE TABLE IF NOT EXISTS disk.recent_notes (note_id TEXT PRIMARY KEY, opened_at INTEGER)');
    for(final e in {
      'webDavUrl':'https://example.test/notes/sync-v2.folio',
      'webDavUser':'fixture',
      'webDavPassCipher':'sealed-test',
    }.entries) {await sqlite.setting(e.key,e.value);}
    final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler<String>(Native.channel,(data)async{
      final op=jsonDecode(data!) as Map;
      final sql=(op['args'] as Map)['sql'] as String?;
      Object? value=true;
      switch(op['method']){
        case 'dbQuery':value=await sqlite.query(sql!);
        case 'dbExec':
          await sqlite.execute(sql!.replaceFirst(
            RegExp(r'^CREATE TABLE IF NOT EXISTS '),'CREATE TABLE IF NOT EXISTS disk.'));
        case 'unprotectSecret':value='fake-password';
      }
      return jsonEncode({'value':value});
    });
    final storage=_AuthStore(),backend=_Backend();
    GoogleDriveAuth auth()=>GoogleDriveAuth(backend:backend,store:storage,
      identity:(token)async{
        final id=token.substring('synthetic-'.length);
        return DriveAccount(id,'$id@example.test');
      });
    final drives={'account-a':_TrackingDrive(),'account-b':_TrackingDrive()};
    var lib=_Library(auth(),(account)=>drives[account.id]!);
    var live=true;
    try{
      await lib.open(directory:directory.path);
      expect(lib.syncProvider,'webdav');
      expect(lib.hasActiveSyncConfig,true);
      await lib.syncSilent();
      expect(lib.webDavCalls,1);
      // Cancelling real account confirmation never provisions a folder or sends notes.
      await lib.connectGoogleDrive(confirmAccount:(a)async{
        expect(a.id,'account-a');return false;
      });
      expect(lib.syncProvider,'webdav');
      expect(drives['account-a']!.rootChecks,0);
      expect(storage.saved,isNull);

      final created=lib.create();
      created.title='Local fixture';
      created.tags='#проекты';
      lib.changed(created);
      final localId=created.id;
      await lib.flush();
      expect(lib.saveFailed,false,reason:lib.status);
      await lib.setTagColor('#проекты',TagTone.sage);
      await lib.connectGoogleDrive(confirmAccount:(a)async=>a.id=='account-a');
      expect(lib.syncProvider,'googleDrive');
      expect(lib.googleDriveAccount!.id,'account-a');
      expect(lib.hasWebDavConfig,true,reason:'inactive credentials are retained');
      expect(lib.googleDriveFolderId,'root');
      expect(lib.googleDriveHasHistory,true);
      expect(lib.webDavCalls,1);
      final a=drives['account-a']!;
      expect(a.writes,greaterThan(0));
      await lib.saveGoogleDrivePreferences(syncOnEdit:false);
      expect(lib.activeSyncOnEdit,false);

      // Simulate a second installation writing a different note and color.
      final remote=await run(a,{});
      final remoteLocal=applied({},remote);
      final tagId=TagTone.preferenceKey('#проекты')!.substring(TagTone.preferencePrefix.length);
      await run(a,{...remoteLocal,
        'n:remote':note('remote','Other device'),
        'n:protected-id':note('protected-id','Never imported'),
        't:$tagId':tone(tagId,'denim',DateTime.now().millisecondsSinceEpoch+1000),
      },baseline:remote.baseline);
      final protected=Note(id:'protected-id',locked:true,cipher:'sealed-fixture');
      lib.notes.add(protected);
      await lib.db.put(protected.id,'note',protected.json());
      await lib.syncActiveProvider();
      expect(lib.notes.where((n)=>n.id=='remote').single.blocks.first['text'],'Other device');
      expect(lib.notes.where((n)=>n.id=='protected-id').single.locked,true);
      expect(lib.tagColorFor('#проекты'),TagTone.denim);
      expect(lib.notes.where((n)=>n.id==localId).single.title,'Local fixture');
      expect(lib.webDavCalls,1);

      // A reopened app retains exact account/folder and accepted causal baseline.
      final before=a.writes;
      await lib.flush();
      lib.dispose();live=false;
      lib=_Library(auth(),(account)=>drives[account.id]!);live=true;
      await lib.open(directory:directory.path);
      expect(lib.syncProvider,'googleDrive');
      expect(lib.googleDriveAccount!.id,'account-a');
      expect(lib.googleDriveFolderId,'root');
      expect(lib.googleDriveSyncOnEdit,false);
      expect(lib.tagColorFor('#проекты'),TagTone.denim);
      await lib.syncSilent();
      expect(a.writes,before);
      expect(lib.webDavCalls,0);

      // Existing edit debounce uses exclusively the active provider.
      await lib.saveGoogleDrivePreferences(syncOnEdit:true);
      final current=lib.notes.firstWhere((n)=>n.id==localId);
      current.title='Edited on device';
      lib.changed(current);
      expect(lib.syncPending,true);
      await Future<void>.delayed(const Duration(seconds:3));
      await lib.flush();
      for(var i=0;i<20&&lib.syncing;i++) {
        await Future<void>.delayed(const Duration(milliseconds:25));
      }
      expect(lib.syncing,false);
      expect(a.writes,greaterThan(before));
      expect(lib.webDavCalls,0);
      expect(lib.lastSyncError,isEmpty);
      final aBeforeSwitch=a.writes;

      // Explicitly choosing a different account isolates its baseline. Cancel
      // leaves account A active and creates no account B folder.
      backend.chosen='account-b';
      await lib.connectGoogleDrive(chooseAccount:true,confirmAccount:(a)async=>false);
      expect(lib.googleDriveAccount!.id,'account-a');
      expect(drives['account-b']!.rootChecks,0);
      await lib.connectGoogleDrive(chooseAccount:true,confirmAccount:(a)async=>a.id=='account-b');
      final b=drives['account-b']!;
      expect(lib.googleDriveAccount!.id,'account-b');
      expect(b.writes,greaterThan(0));
      expect(a.writes,aBeforeSwitch);
      expect((await run(b,{})).notes.any((n)=>n['id']==localId),true);
      expect((await run(b,{})).notes.any((n)=>n['id']=='protected-id'),false);

      await lib.setActiveSyncProvider('webdav');
      await lib.syncSilent();
      expect(lib.webDavCalls,1);
      final bBefore=b.writes;
      await lib.disconnectGoogleDrive();
      expect(lib.syncProvider,'webdav');
      expect(lib.hasGoogleDriveConfig,false);
      expect(lib.googleDriveHasHistory,true);
      expect(b.writes,bBefore);
      expect(lib.notes.where((n)=>n.id==localId).single.title,'Edited on device');
    }finally{
      if(live){await lib.flush();lib.dispose();}
      messenger.setMockDecodedMessageHandler(Native.channel,null);
      sqlite.close();
      await directory.delete(recursive:true);
    }
  },skip:!Platform.isLinux);
}
