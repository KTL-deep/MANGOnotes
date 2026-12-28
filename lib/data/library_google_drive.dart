part of '../library.dart';

/// Google Drive is an explicitly selected alternative provider, never a
/// bridge between cloud accounts. Account IDs and folder IDs stay local;
/// OAuth secrets are supplied only by the platform credential service.
extension GoogleDriveLibrary on Library {
  String _driveScope(String accountId) => dav.davDigest(utf8.encode(accountId));
  String _driveRootKey(String accountId) => '${mangoDriveQaMode?'driveQaRoot':'driveRoot'}:${_driveScope(accountId)}';
  String _drivePendingKey(String accountId) => '${mangoDriveQaMode?'driveQaPendingRoot':'drivePendingRoot'}:${_driveScope(accountId)}';
  String _driveBaselineKey(String accountId,String folderId) =>
      '${mangoDriveQaMode?'driveQaV1':'driveV1'}:${dav.davDigest(utf8.encode(jsonEncode([accountId,folderId])))}';

  Future<void> _loadGoogleDriveConfig() async {
    final provider=await db.getSetting('syncProvider');
    syncProvider=const {'webdav','googleDrive','none'}.contains(provider)
        ?provider!:(mangoDriveQaMode?'none':'webdav');
    if(mangoDriveQaMode && syncProvider=='webdav')syncProvider='none';
    _syncProviderChoicePending=(await db.getSetting('syncProviderChoicePending'))=='true';
    // An incompatible upgrade is an offline transition, never a cloud
    // migration. Persist both values atomically, before startup/edit sync can
    // execute. A later Standard install must not resume Drive automatically
    // if the choice was never resolved. Keep account, folder, auth, histories,
    // settings and all notes intact.
    if(!googleDriveAvailable && syncProvider=='googleDrive') {
      syncProvider='none';
      _syncProviderChoicePending=true;
      await _writeWebDavSettings({
        'syncProvider':'none',
        'syncProviderChoicePending':'true',
      });
    }
    if(syncProviderChoicePending)syncProvider='none';
    final id=await db.getSetting('googleDriveAccountId');
    final email=await db.getSetting('googleDriveAccountEmail');
    final folder=await db.getSetting('googleDriveFolderId');
    if(id!=null && id.isNotEmpty && email!=null && folder!=null && folder.isNotEmpty) {
      googleDriveAccount=DriveAccount(id,email);
      googleDriveFolderId=folder;
    }
    googleDriveHasHistory=hasGoogleDriveConfig || (await db.getSetting('googleDriveHasHistory'))=='true';
    googleDriveSyncOnStartup=(await db.getSetting('googleDriveSyncOnStartup')??'true')!='false';
    googleDriveSyncOnEdit=(await db.getSetting('googleDriveSyncOnEdit')??'true')!='false';
    if(syncProvider=='googleDrive' && !hasGoogleDriveConfig) {
      // Do not fall back to another cloud automatically on an incomplete or
      // interrupted setup. The user must explicitly choose a provider.
      syncProvider='none';
    }
  }

  Future<void> _loadDriveTagVersions() async {
    const prefix='driveTagVersion:';
    final entries=await db.query(
      "SELECT id || ':' || value FROM settings WHERE id GLOB '${prefix}*'");
    _driveTagVersions.clear();
    for(final entry in entries) {
      final split=entry.lastIndexOf(':');
      if(split!=prefix.length+64)continue;
      final version=int.tryParse(entry.substring(split+1));
      if(version!=null && version>=0) {
        _driveTagVersions['${TagTone.preferencePrefix}${entry.substring(prefix.length,split)}']=version;
      }
    }
  }

  DriveRecord? _driveTagRecord(String preferenceKey) {
    final tone=_tagColors[preferenceKey];
    final version=_driveTagVersions[preferenceKey];
    if(tone==null && version==null)return null;
    return {
      'id':preferenceKey.substring(TagTone.preferencePrefix.length),
      'tone':tone?.name,
      'updated':version??0,
    };
  }

  void _requireGoogleDriveAvailable() {
    if(!googleDriveAvailable) {
      throw StateError(t('Google Drive is unavailable in Mango Voice.',
          'Google Диск недоступен в Mango Voice.'));
    }
  }

  DriveSyncStore _driveStore(DriveAccount account) {
    _requireGoogleDriveAvailable();
    return _driveStoreFactory?.call(account) ?? GoogleDriveApi(
      expectedAccountId:account.id,
      accessToken:({required bool forceRefresh})=>googleDriveAuth.accessToken(
        expectedAccountId:account.id,forceRefresh:forceRefresh),
      loadPendingRootId:()async {
        final saved=await db.getSetting(_drivePendingKey(account.id));
        return saved?.isNotEmpty==true?saved:null;
      },
      savePendingRootId:(id)=>saveCollaborationState(_drivePendingKey(account.id),id??''),
    );
  }

