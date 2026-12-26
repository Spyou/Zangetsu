import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../mode/content_mode.dart';
import '../models/episode.dart';
import '../models/page_content.dart';
import 'cbz_image.dart';
import 'document_cache.dart';
import 'download_folder_importer.dart' show ScannedFile, scanDocumentTree;
import 'download_prefs.dart';
import 'epub_book.dart';
import 'local_videos.dart' show LocalVideoLibrary;
import 'natural_compare.dart';

/// One archive, EPUB, or folder of pictures.
class LocalBookFile {
  const LocalBookFile({
    required this.path,
    required this.name,
    required this.files,
  });

  /// Where it is on the phone.
  final String path;
  final String name;

  /// Itself, or the pictures of a folder in page order.
  final List<ScannedFile> files;

  /// Not the picked folder's own path for it, so reading progress survives
  /// picking a different folder.
  String get id => _id(path);
  bool get isPictures => isPagePath(files.first.path);
  int get size => files.fold(0, (sum, f) => sum + f.size);
  int get modified =>
      files.fold(0, (last, f) => f.modified > last ? f.modified : last);
}

/// A manga with its chapters, or one EPUB.
class LocalBook {
  const LocalBook({
    required this.path,
    required this.name,
    required this.mode,
    required this.parts,
    this.cover,
    this.art = const [],
  });

  final String path;
  final String name;
  final ContentMode mode;
  final List<LocalBookFile> parts;
  final ScannedFile? cover;

  /// Pictures beside the chapters. Left behind, they'd look like a manga.
  final List<ScannedFile> art;

  String get id => _id(path);
  String get sourceId => LocalBookLibrary.sourceIdOf(mode);
  int get size => parts.fold(0, (sum, p) => sum + p.size);
  int get modified =>
      parts.fold(0, (last, p) => p.modified > last ? p.modified : last);
}

/// Short, because it ends up in Hive keys.
String _id(String path) =>
    crypto.sha1.convert(utf8.encode(path)).toString().substring(0, 16);

/// The user's own manga and novels, in a folder they picked.
class LocalBookLibrary {
  LocalBookLibrary({
    required DownloadPrefs prefs,
    required Iterable<String> Function() downloaded,
    this.scan = scanDocumentTree,
    Future<Uri?> Function()? pick,
    DocumentCache? documents,
  }) : pick = pick ?? _pickFolder,
       _prefs = prefs,
       _downloaded = downloaded,
       _documents =
           documents ??
           DocumentCache(
             root: () async => Directory(
               '${(await getTemporaryDirectory()).path}/local_books',
             ),
             copy: copyDocument,
             // Whole volumes, so far bigger than a downloaded chapter.
             keep: 4,
           );

  static const _device = MethodChannel('com.spyou.watch_app/device');

  static String sourceIdOf(ContentMode mode) => 'local:${mode.name}';

  final DownloadPrefs _prefs;

  /// Files listed under Manga already, which aren't shown twice.
  final Iterable<String> Function() _downloaded;
  final Future<List<ScannedFile>> Function(String treeUri) scan;
  final Future<Uri?> Function() pick;
  final DocumentCache _documents;

  /// What the reader may ask for, by [LocalBookFile.id].
  final _files = <String, LocalBookFile>{};

  static Future<Uri?> _pickFolder() =>
      FileDownloader().uri.pickDirectory(persistedUriPermission: true);

  /// Asks for the folder to list. False when the user backed out.
  Future<bool> chooseFolder(ContentMode mode) async {
    final uri = await pick();
    if (uri == null) return false;
    await _prefs.setBookFolder(mode.name, uri.toString());
    return true;
  }

