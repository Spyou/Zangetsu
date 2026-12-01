import '../models/media_extras.dart';
import '../models/media_item.dart';
import '../models/provider_info.dart';
import '../playback/watch_history.dart';
import '../zmode/zmode_ids.dart';
import 'custom_poster_prefs.dart';
import 'custom_poster_url_resolver.dart';

/// Applies the Custom Poster Source to Zangetsu's content models.
///
/// Poster URLs are resolved per title here. It
/// deliberately returns the *resolved URL only* (or null): the caller keeps
/// its original poster and hands both to the image widget, so a failed custom
/// load can fall back without touching the model or the cached list.
class CustomPosterSource {
  CustomPosterSource._();

  /// Custom poster for a browse/detail [MediaItem], or null to keep [cover].
  ///
  /// Manga and novel rows always return null: their covers come from reading
  /// sources and carry no IMDb/TMDB identity, so a poster service has nothing
  /// to key on.
  static String? urlForItem(
    MediaItem item, {
    required CustomPosterSurface surface,
    required String shape,
  }) {
    if (item.type == ProviderType.manga || item.type == ProviderType.novel) {
      return null;
    }
    final pattern = CustomPosterPrefs.patternForSurface(surface);
    if (pattern.isEmpty) return null;
    if (shape == 'landscape' &&
        !CustomPosterUrlResolver.patternSupportsShape(pattern)) {
      // A poster-only service cannot supply 16:9 art. Keep the real backdrop
      // rather than stretching a portrait poster into a wide card.
      return null;
    }
    return CustomPosterUrlResolver.resolve(
      pattern,
      idsForItem(item),
      contentTypeForItem(item),
      shape: shape,
    );
  }

  static CustomPosterIds idsForItem(MediaItem item) =>
      CustomPosterUrlResolver.extractIds(
        item.id,
        explicitImdbId: item.imdbId,
        explicitTmdbId: item.tmdbId?.toString(),
        explicitAnilistId: item.anilistId?.toString(),
        explicitMalId: item.malId?.toString(),
      );

  /// `movie` or `series` for the `{type}` placeholder.
  static String contentTypeForItem(MediaItem item) {
    if (item.tmdbIsTv) return 'series';
    final id = item.id;
    // An id that says "movie" wins over the blanket anime rule below, so an
    // anime film that carries a movie id isn't asked for as a series.
    if (id.startsWith('movie:') || id.startsWith('tmdb:movie:')) return 'movie';
    if (id.startsWith('series:') ||
        id.startsWith('tv:') ||
        id.startsWith('tmdb:tv:')) {
      return 'series';
    }
    // The model has no film/series flag for anime, so an anime without a movie
    // id is treated as a series (the common case).
    return item.type == ProviderType.anime ? 'series' : 'movie';
  }

  /// Custom poster for a Continue Watching entry.
  ///
  /// History stores the show URL (`zm://kind/id`) rather than a `MediaItem`;
  /// parsing it recovers the canonical metadata id. Source-native history rows
  /// have no metadata id, so they simply keep their thumbnail.
  static String? urlForHistory(
    HistoryEntry entry, {
    required CustomPosterSurface surface,
    required String shape,
  }) {
    final pattern = CustomPosterPrefs.patternForSurface(surface);
    if (pattern.isEmpty) return null;
    // Continue Watching cards are landscape. A pattern without {shape} can
    // still supply art — resolve it as a poster and let the card display it
    // (the poster field is overlaid on Continue Watching items).
    final actualShape =
        shape == 'landscape' &&
            !CustomPosterUrlResolver.patternSupportsShape(pattern)
        ? 'poster'
        : shape;
    return CustomPosterUrlResolver.resolve(
      pattern,
      idsForHistory(entry),
      contentTypeForHistory(entry),
      shape: actualShape,
    );
  }

  static CustomPosterIds idsForHistory(HistoryEntry entry) {
    final canonical = ZmodeIds.parseShow(entry.showUrl);
    final id = canonical?.id ?? entry.showId;
    return CustomPosterUrlResolver.extractIds(
      id,
      explicitMalId: entry.malId?.toString(),
    );
  }

  static String contentTypeForHistory(HistoryEntry entry) {
    final kind = ZmodeIds.parseShow(entry.showUrl)?.kind;
    if (kind == ZKind.movie) return 'movie';
    return 'series';
  }

  /// Custom poster for a Details → Relations/More Like This card.
  static String? urlForRelation(
    MediaRelation relation, {
    required CustomPosterSurface surface,
    required String shape,
  }) {
    if (relation.isReading) return null;
    final pattern = CustomPosterPrefs.patternForSurface(surface);
    if (pattern.isEmpty) return null;
    if (shape == 'landscape' &&
        !CustomPosterUrlResolver.patternSupportsShape(pattern)) {
      return null;
    }
    return CustomPosterUrlResolver.resolve(
      pattern,
      idsForRelation(relation),
      relation.tmdbId != null && !relation.tmdbIsTv ? 'movie' : 'series',
      shape: shape,
    );
  }

  static CustomPosterIds idsForRelation(MediaRelation relation) {
    final tmdbId = relation.tmdbId?.toString();
    final malId = relation.malId?.toString();
    final anilistId = relation.anilistId?.toString();
    final metaId = tmdbId != null
        ? 'tmdb:$tmdbId'
        : malId != null
        ? 'mal:$malId'
        : anilistId != null
        ? 'anilist:$anilistId'
        : '';
    return CustomPosterUrlResolver.extractIds(
      metaId,
      explicitTmdbId: tmdbId,
      explicitMalId: malId,
      explicitAnilistId: anilistId,
    );
  }
}
