import 'package:flutter/painting.dart';

/// Splits one chapter's styled text into page-sized [TextSpan]s for the novel
/// reader's paginated (book) mode.
///
/// The chapter comes in as a single [TextSpan] whose children carry the inline
/// styling (bold/italic runs). We flatten that tree into styled runs, lay the
/// text out ONCE with a [TextPainter] at `pageSize.width`, and cut it at the
/// line breaks that layout found, so a page always ends on a whole line.
/// Styling is preserved because each page is rebuilt from the same runs, sliced
/// at the chosen offsets, so a bold run stays bold on whatever page it lands on.
///
/// Pure — no widgets, only `painting` (`TextPainter`/`TextSpan`/`Size`). The
/// critical invariant, covered by tests: concatenating every returned page's
/// [TextSpan.toPlainText] equals the source text, so no character is ever
/// dropped or duplicated (pages are contiguous, non-overlapping substrings).
///
/// [WidgetSpan]s are not supported (a `TextPainter` can't lay one out without
/// placeholder sizes) — the paged view feeds a pure-text span tree, so
/// paragraph-spacing gaps are represented as `\n`, not widget gaps.
List<TextSpan> paginateSpans(
  TextSpan chapter, {
  required Size pageSize,
  required TextStyle style,
}) {
  final runs = <_Run>[];
  _collect(chapter, style, runs);

  final buffer = StringBuffer();
  for (final r in runs) {
    buffer.write(r.text);
  }
  final text = buffer.toString();
  if (text.isEmpty) {
    return [TextSpan(style: style, children: const [])];
  }

  final whole = TextPainter(
    text: _slice(runs, 0, text.length, style),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: pageSize.width);
  final tops = <double>[0]; // top of every line, then the bottom of the last
  for (final line in whole.computeLineMetrics()) {
    tops.add(tops.last + line.height);
  }
  final lines = tops.length - 1;

  int startOfLine(int line) {
    if (line >= lines) return text.length;
    final at = whole.getPositionForOffset(
      Offset(0, (tops[line] + tops[line + 1]) / 2),
    );
    return whole.getLineBoundary(at).start;
  }

  final pages = <TextSpan>[];
  var start = 0;
  var line = 0;
  while (start < text.length) {
    var next = line + 1; // always at least one line, however small the page
    while (next < lines && tops[next + 1] - tops[line] <= pageSize.height) {
      next++;
    }
    var end = startOfLine(next);
    var page = _slice(runs, start, end, style);
    // On its own a page can come out a line taller than it was in the whole
    // chapter: one ending in a paragraph break gains an empty last line.
    while (next > line + 1 && _height(page, pageSize.width) > pageSize.height) {
      end = startOfLine(--next);
      page = _slice(runs, start, end, style);
    }
    if (end <= start) {
      // Never expected, but a page that takes no text would loop forever.
      end = text.length;
      page = _slice(runs, start, end, style);
    }
    pages.add(page);
    start = end;
    line = next;
  }
  whole.dispose();
  return pages;
}

/// A contiguous chunk of text sharing one resolved style.
class _Run {
  const _Run(this.text, this.style);
  final String text;
  final TextStyle style;
}

/// Flattens the span tree into ordered runs, resolving each child's style
/// against its inherited style so the slice output re-lays-out identically.
void _collect(InlineSpan span, TextStyle inherited, List<_Run> out) {
  if (span is! TextSpan) return; // WidgetSpan/other: unsupported in paged text
  final resolved = span.style == null ? inherited : inherited.merge(span.style);
  final text = span.text;
  if (text != null && text.isNotEmpty) out.add(_Run(text, resolved));
  final children = span.children;
  if (children != null) {
    for (final child in children) {
      _collect(child, resolved, out);
    }
  }
}

/// Rebuilds the `[start, end)` character range of the runs into a page span,
/// keeping each run's style so inline styling survives the split.
TextSpan _slice(List<_Run> runs, int start, int end, TextStyle style) {
  final children = <InlineSpan>[];
  var offset = 0;
  for (final r in runs) {
    final rStart = offset;
    final rEnd = offset + r.text.length;
    offset = rEnd;
    if (rEnd <= start) continue;
    if (rStart >= end) break;
    final s = start > rStart ? start - rStart : 0;
    final e = end < rEnd ? end - rStart : r.text.length;
    children.add(TextSpan(text: r.text.substring(s, e), style: r.style));
  }
  return TextSpan(style: style, children: children);
}

double _height(TextSpan span, double maxWidth) {
  final tp = TextPainter(
    text: span,
    textDirection: TextDirection.ltr,
    maxLines: null,
  )..layout(maxWidth: maxWidth);
  final h = tp.height;
  tp.dispose();
  return h;
}
