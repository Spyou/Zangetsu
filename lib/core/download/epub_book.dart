import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:xml/xml.dart';

/// A chapter of an EPUB: its title and the files that make it up, as paths
/// inside the book.
typedef EpubPart = ({String title, List<String> files});

/// Unpacks [epub] into [into] and lists its chapters in reading order. Throws
/// when it isn't a readable EPUB, copy-protected ones included.
Future<List<EpubPart>> openEpub(File epub, Directory into) async {
  if (!await into.exists()) {
    // Under another name until it's all there, so a half-unpacked book isn't
    // taken for a whole one next time.
    final part = Directory('${into.path}.part');
    if (await part.exists()) await part.delete(recursive: true);
    final stream = InputFileStream(epub.path);
    try {
      await extractArchiveToDisk(ZipDecoder().decodeStream(stream), part.path);
    } finally {
      await stream.close();
    }
    await part.rename(into.path);
  }
  return epubParts(into);
}

/// The chapters of an EPUB already unpacked in [root].
List<EpubPart> epubParts(Directory root) {
  final opfPath = _elements(
    _xml(root, 'META-INF/container.xml'),
    'rootfile',
  ).first.getAttribute('full-path')!;
  final opf = _xml(root, opfPath);

  final hrefs = <String, String>{};
  String? toc;
  for (final item in _elements(opf, 'item')) {
    final id = item.getAttribute('id'), href = item.getAttribute('href');
    if (id == null || href == null) continue;
    final path = hrefs[id] = _join(opfPath, href);
    final isNav =
        item.getAttribute('properties')?.split(' ').contains('nav') ?? false;
    if (isNav ||
        (toc == null &&
            item.getAttribute('media-type') == 'application/x-dtbncx+xml')) {
      toc = path;
    }
  }
  final spine = [
    for (final ref in _elements(opf, 'itemref'))
      if (hrefs[ref.getAttribute('idref')] case final path?)
        if (_file(root, path).existsSync()) path,
  ];
  if (spine.isEmpty) throw const FormatException('No chapters in this EPUB');
  if (_locked(root).any(spine.contains)) {
    throw const FormatException('This EPUB is copy-protected');
  }

  var titles = const <String, String>{};
  try {
    if (toc != null) titles = _titles(root, toc);
  } catch (_) {
    // A broken contents page only costs the chapter names.
  }
  final parts = <EpubPart>[];
  for (final path in spine) {
    final title = titles[path];
    // Long chapters are often split over several files, and only the first is
    // in the contents.
    if (title == null && parts.isNotEmpty && titles.isNotEmpty) {
      parts.last.files.add(path);
    } else {
      parts.add((title: title ?? _headingOf(root, path), files: [path]));
    }
  }
  return parts;
}

/// The text of a chapter, with its pictures as paths relative to [root].
String epubHtml(Directory root, List<String> files) {
  final out = StringBuffer();
  for (final path in files) {
    final body = _html(root, path).body;
    if (body == null) continue;
    for (final e in body.querySelectorAll('script, style')) {
      e.remove();
    }
    // Covers are usually a picture wrapped in an SVG.
    for (final svg in body.querySelectorAll('svg')) {
      final href = _href(svg.querySelector('image'));
      if (href == null) continue;
      svg.replaceWith(dom.Element.tag('img')..attributes['src'] = href);
    }
    for (final img in body.querySelectorAll('img')) {
      final src = img.attributes['src'];
      if (src == null || src.startsWith('data:')) continue;
      // Nothing about a local book goes online, not even a remote picture.
      if (Uri.tryParse(src)?.hasScheme ?? true) {
        img.remove();
        continue;
      }
      img.attributes['src'] = Uri(
        pathSegments: _join(path, src).split('/'),
      ).toString();
    }
    // Links between chapters lead nowhere in the reader.
    for (final a in body.querySelectorAll('a')) {
      if (!(a.attributes['href'] ?? '').startsWith('http')) {
        a.attributes.remove('href');
      }
    }
    out.write(body.innerHtml);
  }
  return out.toString();
}

String? _href(dom.Element? e) {
  for (final a in e?.attributes.entries ?? const <MapEntry<Object, String>>[]) {
    if (a.key.toString().endsWith('href')) return a.value;
  }
  return null;
}

File _file(Directory root, String path) => File('${root.path}/$path');

String _read(Directory root, String path) =>
    utf8.decode(_file(root, path).readAsBytesSync(), allowMalformed: true);

XmlDocument _xml(Directory root, String path) =>
    XmlDocument.parse(_read(root, path).replaceFirst('\u{FEFF}', ''));

Iterable<XmlElement> _elements(XmlNode node, String name) =>
    node.descendantElements.where((e) => e.localName == name);

/// Read as HTML, where `<title/>` or `<a id="x"/>` would never close and
/// swallow what comes after it.
dom.Document _html(Directory root, String path) => html_parser.parse(
  _read(root, path).replaceAllMapped(
    RegExp(
      r'<(title|script|style|a|p|div|span|i|b|em|strong|h[1-6])(\s[^<>]*)?/>',
    ),
    (m) => '<${m[1]}${m[2] ?? ''}></${m[1]}>',
  ),
);

/// [href] as written in [from], as a path inside the book.
String _join(String from, String href) {
  try {
    final base = Uri(pathSegments: from.split('/'));
    return base.resolve(href).pathSegments.join('/');
  } on FormatException {
    return href;
  }
}

/// File → chapter name, from an EPUB 3 nav page or an EPUB 2 ncx. The first
/// name wins when several point into one file.
Map<String, String> _titles(Directory root, String toc) {
  final out = <String, String>{};
  void add(String? href, String text) {
    final title = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (href == null || title.isEmpty) return;
    out.putIfAbsent(_join(toc, href), () => title);
  }

  if (toc.toLowerCase().endsWith('.ncx')) {
    for (final point in _elements(_xml(root, toc), 'navPoint')) {
      add(
        point.childElements
            .where((e) => e.localName == 'content')
            .firstOrNull
            ?.getAttribute('src'),
        point.childElements
                .where((e) => e.localName == 'navLabel')
                .firstOrNull
                ?.innerText ??
            '',
      );
    }
    return out;
  }
  // The other navs in there list pages and landmarks.
  final navs = _html(root, toc).querySelectorAll('nav');
  final nav = navs.where((n) => n.attributes['epub:type'] == 'toc').firstOrNull;
  for (final a
      in (nav ?? navs.firstOrNull)?.querySelectorAll('a') ??
          const <dom.Element>[]) {
    add(a.attributes['href'], a.text);
  }
  return out;
}

String _headingOf(Directory root, String path) {
  final page = _html(root, path);
  final heading = page.querySelector('h1, h2, h3, title')?.text.trim() ?? '';
  return heading.replaceAll(RegExp(r'\s+'), ' ');
}

/// Files the book says are encrypted. Fonts often are, which is harmless.
Set<String> _locked(Directory root) {
  if (!_file(root, 'META-INF/encryption.xml').existsSync()) return const {};
  return {
    for (final e in _elements(
      _xml(root, 'META-INF/encryption.xml'),
      'CipherReference',
    ))
      if (e.getAttribute('URI') case final uri?) _join('x', uri),
  };
}
