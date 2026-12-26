import '../models.dart';

enum NoteGroupingCriterion { created, updated, title, tag, folder }

typedef NoteGrouping = ({NoteGroupingCriterion criterion, bool ascending});

const validGroupingModes = {
  'date', 'tags', 'none', 'created', 'updated', 'title', 'tag', 'folder',
};

NoteGroupingCriterion? explicitGrouping(String mode) =>
    NoteGroupingCriterion.values.where((c) => c.name == mode).firstOrNull;

/// Old profiles retain their previous rendering until the user applies a
/// choice in the new dialog. The initial radio option maps their existing
/// sort and grouping to the nearest new criterion.
NoteGroupingCriterion legacyGrouping(String mode, String sort) =>
    explicitGrouping(mode) ??
    (mode == 'tags'
      ? NoteGroupingCriterion.tag
      : switch (sort) {
          'created' => NoteGroupingCriterion.created,
          'title' => NoteGroupingCriterion.title,
          _ => NoteGroupingCriterion.updated,
        });

/// Preserve the existing Mango primary-tag convention: first normalized
/// tag in alphabetical order, including inline tags, never protected data.
String primaryNoteTag(Note note) {
  if (note.locked) return '';
  final tags = note.tagSet.toList()..sort();
  return tags.firstOrNull ?? '';
}

String visibleNoteTitle(Note note) => note.locked ? '' : note.effectiveTitle;

String noteInitial(Note note) {
  final title=visibleNoteTitle(note).trim();
  if (title.isEmpty) return '';
  // A meaningful first character; punctuation-only and absent titles have
  // a distinct group. Unicode letters and digits include Cyrillic.
  final first=RegExp(r'[\p{L}\p{N}]',unicode:true).firstMatch(title);
  return first?.group(0)?.toUpperCase() ?? '';
}

/// Real folder identity, with missing/removed/system inbox folders grouped
/// together. Different folders with identical names never merge.
Folder? noteGroupingFolder(Note note, List<Folder> folders) =>
  folders.where((f) => f.id==note.folder && f.id!=SystemFolders.notes &&
    !f.removed && f.rule==null).firstOrNull;

String folderGroupingLabel(Folder folder, List<Folder> folders) {
  final names=<String>[folder.name];
  final seen=<String>{folder.id};
  var parent=folder.parent;
  while(parent!=null && seen.add(parent)) {
    final f=folders.where((f)=>f.id==parent && !f.removed).firstOrNull;
    if(f==null) break;
    names.insert(0,f.name);
    parent=f.parent;
  }
  return names.join(' / ');
}

/// Sort group and member order coherently. Empty tag/folder/title groups
/// remain last in either direction, and pinned notes remain a leading group.
List<Note> orderGroupedNotes(List<Note> notes, List<Folder> folders,
    NoteGrouping grouping) {
  final direction=grouping.ascending?1:-1;
  int optionalKey(String a,String b) {
    if(a.isEmpty!=b.isEmpty) return a.isEmpty?1:-1;
    return a.toLowerCase().compareTo(b.toLowerCase())*direction;
  }
  int byTitle(Note a,Note b) => optionalKey(visibleNoteTitle(a),visibleNoteTitle(b));
  final tagKeys=<String,String>{};
  final initials=<String,String>{};
  final folderKeys=<String,Folder?>{};
  final folderLabels=<String,String>{};
  for(final n in notes) {
    if(grouping.criterion==NoteGroupingCriterion.tag) tagKeys[n.id]=primaryNoteTag(n);
    if(grouping.criterion==NoteGroupingCriterion.title) initials[n.id]=noteInitial(n);
    if(grouping.criterion==NoteGroupingCriterion.folder) {
      final f=noteGroupingFolder(n,folders);
      folderKeys[n.id]=f;
      if(f!=null) folderLabels.putIfAbsent(f.id,()=>folderGroupingLabel(f,folders));
    }
  }
  return notes..sort((a,b) {
    if(a.pinned!=b.pinned) return a.pinned?-1:1;
    var cmp=0;
    switch(grouping.criterion) {
      case NoteGroupingCriterion.created:
        cmp=a.created.compareTo(b.created)*direction;
      case NoteGroupingCriterion.updated:
        cmp=a.updated.compareTo(b.updated)*direction;
      case NoteGroupingCriterion.title:
        if(!a.pinned) cmp=optionalKey(initials[a.id]!,initials[b.id]!);
        if(cmp==0) cmp=byTitle(a,b);
      case NoteGroupingCriterion.tag:
        if(!a.pinned) cmp=optionalKey(tagKeys[a.id]!,tagKeys[b.id]!);
        if(cmp==0) cmp=byTitle(a,b);
      case NoteGroupingCriterion.folder:
        if(!a.pinned) {
          final fa=folderKeys[a.id], fb=folderKeys[b.id];
          cmp=optionalKey(folderLabels[fa?.id]??'',folderLabels[fb?.id]??'');
          if(cmp==0 && fa?.id!=fb?.id) cmp=(fa?.id??'').compareTo(fb?.id??'')*direction;
        }
        if(cmp==0) cmp=byTitle(a,b);
    }
    return cmp!=0?cmp:a.id.compareTo(b.id);
  });
}
