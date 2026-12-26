import 'package:flutter/material.dart';
import '../editor/link_utils.dart';
import '../library.dart';
import '../models.dart';
import '../platform.dart';
import 'icons.dart';
import 'theme.dart';

/// Result chosen by the user when sharing a link/text from a browser into MANGOnotes.
class ShareLinkChoice {
  final String title;
  final String description;
  final String url;
  final String rawText;
  final Note? targetExistingNote; // null => create a new note

  const ShareLinkChoice({
    required this.title,
    required this.description,
    required this.url,
    required this.rawText,
    this.targetExistingNote,
  });
}

/// Interactive Auto-Link-Title chooser sheet triggered when sharing a webpage
/// or text into MANGOnotes (e.g. from Chrome/Firefox on Android).
Future<ShareLinkChoice?> showShareLinkSheet({
  required BuildContext context,
  required Library lib,
  required String sharedText,
  String sharedSubject = '',
}) {
  return showModalBottomSheet<ShareLinkChoice>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => _ShareLinkSheet(
      lib: lib,
      sharedText: sharedText,
      sharedSubject: sharedSubject,
    ),
  );
}

class _ShareLinkSheet extends StatefulWidget {
  final Library lib;
  final String sharedText;
  final String sharedSubject;

  const _ShareLinkSheet({
    required this.lib,
    required this.sharedText,
    required this.sharedSubject,
  });

  @override
  State<_ShareLinkSheet> createState() => _ShareLinkSheetState();
}

class _ShareLinkSheetState extends State<_ShareLinkSheet> {
  late final String _extractedUrl;
  late final TextEditingController _titleCtrl;
  late final TextEditingController _descCtrl;
  final TextEditingController _noteSearchCtrl = TextEditingController();
  bool _loadingMeta = false;
  bool _pickingExisting = false;

  Library get lib => widget.lib;

  @override
  void initState() {
    super.initState();
    final urls = LinkUtils.findUrls(widget.sharedText);
    _extractedUrl = urls.isNotEmpty ? urls.first.url : '';
    final initialTitle = widget.sharedSubject.trim().isNotEmpty
        ? widget.sharedSubject.trim()
        : (_extractedUrl.isNotEmpty ? LinkUtils.hostOf(_extractedUrl) : '');
    _titleCtrl = TextEditingController(text: initialTitle);
    _descCtrl = TextEditingController(
      text: _extractedUrl.isEmpty
          ? widget.sharedText.trim()
          : widget.sharedText.replaceFirst(_extractedUrl, '').trim(),
    );
    if (_extractedUrl.isNotEmpty) {
      _fetchMeta();
    }
  }

  Future<void> _fetchMeta() async {
    setState(() => _loadingMeta = true);
    final meta = await Native.fetchLinkPreview(_extractedUrl);
    if (!mounted) return;
    final fetchedTitle = (meta['title'] as String?)?.trim() ?? '';
    final fetchedDesc = (meta['description'] as String?)?.trim() ?? '';
    setState(() {
      _loadingMeta = false;
      if (fetchedTitle.isNotEmpty &&
          (_titleCtrl.text.trim().isEmpty ||
              _titleCtrl.text.trim() == LinkUtils.hostOf(_extractedUrl))) {
        _titleCtrl.text = fetchedTitle;
      }
      if (fetchedDesc.isNotEmpty && _descCtrl.text.trim().isEmpty) {
        _descCtrl.text = fetchedDesc;
      }
    });
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _noteSearchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final q = _noteSearchCtrl.text.trim().toLowerCase();
    final existingNotes =
        lib.notes
            .where((n) => !n.purged && n.deleted == null && !n.locked)
            .where(
              (n) =>
                  q.isEmpty ||
                  n.effectiveTitle.toLowerCase().contains(q) ||
                  n.plain.toLowerCase().contains(q),
            )
            .toList()
          ..sort(
            (a, b) =>
                (b.openedAt ?? b.updated).compareTo(a.openedAt ?? a.updated),
          );

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 14, 20, 20 + bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: cs.outlineVariant,
                borderRadius: AppRadii.brPill,
              ),
            ),
          ),
          const SizedBox(height: PanelSpacing.section),
          Row(
            children: [
              Icon(AppIcons.link, size: 20, color: cs.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  lib.t('Save shared link', 'Сохранить ссылку'),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (_loadingMeta)
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: cs.primary,
                  ),
                ),
            ],
          ),
          if (_extractedUrl.isNotEmpty) ...[
            const SizedBox(height: PanelSpacing.item),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: cs.surfaceContainer,
                borderRadius: AppRadii.brMd,
              ),
              child: Text(
                _extractedUrl,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ),
          ],
          const SizedBox(height: PanelSpacing.field),
          TextField(
            key: const ValueKey('share-title-input'),
            controller: _titleCtrl,
            decoration: InputDecoration(
              labelText: lib.t('Title (Auto Link Title)', 'Заголовок'),
            ),
          ),
          const SizedBox(height: PanelSpacing.field),
          TextField(
            key: const ValueKey('share-desc-input'),
            controller: _descCtrl,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: lib.t(
                'Description (optional)',
                'Описание (необязательно)',
              ),
            ),
          ),
          const SizedBox(height: PanelSpacing.section),
          if (!_pickingExisting) ...[
            FilledButton.icon(
              key: const ValueKey('share-create-new'),
              onPressed: () => Navigator.pop(
                context,
                ShareLinkChoice(
                  title: _titleCtrl.text.trim(),
                  description: _descCtrl.text.trim(),
                  url: _extractedUrl,
                  rawText: widget.sharedText,
                ),
              ),
              icon: const Icon(AppIcons.compose, size: 19),
              label: Text(lib.t('Create new note', 'Создать новую заметку')),
            ),
            const SizedBox(height: PanelSpacing.item),
            OutlinedButton.icon(
              key: const ValueKey('share-insert-existing'),
              onPressed: existingNotes.isEmpty
                  ? null
                  : () => setState(() => _pickingExisting = true),
              icon: const Icon(Icons.playlist_add_rounded, size: 19),
              label: Text(
                lib.t(
                  'Insert into existing note…',
                  'Вставить в существующую заметку…',
                ),
              ),
            ),
          ] else ...[
            Row(
              children: [
                IconButton(
                  onPressed: () => setState(() => _pickingExisting = false),
                  icon: const Icon(AppIcons.back),
                ),
                Expanded(
                  child: TextField(
                    controller: _noteSearchCtrl,
                    autofocus: true,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: lib.t('Search notes…', 'Поиск заметки…'),
                      prefixIcon: const Icon(AppIcons.search, size: 18),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: PanelSpacing.item),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: existingNotes.length,
                itemBuilder: (_, idx) {
                  final note = existingNotes[idx];
                  final label = note.effectiveTitle.isEmpty
                      ? lib.t('New Note', 'Новая заметка')
                      : note.effectiveTitle;
                  return ListTile(
                    key: ValueKey('share-target-${note.id}'),
                    dense: true,
                    shape: RoundedRectangleBorder(borderRadius: AppRadii.brSm),
                    leading: Icon(
                      Icons.description_outlined,
                      size: 18,
                      color: cs.primary,
                    ),
                    title: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => Navigator.pop(
                      context,
                      ShareLinkChoice(
                        title: _titleCtrl.text.trim(),
                        description: _descCtrl.text.trim(),
                        url: _extractedUrl,
                        rawText: widget.sharedText,
                        targetExistingNote: note,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
