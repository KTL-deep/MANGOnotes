import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:folio/data/google_drive_api.dart';
import 'package:folio/data/google_drive_sync.dart';
import 'package:folio/data/webdav_incremental.dart' as dav;

class MemoryDrive implements DriveSyncStore {
  final files=<DriveStoredFile>[];
  final bytes=<String,List<int>>{};
  int writes=0,reads=0,serial=0;
  bool loseCommit=false;
  bool wrongFolder=false;
  final readIds=<String>[];
  Completer<void>? race;
  int raceCount=0;
  @override
  Future<String> ensureRoot({String? expectedFolderId})async {
    if(wrongFolder || expectedFolderId!=null&&expectedFolderId!='root') {
      throw StateError('Wrong folder');
    }
    return 'root';
  }
  @override
  Future<List<DriveStoredFile>> listFiles(String folderId,String kind)async {
    final snapshot=files.where((f)=>f.kind==kind&&f.folderId==folderId).toList();
    if(kind==driveCommitKind&&race!=null) {
      final barrier=race!;
      if(++raceCount==2) {race=null;barrier.complete();}
      await barrier.future;
    }
    return snapshot;
  }
  @override
  Future<List<int>> readFile(DriveStoredFile file)async {
    reads++;readIds.add(file.id);
    return List.of(bytes[file.id]!);
  }
  @override
  Future<void> putImmutable(String folderId,{required String kind,
      required String hash,required List<int> bytes})async {
    expect(folderId,'root');expect(dav.davDigest(bytes),hash);
    if(files.any((f)=>f.hash==hash&&f.kind==kind&&f.folderId==folderId))return;
    final id='file-${serial++}';
    files.add(DriveStoredFile(id:id,hash:hash,kind:kind,folderId:folderId));
    this.bytes[id]=List.of(bytes);writes++;
    if(kind==driveCommitKind&&loseCommit){loseCommit=false;throw StateError('Lost response');}
  }
}

DriveRecord note(String id,String text,{int updated=1,bool purged=false,
    int? deleted,List<DriveRecord>? blocks})=>{
  'id':id,'folder':'notes','title':purged?'':id,'tags':purged?'':'#demo',
  'pinned':false,'locked':false,'purged':purged,'created':1,'updated':updated,
  'deleted':deleted,'blocks':purged?[]:blocks??[
    {'id':'p','type':'text','text':text,'marks':[]},
  ],
};
DriveRecord folder(String id,{String? parent,int updated=1})=>{
  'id':id,'name':id,'parent':parent,'rule':null,'order':0,
  'updated':updated,'removed':false,
};
DriveRecord tone(String id,String? color,int updated)=>{
  'id':id,'tone':color,'updated':updated,
};
String body(DriveRecord n)=>((n['blocks'] as List).first as Map)['text'] as String;
Map<String,DriveRecord> applied(Map<String,DriveRecord> initial,DriveSyncResult r)=>{
  ...initial,
  for(final n in r.notes)'n:${n['id']}':dav.portableNote(n),
  for(final f in r.folders)'f:${f['id']}':f,
  for(final t in r.tagColors)'t:${t['id']}':t,
};
Future<DriveSyncResult> run(MemoryDrive drive,Map<String,DriveRecord> local,{
  Map<String,String> baseline=const {},Set<String> protected=const {},
  Map<String,List<int>> attachments=const {},void Function()? assertCanWrite,
})=>GoogleDriveSync(drive).sync(folderId:'root',local:local,
    baseline:baseline,protected:protected,assertCanWrite:assertCanWrite,
    readAttachment:(hash)async=>attachments[hash]??(throw StateError('Missing attachment')));