  /// The books in the chosen folder, or null when none is chosen.
  Future<List<LocalBook>?> books(ContentMode mode) async {
    final folder = _prefs.bookFolder(mode.name);
    if (folder == null) return null;
    final found = [
      for (final f in await scan(folder))
        if (!f.path.split('/').any((s) => s.startsWith('.') || s == '__MACOSX'))
          f,
    ];
    if (found.isEmpty) return const [];
    // Paths on the phone instead of inside the picked folder, where the folder
    // is on real storage.
    final first = LocalVideoLibrary.diskPathOf(found.first.uri);
    final end = '/${found.first.path}';
    final root = first.endsWith(end)
        ? first.substring(0, first.length - end.length)
        : folder;
    final files = [
      for (final f in found)
        (
          uri: f.uri,
          path: '$root/${f.path}',
          size: f.size,
          modified: f.modified,
        ),
    ];
    final books = mode == ContentMode.novel
        ? _novels(files)
        : _manga(files, root);
    for (final book in books) {
      for (final part in book.parts) {
        _files[part.id] = part;
      }
    }
    return books;
  }

  static final _epub = RegExp(r'\.epub$', caseSensitive: false);
  static final _archive = RegExp(r'\.(cbz|zip)$', caseSensitive: false);

  /// Next to a book or a saved chapter, pictures are its cover or drawings.
  static final _notPages = RegExp(
    r'\.(cbz|zip|cbr|rar|cb7|7z|epub|pdf|html?)$',
    caseSensitive: false,
  );

  static String _parent(String path) =>
      path.substring(0, path.lastIndexOf('/'));
  static String _last(String path) => path.substring(path.lastIndexOf('/') + 1);
  static String _bare(String path) =>
      _last(path).replaceFirst(RegExp(r'\.[^.]+$'), '');

  static LocalBookFile _single(ScannedFile f) =>
      LocalBookFile(path: f.path, name: _bare(f.path), files: [f]);

  List<LocalBook> _novels(List<ScannedFile> files) => [
    for (final f in files)
      if (_epub.hasMatch(f.path))
        LocalBook(
          path: f.path,
          name: _bare(f.path),
          mode: ContentMode.novel,
          parts: [_single(f)],
          cover: f,
        ),
  ];

  List<LocalBook> _manga(List<ScannedFile> files, String root) {
    final pictures = <String, List<ScannedFile>>{};
    // Folders holding chapters. Their own pictures are covers, not pages.
    final shelves = <String>{};
    for (final f in files) {
      var dir = _parent(f.path);
      final isPicture = isPagePath(f.path);
      if (isPicture) (pictures[dir] ??= []).add(f);
      if (_notPages.hasMatch(f.path)) shelves.add(dir);
      if (!isPicture && !_archive.hasMatch(f.path)) continue;
      while (dir.length > root.length) {
        shelves.add(dir = _parent(dir));
      }
    }

    final own = {
      for (final p in _downloaded()) LocalVideoLibrary.diskPathOf(p),
    };
    // Chapters by the folder they are in. One straight in the picked folder is
    // a manga by itself.
    final books = <String, List<LocalBookFile>>{};
    void add(LocalBookFile part) {
      final dir = _parent(part.path);
      final alone = dir.length <= root.length;
      (books[alone ? part.path : dir] ??= []).add(part);
    }

    for (final f in files) {
      if (_archive.hasMatch(f.path) && !own.contains(f.path)) add(_single(f));
    }
    for (final MapEntry(key: dir, value: pages) in pictures.entries) {
      if (shelves.contains(dir) || own.contains(pages.first.path)) continue;
      pages.sort((a, b) => naturalCompare(a.path, b.path));
      add(LocalBookFile(path: dir, name: _last(dir), files: pages));
    }

    return [
      for (final MapEntry(key: path, value: parts) in books.entries)
        LocalBook(
          path: path,
          name: path == parts.first.path ? parts.first.name : _last(path),
          mode: ContentMode.manga,
          parts: parts..sort((a, b) => naturalCompare(a.name, b.name)),
          art: shelves.contains(path) ? pictures[path] ?? const [] : const [],
          cover: shelves.contains(path) && pictures[path] != null
              ? pictures[path]!.firstWhere(
                  (f) => _last(f.path).toLowerCase().startsWith('cover'),
                  orElse: () => pictures[path]!.first,
                )
              : parts.first.files.first,
        ),
    ];
  }

