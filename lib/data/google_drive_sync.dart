import 'dart:convert';
import 'google_drive_api.dart';
import 'webdav_incremental.dart' as dav;

typedef DriveRecord = Map<String, dynamic>;
const driveObjectKind = 'object-v1';
const driveCommitKind = 'commit-v1';
final _hash = RegExp(r'^[a-f0-9]{64}$');

Object? _sort(Object? value) => switch (value) {
  Map<String, dynamic> m => {
    for (final k in (m.keys.toList()..sort())) k: _sort(m[k]),
  },
  List l => l.map(_sort).toList(),
  _ => value,
};
List<int> driveEncode(Object? value) => utf8.encode(jsonEncode(_sort(value)));
String driveHash(Object? value) => dav.davDigest(driveEncode(value));
DriveRecord _map(Object? value) => Map<String, dynamic>.from(value as Map);

bool _validKey(String k) =>
    k.length > 2 && k.length <= 512 &&
    (k.startsWith('n:') || k.startsWith('f:') ||
      (k.startsWith('t:') && _hash.hasMatch(k.substring(2))));

/// A revision identifies both immutable record bytes and causal parents.
/// The same note content may legitimately recur (undo/recovery); hashing the
/// complete revision rather than just the content avoids conflating that edit
/// with an older revision. A commit can publish multiple revisions atomically.
class _Revision {
  _Revision(this.key, this.value, Iterable<String> parents)
      : parents = (parents.toSet().toList()..sort()) {
    if (!_validKey(key) || !_hash.hasMatch(value) ||
        this.parents.any((p) => !_hash.hasMatch(p))) {
      throw const FormatException('Invalid Drive revision.');
    }
  }
  final String key, value;
  final List<String> parents;
  Map<String, dynamic> toJson() => {
    'key': key, 'value': value, 'parents': parents,
  };
  String get id => driveHash(toJson());
  factory _Revision.parse(Object? raw) {
    final m = _map(raw);
    if (m.length != 3 || m['key'] is! String || m['value'] is! String ||
        m['parents'] is! List) {
      throw const FormatException('Invalid Drive revision.');
    }
    final parents = List<String>.from(m['parents'] as List);
    final revision = _Revision(m['key'] as String, m['value'] as String, parents);
    if (!dav.sameDav(revision.toJson(), m)) {
      throw const FormatException('Noncanonical Drive revision.');
    }
    return revision;
  }
}

class DriveSyncResult {
  const DriveSyncResult({
    required this.baseline,
    required this.notes,
    required this.folders,
    required this.tagColors,
  });
  /// Maps each record key to the exact causal revision accepted by this device.
  /// Save only after successful local import. Retain the old value if a
  /// concurrent local edit caused an incoming record to be skipped.
  final Map<String, String> baseline;
  final List<DriveRecord> notes, folders, tagColors;
}

/// Append-only protocol built on Drive v3 file creation, not mutable manifests
/// or assumptions about WebDAV ETags. Each file is content-addressed. A commit
/// publishes causal revisions only after every referenced content/attachment
/// file is available. Concurrent writes create siblings; deterministic merging
/// creates a new revision whose parents are all observed siblings.
/// No remote object is overwritten, deleted or garbage-collected.
class GoogleDriveSync {
  GoogleDriveSync(this.store,{Map<String,List<int>>? commitCache})
      : _commitCache=commitCache??<String,List<int>>{};
  final DriveSyncStore store;
  // Only metadata (revision IDs/content hashes), never a note or attachment.
  final Map<String,List<int>> _commitCache;
  void _rememberCommit(String hash,List<int> bytes) {
    const maxBytes=16*1024*1024;
    if(bytes.length>maxBytes)return;
    _commitCache.remove(hash);
    _commitCache[hash]=bytes;
    var total=_commitCache.values.fold<int>(0,(n,b)=>n+b.length);
    while(total>maxBytes || _commitCache.length>5000) {
      total-=_commitCache.remove(_commitCache.keys.first)!.length;
    }
  }

  static Map<String, String> parseBaseline(Object? raw) =>
    _map(raw).map((key, value) {
      if (!_validKey(key) || value is! String || !_hash.hasMatch(value)) {
        throw const FormatException('Invalid Drive baseline.');
      }
      return MapEntry(key, value);
    });