void main(){
  test('First sync reuses immutable files, pulls folders/tags/audio and no extra commit',()async{
    final drive=MemoryDrive();
    final audio=[1,2,3,4,5], hash=dav.davDigest(audio);
    final tag='a'*64;
    final local={
      'n:a':note('a','',blocks:[
        {'id':'file','type':'file','name':'voice.m4a','mime':'audio/mp4','sha256':hash},
      ]),
      'f:notes':folder('notes'),
      'f:child':folder('child',parent:'notes'),
      't:$tag':tone(tag,'teal',2),
    };
    final a=await run(drive,local,attachments:{hash:audio});
    final initialWrites=drive.writes;
    final b=await run(drive,{});
    expect(b.notes.single['blocks'].single['data'],base64Encode(audio));
    expect(b.folders.length,2);
    expect(b.tagColors.single['tone'],'teal');
    expect(b.baseline,a.baseline);
    final current=applied({},b);
    expect((await run(drive,current,baseline:b.baseline)).notes,isEmpty);
    expect(drive.writes,initialWrites);
    final reset=await run(drive,{...local,'t:$tag':tone(tag,null,3)},
        baseline:a.baseline,attachments:{hash:audio});
    final pulled=await run(drive,current,baseline:b.baseline);
    expect(pulled.tagColors.single['tone'],isNull);
    expect(reset.baseline,pulled.baseline);
  });

  test('Concurrent edits on the same block preserve one conflict copy and converge',()async{
    final drive=MemoryDrive();
    final base={'n:a':note('a','base')};
    final seed=await run(drive,base);
    drive.race=Completer<void>();
    final a={'n:a':note('a','left',updated:2)};
    final b={'n:a':note('a','right',updated:3)};
    final sides=await Future.wait([
      run(drive,a,baseline:seed.baseline),run(drive,b,baseline:seed.baseline),
    ]);
    final merged=await run(drive,a,baseline:sides[0].baseline);
    final afterA=applied(a,merged);
    final copy=afterA.values.where((n)=>n['id'].toString().startsWith('conflict-')).single;
    expect(body(afterA['n:a']!),'right');
    expect(body(copy),'left');
    final afterB=applied(b,await run(drive,b,baseline:sides[1].baseline));
    expect(afterA,afterB);
    final fresh=applied({},await run(drive,{}));
    expect(fresh,afterA);
    final writes=drive.writes;
    await run(drive,afterA,baseline:merged.baseline);
    expect(drive.writes,writes);
  });

  test('Independent concurrent block changes merge without conflict copy',()async{
    final drive=MemoryDrive();
    DriveRecord n(String a,String b,int updated)=>note('a','',updated:updated,blocks:[
      {'id':'one','type':'text','text':a,'marks':[]},
      {'id':'two','type':'text','text':b,'marks':[]},
    ]);
    final seed=await run(drive,{'n:a':n('one','two',1)});
    drive.race=Completer<void>();
    final left={'n:a':n('left','two',2)};
    final right={'n:a':n('one','right',3)};
    final sides=await Future.wait([run(drive,left,baseline:seed.baseline),
      run(drive,right,baseline:seed.baseline)]);
    final merged=applied(left,await run(drive,left,baseline:sides.first.baseline));
    expect(merged.keys,['n:a']);
    expect((merged['n:a']!['blocks'] as List).map((b)=>b['text']),['left','right']);
  });

  test('Concurrent tombstone wins original ID while edited content remains recoverable',()async{
    final drive=MemoryDrive();
    final seed=await run(drive,{'n:a':note('a','base')});
    drive.race=Completer<void>();
    final purge={'n:a':note('a','',purged:true,deleted:2,updated:2)};
    final edit={'n:a':note('a','new unsynced text',updated:3)};
    await Future.wait([run(drive,purge,baseline:seed.baseline),run(drive,edit,baseline:seed.baseline)]);
    final all=applied({},await run(drive,{}));
    expect(all['n:a']!['purged'],true);
    expect(all['n:a']!['blocks'],isEmpty);
    final copy=all.values.where((n)=>n['id'].toString().startsWith('conflict-')).single;
    expect(body(copy),'new unsynced text');
    expect(copy['purged'],false);
    expect((await run(drive,{})).notes.length,2);
  });

  test('Lost commit response and retries cannot duplicate note revisions',()async{
    final drive=MemoryDrive()..loseCommit=true;
    final local={'n:a':note('a','one')};
    await expectLater(run(drive,local),throwsStateError);
    final written=drive.writes;
    final r=await run(drive,local);
    expect(r.baseline.length,1);
    expect(drive.writes,written);
    expect((await run(drive,{})).notes.length,1);
  });

  test('Protected records are neither uploaded, read, nor imported',()async{
    final drive=MemoryDrive();
    await run(drive,{'n:a':note('a','previously synced')});
    final hash=drive.files.firstWhere((f)=>f.kind==driveObjectKind).id;
    drive.readIds.clear();
    final before=drive.writes;
    final r=await run(drive,{'n:a':note('a','never send')..['locked']=true},
      protected:{'n:a'});
    expect(r.notes,isEmpty);
    expect(drive.readIds,isNot(contains(hash)));
    expect(drive.writes,before);
  });

  test('Corrupt bytes, lost revision and invalid attachment stop before commit',()async{
    final drive=MemoryDrive();
    final r=await run(drive,{'n:a':note('a','base')});
    final file=drive.files.firstWhere((f)=>f.kind==driveCommitKind);
    final good=drive.bytes[file.id]!;
    drive.bytes[file.id]=[0];
    final before=drive.writes;
    await expectLater(run(drive,{},baseline:r.baseline),throwsFormatException);
    expect(drive.writes,before);
    drive.bytes[file.id]=good;
    drive.files.remove(file);
    await expectLater(run(drive,{},baseline:r.baseline),throwsFormatException);
    expect(drive.writes,before);
    final newDrive=MemoryDrive();
    final hash=dav.davDigest([1,2,3]);
    await expectLater(run(newDrive,{'n:a':note('a','',blocks:[
      {'id':'f','type':'file','name':'a','sha256':hash},
    ])},attachments:{hash:[9]}),throwsFormatException);
    expect(newDrive.files.where((f)=>f.kind==driveCommitKind),isEmpty);
  });

  test('Duplicate file markers with conflicting bytes are rejected, same bytes are safe',()async{
    final drive=MemoryDrive();
    await run(drive,{'n:a':note('a','base')});
    final f=drive.files.firstWhere((f)=>f.kind==driveCommitKind);
    drive.files.add(DriveStoredFile(id:'dup',hash:f.hash,kind:f.kind,folderId:'root'));
    drive.bytes['dup']=List.of(drive.bytes[f.id]!);
    expect((await run(drive,{})).notes.length,1);
    drive.bytes['dup']=[9];
    await expectLater(run(drive,{}),throwsFormatException);
  });

  test('Concurrent folder moves repair cycles without deleting folders',()async{
    final drive=MemoryDrive();
    final base={'f:a':folder('a'),'f:b':folder('b')};
    final seed=await run(drive,base);
    drive.race=Completer<void>();
    await Future.wait([
      run(drive,{...base,'f:a':folder('a',parent:'b',updated:2)},baseline:seed.baseline),
      run(drive,{...base,'f:b':folder('b',parent:'a',updated:3)},baseline:seed.baseline),
    ]);
    final result=applied({},await run(drive,{}));
    expect(result.keys.toSet(),{'f:a','f:b'});
    expect(result['f:b']!['parent'],isNull);
    expect(result['f:a']!['parent'],'b');
  });

  test('Matching fresh local content still verifies remote bytes and attachments',()async{
    final drive=MemoryDrive();
    final payload=[9,8,7],hash=dav.davDigest(payload);
    final local={'n:a':note('a','',blocks:[
      {'id':'file','type':'file','name':'voice.m4a','sha256':hash},
    ])};
    final seeded=await run(drive,local,attachments:{hash:payload});
    final attachment=drive.files.firstWhere((f)=>f.hash==hash);
    drive.bytes[attachment.id]=[0];
    final before=drive.writes;
    await expectLater(run(drive,local,attachments:{hash:payload}),throwsFormatException);
    drive.bytes[attachment.id]=payload;
    drive.files.remove(attachment);
    await expectLater(run(drive,local,baseline:seeded.baseline,attachments:{hash:payload}),
      throwsFormatException);
    expect(drive.writes,before);
  });

  test('Note/folder primary-key collision including protected local note is refused',()async{
    final drive=MemoryDrive();
    await expectLater(run(drive,{'n:x':note('x','private'),'f:x':folder('x')},
      protected:{'n:x'}),throwsFormatException);
    expect(drive.writes,0);
  });

  test('Bounded commit cache is reused only with matching Drive checksum metadata',()async{
    final drive=MemoryDrive(),local={'n:a':note('a','one')};
    final seeded=await run(drive,local);
    final commit=drive.files.firstWhere((f)=>f.kind==driveCommitKind);
    final cache=<String,List<int>>{};
    final engine=GoogleDriveSync(drive,commitCache:cache);
    Future<void> sync()async {
      await engine.sync(folderId:'root',local:local,protected:{},
        baseline:seeded.baseline,readAttachment:(_)async=>throw StateError('Unused'));
    }
    await sync();
    expect(cache.keys,contains(commit.hash));
    // The real API verifies this field against the provider's current
    // checksum on every listing; false means media bytes must be loaded.
    final index=drive.files.indexOf(commit);
    drive.files[index]=DriveStoredFile(id:commit.id,hash:commit.hash,kind:commit.kind,
      folderId:commit.folderId,checksumVerified:true);
    drive.readIds.clear();
    await sync();
    expect(drive.readIds,isNot(contains(commit.id)));
    drive.files[index]=commit;
    drive.readIds.clear();
    await sync();
    expect(drive.readIds,contains(commit.id));
  });

  test('Connection/protection guard is rechecked before writes',()async{
    final drive=MemoryDrive();
    await expectLater(run(drive,{'n:a':note('a','local')},assertCanWrite:()=>throw StateError('Changed')),
      throwsStateError);
    expect(drive.writes,0);
  });
}
