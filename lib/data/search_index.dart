import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import '../database.dart';
import '../models.dart';
import '../platform.dart';
import 'attachment_store.dart';
import 'smart_search.dart';

class SearchHit {
  final Note note;
  final double score;
  final String snippet;
  final String matchSource; // 'title' | 'body' | 'tags' | 'attachment' | 'ocr' | 'filter'
  final String? matchedAttachmentName;

  const SearchHit({
    required this.note,
    required this.score,
    required this.snippet,
    required this.matchSource,
    this.matchedAttachmentName,
  });
}

class OcrCacheEntry {
  final String sha256;
  final String text;
  final String lang;
  final int updatedAt;

  const OcrCacheEntry({
    required this.sha256,
    required this.text,
    required this.lang,
    required this.updatedAt,
  });
}

/// Full-text SQLite FTS5 (with automatic FTS4 / in-memory BM25 fallback) search
/// index, recent-query history store, and throttled background OCR + PDF text
/// layer indexer. Strictly excludes locked and purged notes from all indexing.
class SearchIndex {
  final NoteDatabase db;
  final AttachmentStore attachments;
  final Future<Uint8List?> Function(Map<String, dynamic> block) loadBlockBytes;
  final void Function()? onIndexChanged;

  String _backend = 'memory'; // 'fts5' | 'fts4' | 'memory'
  String get backend => _backend;

  final Map<String, OcrCacheEntry> _ocrCache = {};
  final List<String> _recentQueries = [];
  List<String> get recentQueries => List.unmodifiable(_recentQueries);

  final List<({Note note, Map<String, dynamic> block, String key})> _ocrQueue = [];
  final Set<String> _queuedKeys = {};
  bool _ocrRunning = false;
  bool _disposed = false;
  int get pendingOcrCount => _ocrQueue.length + (_ocrRunning ? 1 : 0);

  SearchIndex({
    required this.db,
    required this.attachments,
    required this.loadBlockBytes,
    this.onIndexChanged,
  });

  Future<void> init(List<Note> notes) async {
    await _detectBackend();
    await _loadOcrCache();
    await _loadSearchHistory();
    await rebuildIndex(notes);
  }

  void dispose() {
    _disposed = true;
    _ocrQueue.clear();
    _queuedKeys.clear();
  }

  Future<void> _detectBackend() async {
    try {
      final rows = await db.query(
        "SELECT sql FROM sqlite_master WHERE name='note_fts'",
      );
      if (rows.isNotEmpty) {
        final sql = rows.first.toLowerCase();
        if (sql.contains('using fts5')) {
          _backend = 'fts5';
          return;
        }
        if (sql.contains('using fts4')) {
          _backend = 'fts4';
          return;
        }
      }
    } catch (_) {}
    _backend = 'memory';
  }

  Future<void> _loadOcrCache() async {
    _ocrCache.clear();
    try {
      final rows = await db.query(
        "SELECT sha256 || char(31) || lang || char(31) || CAST(updated_at AS TEXT) || char(31) || text FROM ocr_cache",
      );
      for (final row in rows) {
        final parts = row.split('\x1f');
        if (parts.length < 4) continue;
        final key = parts[0];
        final lang = parts[1];
        final ts = int.tryParse(parts[2]) ?? 0;
        final text = parts.sublist(3).join('\x1f');
        if (key.isNotEmpty) {
          _ocrCache[key] = OcrCacheEntry(
            sha256: key,
            text: text,
            lang: lang,
            updatedAt: ts,
          );
        }
      }
    } catch (_) {}
  }

  Future<void> _loadSearchHistory() async {
    _recentQueries.clear();
    try {
      final rows = await db.query(
        'SELECT query FROM search_history ORDER BY used_at DESC LIMIT 15',
      );
      for (final q in rows) {
        final trimmed = q.trim();
        if (trimmed.isNotEmpty) _recentQueries.add(trimmed);
      }
    } catch (_) {}
  }