  void _resetSyncStatusForProvider() {
    stopSync();
    _pendingEditSync=false;
    lastSyncedAt=null;
    lastSyncError='';
    _driveAuthPaused=false;
    _driveRetryAt=null;
    _webDavAuthPaused=false;
    _webDavRetryAt=null;
    _syncedDriveRevision=-1;
    _driveCommitCache.clear();
    _syncedWebDavRevision=-1;
  }

  /// Uses a staged OAuth candidate. The actual account is shown for explicit
  /// approval before any cloud folder creation or note transfer. Connecting
  /// another provider never revokes or deletes the previous cloud library.
  Future<void> connectGoogleDrive({
    bool chooseAccount=false,
    Future<bool> Function(DriveAccount account)? confirmAccount,
  }) async {
    _requireGoogleDriveAvailable();
    if(syncing || changingSyncProvider) {
      throw StateError(t('Sync is already running.','Обмен уже идёт.'));
    }
    _connectingGoogleDrive=true;
    _notifyDriveListeners();
    var activated=false;
    try {
      final candidate=await googleDriveAuth.connect(chooseAccount:chooseAccount);
      if(candidate==null)return;
      final same=syncProvider=='googleDrive' &&
          googleDriveAccount?.id==candidate.id && hasGoogleDriveConfig;
      if(confirmAccount!=null) {
        if(!await confirmAccount(candidate))return;
      } else if(!same) {
        throw StateError(t('Confirm the selected Google account before connecting.',
            'Подтвердите выбранный аккаунт Google перед подключением.'));
      }

      // Keep bindings per account even across sign-out/account switch. A
      // removed remote folder must not silently become a new empty library.
      final savedRoot=await db.getSetting(_driveRootKey(candidate.id));
      final expectedRoot=savedRoot?.isNotEmpty==true ? savedRoot :
          (googleDriveAccount?.id==candidate.id ? googleDriveFolderId : null);
      final root=await _driveStore(candidate).ensureRoot(expectedFolderId:expectedRoot);
      if(root.isEmpty || (expectedRoot!=null && root!=expectedRoot)) {
        throw const FormatException('Google Drive folder identity changed.');
      }
      // If credentials persist but SQLite fails, an earlier provider remains
      // selected. The auth service refuses a mismatched account ID, so no
      // transfer can ever target an unintended account.
      await googleDriveAuth.commitConnection(candidate.id);
      await _writeWebDavSettings({
        'googleDriveAccountId':candidate.id,
        'googleDriveAccountEmail':candidate.email,
        'googleDriveFolderId':root,
        'googleDriveHasHistory':'true',
        _driveRootKey(candidate.id):root,
        _drivePendingKey(candidate.id):root,
        'syncProvider':'googleDrive',
        if(syncProviderChoicePending)'syncProviderChoicePending':'false',
        'googleDriveSyncOnStartup':googleDriveSyncOnStartup.toString(),
        'googleDriveSyncOnEdit':googleDriveSyncOnEdit.toString(),
      });
      _resetSyncStatusForProvider();
      googleDriveAccount=candidate;
      googleDriveFolderId=root;
      googleDriveHasHistory=true;
      syncProvider='googleDrive';
      _syncProviderChoicePending=false;
      activated=true;
    } finally {
      try {
        if(!activated) await googleDriveAuth.discardConnection();
      } finally {
        _connectingGoogleDrive=false;
        _notifyDriveListeners();
        _resumePendingWebDavSync();
      }
    }
    // A confirmed initial connection may start exchange. Setup/authorization
    // alone does not write any records, and cancellation never changes scope.
    if(activated) await syncActiveProvider();
  }

  /// Explicit selection only. Inactive credentials are retained but no
  /// background operation on them is scheduled. UI confirmation is required
  /// before selecting a different saved cloud destination.
  Future<void> setActiveSyncProvider(String provider) async {
    if(provider=='googleDrive')_requireGoogleDriveAvailable();
    if(mangoDriveQaMode && provider=='webdav') {
      throw StateError('WebDAV is disabled in the isolated Google Drive test build.');
    }
    if(!const {'webdav','googleDrive','none'}.contains(provider)) {
      throw ArgumentError('Unknown sync provider.');
    }
    if(syncing || changingSyncProvider) {
      throw StateError(t('Sync is already running.','Обмен уже идёт.'));
    }
    if(provider==syncProvider && !syncProviderChoicePending)return;
    if(provider=='webdav' && !hasWebDavConfig ||
        provider=='googleDrive' && !hasGoogleDriveConfig) {
      throw StateError(t('Set up this sync provider first.',
          'Сначала настройте этот способ синхронизации.'));
    }
    _switchingSyncProvider=true;
    _notifyDriveListeners();
    try {
      await _writeWebDavSettings({
        'syncProvider':provider,
        if(syncProviderChoicePending)'syncProviderChoicePending':'false',
      });
      _resetSyncStatusForProvider();
      syncProvider=provider;
      _syncProviderChoicePending=false;
    } finally {
      _switchingSyncProvider=false;
      _notifyDriveListeners();
    }
  }

