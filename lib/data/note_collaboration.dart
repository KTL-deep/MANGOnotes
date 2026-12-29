import 'dart:async';
import 'dart:convert';

import '../library.dart';
import '../models.dart';
import '../platform.dart';
import 'collaboration_api.dart';

enum CollaborationIssue { offline, unsupported, conflictCopy, accessEnded }

class SharedNoteLink {
  final CollaborationAddress address;
  final String? editToken;
  final String sealedCredentials;
  CollaborationRevision base;

  SharedNoteLink(
    this.address,
    this.editToken,
    this.sealedCredentials,
    this.base,
  );

  bool get isOwner => editToken != null;

  String? get invitation {
    final token = editToken;
    return token == null
        ? null
        : CollaborationAddress(address.server, address.id, token).invitation;
  }
}

/// Stores device-local links separately from notes and their WebDAV payloads.
class NoteCollaboration {
  static const _setting = 'noteCollaborationV1';
  final Library library;
  final void Function(String noteId, CollaborationIssue issue) onIssue;
  final void Function(String? noteId) onChanged;
  final CollaborationApi _api = CollaborationApi();
  final _links = <String, SharedNoteLink>{};
  final _issues = <String, CollaborationIssue>{};
  late final Future<void> _loaded;
  Future<void> _queue = Future.value();
  Timer? _timer;
  bool _pollQueued = false;
  bool _closed = false;
  bool _updatePaused = false;

  NoteCollaboration(
    this.library, {
    required this.onIssue,
    required this.onChanged,
  }) {
    _loaded = library.dataDirectory.isEmpty ? Future.value() : _load();
    if (library.dataDirectory.isNotEmpty) {
      poll();
      _timer = Timer.periodic(const Duration(seconds: 3), (_) => poll());
    }
  }

  SharedNoteLink? linkFor(Note note) => _links[note.id];
  CollaborationIssue? issueFor(Note note) => _issues[note.id];

  Future<void> _load() async {
    final saved = await library.db.getSetting(_setting);
    if (saved == null) return;
    final links = jsonDecode(saved) as Map<String, dynamic>;
    final loaded = <String, SharedNoteLink>{};
    for (final entry in links.entries) {
      final record = entry.value as Map<String, dynamic>;
      final sealed = record['credentials'] as String;
      final secret = await Native.unprotectSecret(sealed);
      if (secret == null) {
        throw StateError(
          library.t(
            'Shared notes could not be unlocked on this device.',
            'Не удалось открыть доступ к общим заметкам на этом устройстве.',
          ),
        );
      }
      final credentials = jsonDecode(secret) as Map<String, dynamic>;
      loaded[entry.key] = SharedNoteLink(
        CollaborationAddress.parse(credentials['address'] as String),
        credentials['editToken'] as String?,
        sealed,
        CollaborationRevision(
          record['revision'] as int,
          validateCollaborationContent(
            record['content'] as Map<String, dynamic>,
          ),
        ),
      );
    }
    if (!_closed) {
      _links.addAll(loaded);
      onChanged(null);
    }
  }

  Future<void> _save() => library.saveCollaborationState(
    _setting,
    jsonEncode({
      for (final entry in _links.entries)
        entry.key: {
          'credentials': entry.value.sealedCredentials,
          'revision': entry.value.base.number,
          'content': entry.value.base.content,
        },
    }),
  );

  /// Stop new collaboration work; finish queued work before installation.
  Future<bool> beginUpdateHandoff() async {
    if (_closed || _updatePaused) return false;
    _updatePaused = true;
    try {
      await _loaded.timeout(const Duration(seconds: 5));
      await _queue.timeout(const Duration(seconds: 5));
      if (_closed) return false;
      return true;
    } catch (_) {
      _updatePaused = false;
      return false;
    }
  }
  void endUpdateHandoff() {
    if (!_updatePaused) return;
    _updatePaused = false;
    poll();
  }

