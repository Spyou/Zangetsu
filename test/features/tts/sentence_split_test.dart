import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/reader/novel_reader_screen.dart';
import 'package:watch_app/features/tts/novel_speech_text.dart';

void main() {
  test('keeps abbreviations, decimals, and closing quotes together', () {
    expect(
      splitNovelSentences(
        'Dr. Li met Mr. Mao on St. John St. “Ch. 12 costs 3.14!” Next… Done.',
      ),
      [
        'Dr. Li met Mr. Mao on St. John St. “Ch. 12 costs 3.14!”',
        'Next…',
        'Done.',
      ],
    );
  });

  test('cleans paragraphs and applies whole-name pronunciations', () {
    expect(
      novelSpeechParagraphs(
        '<p>***</p><p>Translator: A.</p><p>Read more at example.test</p>'
        '<p>Ch. 12. <b>Mao</b> met Maoli. [Translator’s note: a pun.]</p>'
        '<p>She waved.<br>“Hi!”</p>',
        names: {'Mao': 'Mow'},
      ),
      [
        ['Chapter twelve.', 'Mow met Maoli.'],
        ['She waved.', '“Hi!”'],
      ],
    );
  });

  test('two HTML line breaks start a new spoken paragraph', () {
    expect(novelSpeechParagraphs('First.<br>\n <br>Second.<br>Third.'), [
      ['First.'],
      ['Second.', 'Third.'],
    ]);
  });

  test('page-flip spans retain formatting, entities and break spacing', () {
    const style = TextStyle(fontSize: 18);
    final spans = novelSpans(
      '<p>A &amp; <b>B</b><br><em>C</em></p><script>hide</script><p>D&#33;</p>',
      style,
      paragraphSpacing: 8,
    );
    expect(spans.map((s) => s is TextSpan ? s.text : 'gap'), [
      'A & ',
      'B',
      '\n',
      'C',
      '\n',
      'gap',
      'D!',
      '\n',
      'gap',
    ]);
    expect(
      (spans[1] as TextSpan).style,
      style.copyWith(fontWeight: FontWeight.bold),
    );
    expect(
      (spans[3] as TextSpan).style,
      style.copyWith(fontStyle: FontStyle.italic),
    );
    expect(((spans[5] as WidgetSpan).child as SizedBox).height, 8);
  });
}