  Future<void> saveGoogleDrivePreferences({
    bool? syncOnStartup,
    bool? syncOnEdit,
  }) async {
    _requireGoogleDriveAvailable();
    if(changingSyncProvider || syncing)throw StateError('Sync is already running.');
    await _writeWebDavSettings({
      if(syncOnStartup!=null)'googleDriveSyncOnStartup':syncOnStartup.toString(),
      if(syncOnEdit!=null)'googleDriveSyncOnEdit':syncOnEdit.toString(),
    });
    if(syncOnStartup!=null)googleDriveSyncOnStartup=syncOnStartup;
    if(syncOnEdit!=null) {
      googleDriveSyncOnEdit=syncOnEdit;
      if(syncProvider=='googleDrive' && !syncOnEdit) {
        _editSyncTimer?.cancel();
        _editSyncTimer=null;
        _pendingEditSync=false;
      }
    }
    _notifyDriveListeners();
  }

  Future<void> disconnectGoogleDrive() async {
    _requireGoogleDriveAvailable();
    if(syncing || changingSyncProvider)throw StateError('Sync is already running.');
    _connectingGoogleDrive=true;
    try {
      await _writeWebDavSettings({
        'googleDriveAccountId':'',
        'googleDriveAccountEmail':'',
        'googleDriveFolderId':'',
        if(syncProvider=='googleDrive')'syncProvider':'none',
      });
      if(syncProvider=='googleDrive') {
        _resetSyncStatusForProvider();
        syncProvider='none';
      }
      googleDriveAccount=null;
      googleDriveFolderId=null;
      await googleDriveAuth.disconnect();
    } finally {
      _connectingGoogleDrive=false;
      _notifyDriveListeners();
      _resumePendingWebDavSync();
    }
  }

  Future<void> syncActiveProvider() async {
    if(syncProviderChoicePending || syncing || changingSyncProvider)return;
    if(syncProvider=='webdav' && hasWebDavConfig) {
      await sync(webDavUrl,webDavUser,webDavPassword);
    } else if(googleDriveAvailable && syncProvider=='googleDrive' && hasGoogleDriveConfig) {
      await _syncGoogleDrive();
    }
  }

