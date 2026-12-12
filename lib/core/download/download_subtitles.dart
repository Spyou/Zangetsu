import 'dart:io';

import 'package:dio/dio.dart';

import '../models/video_source.dart';
import 'download_record.dart';
import 'hls_downloader.dart';

/// Saves provider sidecars and merged HLS subtitle renditions for offline playback.
Future<List<OfflineSubtitle>> downloadSubtitles({
  required Dio dio,
  required Directory directory,
  required String fileStem,
  required String url,
  required Map<String, String> headers,
  required List<Subtitle> subtitles,
  required bool fromHls,
  required bool Function() canceled,
}) async {
  final dir = directory;
  await dir.create(recursive: true);
  final saved = <OfflineSubtitle>[];
  var idx = 0;
  for (final sub in subtitles) {
    if (canceled()) break;
    idx++;
    try {
      final path =
          '${dir.path}/${fileStem}_${_safeLanguage(sub.lang)}_$idx'
          '${_subtitleExtension(sub.url, sub.format)}';
      final resp = await dio.get<List<int>>(
        sub.url,
        options: Options(responseType: ResponseType.bytes, headers: headers),
      );
      final bytes = resp.data;
      if (bytes == null || bytes.isEmpty) continue;
      await File(path).writeAsBytes(bytes, flush: true);
      saved.add(
        OfflineSubtitle(
          lang: sub.lang,
          label: sub.label,
          path: path,
          isDefault: sub.isDefault,
        ),
      );
    } catch (_) {
      /* skip this track */
    }
  }
  // HLS renditions, merged into one .vtt each. After the sidecars so an
  // explicitly advertised track wins when a stream offers both.
  if (fromHls && !canceled()) {
    final seen = saved.map((s) => '${s.lang}|${s.label}').toSet();
    final tracks = await HlsDownloader(
      dio,
    ).fetchSubtitleTracks(url, headers, canceled: canceled);
    for (final t in tracks) {
      if (canceled()) break;
      if (!seen.add('${t.lang}|${t.label}')) continue;
      idx++;
      try {
        final path = '${dir.path}/${fileStem}_$idx.vtt';
        await File(path).writeAsString(t.vtt, flush: true);
        saved.add(
          OfflineSubtitle(
            lang: t.lang,
            label: t.label,
            path: path,
            isDefault: t.isDefault,
          ),
        );
      } catch (_) {
        /* skip this track */
      }
    }
  }
  return saved;
}

String _safeLanguage(String language) =>
    language.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');

/// Subtitle file extension (incl. dot) from the url, then the declared
/// [format], defaulting to .vtt.
String _subtitleExtension(String url, String? format) {
  final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
  for (final e in const ['.vtt', '.srt', '.ass', '.ssa', '.sub']) {
    if (path.endsWith(e)) return e;
  }
  final f = (format ?? '').toLowerCase();
  if (f.contains('srt')) return '.srt';
  if (f.contains('ass')) return '.ass';
  if (f.contains('ssa')) return '.ssa';
  return '.vtt';
}
