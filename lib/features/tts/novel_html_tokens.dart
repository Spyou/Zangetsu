/// A decoded inline run or a break in novel HTML.
class NovelHtmlToken {
  const NovelHtmlToken.text(
    this.text, {
    required this.bold,
    required this.italic,
  }) : isBreak = false,
       paragraphBreak = false;
  const NovelHtmlToken.brk({required this.paragraphBreak})
    : text = '',
      bold = false,
      italic = false,
      isBreak = true;

  final String text;
  final bool bold;
  final bool italic;
  final bool isBreak;
  // Only meaningful when [isBreak] is true: a closed `</p>` (block boundary)
  // vs. a bare `<br>` (soft line break within a paragraph, e.g. a poem line).
  final bool paragraphBreak;
}

/// Walks novel HTML into text and break tokens.
List<NovelHtmlToken> tokenizeNovelHtml(String html) {
  // `(?:</\1>|$)` (not just `</\1>`) so an unclosed <script>/<style> tag
  // still gets its raw content stripped through end-of-string instead of
  // leaking into the rendered chapter.
  final cleaned = html.replaceAll(
    RegExp(
      r'<(script|style)[^>]*>.*?(?:</\1>|$)',
      caseSensitive: false,
      dotAll: true,
    ),
    '',
  );

  final tokens = <NovelHtmlToken>[];
  final buffer = StringBuffer();
  var bold = false;
  var italic = false;

  void flush() {
    if (buffer.isEmpty) return;
    tokens.add(
      NovelHtmlToken.text(buffer.toString(), bold: bold, italic: italic),
    );
    buffer.clear();
  }

  final tagRe = RegExp(r'<[^>]*>');
  var last = 0;
  for (final m in tagRe.allMatches(cleaned)) {
    if (m.start > last) {
      buffer.write(_unescapeHtml(cleaned.substring(last, m.start)));
    }
    final tag = cleaned.substring(m.start, m.end).toLowerCase();
    if (tag.startsWith('</p') || tag.startsWith('<br')) {
      flush();
      tokens.add(NovelHtmlToken.brk(paragraphBreak: tag.startsWith('</p')));
    } else if (tag.startsWith('<b') || tag.startsWith('<strong')) {
      flush();
      bold = true;
    } else if (tag.startsWith('</b') || tag.startsWith('</strong')) {
      flush();
      bold = false;
    } else if (tag.startsWith('<i') || tag.startsWith('<em')) {
      flush();
      italic = true;
    } else if (tag.startsWith('</i') || tag.startsWith('</em')) {
      flush();
      italic = false;
    }
    // everything else (<p>, <div>, <span>, ...): stripped, no-op
    last = m.end;
  }
  if (last < cleaned.length) {
    buffer.write(_unescapeHtml(cleaned.substring(last)));
  }
  flush();
  return tokens;
}

const Map<String, String> _htmlEntities = {
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': ' ',
  'mdash': '—',
  'ndash': '–',
  'hellip': '…',
  'lsquo': '‘',
  'rsquo': '’',
  'ldquo': '“',
  'rdquo': '”',
};

/// Decodes the handful of HTML entities real scraped chapter text actually
/// contains (named + numeric). Anything unrecognised — including a numeric
/// reference outside the valid Unicode code point range (`&#99999999;`,
/// which a source with odd markup can genuinely contain) — is left as-is
/// rather than crashing: [String.fromCharCode] throws a [RangeError] outside
/// 0..0x10FFFF, and this runs synchronously from `build()`, well outside the
/// try/catch that only guards the network fetch in `_load()`.
///
/// Lone UTF-16 surrogates (0xD800-0xDFFF) are deliberately NOT special-cased:
/// `String.fromCharCode` doesn't throw for them (confirmed), it just renders
/// as tofu — a display quirk, not a crash, so out of scope for this guard.
String _unescapeHtml(String s) {
  if (!s.contains('&')) return s;
  return s.replaceAllMapped(RegExp(r'&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);'), (
    m,
  ) {
    final ref = m.group(1)!;
    if (ref.startsWith('#x')) {
      final code = int.tryParse(ref.substring(2), radix: 16);
      return _charOrRaw(code, m.group(0)!);
    }
    if (ref.startsWith('#')) {
      final code = int.tryParse(ref.substring(1));
      return _charOrRaw(code, m.group(0)!);
    }
    return _htmlEntities[ref] ?? m.group(0)!;
  });
}

String _charOrRaw(int? code, String raw) {
  if (code == null || code < 0 || code > 0x10FFFF) return raw;
  return String.fromCharCode(code);
}
