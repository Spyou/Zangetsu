import 'novel_html_tokens.dart';

final _sentenceEnd = RegExp(
  r'''[.!?…]+["'”’»）)\]]*(?=\s|$)|[。！？]+["'”’」』）]*''',
);
final _abbreviation = RegExp(
  r'\b(?:Mr|Mrs|Ms|Dr|St|Ch)\.$',
  caseSensitive: false,
);
final _chapterNumber = RegExp(r'\bCh\.\s*(\d+)\b', caseSensitive: false);
final _note = RegExp(
  r'''\[(?:translator(?:['’]s)?\s+note|T/?N)\s*[:：][^\]]*\]|\((?:translator(?:['’]s)?\s+note|T/?N)\s*[:：][^)]*\)''',
  caseSensitive: false,
);
final _credit = RegExp(
  r'''^(?:translator(?:['’]s)?(?: note)?|translation|translated by|edited by|editor|proofreader|T/?N)\s*[:：]|^(?:translated by\s|read (?:more |this (?:novel|chapter) )?(?:at|on)\s|(?:please )?(?:support|visit) (?:the (?:translator|author)|our (?:site|website))\b|https?://\S+$)''',
  caseSensitive: false,
);

List<String> splitNovelSentences(String text) {
  final sentences = <String>[];
  var start = 0;
  for (final end in _sentenceEnd.allMatches(text)) {
    final candidate = text.substring(start, end.end).trim();
    if (end.end < text.length && _abbreviation.hasMatch(candidate)) continue;
    if (candidate.isNotEmpty) sentences.add(candidate);
    start = end.end;
  }
  final tail = text.substring(start).trim();
  if (tail.isNotEmpty) sentences.add(tail);
  return sentences;
}

List<List<String>> novelSpeechParagraphs(
  String html, {
  Map<String, String> names = const {},
}) {
  final paragraphs = <List<String>>[];
  final buffer = StringBuffer();
  final namePattern = names.isEmpty
      ? null
      : RegExp(
          '(?<![\\p{L}\\p{N}_])(?:${names.keys.map(RegExp.escape).join('|')})(?![\\p{L}\\p{N}_])',
          unicode: true,
        );

  void flush() {
    final paragraph = buffer
        .toString()
        .replaceAll(_note, ' ')
        .replaceAll(RegExp(r'\*{3,}'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    buffer.clear();
    if (paragraph.isEmpty || _credit.hasMatch(paragraph)) return;
    paragraphs.add([
      for (final sentence in splitNovelSentences(paragraph))
        sentence
            .replaceAllMapped(_chapterNumber, (match) {
              final digits = match[1]!;
              final number = int.tryParse(digits);
              return 'Chapter ${number == null || number >= 1000000 ? digits : _numberWords(number)}';
            })
            .replaceAllMapped(
              namePattern ?? _noNames,
              (match) => names[match[0]]!,
            ),
    ]);
  }

  final blocks = html.replaceAll(
    RegExp(r'</(?:div|blockquote|li|h[1-6])\s*>', caseSensitive: false),
    '</p>',
  );
  var softBreak = false;
  for (final token in tokenizeNovelHtml(blocks)) {
    if (token.paragraphBreak || (token.isBreak && softBreak)) {
      flush();
      softBreak = false;
    } else if (token.isBreak) {
      buffer.write(' ');
      softBreak = true;
    } else {
      buffer.write(token.text);
      if (token.text.trim().isNotEmpty) softBreak = false;
    }
  }
  flush();
  return paragraphs;
}

final _noNames = RegExp(r'(?!)');

String _numberWords(int number) {
  const small = [
    'zero',
    'one',
    'two',
    'three',
    'four',
    'five',
    'six',
    'seven',
    'eight',
    'nine',
    'ten',
    'eleven',
    'twelve',
    'thirteen',
    'fourteen',
    'fifteen',
    'sixteen',
    'seventeen',
    'eighteen',
    'nineteen',
  ];
  const tens = [
    '',
    '',
    'twenty',
    'thirty',
    'forty',
    'fifty',
    'sixty',
    'seventy',
    'eighty',
    'ninety',
  ];
  if (number < 20) return small[number];
  if (number < 100) {
    final rest = number % 10;
    return '${tens[number ~/ 10]}${rest == 0 ? '' : '-${small[rest]}'}';
  }
  final scale = number < 1000 ? 100 : 1000;
  final unit = scale == 100 ? 'hundred' : 'thousand';
  final rest = number % scale;
  return '${_numberWords(number ~/ scale)} $unit${rest == 0 ? '' : ' ${_numberWords(rest)}'}';
}
