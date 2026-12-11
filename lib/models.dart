import 'dart:convert';
import 'dart:math';
import 'data/smart_folder_rules.dart';

String uid() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${Random.secure().nextInt(0x7fffffff).toRadixString(36)}';

class SystemFolders {
  static const String all = 'all';
  static const String notes = 'notes';
  static const String quickNotes = 'quick_notes';
  static const String imported = 'imported';
  static const String callRecordings = 'call_recordings';
  static const String deleted = 'deleted';
  static const String recent = 'recent';
  static const String pinned = 'pinned';
  static const String checklist = 'checklist';
  static const String attachments = 'attachments';

  static const Set<String> writableSystemFolders = {
    notes,
    quickNotes,
    imported,
    callRecordings,
  };
}

class Folder {
  String id, name;
  String? parent, rule;
  int order;
  String? sortBy;
  bool? sortAsc;
  String? groupBy; // 'date' | 'tags' | 'none'
  int updated;
  bool removed;

  Folder({
    required this.id,
    required this.name,
    this.parent,
    this.rule,
    this.order = 0,
    this.sortBy,
    this.sortAsc,
    this.groupBy,
    int? updated,
    this.removed = false,
  }) : updated = updated ?? DateTime.now().millisecondsSinceEpoch;

  factory Folder.from(Map<String, dynamic> j) => Folder(
    id: j['id'],
    name: j['name'],
    parent: j['parent'],
    rule: j['rule'],
    order: (j['order'] as num?)?.toInt() ?? 0,
    sortBy: j['sortBy'] as String?,
    sortAsc: j['sortAsc'] as bool?,
    groupBy: j['groupBy'] as String?,
    updated: j['updated'],
    removed: j['removed'] ?? false,
  );

  Map<String, dynamic> json() => {
    'id': id,
    'name': name,
    'parent': parent,
    'rule': rule,
    'order': order,
    if (sortBy != null) 'sortBy': sortBy,
    if (sortAsc != null) 'sortAsc': sortAsc,
    if (groupBy != null) 'groupBy': groupBy,
    'updated': updated,
    'removed': removed,
  };
}

class Note {
  String id, folder, title, tags, cipher;
  String? source;
  bool pinned, locked, purged;
  int created, updated;
  int? openedAt;
  int? deleted;
  List<Map<String, dynamic>> blocks;

  Note({
    required this.id,
    this.folder = 'notes',
    this.title = '',
    this.tags = '',
    this.source,
    this.pinned = false,
    this.locked = false,
    this.cipher = '',
    this.purged = false,
    int? created,
    int? updated,
    this.openedAt,
    this.deleted,
    List<Map<String, dynamic>>? blocks,
  }) : created = created ?? DateTime.now().millisecondsSinceEpoch,
       updated = updated ?? DateTime.now().millisecondsSinceEpoch,
       blocks =
           blocks ??
           [
             {'id': uid(), 'type': 'text', 'text': '', 'marks': <dynamic>[]},
           ];

  factory Note.from(Map<String, dynamic> j) => Note(
    id: j['id'],
    folder: switch (j['folder']) {
      null || 'math_notes' => SystemFolders.notes,
      final String id => id,
      _ => SystemFolders.notes,
    },
    title: j['title'] ?? '',
    tags: j['tags'] ?? '',
    source: j['source'] == 'math' ? null : j['source'] as String?,
    pinned: j['pinned'] ?? false,
    locked: j['locked'] ?? false,
    cipher: j['cipher'] ?? '',
    purged: j['purged'] ?? false,
    created: j['created'],
    updated: j['updated'],
    openedAt: (j['openedAt'] as num?)?.toInt(),
    deleted: j['deleted'],
    blocks: (j['blocks'] as List? ?? [])
        .map((b) => Map<String, dynamic>.from(b))
        .toList(),
  );

  Map<String, dynamic> content() => {
    'title': title,
    'tags': tags,
    'blocks': blocks,
  };

  void loadContent(String value) {
    final j = jsonDecode(value);
    title = j['title'];
    tags = j['tags'];
    blocks = (j['blocks'] as List)
        .map((b) => Map<String, dynamic>.from(b))
        .toList();
  }

  Map<String, dynamic> json() => {
    'id': id,
    'folder': folder,
    'title': locked ? '' : title,
    'tags': locked ? '' : tags,
    if (source != null) 'source': source,
    'pinned': pinned,
    'locked': locked,
    'cipher': cipher,
    'purged': purged,
    'created': created,
    'updated': updated,
    if (openedAt != null) 'openedAt': openedAt,
    'deleted': deleted,
    'blocks': locked ? [] : blocks,
  };

  /// Explicit title if present, otherwise automatically derived from the first non-empty line.
  String get effectiveTitle {
    final trimmed = title.trim();
    if (trimmed.isNotEmpty) return trimmed;
    for (final b in blocks) {
      if (b['type'] == 'text' || b['type'] == 'check') {
        final raw = (b['text'] as String? ?? '').trim();
        if (raw.isNotEmpty) {
          final firstLine = raw
              .split('\n')
              .map((l) => l.trim())
              .firstWhere((l) => l.isNotEmpty, orElse: () => '');
          if (firstLine.isNotEmpty) {
            return firstLine.length > 120
                ? firstLine.substring(0, 120)
                : firstLine;
          }
        }
      }
    }
    return '';
  }

  String get plain => [
    title,
    tags,
    ...blocks.map(
      (b) => switch (b['type']) {
        'table' => (b['cells'] as List).expand((r) => r as List).join(' '),
        'file' => b['name'] ?? '',
        'link' => '${b['title'] ?? ''} ${b['url'] ?? ''}',
        'drawing' => '',
        _ => b['text'] ?? '',
      },
    ),
  ].join(' ');

  String get previewText {
    final eff = effectiveTitle;
    var text = plain.trim();
    if (eff.isNotEmpty && text.startsWith(eff)) {
      text = text.substring(eff.length).trim();
    }
    return text.replaceAll(RegExp(r'\s+'), ' ');
  }

  Set<String> get tagSet {
    final result = TagUtils.extract('$tags $plain');
    // Also recognize bare tag tokens stored explicitly in the `tags` metadata field
    // (e.g., legacy or imported notes where `#` was omitted).
    if (tags.trim().isNotEmpty) {
      for (final part in tags.split(RegExp(r'[\s,;]+'))) {
        final norm = TagUtils.normalize(part);
        if (norm.isNotEmpty) result.add(norm);
      }
    }
    return result;
  }

  bool matchesRule(
    String rule, {
    Map<String, Set<String>>? folderDescendants,
  }) => SmartFolderRule.parse(
    rule,
  ).matches(this, folderDescendants: folderDescendants);
}
