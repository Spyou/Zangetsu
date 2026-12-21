import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/zmode/zmode_ids.dart';

/// Which thread a comment belongs to. The key uses MAL and TMDB ids and never
/// the source, so the same show opened from any source shares one thread.
///
/// * anime episode: `mal:ID:ep:N`, manga or novel chapter: `mal:ID:ch:N`
/// * manga/manhwa/novel with no MAL page: `mb:ID:ch:N` (MangaBaka id)
/// * TV episode: `tmdb:tv:ID:s1e2`, movie: `tmdb:movie:ID`
class CommentTarget {
  const CommentTarget({
    required this.type,
    this.malId,
    this.tmdbId,
    this.mangabakaId,
    this.isFilm = false,
  });

  final ProviderType type;
  final int? malId;
  final int? tmdbId;

  /// Only used for manga and novels that have no [malId]: MAL always wins, so
  /// one series never ends up with two threads.
  final int? mangabakaId;

  /// A one-part title: one thread, no episode chips.
  final bool isFilm;

  bool get _reading => type == ProviderType.manga || type == ProviderType.novel;

  /// The show-level key the counts are asked for, or null when comments
  /// aren't available for this title (no MAL or TMDB id to hang them on).
  String? get showKey {
    if (malId != null && type != ProviderType.movie) return 'mal:$malId';
    if (mangabakaId != null && _reading) return 'mb:$mangabakaId';
    if (tmdbId != null && !_reading) {
      return isFilm ? 'tmdb:movie:$tmdbId' : 'tmdb:tv:$tmdbId';
    }
    return null;
  }

  /// The thread for one episode or chapter. [number] is the episode or
  /// chapter number; [season] only matters for TMDB shows.
  String? subject({double? number, int? season}) {
    // A one-part anime or manga title has no number to pick: it is just 1.
    final n = _fmt(number ?? (isFilm ? 1 : null));
    if (malId != null && type != ProviderType.movie) {
      if (n == null) return null;
      return 'mal:$malId:${_reading ? 'ch' : 'ep'}:$n';
    }
    if (mangabakaId != null && _reading) {
      return n == null ? null : 'mb:$mangabakaId:ch:$n';
    }
    if (tmdbId != null && !_reading) {
      if (isFilm) return 'tmdb:movie:$tmdbId';
      if (n == null || n.contains('.')) return null;
      return 'tmdb:tv:$tmdbId:s${season ?? 1}e$n';
    }
    return null;
  }

  /// 5, not 5.0; 12.5 stays 12.5. Null when there is no sensible number.
  static String? _fmt(double? v) {
    if (v == null || v.isNaN || v.isInfinite || v < 0) return null;
    if (v == v.roundToDouble()) return v.round().toString();
    final s = v.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '');
    return s.endsWith('.') ? s.substring(0, s.length - 1) : s;
  }

  /// "EP 5" / "CH 12.5" for a thread key, or null for a film or unknown key.
  static String? tag(String subjectKey) {
    final ep = RegExp(
      r'^(?:mal|mb):\d+:(ep|ch):([0-9.]+)$',
    ).firstMatch(subjectKey);
    if (ep != null) return '${ep.group(1)!.toUpperCase()} ${ep.group(2)}';
    final tv = RegExp(r'^tmdb:tv:\d+:s(\d+)e(\d+)$').firstMatch(subjectKey);
    if (tv != null) return 'S${tv.group(1)} E${tv.group(2)}';
    return null;
  }
}

/// Where a comment thread key leads: the metadata page of the title plus the
/// episode or chapter number. Null for keys that have no such page (MangaBaka).
({MediaItem item, double? number})? commentLink(String? subjectKey) {
  final k = subjectKey;
  if (k == null) return null;
  MediaItem item(ZKind kind, ProviderType type, String id) => MediaItem(
    id: id,
    title: '',
    url: ZmodeIds.showUrl(ZCanonical(kind, id)),
    type: type,
    sourceId: ZmodeIds.sourceId,
  );
  final mal = RegExp(r'^mal:(\d+):(ep|ch):([0-9.]+)$').firstMatch(k);
  if (mal != null) {
    final reading = mal.group(2) == 'ch';
    return (
      item: item(
        reading ? ZKind.manga : ZKind.anime,
        reading ? ProviderType.manga : ProviderType.anime,
        'mal:${mal.group(1)}',
      ),
      number: double.tryParse(mal.group(3)!),
    );
  }
  final tv = RegExp(r'^tmdb:tv:(\d+):s\d+e(\d+)$').firstMatch(k);
  if (tv != null) {
    return (
      item: item(ZKind.tv, ProviderType.movie, 'tmdb:${tv.group(1)}'),
      number: double.tryParse(tv.group(2)!),
    );
  }
  final movie = RegExp(r'^tmdb:movie:(\d+)$').firstMatch(k);
  if (movie != null) {
    return (
      item: item(ZKind.movie, ProviderType.movie, 'tmdb:${movie.group(1)}'),
      number: null,
    );
  }
  return null;
}
