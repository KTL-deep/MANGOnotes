import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../platform.dart';
import '../data/search_query.dart';
import 'search_highlight.dart';
import 'icons.dart';

enum PdfDisplaySize { compact, medium, large }

/// Explicitly opened previews are bounded; notes do not render PDFs on scroll.
class PdfAttachmentPreview extends StatefulWidget {
  const PdfAttachmentPreview({
    super.key,
    required this.name,
    required this.loadData,
    required this.translate,
    this.globalSearch,
  });
  final String name;
  final SearchQuery? globalSearch;
  final Future<String> Function() loadData;
  final String Function(String, String) translate;

  @override
  State<PdfAttachmentPreview> createState() => _PdfAttachmentPreviewState();
}

class _PdfAttachmentPreviewState extends State<PdfAttachmentPreview> {
  PdfDisplaySize _size = PdfDisplaySize.compact;
  Future<String>? _source;
  Future<String> _load() => _source ??= widget.loadData();

  @override
  Widget build(BuildContext context) {
    final t = widget.translate;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.hardEdge,
      child: Column(
        children: [
          ListTile(
            dense: true,
            leading: const Icon(Icons.picture_as_pdf_outlined),
            title: searchHighlightedText(context, widget.name, widget.globalSearch, maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () async {
              final source = _load();
              await Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (context) => Scaffold(
                  appBar: AppBar(title: Text(widget.name)),
                  body: SafeArea(
                    child: _PdfReader(source: source, t: t, expanded: true),
                  ),
                ),
              ));
            },
            trailing: PopupMenuButton<PdfDisplaySize>(
              icon: const Icon(AppIcons.more),
              tooltip: t('PDF view size', 'Размер просмотра PDF'),
              initialValue: _size,
              onSelected: (size) => setState(() {
                _size = size;
                if (size == PdfDisplaySize.compact) _source = null;
              }),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: PdfDisplaySize.compact,
                  child: Text(t('Compact', 'Компактный')),
                ),
                PopupMenuItem(
                  value: PdfDisplaySize.medium,
                  child: Text(t('Medium', 'Средний')),
                ),
                PopupMenuItem(
                  value: PdfDisplaySize.large,
                  child: Text(t('Large', 'Большой')),
                ),
              ],
            ),
          ),
          if (_size != PdfDisplaySize.compact)
            SizedBox(
              height: _size == PdfDisplaySize.medium ? 240 : 390,
              child: _PdfReader(source: _load(), t: t),
            ),
        ],
      ),
    );
  }
}

class _PdfPage {
  const _PdfPage(this.count, this.data);
  final int count;
  final Uint8List data;
}

Future<_PdfPage> _render(String source, int index, int edge) async {
  if (source.isEmpty || source.length > 35000000) {
    throw const FormatException('PDF preview unavailable.');
  }
  final result = await Native.call('renderPdfPage', {
    'data': source,
    'index': index,
    'maxEdge': edge,
  }) as Map<String, dynamic>;
  final count = result['pageCount'] as int;
  final base64 = result['data'] as String;
  if (count < 1 || index >= count || base64.length > 16000000) {
    throw const FormatException('Invalid PDF preview response.');
  }
  return _PdfPage(count, base64Decode(base64));
}

class _PdfReader extends StatefulWidget {
  const _PdfReader({required this.source, required this.t, this.expanded = false});
  final Future<String> source;
  final String Function(String, String) t;
  final bool expanded;

  @override
  State<_PdfReader> createState() => _PdfReaderState();
}

class _PdfReaderState extends State<_PdfReader> {
  int _index = 0, _count = 0;
  bool _busy = false, _thumbnails = false;
  _PdfPage? _page;
  Object? _failure;
  int _thumbnailEpoch = 0;
  final _thumbs = <int, Uint8List>{};
  final _zoom = TransformationController();

  @override
  void initState() {
    super.initState();
    _load(0);
  }

  @override
  void dispose() {
    _thumbnailEpoch++;
    _zoom.dispose();
    super.dispose();
  }

  Future<void> _load(int index) async {
    if (_busy) return;
    _thumbnailEpoch++;
    setState(() {
      _busy = true;
      _failure = null;
      _index = index;
      _zoom.value = Matrix4.identity();
    });
    try {
      final source = await widget.source;
      if (!mounted) return;
      final page = await _render(source, index, widget.expanded ? 1600 : 850);
      if (!mounted) return;
      setState(() {
        _page = page;
        _count = page.count;
      });
    } catch (e) {
      if (mounted) setState(() => _failure = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted && _thumbnails && _failure == null) _loadThumbnails();
  }

  int get _start => (_index - 2).clamp(0, _count > 5 ? _count - 5 : 0);

  Future<void> _loadThumbnails() async {
    if (_busy) return;
    final epoch = ++_thumbnailEpoch;
    final start = _start;
    final end = (start + 5).clamp(0, _count);
    setState(() => _thumbs.removeWhere((i, _) => i < start || i >= end));
    try {
      final source = await widget.source;
      for (var i = start; i < end; i++) {
        if (!mounted || epoch != _thumbnailEpoch || !_thumbnails) return;
        if (_thumbs.containsKey(i)) continue;
        final page = await _render(source, i, 140);
        if (!mounted || epoch != _thumbnailEpoch) return;
        setState(() => _thumbs[i] = page.data);
      }
    } catch (_) {
      // Numbered buttons remain available even if a thumbnail cannot render.
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    final page = _page;
    return Column(
      children: [
        Expanded(
          child: _busy
              ? const Center(child: CircularProgressIndicator())
              : _failure != null || page == null
                  ? Center(child: Text(t(
                      'Cannot preview this PDF. It may be damaged, encrypted, or too large.',
                      'Не удалось открыть PDF: файл повреждён, защищён паролем или слишком велик.',
                    )))
                  : InteractiveViewer(
                      key: ValueKey(_index),
                      transformationController: _zoom,
                      maxScale: 5,
                      child: Center(child: Image.memory(page.data, fit: BoxFit.contain)),
                    ),
        ),
        if (_count > 0) ...[
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: t('Previous page', 'Предыдущая страница'),
                onPressed: !_busy && _index > 0 ? () => _load(_index - 1) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Text('${_index + 1} / $_count'),
              IconButton(
                tooltip: t('Next page', 'Следующая страница'),
                onPressed: !_busy && _index + 1 < _count ? () => _load(_index + 1) : null,
                icon: const Icon(Icons.chevron_right),
              ),
              IconButton(
                tooltip: t('Toggle thumbnails', 'Показать или скрыть миниатюры'),
                onPressed: () {
                  setState(() => _thumbnails = !_thumbnails);
                  if (_thumbnails) {
                    _loadThumbnails();
                  } else {
                    _thumbnailEpoch++;
                  }
                },
                icon: const Icon(Icons.view_carousel_outlined),
              ),
            ],
          ),
          if (_thumbnails)
            SizedBox(
              height: 62,
              child: ListView(
                shrinkWrap: true,
                scrollDirection: Axis.horizontal,
                children: [
                  for (var i = _start; i < _count && i < _start + 5; i++)
                    Padding(
                      padding: const EdgeInsets.all(2),
                      child: OutlinedButton(
                        onPressed: _busy || i == _index ? null : () => _load(i),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (_thumbs[i] != null)
                              Image.memory(_thumbs[i]!, height: 32, width: 30),
                            Text('${i + 1}'),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}
