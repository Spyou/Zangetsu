import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/download/cbz_image.dart';
import 'package:watch_app/core/download/document_cache.dart';
import 'package:watch_app/core/download/download_folder_importer.dart';
import 'package:watch_app/core/download/download_prefs.dart';
import 'package:watch_app/core/download/local_books.dart';
import 'package:watch_app/core/download/natural_compare.dart';
import 'package:watch_app/core/mode/content_mode.dart';

void main() {
  late Directory temp;
  late List<String> paths;
  late List<String> downloaded;
  late Map<String, List<int>> contents;

  const tree =
      'content://com.android.externalstorage.documents/tree/primary%3ABooks';
  String uriOf(String path) =>
      '$tree/document/${Uri.encodeComponent('primary:Books/$path')}';

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('local_books');
    await Hive.openBox(DownloadPrefs.boxName, bytes: Uint8List(0));
    downloaded = [];
    contents = {};
  });

  tearDown(() async {
    releaseCbz();
    await Hive.close();
    await temp.delete(recursive: true);
  });

  LocalBookLibrary library() => LocalBookLibrary(
    prefs: DownloadPrefs(),
    downloaded: () => downloaded,
    pick: () async => Uri.parse(tree),
    scan: (_) async => <ScannedFile>[
      for (final (i, p) in paths.indexed)
        (uri: uriOf(p), path: p, size: 10, modified: i),
    ],
    documents: DocumentCache(
      root: () async => temp,
      copy: (uri, to) async {
        await File(to).writeAsBytes(contents[uri]!);
        return true;
      },
    ),
  );

  Future<Map<String, List<String>>> manga() async {
    final lib = library();
    await lib.chooseFolder(ContentMode.manga);
    final books = await lib.books(ContentMode.manga);
    return {
      for (final b in books!) b.name: [for (final p in b.parts) p.name],
    };
  }

  test('nothing until a folder is chosen', () async {
    paths = ['a.cbz'];
    expect(await library().books(ContentMode.manga), isNull);
  });

  test('names are ordered the way people count', () {
    final names = ['Ch 10', 'ch 2', 'Ch 1', 'Ch 02.5']..sort(naturalCompare);
    expect(names, ['Ch 1', 'ch 2', 'Ch 02.5', 'Ch 10']);
  });

  test('groups chapters by manga', () async {
    paths = [
      // Archives, with a cover and an info file beside them.
      'Paper Foxes/Ch 10.cbz',
      'Paper Foxes/Ch 2.zip',
      'Paper Foxes/cover.jpg',
      'Paper Foxes/ComicInfo.xml',
      // Folders of pictures.
      'Rain/Ch 1/2.png',
      'Rain/Ch 1/10.png',
      'Rain/Ch 2/1.png',
      // Straight in the chosen folder.
      'One Shot.cbz',
      'Sketches/1.jpg',
      // Not manga.
      'Novel/book.epub',
      'Novel/art.jpg',
      'Saved novel/Ch 1/text.html',
      'Saved novel/Ch 1/img_0.jpg',
      '.thumbnails/1.jpg',
      '__MACOSX/Paper Foxes/Ch 2.zip',
    ];
    expect(await manga(), {
      'Paper Foxes': ['Ch 2', 'Ch 10'],
      'One Shot': ['One Shot'],
      'Rain': ['Ch 1', 'Ch 2'],
      'Sketches': ['Sketches'],
    });
  });

  test('covers and the pictures of a chapter', () async {
    paths = ['A/1.cbz', 'A/back.jpg', 'A/Cover.jpg', 'B/1/2.png', 'B/1/10.png'];
    final lib = library();
    await lib.chooseFolder(ContentMode.manga);
    final books = (await lib.books(ContentMode.manga))!;
    expect(books.first.cover!.uri, uriOf('A/Cover.jpg'));
    expect(books.last.cover!.uri, uriOf('B/1/2.png'));
    expect(books.last.path, '/storage/emulated/0/Books/B');

    contents = {
      uriOf('B/1/2.png'): [1],
      uriOf('B/1/10.png'): [2],
    };
    final chapter = (await lib.chapters(books.last)).single;
    // A number is what trackers would be told.
    expect(chapter.number, isNull);
    final pages = await lib.pages(chapter.url);
    expect([for (final p in pages) p.url.split('/').last], ['2.png', '10.png']);
  });

  test("a download isn't listed again", () async {
    paths = ['Zangetsu/Show/Ch 1.cbz', 'Zangetsu/Show/Ch 2.cbz'];
    downloaded = [
      '/storage/emulated/0/Books/Zangetsu/Show/Ch 1.cbz',
      uriOf('Zangetsu/Show/Ch 2.cbz'),
    ];
    expect(await manga(), isEmpty);
  });

  test('reads the pages of an archive made elsewhere', () async {
    final zip = Archive()
      ..addFile(ArchiveFile.string('ComicInfo.xml', '<x/>'))
      ..addFile(ArchiveFile.bytes('p/10.jpg', [10]))
      ..addFile(ArchiveFile.bytes('p/2.jpg', [2]))
      ..addFile(ArchiveFile.bytes('__MACOSX/p/._2.jpg', [0]));
    paths = ['A/1.cbz'];
    contents = {uriOf('A/1.cbz'): ZipEncoder().encode(zip)};
    final lib = library();
    await lib.chooseFolder(ContentMode.manga);
    final book = (await lib.books(ContentMode.manga))!.single;
    final pages = await lib.pages((await lib.chapters(book)).single.url);
    expect(pages, hasLength(2));
    final bytes = <int>[];
    for (final p in pages) {
      final page = CbzImage.tryParse(p.url)!;
      bytes.addAll((await readCbzArchiveEntry(page.archivePath, page.index))!);
    }
    expect(bytes, [2, 10]);
  });

  test('opens an EPUB from the folder', () async {
    paths = ['Rain Letters.epub', 'notes.txt'];
    contents = {
      uriOf('Rain Letters.epub'): ZipEncoder().encode(
        Archive()
          ..addFile(
            ArchiveFile.string(
              'META-INF/container.xml',
              '<container><rootfiles><rootfile full-path="b.opf"/>'
                  '</rootfiles></container>',
            ),
          )
          ..addFile(
            ArchiveFile.string(
              'b.opf',
              '<package><manifest><item id="a" href="a.xhtml"/></manifest>'
                  '<spine><itemref idref="a"/></spine></package>',
            ),
          )
          ..addFile(
            ArchiveFile.string(
              'a.xhtml',
              '<html><body><h1>One</h1><p>Rain.</p></body></html>',
            ),
          ),
      ),
    };
    final lib = library();
    await lib.chooseFolder(ContentMode.novel);
    final book = (await lib.books(ContentMode.novel))!.single;
    expect(book.name, 'Rain Letters');
    final chapter = (await lib.chapters(book)).single;
    expect(chapter.title, 'One');
    expect((await lib.text(chapter.url)).html, contains('Rain.'));
  });
}