  /// Verify records before writing or applying them. Portable records never
  /// carry local attachment paths, inline file bytes or encrypted note bodies.
  static void _validate(String key, DriveRecord value) {
    if (!_validKey(key) || value['id'] != key.substring(2) ||
        value['updated'] is! int) {
      throw const FormatException('Invalid Drive record identity.');
    }
    if (key.startsWith('n:')) {
      if (value['locked'] != false || value.containsKey('cipher') ||
          value['purged'] is! bool || value['title'] is! String ||
          value['folder'] is! String || value['tags'] is! String ||
          value['created'] is! int || value['pinned'] is! bool ||
          (value['deleted'] != null && value['deleted'] is! int) ||
          (value['source'] != null && value['source'] is! String) ||
          value['blocks'] is! List) {
        throw const FormatException('Invalid or protected Drive note.');
      }
      if (value['purged'] == true &&
          ((value['blocks'] as List).isNotEmpty || value['title'] != '' || value['tags'] != '')) {
        throw const FormatException('Invalid Drive tombstone.');
      }
      final blockIds=<String>{};
      for (final block in value['blocks'] as List) {
        if (block is! Map || block['id'] is! String ||
            (block['id'] as String).isEmpty ||
            !blockIds.add(block['id'] as String) || block['type'] is! String) {
          throw const FormatException('Invalid Drive note block.');
        }
        if (block['type'] == 'file' &&
            (block['sha256'] is! String || !_hash.hasMatch(block['sha256'] as String) ||
             block.containsKey('data') || block.containsKey('relPath') ||
             block.containsKey('attachmentId'))) {
          throw const FormatException('Invalid portable Drive attachment.');
        }
      }
    } else if (key.startsWith('f:')) {
      if (value['name'] is! String || value['removed'] is! bool ||
          value['order'] is! int ||
          ['parent','rule','sortBy','groupBy'].any((k)=>value[k]!=null && value[k] is! String) ||
          (value['sortAsc']!=null && value['sortAsc'] is! bool)) {
        throw const FormatException('Invalid Drive folder.');
      }
    } else {
      if (value.length != 3 || !value.containsKey('tone') ||
          (value['tone'] != null && !const {
            'amber','coral','sage','teal','denim','lavender','rose','slate',
          }.contains(value['tone']))) {
        throw const FormatException('Invalid Drive tag color.');
      }
    }
  }

