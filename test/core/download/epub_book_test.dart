import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/download/epub_book.dart';
import 'package:watch_app/core/export/epub_writer.dart';

void main() {
  late Directory temp;
  late Directory root;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('epub_book');
    root = Directory('${temp.path}/book');
  });
  tearDown(() => temp.delete(recursive: true));

  Future<void> write(Map<String, String> files) async {
    for (final MapEntry(:key, :value) in files.entries) {
      final f = await File('${root.path}/$key').create(recursive: true);
      await f.writeAsString(value);
    }
  }

  Map<String, String> book({String toc = ''}) => {
    'META-INF/container.xml':
        '<?xml version="1.0"?><container><rootfiles>'
        '<rootfile full-path="OEBPS/b.opf"/></rootfiles></container>',
    'OEBPS/b.opf':
        '\u{FEFF}<opf:package xmlns:opf="http://www.idpf.org/2007/opf">'
        '<opf:manifest>'
        '<opf:item id="cover" href="Text/cover.xhtml"/>'
        '<opf:item id="c1" href="Text/one%20a.xhtml"/>'
        '<opf:item id="c1b" href="Text/one-b.xhtml"/>'
        '<opf:item id="c2" href="Text/two.xhtml"/>'
        '<opf:item id="gone" href="Text/gone.xhtml"/>'
        '$toc</opf:manifest><opf:spine>'
        '<opf:itemref idref="cover"/><opf:itemref idref="c1"/>'
        '<opf:itemref idref="c1b"/><opf:itemref idref="c2"/>'
        '<opf:itemref idref="gone"/></opf:spine></opf:package>',
    'OEBPS/Text/cover.xhtml':
        '<html><head><title/></head><body><svg><image '
        'xlink:href="../Images/my%20cover.jpg"/></svg></body></html>',
    'OEBPS/Text/one a.xhtml':
        '<html><body><a id="x"/><p>First.</p><img src="pic.png"/>'
        '<img src="https://example.com/spy.gif"/>'
        '<a href="two.xhtml">next</a><script>bad()</script></body></html>',
    'OEBPS/Text/one-b.xhtml': '<html><body><p>Still one.</p></body></html>',
    'OEBPS/Text/two.xhtml': '<html><body><h2>Two</h2></body></html>',
  };

  const ncx =
      '<opf:item id="n" href="toc.ncx" '
      'media-type="application/x-dtbncx+xml"/>';
  const ncxFile =
      '<ncx><navMap><navPoint><navLabel><text>Chapter\n One</text></navLabel>'
      '<content src="Text/one%20a.xhtml#top"/>'
      '<navPoint><navLabel><text>A scene</text></navLabel>'
      '<content src="Text/one%20a.xhtml#later"/></navPoint></navPoint>'
      '<navPoint><navLabel><text>Chapter Two</text></navLabel>'
      '<content src="Text/two.xhtml"/></navPoint></navMap></ncx>';

  test('chapters come from the contents, split files joined', () async {
    await write({...book(toc: ncx), 'OEBPS/toc.ncx': ncxFile});
    final parts = epubParts(root);
    expect(
      [for (final p in parts) p.title],
      ['', 'Chapter One', 'Chapter Two'],
    );
    expect(parts[1].files, [
      'OEBPS/Text/one a.xhtml',
      'OEBPS/Text/one-b.xhtml',
    ]);
  });

  test('without contents every file is a chapter', () async {
    await write(book());
    expect([for (final p in epubParts(root)) p.title], ['', '', '', 'Two']);
  });

  test('pictures point into the book and nothing goes online', () async {
    await write(book());
    expect(
      epubHtml(root, ['OEBPS/Text/cover.xhtml']),
      contains('src="OEBPS/Images/my%20cover.jpg"'),
    );
    final html = epubHtml(root, [
      'OEBPS/Text/one a.xhtml',
      'OEBPS/Text/one-b.xhtml',
    ]);
    expect(html, contains('First.'));
    expect(html, contains('src="OEBPS/Text/pic.png"'));
    expect(html, contains('Still one.'));
    for (final gone in ['example.com', 'two.xhtml', 'bad()']) {
      expect(html, isNot(contains(gone)));
    }
  });

  test('a copy-protected book is refused, locked fonts are fine', () async {
    String locked(String uri) =>
        '<encryption><EncryptedData><CipherData><CipherReference '
        'URI="$uri"/></CipherData></EncryptedData></encryption>';
    await write({
      ...book(),
      'META-INF/encryption.xml': locked('OEBPS/Fonts/a.otf'),
    });
    expect(epubParts(root), isNotEmpty);
    await write({'META-INF/encryption.xml': locked('OEBPS/Text/two.xhtml')});
    expect(() => epubParts(root), throwsFormatException);
  });

  test('reads back what the app exports', () async {
    final file = await EpubWriter.write(
      outPath: '${temp.path}/x.epub',
      title: 'Rain',
      chapters: const [
        EpubChapter(title: 'One & only', html: '<p>Hello</p>'),
        EpubChapter(title: 'Two', html: '<p>Bye</p>'),
      ],
    );
    final parts = await openEpub(file, root);
    expect([for (final p in parts) p.title], ['One & only', 'Two']);
    expect(epubHtml(root, parts.last.files), contains('Bye'));
  });

  test('something else named .epub is an error, not a crash', () async {
    final file = await File('${temp.path}/x.epub').writeAsString('hello');
    await expectLater(openEpub(file, root), throwsA(anything));
  });
}
