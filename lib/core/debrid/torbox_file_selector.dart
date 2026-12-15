import 'torbox_api_client.dart';

final _videoExtension = RegExp(
  r'\.(mkv|mp4|m4v|webm|mov|avi|ts|m2ts)$',
  caseSensitive: false,
);
final _bonus = RegExp(
  r'(?:^|[^a-z0-9])(?:samples?|trailers?|extras?)(?:[^a-z0-9]|$)',
  caseSensitive: false,
);

String _basename(String path) => path.split(RegExp(r'[/\\]')).last;

String _normalizedName(String path) =>
    _basename(path)
        .toLowerCase()
        .replaceAll(_videoExtension, '')
        .replaceAll(RegExp(r'\band\b'), '')
        .replaceAll(RegExp(r'[^a-z0-9\u0080-\uffff]+'), '');

bool _matchesEpisode(String name, int? season, int episode) {
  final matches = RegExp(
    r'(?:^|[^a-z0-9])(?:s(\d+)\s*e(\d+)|(\d+)x(\d+))(?!\d)',
    caseSensitive: false,
  ).allMatches(name);
  if (matches.isNotEmpty) {
    return matches.any(
      (match) =>
          (season == null || int.parse((match[1] ?? match[3])!) == season) &&
          int.parse((match[2] ?? match[4])!) == episode,
    );
  }
  if (season != null && season > 1) return false;
  final number = '0*$episode';
  return RegExp(
    '(?:^|[^a-z0-9])(?:ep(?:isode)?[ ._-]*|e[ ._-]*)$number(?:v[0-9]+)?(?![a-z0-9])'
    '|(?:^|[ ._\\[-])$number(?:v[0-9]+)?(?=\\s*\\[|[ ._\\])]|\$)',
    caseSensitive: false,
  ).hasMatch(name);
}

TorboxFile? selectTorboxFile(
  List<TorboxFile> files, {
  int? fileIndex,
  String? filenameHint,
  int? season,
  int? episode,
}) {
  final videos = files
      .where(
        (file) =>
            file.id >= 0 &&
            (_videoExtension.hasMatch(file.name) ||
                _videoExtension.hasMatch(file.shortName ?? '')),
      )
      .toList();
  if (videos.isEmpty) return null;
  final main = videos
      .where(
        (file) =>
            !_bonus.hasMatch(file.name) &&
            !_bonus.hasMatch(file.shortName ?? ''),
      )
      .toList();
  final candidates = main.isEmpty ? videos : main;
  if (fileIndex != null &&
      fileIndex >= 0 &&
      fileIndex < files.length &&
      candidates.contains(files[fileIndex])) {
    return files[fileIndex];
  }
  Iterable<String> names(TorboxFile file) => [
    _basename(file.name),
    if (file.shortName != null) _basename(file.shortName!),
  ];

  if (filenameHint != null && filenameHint.trim().isNotEmpty) {
    final exact = _basename(filenameHint.trim()).toLowerCase();
    for (final file in candidates) {
      if (names(file).any((name) => name.toLowerCase() == exact)) return file;
    }
    final normalized = _normalizedName(exact);
    for (final file in candidates) {
      if (normalized.isNotEmpty &&
          names(file).any((name) => _normalizedName(name) == normalized)) {
        return file;
      }
    }
  }
  if (episode != null && episode >= 0) {
    final matching = candidates
        .where(
          (file) =>
              names(file).any((name) => _matchesEpisode(name, season, episode)),
        )
        .toList();
    if (matching.isNotEmpty) {
      return matching.reduce((a, b) => a.size >= b.size ? a : b);
    }
  }
  return candidates.reduce((a, b) => a.size >= b.size ? a : b);
}