  Future<void> _syncGoogleDrive() async {
    final account=googleDriveAccount;
    final folder=googleDriveFolderId;
    if(!googleDriveAvailable || syncProviderChoicePending ||
        account==null || folder==null || syncProvider!='googleDrive' ||
        syncing || changingSyncProvider)return;
    if(_driveRetryAt?.isAfter(DateTime.now())??false) {
      throw StateError(t('Google Drive is temporarily rate limited. Try again later.',
          'Google Диск временно ограничил запросы. Повторите позже.'));
    }
    final localRevision=_localWebDavRevision;
    syncing=true;
    _notifyDriveListeners();
    try {
      await flush();
      if(saveFailed)throw StateError(t('Retry saving locally before syncing.',
          'Сначала повторите сохранение на устройстве.'));
      final store=_driveStore(account);
      final verified=await store.ensureRoot(expectedFolderId:folder);
      if(verified!=folder)throw const FormatException('Google Drive folder identity changed.');

      final local=<String,DriveRecord>{};
      final protected=<String>{};
      final refs=<String,(String?,String?)>{};
      for(final n in notes) {
        if(n.locked) {
          protected.add('n:${n.id}');
          continue;
        }
        final portable=dav.portableNote(Library._cloneJson(n.json()) as Map<String,dynamic>);
        local['n:${n.id}']=portable;
        if(!n.purged) {
          final blocks=portable['blocks'] as List;
          for(var i=0;i<blocks.length;i++) {
            final b=blocks[i] as Map;
            if(b['type']=='file') {
              final original=n.blocks[i];
              refs[b['sha256'] as String]=(original['relPath'] as String?,original['data'] as String?);
            }
          }
        }
      }
      for(final f in folders) {
        local['f:${f.id}']=f.json();
      }
      // The preference keys are SHA-256 hashes, never plaintext tag labels.
      for(final key in {..._tagColors.keys,..._driveTagVersions.keys}) {
        final r=_driveTagRecord(key);
        if(r!=null)local['t:${r['id']}']=r;
      }

      final key=_driveBaselineKey(account.id,folder);
      final saved=await db.getSetting(key);
      final previous=saved==null||saved.isEmpty?<String,String>{}:
          GoogleDriveSync.parseBaseline(jsonDecode(saved));
      void assertCanWrite() {
        if(!googleDriveAvailable || syncProviderChoicePending ||
            syncProvider!='googleDrive' || googleDriveAccount?.id!=account.id ||
            googleDriveFolderId!=folder) {
          throw StateError('Google Drive connection changed during sync.');
        }
        if(notes.any((n)=>n.locked && local.containsKey('n:${n.id}'))) {
          throw StateError(t('A note was protected while syncing. Retry safely.',
              'Заметка была защищена во время обмена. Повторите синхронизацию.'));
        }
      }
      final result=await GoogleDriveSync(store,commitCache:_driveCommitCache).sync(
        folderId:folder,local:local,protected:protected,baseline:previous,
        assertCanWrite:assertCanWrite,
        readAttachment:(hash)async {
          final ref=refs[hash];
          final data=ref?.$2 ??
              (ref?.$1==null?null:await attachments.readBase64(ref!.$1!));
          if(data==null)throw const FileSystemException('Attachment not available locally.');
          return base64Decode(data);
        },
      );
      assertCanWrite();
      if(result.notes.isNotEmpty || result.folders.isNotEmpty) {
        await merge({
          'format':'folio','version':1,
          'notes':result.notes,'folders':result.folders,
        },webDavExpected:local);
      }
      // If a concurrent in-app edit was not accepted, keep the old causal
      // baseline; a future run merges that edit instead of silently dropping it.
      void retainPrevious(String id) {
        final old=previous[id];
        if(old==null)result.baseline.remove(id);else result.baseline[id]=old;
      }
      for(final n in result.notes) {
        final id=n['id'];
        final now=notes.where((v)=>v.id==id).firstOrNull;
        if(now==null || now.locked ||
            !dav.sameDav(dav.portableNote(now.json()),dav.portableNote(n))) {
          retainPrevious('n:$id');
        }
      }
      for(final f in result.folders) {
        final id=f['id'];
        final now=folders.where((v)=>v.id==id).firstOrNull;
        if(!dav.sameDav(now?.json(),f))retainPrevious('f:$id');
      }
      if(result.tagColors.isNotEmpty) {
        // A single queued SQL statement persists all accepted tone versions.
        // Changes to a tone while network I/O was pending win locally until
        // merged by the next run, just like edits to notes.
        await _enqueue(()async {
          final accepted=<String,DriveRecord>{},settings=<String,String>{};
          for(final tone in result.tagColors) {
            final id=tone['id'] as String;
            final pref='${TagTone.preferencePrefix}$id';
            if(!dav.sameDav(_driveTagRecord(pref),local['t:$id'])) {
              retainPrevious('t:$id');
              continue;
            }
            accepted[pref]=tone;
            settings[pref]=(tone['tone'] as String?)??'';
            settings['driveTagVersion:$id']=tone['updated'].toString();
          }
          if(settings.isNotEmpty) {
            final values=settings.entries.map((e)=>
                '(${NoteDatabase.quote(e.key)},${NoteDatabase.quote(e.value)})').join(',');
            await db.execute('INSERT OR REPLACE INTO settings VALUES $values');
            for(final e in accepted.entries) {
              final id=e.value['tone'] as String?;
              final tone=id==null?null:TagTone.fromId(id);
              if(tone==null)_tagColors.remove(e.key);else _tagColors[e.key]=tone;
              _driveTagVersions[e.key]=e.value['updated'] as int;
            }
          }
        },affectSaveState:false);
      }
      await saveCollaborationState(key,jsonEncode(result.baseline));
      _syncedDriveRevision=localRevision;
      lastSyncedAt=DateTime.now().millisecondsSinceEpoch;
      lastSyncError='';
      _driveAuthPaused=false;
      _driveRetryAt=null;
    } catch(e) {
      if(e is DriveApiException) {
        if(e.retryAfter!=null) {
          _driveRetryAt=e.retryAfter;
        } else if(e.status==401 || e.status==403) {
          _driveAuthPaused=true;
        }
      } else if(e is DriveAuthException && e.requiresReauth) {
        _driveAuthPaused=true;
      }
      lastSyncError=googleDriveDiagnostic(e,russian:ru);
      rethrow;
    } finally {
      syncing=false;
      _notifyDriveListeners();
      _resumePendingWebDavSync();
    }
  }
}