  /// Path of a small cover for [book], or null when it has none.
  Future<String?> cover(LocalBook book) async {
    final from = book.cover;
    if (from == null) return null;
    final args = {
      'uri': from.uri,
      'archive': !isPagePath(from.path),
      'modified': from.modified,
    };
    try {
      final path = await _device.invokeMethod<String>('bookCover', args);
      if (path != null || !Platform.isIOS || args['archive'] == false) {
        return path;
      }
      // iOS can't look inside an archive itself.
      final file = from.uri;
      final bytes = await Isolate.run(() => archiveCover(file));
      if (bytes == null) return null;
      return await _device.invokeMethod<String>('bookCover', {
        ...args,
        'bytes': bytes,
      });
    } catch (_) {
      return null;
    }
  }

  /// [book]'s chapters for the reader. They carry no number on purpose: that
  /// is what trackers are told, and these stay on the phone.
  Future<List<Episode>> chapters(LocalBook book) async {
    if (book.mode != ContentMode.novel) {
      return [
        for (final p in book.parts) Episode(id: p.id, title: p.name, url: p.id),
      ];
    }
    final id = book.parts.single.id;
    final (_, parts) = await _open(id);
    return [
      for (final (i, p) in parts.indexed)
        Episode(
          id: '$i',
          // Only the cover page is usually without a name.
          title: p.title.isNotEmpty
              ? p.title
              : i == 0
              ? book.name
              : '${i + 1}',
          url: '$id/$i',
        ),
    ];
  }

  Future<List<PageImage>> pages(String url) async {
    final part = _files[url];
    if (part == null) return const [];
    if (part.isPictures) {
      final pages = <PageImage>[];
      // A few at a time: one by one is slow, all at once is a thread each.
      for (var i = 0; i < part.files.length; i += 8) {
        final some = part.files.skip(i).take(8);
        final copies = await Future.wait(some.map((f) => _copy(part, f)));
        pages.addAll(copies.nonNulls.map((f) => PageImage(url: f.path)));
      }
      return pages;
    }
    final archive = await _copy(part, part.files.single);
    if (archive == null) return const [];
    final count = await cbzPageCount(archive.path);
    return [
      for (var i = 0; i < count; i++) PageImage(url: cbzUrl(archive.path, i)),
    ];
  }

  Future<ChapterText> text(String url) async {
    final [id, index] = url.split('/');
    final (root, parts) = await _open(id);
    final files = parts[int.parse(index)].files;
    return ChapterText(
      html: await Isolate.run(() => epubHtml(root, files)),
      folder: root.path,
    );
  }

  Future<File?> _copy(LocalBookFile part, ScannedFile file) =>
      _documents.file(file.uri, group: '${part.path}|${part.modified}');

  (String, Future<(Directory, List<EpubPart>)>)? _opened;

  /// The EPUB [id], unpacked. The last one is remembered, as every chapter
  /// asks again.
  Future<(Directory, List<EpubPart>)> _open(String id) async {
    final opened = _opened;
    if (opened != null && opened.$1 == id) {
      try {
        final book = await opened.$2;
        if (await book.$1.exists()) return book;
      } catch (_) {
        // Try again below.
      }
    }
    final book = _unpack(id);
    _opened = (id, book);
    return book;
  }

  Future<(Directory, List<EpubPart>)> _unpack(String id) async {
    final part = _files[id];
    final file = part == null ? null : await _copy(part, part.files.single);
    if (file == null) throw const FileSystemException('Cannot read this book');
    final root = Directory('${file.parent.path}/unpacked');
    return (root, await Isolate.run(() => openEpub(file, root)));
  }

  /// What goes when [parts] of [book] are deleted.
  static List<ScannedFile> filesOf(LocalBook book, List<LocalBookFile> parts) =>
      [
        for (final p in parts) ...p.files,
        if (parts.length == book.parts.length) ...book.art,
      ];

  /// Deletes [files] from the phone. False when something is still there.
  Future<bool> delete(List<ScannedFile> files) async {
    try {
      return await _device.invokeMethod<bool>('deleteDocuments', {
            'uris': [for (final f in files) f.uri],
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
