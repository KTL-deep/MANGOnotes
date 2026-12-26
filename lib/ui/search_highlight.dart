import 'package:flutter/material.dart';
import '../data/search_query.dart';

/// Transient foreground/background colors independent of a custom accent.
/// Keep the underlying font, links, decorations and saved marks untouched.
TextStyle searchHighlightStyle(BuildContext context) {
  return Theme.of(context).brightness == Brightness.dark
      ? const TextStyle(backgroundColor: Color(0xff70510a), color: Color(0xfffff8e1))
      : const TextStyle(backgroundColor: Color(0xffffdb78), color: Color(0xff29200b));
}

TextSpan searchHighlightSpan(
  BuildContext context, String text, SearchQuery? query, {TextStyle? style,
  TextRange? composing}
) {
  final hits = query?.ranges(text) ?? const <SearchRange>[];
  final cuts = <int>{0, text.length,
    for (final hit in hits) ...[hit.start, hit.end],
    if (composing != null) ...[composing.start, composing.end],
  }.toList()..sort();
  if (cuts.length <= 2 && hits.isEmpty && composing == null) {
    return TextSpan(text: text, style: style);
  }
  return TextSpan(style: style, children: [
    for (var i = 0; i + 1 < cuts.length; i++)
      TextSpan(
        text: text.substring(cuts[i], cuts[i+1]),
        style: (hits.any((hit) => hit.start <= cuts[i] && cuts[i] < hit.end)
            ? searchHighlightStyle(context) : const TextStyle()).merge(
          composing != null && composing.start <= cuts[i] && cuts[i] < composing.end
              ? const TextStyle(decoration: TextDecoration.underline) : null,
        ),
      ),
  ]);
}

Widget searchHighlightedText(BuildContext context, String text, SearchQuery? query,
    {TextStyle? style, int? maxLines, TextOverflow? overflow}) {
  if (query == null || query.ranges(text).isEmpty) {
    return Text(text, style: style, maxLines: maxLines, overflow: overflow);
  }
  return Text.rich(searchHighlightSpan(context, text, query),
      style: style, maxLines: maxLines, overflow: overflow);
}

class SearchHighlightController extends TextEditingController {
  SearchHighlightController({super.text});
  SearchQuery? searchQuery;

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style,
      required bool withComposing}) {
    if (searchQuery == null || searchQuery!.isEmpty) {
      return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    }
    return searchHighlightSpan(context, text, searchQuery, style: style,
        composing: withComposing && value.isComposingRangeValid &&
            !value.composing.isCollapsed ? value.composing : null);
  }
}