  Future<T> _run<T>(Future<T> Function() action) {
    if (_updatePaused) return Future.error(StateError('Update handoff in progress.'));
    final result = _queue.then((_) async {
      await _loaded;
      if (_closed) throw StateError('Note collaboration is closed.');
      return action();
    });
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<SharedNoteLink> _link(
    CollaborationAddress address,
    String? editToken,
    CollaborationRevision revision,
  ) async {
    final sealed = await Native.protectSecret(
      jsonEncode({'address': address.invitation, 'editToken': editToken}),
    );
    return SharedNoteLink(address, editToken, sealed, revision);
  }

  Future<void> _attach(Note note, SharedNoteLink link) async {
    final previous = _links[note.id];
    _links[note.id] = link;
    try {
      await _save();
    } catch (_) {
      if (previous == null) {
        _links.remove(note.id);
      } else {
        _links[note.id] = previous;
      }
      rethrow;
    }
  }

  Future<SharedNoteLink> share(Note note, Uri server, String creationKey) =>
      _run(() async {
        final existing = linkFor(note);
        if (existing != null) return existing;
        if (note.locked || note.deleted != null || note.purged) {
          throw StateError(
            library.t(
              'Only an unlocked, active note can be shared.',
              'Поделиться можно только активной заметкой без защиты.',
            ),
          );
        }
        final content = validateCollaborationContent(note.content());
        final created = await _api.create(server, creationKey, content);
        try {
          final link = await _link(
            created.address,
            created.editToken,
            created.revision,
          );
          await _attach(note, link);
          return link;
        } catch (_) {
          await _api.revoke(created.address);
          rethrow;
        }
      });

  Future<Note> join(CollaborationAddress invitation) => _run(() async {
    final revision = await _api.get(invitation);
    for (final note in library.notes) {
      final existing = linkFor(note);
      if (existing != null &&
          existing.address.server == invitation.server &&
          existing.address.id == invitation.id &&
          !note.purged) {
        if (!existing.isOwner && existing.address.token != invitation.token) {
          await _attach(note, await _link(invitation, null, existing.base));
        }
        if (note.deleted != null) library.restore(note);
        return note;
      }
    }
    final link = await _link(invitation, null, revision);
    final note = _newLocalNote(revision.content);
    await library.flush();
    if (library.saveFailed) throw StateError(library.status);
    await _attach(note, link);
    return note;
  });

  Note _newLocalNote(Map<String, dynamic> content, {String folder = 'notes'}) {
    final note = Note(id: uid(), folder: folder);
    note.loadContent(jsonEncode(content));
    library.notes.add(note);
    library.changed(note);
    return note;
  }

  Future<void> stop(Note note) => _run(() async {
    final link = linkFor(note);
    if (link == null) return;
    if (link.isOwner) await _api.revoke(link.address);
    await _detach(note.id);
  });

  Future<void> _detach(String noteId) async {
    final link = _links.remove(noteId);
    try {
      await _save();
      _issues.remove(noteId);
    } catch (_) {
      if (link != null) _links[noteId] = link;
      rethrow;
    }
  }

  void poll() {
    if (_closed || _updatePaused || _pollQueued) return;
    _pollQueued = true;
    unawaited(
      _run(() async {
        for (final entry in _links.entries.toList()) {
          if (_closed) return;
          try {
            final note = library.notes
                .where((n) => n.id == entry.key)
                .firstOrNull;
            if (note == null ||
                note.purged ||
                note.locked ||
                (note.deleted != null && entry.value.isOwner)) {
              if (entry.value.isOwner) await _api.revoke(entry.value.address);
              await _detach(entry.key);
              if (!_closed) onChanged(null);
            } else if (note.deleted == null) {
              await _sync(note, entry.value);
            }
          } on CollaborationException catch (error) {
            if (error.statusCode == 404 ||
                error.statusCode == 401 ||
                error.statusCode == 403) {
              await _detach(entry.key);
              if (!_closed) onIssue(entry.key, CollaborationIssue.accessEnded);
            } else if (error.statusCode == 413) {
              _report(entry.key, CollaborationIssue.unsupported);
            } else {
              _report(entry.key, CollaborationIssue.offline);
            }
          } on FormatException {
            _report(entry.key, CollaborationIssue.unsupported);
          } catch (_) {
            _report(entry.key, CollaborationIssue.offline);
          }
        }
      }).then<void>((_) {}, onError: (Object _, StackTrace _) {}).whenComplete(
        () {
          _pollQueued = false;
        },
      ),
    );
  }

  void _report(String noteId, CollaborationIssue issue) {
    if (_closed || _issues[noteId] == issue) return;
    _issues[noteId] = issue;
    onIssue(noteId, issue);
  }

  Future<void> _sync(Note note, SharedNoteLink link) async {
    final remote = await _api.get(link.address);
    if (_closed ||
        !library.notes.contains(note) ||
        note.locked ||
        note.deleted != null ||
        note.purged)
      return;
    final local = validateCollaborationContent(note.content());
    final base = link.base;
    if (remote.number < base.number ||
        (remote.number == base.number &&
            !_same(remote.content, base.content))) {
      throw const CollaborationException(
        'The server returned an older note state.',
      );
    }
    if (_same(local, remote.content)) {
      if (base.number != remote.number) await _advance(link, remote);
    } else if (base.number == remote.number) {
      final result = await _api.put(link.address, base.number, local);
      if (result.conflict) return; // Refetch against the same base next time.
      if (!_closed) await _advance(link, result.revision);
    } else {
      final merged = _same(local, base.content)
          ? remote.content
          : mergeSharedNote(base.content, local, remote.content);
      if (merged == null) {
        _newLocalNote({
          ...local,
          'title':
              '${note.effectiveTitle} ${library.t('(conflict copy)', '(копия с конфликтом)')}',
        }, folder: note.folder);
      }
      final replacement = merged ?? remote.content;
      if (!_same(local, replacement)) {
        note.loadContent(jsonEncode(replacement));
        onChanged(note.id);
        library.changed(note);
        await library.flush();
        if (library.saveFailed) throw StateError(library.status);
      }
      await _advance(link, remote);
      if (merged == null && !_closed)
        onIssue(note.id, CollaborationIssue.conflictCopy);
    }
    if (_issues.remove(note.id) != null && !_closed) onChanged(null);
  }

  Future<void> _advance(
    SharedNoteLink link,
    CollaborationRevision revision,
  ) async {
    final previous = link.base;
    link.base = revision;
    try {
      await _save();
    } catch (_) {
      link.base = previous;
      rethrow;
    }
  }

  void dispose() {
    _closed = true;
    _timer?.cancel();
    _api.close();
  }
}

bool _same(Object? left, Object? right) =>
    jsonEncode(left) == jsonEncode(right);

/// Merges edits to different fields or blocks. Two divergent edits to the same
/// block (or two incompatible block order changes) need a separate local copy.
Map<String, dynamic>? mergeSharedNote(
  Map<String, dynamic> base,
  Map<String, dynamic> local,
  Map<String, dynamic> remote,
) {
  const conflict = Object();
  Object? choose(Object? old, Object? here, Object? there) {
    if (_same(here, there) || _same(there, old)) return here;
    if (_same(here, old)) return there;
    return conflict;
  }

  Map<String, dynamic> byId(Map<String, dynamic> content) => {
    for (final block in content['blocks'] as List) block['id'] as String: block,
  };

  final title = choose(base['title'], local['title'], remote['title']);
  final tags = choose(base['tags'], local['tags'], remote['tags']);
  final old = byId(base), here = byId(local), there = byId(remote);
  final order = choose(
    old.keys.toList(),
    here.keys.toList(),
    there.keys.toList(),
  );
  if (title == conflict || tags == conflict || order == conflict) return null;
  final blocks = <dynamic>[];
  for (final id in {...(order as List<String>), ...old.keys}) {
    final block = choose(old[id], here[id], there[id]);
    if (block == conflict) return null;
    if (block != null) blocks.add(block);
  }
  return {'title': title, 'tags': tags, 'blocks': blocks};
}