  Future<void> recordSearchQuery(String raw) async {
    final q = raw.trim();
    if (q.length < 2) return;
    _recentQueries.removeWhere((e) => e.toLowerCase() == q.toLowerCase());
    _recentQueries.insert(0, q);
    if (_recentQueries.length > 15) {
      _recentQueries.removeRange(15, _recentQueries.length);
    }
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.execute(
        'INSERT OR REPLACE INTO search_history (query, used_at) VALUES '
        '(${NoteDatabase.quote(q)}, $now)',
      );
      await db.execute(
        'DELETE FROM search_history WHERE query NOT IN '
        '(SELECT query FROM search_history ORDER BY used_at DESC LIMIT 15)',
      );
    } catch (_) {}
    onIndexChanged?.call();
  }

  Future<void> removeSearchQuery(String q) async {
    _recentQueries.remove(q);
    try {
      await db.execute(
        'DELETE FROM search_history WHERE query=${NoteDatabase.quote(q)}',
      );
    } catch (_) {}
    onIndexChanged?.call();
  }

  Future<void> clearSearchHistory() async {
    _recentQueries.clear();
    try {
      await db.execute('DELETE FROM search_history');
    } catch (_) {}
    onIndexChanged?.call();
  }

  /// Returns cached OCR / extracted PDF text for a file block, if available.
  String? cachedTextForBlock(Map<String, dynamic> block) {
    final inline = (block['ocrText'] as String? ?? '').trim();
    if (inline.isNotEmpty) return inline;
    final key = _blockCacheKey(block);
    if (key == null) return null;
    final entry = _ocrCache[key];
    if (entry == null || entry.text.trim().isEmpty) return null;
    return entry.text;
  }

  String? _blockCacheKey(Map<String, dynamic> block) {
    final sha = (block['sha256'] as String? ?? '').trim();
    if (sha.isNotEmpty) return sha;
    final attId = (block['attachmentId'] as String? ?? '').trim();
    if (attId.isNotEmpty) return 'att:$attId';
    return null;
  }

  static bool isOcrSupportedFile(String name) => isImageFile(name);

  static bool isImageFile(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.bmp') ||
        lower.endsWith('.gif');
  }

  ({
    String title,
    String body,
    String tags,
    String attachments,
    String ocrText,
  }) _extractFields(Note note) {
    final bodyParts = <String>[];
    final attNames = <String>[];
    final ocrParts = <String>[];

    for (final b in note.blocks) {
      final type = b['type'] as String? ?? 'text';
      switch (type) {
        case 'table':
          final cells = (b['cells'] as List? ?? const []);
          for (final row in cells) {
            if (row is List) {
              for (final cell in row) {
                final s = '$cell'.trim();
                if (s.isNotEmpty) bodyParts.add(s);
              }
            }
          }
        case 'file':
          final name = (b['name'] as String? ?? '').trim();
          if (name.isNotEmpty) attNames.add(name);
          final cached = cachedTextForBlock(b);
          if (cached != null && cached.isNotEmpty) {
            ocrParts.add(cached);
          }
        case 'link':
          final t = (b['title'] as String? ?? '').trim();
          final u = (b['url'] as String? ?? '').trim();
          final desc = (b['description'] as String? ?? '').trim();
          if (t.isNotEmpty) bodyParts.add(t);
          if (desc.isNotEmpty) bodyParts.add(desc);
          if (u.isNotEmpty) bodyParts.add(u);
        case 'audio':
          final tr = (b['transcript'] as String? ?? '').trim();
          if (tr.isNotEmpty) bodyParts.add(tr);
          final name = (b['name'] as String? ?? '').trim();
          if (name.isNotEmpty) attNames.add(name);
        case 'drawing':
          final caption = (b['caption'] as String? ?? '').trim();
          if (caption.isNotEmpty) bodyParts.add(caption);
        default:
          final txt = (b['text'] as String? ?? '').trim();
          if (txt.isNotEmpty) bodyParts.add(txt);
      }
    }

    final tagStr = {...note.tagSet, if (note.tags.trim().isNotEmpty) note.tags.trim()}.join(' ');
    return (
      title: note.effectiveTitle,
      body: bodyParts.join('\n'),
      tags: tagStr,
      attachments: attNames.join(' '),
      ocrText: ocrParts.join('\n'),
    );
  }

  /// Indexes or removes a single note in SQLite FTS.
  /// Locked and purged notes are strictly removed and NEVER indexed.
  Future<void> indexNote(Note note) async {
    if (_backend == 'memory') return;
    try {
      await db.execute(
        'DELETE FROM note_fts WHERE note_id=${NoteDatabase.quote(note.id)}',
      );
      if (note.locked || note.purged) return;
      final f = _extractFields(note);
      await db.execute(
        'INSERT INTO note_fts (note_id, title, body, tags, attachments, ocr_text) VALUES ('
        '${NoteDatabase.quote(note.id)}, '
        '${NoteDatabase.quote(f.title)}, '
        '${NoteDatabase.quote(f.body)}, '
        '${NoteDatabase.quote(f.tags)}, '
        '${NoteDatabase.quote(f.attachments)}, '
        '${NoteDatabase.quote(f.ocrText)})',
      );
    } catch (_) {}
  }

  Future<void> removeNote(String noteId) async {
    if (_backend == 'memory') return;
    try {
      await db.execute(
        'DELETE FROM note_fts WHERE note_id=${NoteDatabase.quote(noteId)}',
      );
    } catch (_) {}
  }

  Future<void> rebuildIndex(List<Note> notes) async {
    if (_backend == 'memory') return;
    try {
      await db.execute('BEGIN IMMEDIATE');
      await db.execute('DELETE FROM note_fts');
      for (final n in notes) {
        if (n.locked || n.purged) continue;
        final f = _extractFields(n);
        await db.execute(
          'INSERT INTO note_fts (note_id, title, body, tags, attachments, ocr_text) VALUES ('
          '${NoteDatabase.quote(n.id)}, '
          '${NoteDatabase.quote(f.title)}, '
          '${NoteDatabase.quote(f.body)}, '
          '${NoteDatabase.quote(f.tags)}, '
          '${NoteDatabase.quote(f.attachments)}, '
          '${NoteDatabase.quote(f.ocrText)})',
        );
      }
      await db.execute('COMMIT');
    } catch (_) {
      try {
        await db.execute('ROLLBACK');
      } catch (_) {}
    }
  }

  /// Schedules uncached attachments of unlocked notes for throttled background OCR.
  void scheduleBackgroundScan(List<Note> notes) {
    if (_disposed) return;
    for (final n in notes) {
      if (n.locked || n.purged || n.deleted != null) continue;
      enqueueNoteForOcr(n);
    }
  }

  void enqueueNoteForOcr(Note note) {
    if (_disposed || note.locked || note.purged) return;
    for (final b in note.blocks) {
      if (b['type'] != 'file') continue;
      final name = (b['name'] as String? ?? '').trim();
      if (!isOcrSupportedFile(name)) continue;
      final key = _blockCacheKey(b);
      if (key == null) continue;
      if (_ocrCache.containsKey(key) || _queuedKeys.contains(key)) continue;
      _queuedKeys.add(key);
      _ocrQueue.add((note: note, block: b, key: key));
    }
    if (!_ocrRunning && _ocrQueue.isNotEmpty) {
      unawaited(_drainOcrQueue());
    }
  }

  Future<void> _drainOcrQueue() async {
    if (_ocrRunning) return;
    _ocrRunning = true;
    try {
      while (!_disposed && _ocrQueue.isNotEmpty) {
        final job = _ocrQueue.removeAt(0);
        _queuedKeys.remove(job.key);
        if (job.note.locked || job.note.purged) continue;
        if (_ocrCache.containsKey(job.key)) continue;
        try {
          await _processBlockOcr(job.note, job.block, job.key);
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 140));
      }
    } finally {
      _ocrRunning = false;
    }
  }

  /// Explicitly runs (or re-runs with [force]: true) OCR / PDF text extraction
  /// for a single attachment block and returns the extracted text.
  Future<String> recognizeBlockNow(
    Note note,
    Map<String, dynamic> block, {
    bool force = false,
  }) async {
    if (note.locked || note.purged) return '';
    final key = _blockCacheKey(block);
    if (!force && key != null && _ocrCache.containsKey(key)) {
      return _ocrCache[key]!.text;
    }
    return _processBlockOcr(note, block, key);
  }

  Future<String> _processBlockOcr(
    Note note,
    Map<String, dynamic> block,
    String? existingKey,
  ) async {
    final name = (block['name'] as String? ?? '').trim();
    if (!isOcrSupportedFile(name)) return '';
    final bytes = await loadBlockBytes(block);
    if (bytes == null || bytes.isEmpty) return '';

    final key = existingKey ?? sha256.convert(bytes).toString();
    String extracted = '';
    String lang = '';

    if (isImageFile(name)) {
      final res = await Native.ocrImage(base64Encode(bytes));
      extracted = (res['text'] as String? ?? '').trim();
      lang = (res['lang'] as String? ?? '').trim();
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    _ocrCache[key] = OcrCacheEntry(
      sha256: key,
      text: extracted,
      lang: lang,
      updatedAt: now,
    );
    try {
      await db.execute(
        'INSERT OR REPLACE INTO ocr_cache (sha256, text, lang, updated_at) VALUES ('
        '${NoteDatabase.quote(key)}, '
        '${NoteDatabase.quote(extracted)}, '
        '${NoteDatabase.quote(lang)}, '
        '$now)',
      );
    } catch (_) {}

    if (!note.locked && !note.purged) {
      await indexNote(note);
      onIndexChanged?.call();
    }
    return extracted;
  }

  /// Sanitizes user search terms into a safe FTS5/FTS4 prefix MATCH query.
  static String buildFtsMatchQuery(List<String> terms) {
    final tokens = <String>[];
    for (final raw in terms) {
      final clean = raw
          .replaceAll(RegExp(r'["*^():{}[\]\\]'), ' ')
          .trim();
      if (clean.isEmpty) continue;
      for (final sub in clean.split(RegExp(r'\s+'))) {
        if (sub.isNotEmpty) tokens.add('"$sub"*');
      }
    }
    return tokens.join(' ');
  }

  /// Executes a full-text + smart-filter global search across [allNotes].
  /// Returns results ranked by BM25 relevance (when text terms are present)
  /// or by update recency (when filtering by structured criteria only).
  Future<List<SearchHit>> search(
    List<Note> allNotes,
    SmartSearchQuery parsed, {
    int limit = 150,
  }) async {
    final byId = <String, Note>{for (final n in allNotes) n.id: n};

    // Case 1: Only structured filters (e.g., "Созданные сегодня", "С документами", "#work")
    if (parsed.terms.isEmpty) {
      final hits = <SearchHit>[];
      for (final n in allNotes) {
        if (!parsed.matchesStructuredFilters(n)) continue;
        hits.add(
          SearchHit(
            note: n,
            score: n.updated.toDouble(),
            snippet: SearchHighlightHelper.extractSnippet(n.previewText, const []),
            matchSource: 'filter',
          ),
        );
      }
      hits.sort((a, b) {
        if (a.note.pinned != b.note.pinned) return a.note.pinned ? -1 : 1;
        return b.note.updated.compareTo(a.note.updated);
      });
      return hits.take(limit).toList();
    }

    // Case 2: Text query present -> query FTS5/FTS4 first, then merge exact substring matches.
    final scoreById = <String, double>{};
    final matchExpr = buildFtsMatchQuery(parsed.terms);

    if (matchExpr.isNotEmpty && _backend == 'fts5') {
      try {
        final rows = await db.query(
          'SELECT note_id || char(31) || CAST(bm25(note_fts, 0.0, 10.0, 4.0, 6.0, 3.0, 2.0) AS TEXT) '
          'FROM note_fts '
          'WHERE note_fts MATCH ${NoteDatabase.quote(matchExpr)} '
          'ORDER BY bm25(note_fts, 0.0, 10.0, 4.0, 6.0, 3.0, 2.0) '
          'LIMIT $limit',
        );
        for (final row in rows) {
          final sep = row.indexOf('\x1f');
          if (sep <= 0) continue;
          final id = row.substring(0, sep);
          final bm25Val = double.tryParse(row.substring(sep + 1)) ?? 0.0;
          // SQLite bm25() returns more negative values for better matches.
          // Invert to positive relevance score where higher is better.
          scoreById[id] = 1000.0 - bm25Val;
        }
      } catch (_) {}
    } else if (matchExpr.isNotEmpty && _backend == 'fts4') {
      try {
        final rows = await db.query(
          'SELECT note_id FROM note_fts '
          'WHERE note_fts MATCH ${NoteDatabase.quote(matchExpr)} '
          'LIMIT $limit',
        );
        int rank = rows.length;
        for (final id in rows) {
          scoreById[id] = 500.0 + (rank--);
        }
      } catch (_) {}
    }

    // Substring & pure-Dart BM25 fallback (also catches mid-word substrings like "notes" in "MANGOnotes").
    final lowerTerms = parsed.terms.map((t) => t.toLowerCase()).toList();
    for (final n in allNotes) {
      if (!parsed.matchesStructuredFilters(n)) continue;
      if (scoreById.containsKey(n.id)) continue;
      final f = _extractFields(n);
      final combined =
          '${f.title}\n${f.tags}\n${f.body}\n${f.attachments}\n${f.ocrText}'
              .toLowerCase();
      if (lowerTerms.every(combined.contains)) {
        double score = 100.0;
        final tl = f.title.toLowerCase();
        final tg = f.tags.toLowerCase();
        final bl = f.body.toLowerCase();
        final al = f.attachments.toLowerCase();
        final ol = f.ocrText.toLowerCase();
        for (final t in lowerTerms) {
          if (tl.contains(t)) score += 30.0;
          if (tg.contains(t)) score += 18.0;
          if (bl.contains(t)) score += 10.0;
          if (al.contains(t)) score += 8.0;
          if (ol.contains(t)) score += 6.0;
        }
        scoreById[n.id] = score;
      }
    }

    final hits = <SearchHit>[];
    for (final entry in scoreById.entries) {
      final n = byId[entry.key];
      if (n == null || !parsed.matchesStructuredFilters(n)) continue;
      final f = _extractFields(n);
      final matchMeta = _pickBestSnippetAndSource(n, f, parsed.terms);
      hits.add(
        SearchHit(
          note: n,
          score: entry.value,
          snippet: matchMeta.snippet,
          matchSource: matchMeta.source,
          matchedAttachmentName: matchMeta.attachmentName,
        ),
      );
    }

    hits.sort((a, b) {
      final c = b.score.compareTo(a.score);
      if (c != 0) return c;
      return b.note.updated.compareTo(a.note.updated);
    });
    return hits.take(limit).toList();
  }

  ({String snippet, String source, String? attachmentName})
  _pickBestSnippetAndSource(
    Note note,
    ({
      String title,
      String body,
      String tags,
      String attachments,
      String ocrText,
    }) fields,
    List<String> terms,
  ) {
    final inTitle = SearchHighlightHelper.findRanges(fields.title, terms).isNotEmpty;
    final inBody = SearchHighlightHelper.findRanges(fields.body, terms).isNotEmpty;
    final inTags = SearchHighlightHelper.findRanges(fields.tags, terms).isNotEmpty;
    final inAtt = SearchHighlightHelper.findRanges(fields.attachments, terms).isNotEmpty;
    final inOcr = SearchHighlightHelper.findRanges(fields.ocrText, terms).isNotEmpty;

    if (inBody) {
      return (
        snippet: SearchHighlightHelper.extractSnippet(fields.body, terms),
        source: inTitle ? 'title' : 'body',
        attachmentName: null,
      );
    }
    if (inOcr) {
      String? matchedName;
      for (final b in note.blocks) {
        if (b['type'] != 'file') continue;
        final txt = cachedTextForBlock(b);
        if (txt != null && SearchHighlightHelper.findRanges(txt, terms).isNotEmpty) {
          matchedName = b['name'] as String?;
          return (
            snippet: SearchHighlightHelper.extractSnippet(txt, terms),
            source: 'ocr',
            attachmentName: matchedName,
          );
        }
      }
      return (
        snippet: SearchHighlightHelper.extractSnippet(fields.ocrText, terms),
        source: 'ocr',
        attachmentName: matchedName,
      );
    }
    if (inAtt) {
      String? matchedName;
      for (final b in note.blocks) {
        if (b['type'] != 'file') continue;
        final name = b['name'] as String? ?? '';
        if (SearchHighlightHelper.findRanges(name, terms).isNotEmpty) {
          matchedName = name;
          break;
        }
      }
      return (
        snippet: SearchHighlightHelper.extractSnippet(fields.attachments, terms),
        source: 'attachment',
        attachmentName: matchedName,
      );
    }
    if (inTags) {
      return (
        snippet: SearchHighlightHelper.extractSnippet(fields.tags, terms),
        source: 'tags',
        attachmentName: null,
      );
    }
    return (
      snippet: SearchHighlightHelper.extractSnippet(
        fields.body.isNotEmpty ? fields.body : fields.title,
        terms,
      ),
      source: inTitle ? 'title' : 'body',
      attachmentName: null,
    );
  }
}