  /// A transaction may add multiple local and merge revisions for a key;
  /// all are reachable in the causal graph before any local data is changed.
  Future<DriveSyncResult> sync({
    required String folderId,
    required Map<String, DriveRecord> local,
    required Set<String> protected,
    required Map<String, String> baseline,
    required Future<List<int>> Function(String hash) readAttachment,
    void Function()? assertCanWrite,
  }) async {
    final revisions = <String, _Revision>{};
    final revisionsByKey = <String, Set<String>>{};
    final children = <String, Set<String>>{};
    final pending = <String, _Revision>{};
    final cache = <String, List<int>>{};
    final writes = <String, List<int>>{};
    final objects = <String, List<DriveStoredFile>>{};
    final commits = <String, List<DriveStoredFile>>{};

    void indexFiles(List<DriveStoredFile> files, String kind,
        Map<String, List<DriveStoredFile>> index) {
      for (final file in files) {
        if (file.kind != kind || !_hash.hasMatch(file.hash)) {
          throw const FormatException('Invalid Drive file marker.');
        }
        (index[file.hash] ??= []).add(file);
      }
    }
    indexFiles(await store.listFiles(folderId, driveCommitKind), driveCommitKind, commits);
    indexFiles(await store.listFiles(folderId, driveObjectKind), driveObjectKind, objects);

    Future<List<int>> checkedLoad(String hash, List<DriveStoredFile> files) async {
      List<int>? result;
      for (final file in files) {
        final bytes = await store.readFile(file);
        if (dav.davDigest(bytes) != hash) {
          throw const FormatException('Drive object integrity check failed.');
        }
        result ??= bytes;
      }
      if (result == null) throw const FormatException('Missing Drive object.');
      return result;
    }
    Future<List<int>> load(String hash,{bool cacheBytes=true}) async {
      if (!_hash.hasMatch(hash)) throw const FormatException('Invalid Drive object hash.');
      if (cache.containsKey(hash)) return cache[hash]!;
      final files = objects[hash];
      if (files == null) throw const FormatException('Missing Drive object; retry after the remote listing is complete.');
      final loaded=await checkedLoad(hash,files);
      if(cacheBytes)cache[hash]=loaded;
      return loaded;
    }

    void addRevision(_Revision r, {bool newRevision = false}) {
      final id = r.id;
      if (revisions.containsKey(id)) return;
      revisions[id] = r;
      (revisionsByKey[r.key] ??= {}).add(id);
      for (final p in r.parents) {
        (children[p] ??= {}).add(id);
      }
      if (newRevision) pending[id] = r;
    }
    // A Drive search may be briefly stale. A missing causal parent is not an
    // invitation to overwrite or infer deletion: stop and try again later.
    for (final entry in commits.entries) {
      final cached=_commitCache[entry.key];
      // The listing itself checks ownership, parent, marker and Drive's
      // current SHA-256 checksum. If this API omits checksum metadata we
      // download/verify bytes again. A new duplicate is never trusted by
      // name alone; every duplicate must present the matching checksum.
      final bytes=cached!=null && entry.value.every((f)=>f.checksumVerified) &&
          dav.davDigest(cached)==entry.key ? cached :
          await checkedLoad(entry.key,entry.value);
      _rememberCommit(entry.key,bytes);
      final m = _map(jsonDecode(utf8.decode(bytes)));
      if (m['format'] != 'mangonotes-drive' || m['version'] != 1 ||
          m['revisions'] is! List || (m['revisions'] as List).isEmpty) {
        throw const FormatException('Invalid Drive commit.');
      }
      for (final raw in m['revisions'] as List) {
        addRevision(_Revision.parse(raw));
      }
    }
    for (final r in revisions.values) {
      for (final p in r.parents) {
        if (revisions[p]?.key != r.key) {
          throw const FormatException('Missing or unrelated Drive revision parent; retry synchronization.');
        }
      }
      if (!protected.contains(r.key) && !objects.containsKey(r.value)) {
        throw const FormatException('Missing Drive record bytes; retry synchronization.');
      }
    }
    // Validate DAG without recursion (very long edit histories are normal).
    final remaining = <String,int>{
      for (final e in revisions.entries) e.key: e.value.parents.length,
    };
    final ready = remaining.entries.where((e)=>e.value==0).map((e)=>e.key).toList();
    var visited = 0;
    for (var cursor=0; cursor<ready.length; cursor++) {
      final id=ready[cursor]; visited++;
      for (final child in children[id] ?? const <String>{}) {
        final n=remaining[child]!-1;
        remaining[child]=n;
        if(n==0) ready.add(child);
      }
    }
    if (visited != revisions.length) throw const FormatException('Cyclic Drive revision graph.');
    for (final entry in baseline.entries) {
      if (protected.contains(entry.key)) continue;
      if (revisions[entry.value]?.key != entry.key) {
        throw const FormatException('Previously accepted Drive revision is missing. No data was overwritten.');
      }
    }

    List<String> heads(String key) =>
      (revisionsByKey[key] ?? const <String>{})
          .where((id) => !children.containsKey(id)).toList()..sort();

    Future<DriveRecord> record(String id) async {
      final r = revisions[id]!;
      if (protected.contains(r.key)) {
        throw const FormatException('Protected Drive record cannot be loaded.');
      }
      final n = _map(jsonDecode(utf8.decode(await load(r.value))));
      _validate(r.key,n);
      if(!pending.containsKey(id)) {
        for(final b in n['blocks'] as List? ?? const []) {
          if(b['type']=='file' && !objects.containsKey(b['sha256'])) {
            throw const FormatException('Committed Drive attachment is missing; retry synchronization.');
          }
        }
      }
      return n;
    }

    String addValue(String key, DriveRecord value, Iterable<String> parents) {
      _validate(key,value);
      final bytes = driveEncode(value);
      final hash = dav.davDigest(bytes);
      final r = _Revision(key,hash,parents);
      addRevision(r,newRevision: true);
      cache[hash] = bytes;
      if (!objects.containsKey(hash)) writes[hash] = bytes;
      return r.id;
    }

    // Add each local edit as a child of the exact acknowledged revision, not
    // of unrelated tips discovered during this run. Conflict resolution can
    // then see both sides even when a competing device publishes later.
    for (final entry in local.entries) {
      final key = entry.key;
      if (protected.contains(key)) continue;
      _validate(key,entry.value);
      final here = driveHash(entry.value);
      final old = baseline[key];
      if (old != null && revisions[old]!.value == here) continue;
      if (heads(key).any((id)=>revisions[id]!.value==here)) continue;
      addValue(key,entry.value,[if(old!=null) old]);
    }

    Set<String> ancestors(String start) {
      final found=<String>{}, stack=[start];
      while(stack.isNotEmpty) {
        final id=stack.removeLast();
        if(found.add(id)) stack.addAll(revisions[id]!.parents);
      }
      return found;
    }
    String? commonBase(List<String> tips) {
      if(tips.length!=2)return null;
      final common=ancestors(tips.first).intersection(ancestors(tips.last));
      // Choose a unique maximal common ancestor. Criss-cross histories
      // deliberately fall back to a conflict copy rather than guessing.
      final maximal=common.where((id)=>
          !(children[id]??const <String>{}).any(common.contains)).toList();
      return maximal.length==1?maximal.single:null;
    }

    final resolved = <String,String>{};
    final conflictCandidates = <String,DriveRecord>{};
    final keys=<String>{...revisionsByKey.keys,...local.keys}.toList()..sort();
    for(final key in keys) {
      if(protected.contains(key))continue;
      final tips=heads(key);
      if(tips.isEmpty)continue;
      if(tips.length==1) {
        resolved[key]=tips.single;
        continue;
      }
      final records=<String,DriveRecord>{
        for(final id in tips) id:await record(id),
      };
      final same=tips.every((id)=>revisions[id]!.value==revisions[tips.first]!.value);
      if(same) {
        resolved[key]=addValue(key,records[tips.first]!,tips);
        continue;
      }
      final base=key.startsWith('n:')?commonBase(tips):null;
      if(base!=null) {
        final merged=dav.mergeDavNote(await record(base),records[tips.first]!,records[tips.last]!);
        if(merged!=null) {
          resolved[key]=addValue(key,merged,tips);
          continue;
        }
      }

      // A permanent deletion wins over a concurrent edit of the same ID,
      // but the competing edited content is retained as a distinct copy.
      // Otherwise prefer updated timestamps and deterministic hashes.
      int compare(String a,String b) {
        final av=records[a]!,bv=records[b]!;
        final tombA=(av['purged']==true||av['removed']==true)?1:0;
        final tombB=(bv['purged']==true||bv['removed']==true)?1:0;
        if(tombA!=tombB)return tombA.compareTo(tombB);
        final updated=(av['updated'] as int).compareTo(bv['updated'] as int);
        if(updated!=0)return updated;
        final value=revisions[a]!.value.compareTo(revisions[b]!.value);
        return value==0?a.compareTo(b):value;
      }
      tips.sort(compare);
      final winner=tips.last;
      for(final loser in tips.take(tips.length-1)) {
        final l=records[loser]!;
        if(revisions[loser]!.value==revisions[winner]!.value ||
            l['purged']==true || l['removed']==true || key.startsWith('t:') ||
            key=='f:notes')continue;
        final id='conflict-${driveHash([key,revisions[loser]!.value])}';
        final copyKey=key.substring(0,2)+id;
        // Don't revive a conflict copy that the user later deleted. Copies
        // are deterministic by source key and losing immutable content.
        if(protected.contains(copyKey) || revisionsByKey.containsKey(copyKey) ||
            local.containsKey(copyKey))continue;
        conflictCandidates[copyKey]={
          ...l,'id':id,
          if(key.startsWith('n:'))
            'title':"${l['title']??''} (конфликт синхронизации)".trim()
          else ...{
            'name':"${l['name']??''} (конфликт синхронизации)".trim(),
            'parent':null,
          },
        };
      }
      resolved[key]=addValue(key,records[winner]!,tips);
    }
    for(final e in conflictCandidates.entries) {
      resolved[e.key]=addValue(e.key,e.value,const []);
    }

    // SQLite uses one primary-key namespace for notes and folders.
    // Reject malformed graphs before a different record kind can replace
    // an existing row; even a protected local note reserves its identity.
    final noteIds=<String>{
      for(final key in {...local.keys,...resolved.keys,...protected})
        if(key.startsWith('n:')) key.substring(2),
    };
    if({...local.keys,...resolved.keys}.any((key)=>
        key.startsWith('f:') && noteIds.contains(key.substring(2)))) {
      throw const FormatException('Conflicting Drive note and folder identities.');
    }

    // Concurrent folder moves can form a cycle even though each device's
    // local tree was valid. Preserve all records, but deterministically move
    // one node in each cycle to the root. The prior parent is retained in
    // immutable history; no folder or note is removed.
    final folderRecords=<String,DriveRecord>{
      for(final e in resolved.entries)
        if(e.key.startsWith('f:')) e.key:await record(e.value),
    };
    for(final start in folderRecords.keys.toList()..sort()) {
      final path=<String>[],seen=<String,int>{};
      String? cursor=start;
      while(cursor!=null && folderRecords.containsKey(cursor) &&
          folderRecords[cursor]!['removed']!=true) {
        if(seen.containsKey(cursor)) {
          final cycle=path.sublist(seen[cursor]!)..sort();
          final picked=cycle.last;
          final adjusted={...folderRecords[picked]!, 'parent':null};
          resolved[picked]=addValue(picked,adjusted,[resolved[picked]!]);
          folderRecords[picked]=adjusted;
          break;
        }
        seen[cursor]=path.length;path.add(cursor);
        final parent=folderRecords[cursor]!['parent'];
        cursor=parent is String?'f:$parent':null;
      }
    }

    final attachmentWrites=<String>{},verifiedAttachments=<String>{};
    Future<List<int>> attachment(String hash) async {
      // Do not retain potentially large audio/image payloads for all notes
      // in the commit cache. Read one attachment at a time and verify it.
      if(objects.containsKey(hash))return load(hash,cacheBytes:false);
      final bytes=await readAttachment(hash);
      if(dav.davDigest(bytes)!=hash) {
        throw const FormatException('Local Drive attachment hash mismatch.');
      }
      attachmentWrites.add(hash);
      return bytes;
    }
    // Ensure every new record (including conflict/intermediate revisions)
    // has verified attachment content before publishing a commit.
    for(final r in pending.values) {
      // When a local value already has a remote hash, verify the actual
      // stored copies rather than trusting its metadata or the local cache.
      if(objects.containsKey(r.value)) {
        await checkedLoad(r.value,objects[r.value]!);
      }
      final n=await record(r.id);
      for(final b in n['blocks'] as List? ?? const []) {
        if(b['type']=='file' && verifiedAttachments.add(b['sha256'] as String)) {
          await attachment(b['sha256'] as String);
        }
      }
    }

    final notes=<DriveRecord>[],folders=<DriveRecord>[],tagColors=<DriveRecord>[];
    for(final e in resolved.entries) {
      final r=revisions[e.value]!;
      final current=local[e.key];
      if(current!=null && driveHash(current)==r.value) {
        final acceptedBefore=baseline[e.key]==e.value;
        // A matching local hash is not proof of remote integrity. On a
        // newly accepted head, validate the actual committed remote bytes
        // and referenced attachments. On unchanged heads check metadata
        // presence without downloading all known audio on every poll.
        if(!pending.containsKey(e.value)) {
          final checked=acceptedBefore?current:await record(e.value);
          for(final b in checked['blocks'] as List? ?? const []) {
            if(b['type']!='file')continue;
            final hash=b['sha256'] as String;
            if(!objects.containsKey(hash)) {
              throw const FormatException('Committed Drive attachment is missing; retry synchronization.');
            }
            if(!acceptedBefore) await load(hash,cacheBytes:false);
          }
        }
        continue;
      }
      final n=await record(e.value);
      if(e.key.startsWith('n:')) {
        final blocks=<DriveRecord>[];
        for(final b in n['blocks'] as List) {
          final block=_map(b);
          if(block['type']=='file') {
            block['data']=base64Encode(await attachment(block['sha256'] as String));
          }
          blocks.add(block);
        }
        notes.add({...n,'blocks':blocks});
      } else if(e.key.startsWith('f:')) {
        folders.add(n);
      } else {
        tagColors.add(n);
      }
    }

    if(pending.isNotEmpty) {
      // Recheck the bound folder before any write. The API also verifies
      // the owning account and folder markers on each operation.
      assertCanWrite?.call();
      await store.ensureRoot(expectedFolderId: folderId);
      // Stream the transaction one attachment at a time from the local
      // attachment store; never accumulate all newly uploaded voice files
      // in RAM. Reverify bytes in case a source changed after preflight.
      for(final hash in attachmentWrites) {
        assertCanWrite?.call();
        final bytes=await readAttachment(hash);
        if(dav.davDigest(bytes)!=hash) {
          throw const FormatException('Local Drive attachment changed before upload.');
        }
        await store.putImmutable(folderId,kind:driveObjectKind,hash:hash,bytes:bytes);
      }
      for(final e in writes.entries) {
        assertCanWrite?.call();
        await store.putImmutable(folderId,kind:driveObjectKind,hash:e.key,bytes:e.value);
      }
      final sorted=pending.keys.toList()..sort();
      final commit=driveEncode({
        'format':'mangonotes-drive','version':1,
        'revisions':[for(final id in sorted)pending[id]!.toJson()],
      });
      assertCanWrite?.call();
      final commitHash=dav.davDigest(commit);
      await store.putImmutable(folderId,kind:driveCommitKind,
        hash:commitHash,bytes:commit);
      _rememberCommit(commitHash,commit);
    }

    return DriveSyncResult(
      baseline:{...baseline,...resolved},
      notes:notes,folders:folders,tagColors:tagColors,
    );
  }
}
