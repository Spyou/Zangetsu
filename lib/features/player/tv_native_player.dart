import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/di/injector.dart';
import '../../core/discord/discord_presence.dart';
import '../../core/discord/discord_rpc.dart';
import '../../core/metadata/episode_metadata_service.dart';
import '../../core/metadata/synopsis.dart';
import '../../core/models/episode.dart';
import '../../core/models/episode_title.dart';
import '../../core/models/film.dart';
import '../../core/models/provider_info.dart';
import '../../core/models/video_source.dart';
import '../../core/playback/filler_service.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/playback/title_prefs.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/skip_service.dart';
import '../../core/playback/source_selection.dart';
import '../../core/playback/subtitle_download_service.dart';
import '../../core/privacy/incognito_mode.dart';
import '../../core/playback/subtitle_language.dart';
import '../../core/playback/subtitle_translate_service.dart';
import '../../core/playback/subtitle_encode_skew.dart';
import '../../core/playback/subtitle_font_stage.dart';
import '../../core/playback/subtitle_search_service.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/repository/source_repository.dart';
import '../../core/share/local_video_link.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/tv/tv_playback_failure.dart';
import '../../core/zmode/playback_resolver.dart';
import '../../core/zmode/source_matcher.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../core/playback/tv_playback_tracker.dart';
import '../../core/playback/tv_track_helpers.dart';
import '../../core/playback/watch_history.dart';
import '../../core/theme/app_colors.dart';
import '../../core/torrent/torrent_prefs.dart';
import '../../core/torrent/torrent_service.dart';
import '../../core/torrent/torrent_util.dart';
import '../../core/ui/performance_prefs.dart';
import '../detail/cubit/detail_cubit.dart' show seasonOf;
import 'phone_playback_launch.dart'
    show PhoneNativePlayer, autoDownloadedPhoneSubtitle, phoneQualityHeight;
import 'playback_loading_title.dart' show playbackArtworkHeaders;
import 'subtitle_font_service.dart';
import 'tv_progressive_sources.dart';

/// What the native TV player's loading card says about each episode.
Map<String, dynamic> tvEpisodeCardData(
  List<Episode> episodes, {
  required bool isMovie,
}) => {
  'isMovie': isMovie,
  'still': PerformancePrefs.enabled,
  'episodes': [
    for (final (i, ep) in episodes.indexed)
      {
        'index': i,
        'cardNumber': ep.number,
        'cardName': episodeCardName(ep),
        'season': seasonOf(ep),
      },
  ],
};

/// Launches and services the fully-native TV player (TvPlayerActivity —
/// real-window ExoPlayer/SurfaceView) instead of the Flutter platform-view
/// player, for TVs that black-screen the embedded surface.
///
/// The channel is bidirectional on `zangetsu/tv_player`:
///  - Dart → native `launch`      : open the player with the first episode ready.
///  - native → Dart `resolveEpisode`: resolve a stream on demand (episode switch,
///                                     Next Episode) using the SAME resolver +
///                                     [pickDefault] the Flutter player uses.
///  - native → Dart `saveProgress` : persist resume + Continue Watching for an
///                                     episode (on switch and on exit).
///
/// Resolution and persistence stay entirely in Dart; nothing here touches the
/// phone (media_kit) player.
class TvNativePlayer {
  static const _ch = MethodChannel('zangetsu/tv_player');
  static bool _handlerBound = false;

  /// Set when [play] fails during source resolution — surfaced by
  /// [launchTvPlayback] instead of a generic error dialog.
  static TvPlaybackLoadFailure? lastFailure;

  /// Populated when the native ExoPlayer reports a fatal playback error
  /// (e.g. PARSING_CONTAINER_NOT_SUPPORTED) — the source resolved fine, but
  /// the stream couldn't play. [launchTvPlayback] reads this after [play]
  /// returns and offers Try Next Source / Select Source. Null when play
  /// succeeded or the user simply backed out.
  static String? lastPlaybackErrorCode;

  /// The episode the native player was on when it reported [lastPlaybackErrorCode].
  /// The viewer may have moved past the start episode, so an automatic source
  /// hop must replay THIS one, not the one the session opened on.
  static int? lastPlaybackErrorIndex;

  /// How long a fresh (non-fast) re-resolve may take after the native player
  /// reports an expired link (HTTP 403). Same budget as the phone player.
  @visibleForTesting
  static Duration refreshTimeout = const Duration(seconds: 15);

  /// How long the picker waits on the running resolve's snapshot.
  static const Duration pollSnapshotTimeout = Duration(seconds: 2);

  // Current session context — set on [play], read by the native→Dart handlers.
  // Only one native player is on screen at a time, so a plain static context is
  // enough (a new play() overwrites it).
  static Future<List<VideoSource>> Function(String episodeUrl)? _resolve;
  static TvProgressiveSources? _progressiveSources;
  static int _session = 0;
  static List<Episode> _episodes = const [];
  static String _sourceId = '';
  static String _showId = '';
  static String? _showUrl;
  static String _showTitle = '';
  static String? _cover;
  static Map<String, String>? _coverHeaders;
  static int? _malId;
  static String? _skipTitle;
  static String? _skipImdbId;
  static int? _skipTmdbId;
  static bool _skipIsTv = false;
  static TvPlaybackTracker? _tracker;
  static List<SubtitleSearchResult> _subResults =
      const []; // last online search
  static String _category = 'sub';
  static ResumeStore? _resume;
  static String? _torrentId; // active torrent stream (stopped on switch/close)

  /// Returns `false` when the episode could not be resolved or started (no
  /// sources, torrent blocked, etc.). Callers should surface that to the user;
  /// this method itself has no UI.
  static Future<bool> play({
    required String sourceId,
    required List<Episode> episodes,
    required int startIndex,
    required ResumeStore resume,
    required Future<List<VideoSource>> Function(String episodeUrl)
    resolveSources,
    Future<List<VideoSource>> Function(String episodeUrl)? pollSources,
    String? showUrl,
    String? showTitle,
    String? cover,
    Map<String, String>? coverHeaders,
    String? loadingArtwork,
    String? loadingLogo,
    String category = 'sub',
    List<String> availableCategories = const [],
    int? malId,
    String? scrobbleTitle,
    int? tmdbId,
    bool tmdbIsTv = false,
    bool isMovie = false,
    String? imdbId,
    String? synopsis,
    String? year,
    List<String> cast = const [],
  }) async {
    if (startIndex < 0 || startIndex >= episodes.length) return false;
    lastFailure = null;
    lastPlaybackErrorCode = null;
    lastPlaybackErrorIndex = null;

    final session = ++_session;
    _subtitleLookups.clear();
    _stopProgressiveSources();
    _resolve = resolveSources;
    _episodes = episodes;
    _sourceId = sourceId;
    _showUrl = showUrl;
    _showId = showUrl ?? sourceId;
    _showTitle = showTitle ?? '';
    _cover = cover;
    _coverHeaders = coverHeaders;
    _malId = malId;
    _skipTitle = scrobbleTitle;
    _skipImdbId = imdbId;
    _skipTmdbId = tmdbId;
    _skipIsTv = tmdbIsTv;
    _category = category;
    _resume = resume;
    _tracker = TvPlaybackTracker(
      malId: malId,
      scrobbleTitle: scrobbleTitle,
      tmdbId: tmdbId,
      tmdbIsTv: tmdbIsTv,
      imdbId: imdbId,
    );
    if (sourceId == ZmodeIds.sourceId && sl.isRegistered<PlaybackResolver>()) {
      final resolver = sl<PlaybackResolver>();
      _progressiveSources = TvProgressiveSources(
        (url, cut) => resolver
            .resolveProgressive(url, category: cut, stopAfterFirstWave: true)
            .map((event) => event.streams),
        poll: (url, cut) async =>
            (await resolver.polledSources(url, category: cut)).sources,
      );
    } else if (pollSources != null) {
      _progressiveSources = TvProgressiveSources(
        (url, _) => Stream.fromFuture(resolveSources(url)),
        poll: (url, _) => pollSources(url),
      );
    }
    if (!_handlerBound) {
      _ch.setMethodCallHandler(_onNativeCall);
      _handlerBound = true;
    }

    final ep = _episodes[startIndex];
    // Full subtitle style, computed the SAME way as the Flutter PlatformView TV
    // player so both render identically (colour, box, outline, font).
    final prefs = sl<PlaybackPrefs>();
    final subStyle = captionStyleFromPrefs(
      scale: prefs.subtitleScale,
      colorHex: prefs.subtitleColorHex,
      bgOpacity: prefs.subtitleBgOpacity,
      font: prefs.subtitleFont,
      outlineType: prefs.subtitleOutlineType,
    );
    final subFontPath = await () async {
      await SubtitleFontService.instance.ensure(prefs.subtitleFont);
      return stageSubtitleFont(prefs.subtitleFont);
    }();

    // Filler flags: use warm cache immediately so launch isn't blocked; push an
    // update over the channel if the Tenrai fetch lands after the player is up.
    final warm = malId != null ? FillerService.instance.peekCache(malId) : null;
    final fillerFlags = _fillerFlags(_episodes, warm ?? const {});
    if (malId != null) {
      unawaited(
        FillerService.instance.fillerEpisodes(malId).then((s) async {
          if (s.isEmpty && warm == null) return;
          final flags = _fillerFlags(_episodes, s);
          try {
            await _ch.invokeMethod<void>('setFillerInfo', {
              'fillerFlags': flags,
              'autoSkipFiller': prefs.autoSkipFiller,
            });
          } catch (_) {}
        }),
      );
    }

    final startupArtwork = [
      ep.thumbnail,
      loadingArtwork,
      cover,
    ].whereType<String>().where((url) => url.trim().isNotEmpty).firstOrNull;
    // Home doesn't say, so there the app's own film check decides. It also
    // catches live channels: one entry named after the channel.
    final film =
        isMovie ||
        episodes.length == 1 &&
            isFilmContent(
              episodes: episodes,
              showTitle: showTitle,
              tmdbId: tmdbId,
              tmdbIsTv: tmdbIsTv,
              zmUrl: showUrl,
            );
    final launch = _ch.invokeMapMethod<String, dynamic>('launch', {
      'resolveOnOpen': true,
      'cardData': tvEpisodeCardData(episodes, isMovie: film),
      'title': _showTitle,
      // Pause-sheet metadata (shown after a few seconds paused).
      'synopsis': ?cleanSynopsis(synopsis),
      'year': ?year,
      'cast': cast.take(6).toList(),
      'loadingArtwork': startupArtwork,
      'loadingLogo': ?loadingLogo,
      'loadingArtworkHeaders': ?playbackArtworkHeaders(
        startupArtwork,
        cover,
        coverHeaders,
      ),
      'episodeLabel': _episodeLabel(ep),
      'episodeLabels': [for (final e in _episodes) _episodeLabel(e)],
      // Up-next card picture; empty string = none.
      'episodeThumbs': [for (final e in _episodes) e.thumbnail ?? ''],
      'episodeCount': episodes.length,
      'startIndex': startIndex,
      'category': category,
      'availableCategories': availableCategories,
      'accentColor': AppColors.accent.toARGB32(),
      'decoderMode': prefs.tvDecoderMode.wireValue,
      // Playback + subtitle-style defaults from the shared prefs.
      'defaultSpeed': prefs.defaultSpeed,
      'volumeBoost': prefs.volumeBoost,
      // Buffer preset → ExoPlayer LoadControl. Resolved Dart-side so the
      // preset→number mapping stays in PlaybackPrefs (one place, unit-tested)
      // rather than being written a second time in Kotlin.
      ...prefs.exoBufferParams,
      'subtitleScale': subStyle.scale,
      'subtitleFgColor': subStyle.fgColor,
      'subtitleBgColor': subStyle.bgColor,
      'subtitleEdge': subStyle.edge,
      'subtitleEdgeType': subStyle.edgeType,
      'subtitleColorHex': prefs.subtitleColorHex,
      'subtitleOutlineType': prefs.subtitleOutlineType,
      'subtitleFontFamily': prefs.subtitleFont,
      'subtitlePositionPref': prefs.subtitlePosition,
      'subtitleBgOpacity': prefs.subtitleBgOpacity,
      'subtitleFontPath': ?subFontPath,
      // What this show starts with: its own saved pick, else the setting.
      'subtitlePreference': _subtitlePreference(),
      'audioPreference':
          _titlePref((t, show) => t.audioTrack(_sourceId, show)) ?? '',
      'preferredQuality': phoneQualityHeight(_preferredQuality()),
      'autoTranslateTo': prefs.autoTranslateSubtitles
          ? prefs.translateSubtitleTo
          : '',
      'subtitleApiKeySet': prefs.subtitleApiKey.trim().isNotEmpty,
      'autoplayNext': prefs.autoplayNext,
      'megaSkip': prefs.megaSkip,
      'megaSkipSeconds': prefs.megaSkipSeconds,
      'skipIntro': prefs.skipIntro,
      'autoSkipOp': prefs.autoSkipOp,
      'autoSkipEd': prefs.autoSkipEd,
      'autoSkipRecap': prefs.autoSkipRecap,
      'autoSkipFiller': prefs.autoSkipFiller,
      'fillerFlags': fillerFlags,
    });
    // Enrichment can finish behind the player. Preserve the current cut if
    // an episode/category switch replaced the list while metadata was loading.
    unawaited(
      _enrichEpisodes(
        episodes,
        malId: malId,
        tmdbId: tmdbId,
        tmdbIsTv: tmdbIsTv,
        anime: scrobbleTitle != null || malId != null,
      ).then((enriched) {
        if (_session == session && identical(_episodes, episodes)) {
          _episodes = enriched;
          unawaited(
            _ch
                .invokeMethod<void>(
                  'setCardData',
                  tvEpisodeCardData(enriched, isMovie: film),
                )
                .catchError((_) {}),
          );
        }
      }),
    );
    var isCurrentSession = false;
    final res = await launch.whenComplete(() {
      isCurrentSession = _session == session;
      if (isCurrentSession) {
        _session++;
        _stopProgressiveSources();
      }
    });

    if (!isCurrentSession) return true;
    debugPrint('[TvNativePlayer] launch returned: $res');

    // Player closed — stop any active torrent stream.
    _stopTorrent();
    // On close the native side returns the FINAL episode + position, so a session
    // that switched episodes saves progress against the right one.
    final index = (res?['episodeIndex'] as num?)?.toInt() ?? startIndex;
    final posMs = (res?['positionMs'] as num?)?.toInt() ?? 0;
    final durMs = (res?['durationMs'] as num?)?.toInt() ?? 0;
    _saveProgress(index, posMs, durMs);
    _tracker?.stopLive();
    // A fatal ExoPlayer error (e.g. PARSING_CONTAINER_NOT_SUPPORTED) is
    // reported on the channel BEFORE the activity finishes; the result flag
    // confirms it so launchTvPlayback can offer Try Next Source / Select Source.
    if ((res?['playbackError'] as bool?) ?? false) {
      lastPlaybackErrorCode ??= 'PLAYBACK_FAILED';
    }
    // Player closed → drop Watching, then restore browsing. The detail screen
    // stays mounted underneath and won't re-fire it.
    _announceBrowsing();
    return res?['launched'] == true && res?['sourceLookupFailed'] != true;
  }

  /// Handles native→Dart calls while the player is on screen.
  static Future<dynamic> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'resolveEpisode':
        final session = _session;
        final args = (call.arguments as Map).cast<String, dynamic>();
        final index = (args['index'] as num?)?.toInt() ?? -1;
        final category = (args['category'] as String?) ?? _category;
        if (index < 0 || index >= _episodes.length) return null;
        // Self-contained Sub/Dub swap: don't rely on setCategory finishing
        // first (Kotlin fires both; Flutter may interleave them). Opaque
        // episode urls need the other cut's list or Sub keeps playing Dub.
        final epIndex = args['opening'] == true
            ? index
            : await _ensureEpisodesForCategory(index, category);
        if (_session != session || epIndex < 0 || epIndex >= _episodes.length) {
          return null;
        }
        final ep = _episodes[epIndex];
        final picked = await _resolveSource(ep, category: category);
        if (_session != session || picked == null) return null;
        final src = await _withDownloadedSubtitle(
          await _withSkewedSubtitles(picked),
          ep,
        );
        if (_session != session) return null;
        final playUrl = await _playableUrl(src.url);
        if (_session != session || playUrl == null) return null;
        _category = category;
        _tracker?.maybeMarkWatching();
        final mark = _resume?.get(_sourceId, _showId, ep.id);
        // Episode switch / Next Episode → advance the Discord "Watching" line.
        _announceWatching(
          ep,
          positionMs: mark?.position.inMilliseconds ?? 0,
          durationMs: mark?.duration.inMilliseconds ?? 0,
        );
        return {
          ..._streamPayload(src, mark?.position.inMilliseconds ?? 0),
          'url': playUrl,
          'episodeLabel': _episodeLabel(ep),
          // The provider that served this episode, for the native Info panel.
          'providerName': _providerName(epIndex, category),
        };
      case 'saveProgress':
        final args = (call.arguments as Map).cast<String, dynamic>();
        final index = (args['index'] as num?)?.toInt() ?? -1;
        final posMs = (args['positionMs'] as num?)?.toInt() ?? 0;
        final durMs = (args['durationMs'] as num?)?.toInt() ?? 0;
        final completed = args['completed'] as bool? ?? false;
        _saveProgress(index, posMs, durMs, completed: completed);
        if (index >= 0 && index < _episodes.length) {
          _tracker?.liveProgress(
            index: index,
            episode: _episodes[index],
            seasonEpisode: seasonEpisodeOf(_episodes, _episodes[index]),
            positionMs: posMs,
            durationMs: durMs,
            playing: args['playing'] as bool? ?? true,
            completed: completed,
          );
          _announceWatching(
            _episodes[index],
            positionMs: posMs,
            durationMs: durMs,
            playing: args['playing'] as bool? ?? true,
          );
        }
        return null;
      case 'trackingTick':
        // Slow heartbeat from the native player while it plays. Saves the
        // resume position and Continue Watching locally (no forced cloud push),
        // so an abrupt exit still leaves the title in the row, and feeds the
        // live tracker timeline.
        final args = (call.arguments as Map).cast<String, dynamic>();
        final index = (args['index'] as num?)?.toInt() ?? -1;
        if (index < 0 || index >= _episodes.length) return null;
        final position = (args['positionMs'] as num?)?.toInt() ?? 0;
        final duration = (args['durationMs'] as num?)?.toInt() ?? 0;
        if (args['playing'] == true) {
          _saveLocal(index, position, duration, flush: false);
        }
        final progressive = _progressiveSources;
        if (progressive != null &&
            duration > 0 &&
            position >= duration * .85 &&
            index + 1 < _episodes.length &&
            args['playing'] == true) {
          unawaited(
            progressive.prefetch(
              tvEpisodeUrl(_episodes[index + 1].url, _category),
              _category,
            ),
          );
        }
        _tracker?.liveProgress(
          index: index,
          episode: _episodes[index],
          seasonEpisode: seasonEpisodeOf(_episodes, _episodes[index]),
          positionMs: (args['positionMs'] as num?)?.toInt() ?? 0,
          durationMs: (args['durationMs'] as num?)?.toInt() ?? 0,
          playing: args['playing'] as bool? ?? true,
          completed: args['completed'] as bool? ?? false,
        );
        return null;
      case 'setCategory':
        // The native player switched sub/dub — remember it for this title so the
        // next launch opens in the same version (mirrors the ExoPlayer player).
        // Also re-fetch via CatalogueRepository so Z Mode's remembered cut
        // updates before the next resolveEpisode (sources() has no category
        // arg). SourceRepository would leave the cut on sub and keep Japanese.
        final cat = (call.arguments as Map)['category'] as String?;
        if (cat != null) {
          _category = cat;
          if (_showUrl != null) {
            await sl<TitlePrefsStore>().setCategory(_sourceId, _showUrl!, cat);
            try {
              final other = await sl<CatalogueRepository>().episodes(
                _showUrl!,
                category: cat,
                sourceId: _sourceId,
              );
              if (other.isNotEmpty) {
                _episodes = await _enrichEpisodes(other);
              }
            } catch (_) {}
          }
        }
        return null;
      case 'rememberSubtitle':
        // Native track pick — remember it for this show, same as the mpv
        // player's in-player picker. 'off' is a real choice, not empty.
        final choice = (call.arguments as Map)['choice'] as String?;
        if (choice != null &&
            choice.isNotEmpty &&
            !IncognitoMode.on &&
            _showUrl != null &&
            _showUrl!.isNotEmpty) {
          await sl<TitlePrefsStore>().setSubtitleChoice(
            _sourceId,
            _showUrl!,
            choice,
          );
        }
        return null;
      case 'rememberAudio':
        final choice = (call.arguments as Map)['choice'] as String?;
        if (choice != null && !IncognitoMode.on) {
          await _titlePref<Future<void>>(
            (t, show) => t.setAudioTrack(_sourceId, show, choice),
          );
        }
        return null;
      case 'rememberQuality':
        // For this show, and as the default for new ones, like the phone.
        final height = ((call.arguments as Map)['quality'] as num?)?.toInt();
        if (height == null || height < 0 || IncognitoMode.on) return null;
        final label = height == 0 ? 'auto' : '${height}p';
        await _titlePref<Future<void>>(
          (t, show) => t.setQuality(_sourceId, show, label),
        );
        await sl<PlaybackPrefs>().setDefaultQuality(label);
        return null;
      case 'findSubtitle':
        final index = ((call.arguments as Map)['index'] as num?)?.toInt() ?? -1;
        if (index < 0 || index >= _episodes.length) return null;
        final found = await _findSubtitle(_episodes[index]);
        return found == null ? null : _subtitleMap(found);
      case 'translateSubtitle':
        final args = (call.arguments as Map).cast<String, dynamic>();
        return _translateSubtitle(
          args['url'] as String? ?? '',
          args['to'] as String? ?? '',
          (args['index'] as num?)?.toInt() ?? 0,
        );
      case 'setSubtitleScale':
        // In-player subtitle-size change — persist so it sticks next launch.
        final s = (call.arguments as Map)['scale'] as num?;
        if (s != null) await sl<PlaybackPrefs>().setSubtitleScale(s.toDouble());
        return null;
      case 'setSubtitleColorHex':
        final hex = (call.arguments as Map)['hex'] as String?;
        if (hex != null) await sl<PlaybackPrefs>().setSubtitleColorHex(hex);
        return null;
      case 'setSubtitleBgOpacity':
        final o = (call.arguments as Map)['opacity'] as num?;
        if (o != null) {
          await sl<PlaybackPrefs>().setSubtitleBgOpacity(o.toDouble());
        }
        return null;
      case 'setSubtitleOutlineType':
        final t = (call.arguments as Map)['type'] as String?;
        if (t != null) await sl<PlaybackPrefs>().setSubtitleOutlineType(t);
        return null;
      case 'setSubtitleFont':
        final f = (call.arguments as Map)['font'] as String?;
        if (f != null) await sl<PlaybackPrefs>().setSubtitleFont(f);
        return null;
      case 'setSubtitlePosition':
        final p = (call.arguments as Map)['position'] as num?;
        if (p != null) await sl<PlaybackPrefs>().setSubtitlePosition(p.toInt());
        return null;
      case 'setDefaultSpeed':
        final s = (call.arguments as Map)['speed'] as num?;
        if (s != null) await sl<PlaybackPrefs>().setDefaultSpeed(s.toDouble());
        return null;
      case 'stageSubtitleFont':
        final font = (call.arguments as Map)['font'] as String? ?? '';
        if (font.isEmpty) return null;
        await SubtitleFontService.instance.ensure(font);
        return await stageSubtitleFont(font);
      case 'searchSubtitles':
        // OpenSubtitles search for the current show; results cached for download.
        // The show's own pick beats the global preference for the search lang.
        final pref = _subtitlePreference();
        final lang = (pref.isEmpty || pref == 'off') ? 'en' : pref;
        try {
          _subResults = await SubtitleSearchService().search(
            _showTitle,
            language: lang,
          );
        } catch (_) {
          _subResults = const [];
        }
        return [
          for (final r in _subResults) {'name': r.name, 'language': r.language},
        ];
      case 'downloadSubtitle':
        final idx = ((call.arguments as Map)['index'] as num?)?.toInt() ?? -1;
        if (idx < 0 || idx >= _subResults.length) return null;
        try {
          final r = _subResults[idx];
          final path = await SubtitleSearchService().download(r);
          return {
            'path': path,
            'language': r.language,
            'name': r.name,
            'format': r.format,
          };
        } catch (_) {
          return null;
        }
      case 'resolveTorrent':
        // A magnet/.torrent picked from the Sources menu → local stream URL.
        final url = (call.arguments as Map)['url'] as String?;
        return url == null ? null : await _playableUrl(url);
      case 'sourcesFor':
        // The full mirror list for the Server/Source picker, and the mirror
        // walk the native player runs after a playback error. `refresh: true`
        // (sent once, after an HTTP 403 with no untried mirror left) means the
        // links have expired: fetch a FULL fresh set, the way the phone does.
        final args = (call.arguments as Map).cast<String, dynamic>();
        final index = (args['index'] as num?)?.toInt() ?? -1;
        final category = (args['category'] as String?) ?? _category;
        final refresh = args['refresh'] == true;
        if (index < 0 || index >= _episodes.length) return const <Map>[];
        final session = _session;
        final requestCategory = _category;
        bool stale() => _session != session || _category != requestCategory;
        try {
          final url = tvEpisodeUrl(_episodes[index].url, category);
          final progressive = _progressiveSources;
          var sources = progressive != null
              ? await progressive.latest(url, category)
              : await _snapshotOrResolve(url);
          if (stale()) return const <Map>[];
          if (refresh) {
            final fresh = await _freshSources(url);
            if (stale()) return const <Map>[];
            if (fresh.isNotEmpty) {
              if (progressive != null &&
                  identical(progressive, _progressiveSources)) {
                progressive.addMirrors(url, category, fresh);
              }
              sources = mergeSourcesByUrl(sources, fresh);
            }
          }
          var prepared = await _prepareSources(sources);
          // The playing server got its subtitle from a lookup: the others keep it.
          final ep = _episodes[index];
          if (_subtitleLookups.keys.any((k) => k.startsWith('${ep.id}|'))) {
            prepared = await Future.wait([
              for (final source in prepared)
                _withDownloadedSubtitle(source, ep),
            ]);
          }
          if (stale()) return const <Map>[];
          return [
            for (var i = 0; i < prepared.length; i++)
              {..._srcMap(prepared[i]), 'label': serverLabel(prepared[i], i)},
          ];
        } catch (_) {
          return const <Map>[];
        }
      case 'pauseInfo':
        // Asked by the native pause sheet (Home launches don't carry a synopsis).
        // On demand, so nothing is fetched for a video that is never paused.
        final url = _showUrl;
        if (url == null) return const <String, dynamic>{};
        try {
          final d = await sl<CatalogueRepository>().detail(
            url,
            category: _category,
            sourceId: _sourceId,
          );
          return <String, dynamic>{
            'synopsis': cleanSynopsis(d.description),
            'year': d.year,
            'cast': d.cast.take(6).toList(),
          };
        } catch (_) {
          return const <String, dynamic>{};
        }
      case 'skipsFor':
        final args = (call.arguments as Map).cast<String, dynamic>();
        final index = (args['index'] as num?)?.toInt() ?? -1;
        final durMs = (args['durationMs'] as num?)?.toInt() ?? 0;
        if (index < 0 || index >= _episodes.length) {
          return const <Map>[];
        }
        final ep = _episodes[index];
        final epNo = ep.number?.toInt() ?? (index + 1);
        try {
          final service = sl<SkipService>();
          final duration = Duration(milliseconds: durMs);
          final title = _skipTitle;
          final skips = title != null
              ? await service.skipTimes(
                  title: title,
                  episode: epNo,
                  duration: duration,
                )
              : await service.introDbTimes(
                  imdbId: _skipImdbId,
                  tmdbId: _skipTmdbId,
                  isTv: _skipIsTv,
                  season: ep.season,
                  episode: ep.number,
                  duration: duration,
                );
          return [
            for (final s in skips)
              {
                'start': s.start.inMilliseconds,
                'end': s.end.inMilliseconds,
                'type': s.type,
              },
          ];
        } catch (_) {
          return const <Map>[];
        }
      case 'playbackError':
        // Native ExoPlayer hit a playback error (e.g. PARSING_CONTAINER_NOT_SUPPORTED).
        // Mark the source unhealthy so the resolver deprioritizes it next time,
        // and invalidate the winner cache so the next resolve re-sweeps.
        {
          final args = (call.arguments as Map).cast<String, dynamic>();
          final code = args['errorCode'] as String? ?? '';
          final msg = args['message'] as String? ?? '';
          final index = (args['index'] as num?)?.toInt() ?? -1;
          debugPrint(
            '[TvNativePlayer] playbackError · code=$code msg=$msg index=$index',
          );
          lastPlaybackErrorCode = code.isEmpty ? 'PLAYBACK_FAILED' : code;
          lastPlaybackErrorIndex = index >= 0 && index < _episodes.length
              ? index
              : null;
          unawaited(_handlePlaybackError(code, msg, index));
          return null;
        }
    }
    return null;
  }

  /// Handles a playback error reported by the native ExoPlayer — excludes the
  /// source that served it for THIS episode so the next resolve sweeps past it.
  ///
  /// Nothing is written to the source health store: the phone player doesn't,
  /// and a health strike hid the whole source from sweeps and search for 30
  /// minutes after ONE bad mirror (4KHDHub then "only worked sometimes" on TV).
  static Future<void> _handlePlaybackError(
    String code,
    String message,
    int index,
  ) async {
    if (_showUrl == null) return;
    // The actual source that served the stream (fourkhdhub, etc.) — for metadata
    // (zm) this differs from _sourceId (which is 'zm').
    String failedSourceId = _sourceId;
    if (ZmodeIds.isZ(_showUrl!) && index >= 0 && index < _episodes.length) {
      final epUrl = tvEpisodeUrl(_episodes[index].url, _category);
      if (sl.isRegistered<PlaybackResolver>()) {
        final resolver = sl<PlaybackResolver>();
        failedSourceId =
            resolver.resolvedSourceId(epUrl, category: _category) ?? _sourceId;
        // Exclude THIS source for THIS episode, rather than forgetting
        // everything we know about the episode. invalidateWinner wipes the
        // _unplayable set as part of its job, so using it here would clear the
        // very memory we are trying to write and the next sweep would hand
        // back the same dead link. Same call the phone player makes.
        resolver.markSourceUnplayable(
          epUrl,
          failedSourceId,
          category: _category,
        );
      }
    }
    debugPrint(
      '[TvNativePlayer] playbackError · excluded $failedSourceId for this episode',
    );
  }

  /// Test hook for native→Dart calls (the channel handler is private).
  @visibleForTesting
  static Future<dynamic> debugHandleNativeCall(MethodCall call) =>
      _onNativeCall(call);

  /// [existing] in order, each replaced by its [fresh] twin (newer headers,
  /// cookies and tokens), then the new [fresh] links. One entry per url.
  @visibleForTesting
  static List<VideoSource> mergeSourcesByUrl(
    List<VideoSource> existing,
    List<VideoSource> fresh,
  ) {
    final byUrl = <String, VideoSource>{
      for (final source in existing) source.url: source,
    };
    for (final source in fresh) {
      byUrl[source.url] = source;
    }
    return byUrl.values.toList();
  }

  /// A full (non-fast) resolve for expired links. Never throws: a timeout or
  /// failure returns no links and the caller keeps what it already had.
  static Future<List<VideoSource>> _freshSources(String url) async {
    try {
      if (sl.isRegistered<CatalogueRepository>()) {
        return await sl<CatalogueRepository>()
            .sources(url, sourceId: _sourceId, fast: false)
            .timeout(refreshTimeout);
      }
      return await _resolve!(url).timeout(refreshTimeout);
    } catch (e) {
      debugPrint('[TvNativePlayer] refresh failed · $e');
      return const [];
    }
  }

  /// The running resolve's snapshot first, so the picker doesn't start a new
  /// lookup (that replaces the plugin's link session and kills the mirrors
  /// still arriving). Falls back to a resolve only when the snapshot is empty.
  static Future<List<VideoSource>> _snapshotOrResolve(String url) async {
    if (sl.isRegistered<CatalogueRepository>()) {
      try {
        final polled = await sl<CatalogueRepository>()
            .polledSources(url, sourceId: _sourceId)
            .timeout(pollSnapshotTimeout);
        if (polled.sources.isNotEmpty) return polled.sources;
      } catch (_) {
        // Resolve below.
      }
    }
    return _resolve!(url);
  }

  /// Bakes a provider's subtitle timing skew into local files, as the phone
  /// player does. A failure keeps the raw source.
  static Future<VideoSource> _withSkewedSubtitles(VideoSource src) async {
    if ((src.subtitleSkewSeconds ?? 0).abs() < 0.05) return src;
    try {
      return await materializeSkewedSubtitles(src);
    } catch (e) {
      debugPrint('[TvNativePlayer] subtitle skew failed · $e');
      return src;
    }
  }

  /// What this show has saved, or null when there is no show to look up.
  static T? _titlePref<T>(T? Function(TitlePrefsStore t, String show) read) {
    final show = _showUrl;
    return show != null && show.isNotEmpty && sl.isRegistered<TitlePrefsStore>()
        ? read(sl<TitlePrefsStore>(), show)
        : null;
  }

  /// '' for Auto, 'off', or a language. The show's own pick beats the setting.
  static String _subtitlePreference() =>
      _titlePref((t, show) => t.subtitleChoice(_sourceId, show)) ??
      sl<PlaybackPrefs>().subtitlePreference;

  static String _preferredQuality() =>
      _titlePref((t, show) => t.quality(_sourceId, show)) ??
      sl<PlaybackPrefs>().defaultQuality;

  /// How long a subtitle lookup may hold up the start of an episode. A slower
  /// one is added by the native player once it's found.
  static const Duration _subtitleLookupWait = Duration(seconds: 2);

  /// Lookups made in this session, by episode and language.
  static final Map<String, Future<Subtitle?>> _subtitleLookups = {};

  @visibleForTesting
  static SubtitleDownloadService subtitleDownloads = SubtitleDownloadService();

  /// The subtitle found online for [ep], as the phone player does. Asked once
  /// per episode, so another server gets the same one.
  static Future<Subtitle?> _findSubtitle(Episode ep) {
    final pref = _subtitlePreference();
    final lang = pref == 'off' ? null : languageByPref(pref);
    if (lang == null) return Future.value();
    return _subtitleLookups['${ep.id}|${lang.iso2}'] ??=
        autoDownloadedPhoneSubtitle(
          existing: const [],
          autoDownload: sl<PlaybackPrefs>().autoDownloadSubtitles,
          hasIdentifiers:
              (_skipImdbId?.isNotEmpty ?? false) ||
              _skipTmdbId != null ||
              _showTitle.isNotEmpty,
          iso2: lang.iso2,
          label: lang.name,
          fetch: () => subtitleDownloads.find(
            imdbId: _skipImdbId,
            tmdbId: _skipTmdbId,
            isTv: _skipIsTv,
            season: _skipIsTv ? (seasonOf(ep) ?? 1) : null,
            episode: _skipIsTv
                ? seasonEpisodeOf(_episodes, ep) ?? ep.number?.toInt()
                : null,
            title: _showTitle.isNotEmpty ? _showTitle : null,
            iso2: lang.iso2,
            iso1: lang.iso1,
          ),
        );
  }

  /// [src] with a subtitle found online, when it has none of its own.
  static Future<VideoSource> _withDownloadedSubtitle(
    VideoSource src,
    Episode ep,
  ) async {
    final scheme = Uri.tryParse(src.url)?.scheme;
    if (src.subtitles.isNotEmpty || (scheme != 'http' && scheme != 'https')) {
      return src;
    }
    final found = await _findSubtitle(
      ep,
    ).timeout(_subtitleLookupWait, onTimeout: () => null);
    return found == null ? src : src.withSubtitles([found]);
  }

  /// Translates the subtitle file at [url]. Null when it can't be done.
  static Future<Map<String, String>?> _translateSubtitle(
    String url,
    String to,
    int index,
  ) async {
    final session = _session;
    try {
      final text = await PhoneNativePlayer.readSubtitleText(url);
      if (text.trim().isEmpty) return null;
      final srt = await SubtitleTranslateService.instance.translate(text, to);
      final dir = await getTemporaryDirectory();
      final out = File('${dir.path}/tv_translated_${to}_${session}_$index.srt');
      await out.writeAsString(srt, flush: true);
      return {
        'path': out.path,
        'label': 'Translated (${languageByPref(to)?.name ?? to})',
      };
    } catch (e) {
      debugPrint('[TvNativePlayer] subtitle translate failed · $e');
      return null;
    }
  }

  static Future<List<VideoSource>> _prepareSources(List<VideoSource> sources) =>
      // In parallel: the native mirror walk waits at most 30 s on this list,
      // and each skewed mirror may download several subtitle files.
      Future.wait([for (final source in sources) _withSkewedSubtitles(source)]);

  /// Human label for a mirror in the Server picker, built like the phone and
  /// PC Sources sheet: the provider's own name (else "Server N"), then Sub /
  /// Dub / Raw with the audio language when known, then the resolution. Two
  /// servers with the same name ("Vidstream") then read "Vidstream · Sub" and
  /// "Vidstream · Dub". Parts the name already contains are not repeated.
  @visibleForTesting
  static String serverLabel(VideoSource src, int i) {
    final name = src.label?.trim();
    final base = (name != null && name.isNotEmpty) ? name : 'Server ${i + 1}';
    final lower = base.toLowerCase();
    final parts = <String>[base];
    final audio = audioTag(src);
    if (audio != null && !_containsWord(lower, audio.toLowerCase())) {
      parts.add(audio);
    }
    final q = src.quality?.trim() ?? '';
    if (q.isNotEmpty &&
        q.toLowerCase() != 'auto' &&
        !lower.contains(q.toLowerCase())) {
      parts.add(q);
    }
    return parts.join(' · ');
  }

  /// "Sub", "Dub" or "Raw" for [src], with its audio language in brackets
  /// when the provider gave one ("Dub (English)", "Dub (EN)"). Null when the
  /// source says nothing about its audio.
  @visibleForTesting
  static String? audioTag(VideoSource src) {
    final kind = switch (src.kind) {
      AudioKind.sub => 'Sub',
      AudioKind.dub => 'Dub',
      AudioKind.raw => 'Raw',
      AudioKind.unknown => null,
    };
    final rawLang = src.audioLang?.trim() ?? '';
    final lang = rawLang.length <= 3 ? rawLang.toUpperCase() : rawLang;
    if (kind == null) return lang.isEmpty ? null : lang;
    return lang.isEmpty ? kind : '$kind ($lang)';
  }

  /// Whether [word] (lower case) appears in [text] (lower case) as a whole
  /// word, so "Dub" is found in "HD-1 (Dub)" but not in "Dubai".
  static bool _containsWord(String text, String word) {
    // Only the first word of the tag ("dub" of "dub (english)") matters.
    final head = word.split(' ').first;
    return RegExp('\\b${RegExp.escape(head)}\\b').hasMatch(text);
  }

  static Map<String, dynamic> _srcMap(VideoSource src) => {
    'url': src.url,
    'headers': src.headers ?? const <String, String>{},
    'mimeType': _mimeFor(src),
    // The mobile Quality menu keys off per-source quality; carry it through so
    // the native Quality menu can list distinct resolutions.
    'quality': src.quality ?? '',
    // Shown by the native Info panel: the server's own name and its audio
    // ("Sub", "Dub (English)"); empty when the source doesn't say.
    'serverName': src.label?.trim() ?? '',
    'audioTag': audioTag(src) ?? '',
    // Sub/Dub of this mirror, for the phone remote's Sources list.
    if (src.kind != AudioKind.unknown) 'kind': src.kind.name,
    'subtitleSkewSeconds': src.subtitleSkewSeconds ?? 0.0,
    'subtitleSkewAfterSeconds': src.subtitleSkewAfterSeconds ?? 0.0,
    // ClearKey DRM (base64url kid/key) for encrypted CENC/DASH channels; the
    // native TV player builds an ExoPlayer clearkey session when present.
    if (src.isDrm) 'drmKid': src.drmKid,
    if (src.isDrm) 'drmKey': src.drmKey,
    'subtitles': [for (final s in src.subtitles) _subtitleMap(s)],
  };

  static Map<String, dynamic> _subtitleMap(Subtitle s) => {
    'url': s.url,
    'lang': s.lang,
    'label': s.label ?? s.lang,
    'format': s.format ?? '',
    'isDefault': s.isDefault,
  };

  /// Swap `_episodes` to [category] when URL rewrite can't express the cut.
  /// Returns the index to resolve (clamped if the other list is shorter).
  static Future<int> _ensureEpisodesForCategory(
    int index,
    String category,
  ) async {
    if (index < 0 || index >= _episodes.length) return index;
    final current = _episodes[index];
    if (!categorySwitchNeedsEpisodeRefetch(current.url, category)) {
      return index;
    }
    if (_showUrl == null) return index;
    try {
      final other = await sl<CatalogueRepository>().episodes(
        _showUrl!,
        category: category,
        sourceId: _sourceId,
      );
      if (other.isEmpty) return index;
      _episodes = await _enrichEpisodes(other);
      return index < _episodes.length ? index : 0;
    } catch (_) {
      return index;
    }
  }

  static Future<VideoSource?> _resolveSource(
    Episode ep, {
    String? category,
  }) async {
    final session = _session;
    final cat = category ?? _category;
    try {
      final url = tvEpisodeUrl(ep.url, cat);
      final progressive = _progressiveSources;
      final sources = progressive != null
          ? await progressive.first(url, cat)
          : await _resolve!(url);
      if (_session != session) return null;
      // A Stremio title replays the link the viewer picked last time.
      final saved =
          _sourceId == stremioSourceId && sl.isRegistered<TitlePrefsStore>()
          ? sl<TitlePrefsStore>().preferredStremioLink(
              ep.url,
              sources,
              showUrl: _showUrl,
            )
          : null;
      final picked =
          saved ??
          pickDefault(
            sources,
            prefer: cat == 'dub' ? AudioKind.dub : AudioKind.sub,
            preferQuality: _preferredQuality(),
          );
      if (picked == null && sources.isEmpty) {
        lastFailure ??= const TvPlaybackLoadFailure(
          TvPlaybackLoadFailureKind.episodeNotAvailable,
        );
      }
      return picked;
    } on NoSourceMatch catch (e) {
      if (_session != session) return null;
      lastFailure ??= classifyPlaybackError(
        e,
        mode: playbackContentMode(showUrl: _showUrl),
      );
      rethrow;
    } on EpisodeNotAvailable catch (e) {
      if (_session != session) return null;
      lastFailure ??= classifyPlaybackError(
        e,
        mode: playbackContentMode(showUrl: _showUrl),
      );
      rethrow;
    } catch (_) {
      if (_session != session) return null;
      lastFailure ??= TvPlaybackLoadFailure(
        TvPlaybackLoadFailureKind.generic,
        mode: playbackContentMode(showUrl: _showUrl),
      );
      rethrow;
    }
  }

  static void _stopProgressiveSources() {
    final lookup = _progressiveSources;
    _progressiveSources = null;
    if (lookup != null) unawaited(lookup.dispose());
  }

  /// A URL ExoPlayer can play: a magnet/.torrent is streamed through the shared
  /// [TorrentService] (libtorrent → a local http:// stream) exactly like the phone
  /// player does; anything else passes through unchanged. Returns null on
  /// torrent failure / Wi-Fi-only.
  static Future<String?> _playableUrl(String url) async {
    if (!isTorrentUrl(url)) return url;
    final session = _session;
    _stopTorrent();
    try {
      final torrents = sl<TorrentService>();
      final t = await torrents.startStream(
        url,
        allowMobileData: sl<TorrentPrefs>().allowMobileData,
      );
      if (_session != session) {
        await torrents.stop(t.id);
        return null;
      }
      _torrentId = t.id;
      return t.localUrl;
    } catch (_) {
      return null;
    }
  }

  static void _stopTorrent() {
    final id = _torrentId;
    if (id != null) {
      sl<TorrentService>().stop(id);
      _torrentId = null;
    }
  }

  static Map<String, dynamic> _streamPayload(VideoSource src, int positionMs) =>
      {..._srcMap(src), 'positionMs': positionMs};

  /// Resume position + Continue Watching, nothing else. The heartbeat calls this
  /// with [flush] false so a killed app loses seconds, not the whole episode.
  static void _saveLocal(int index, int posMs, int durMs, {bool flush = true}) {
    if (index < 0 || index >= _episodes.length || durMs <= 0 || posMs <= 0) {
      return;
    }
    final ep = _episodes[index];
    _resume?.save(
      _sourceId,
      _showId,
      ep.id,
      Duration(milliseconds: posMs),
      Duration(milliseconds: durMs),
    );
    if (LocalVideoLink.isLocal(_sourceId)) return; // the user's own file
    sl<WatchHistory>().save(
      HistoryEntry(
        sourceId: _sourceId,
        showId: _showId,
        showTitle: _showTitle,
        cover: _cover,
        coverHeaders: _coverHeaders,
        showUrl: _showUrl ?? '',
        category: _category,
        episodeId: ep.id,
        episodeNumber: ep.number,
        episodeUrl: ep.url,
        position: Duration(milliseconds: posMs),
        duration: Duration(milliseconds: durMs),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        malId: _malId,
      ),
      flush: flush,
    );
  }

  static void _saveProgress(
    int index,
    int posMs,
    int durMs, {
    bool completed = false,
  }) {
    if (index < 0 || index >= _episodes.length) return;
    // Played to its end counts even when the stream never gave its length;
    // [_saveLocal] still needs one to store a position.
    if (!completed && (durMs <= 0 || posMs <= 0)) return;
    final ep = _episodes[index];
    _saveLocal(index, posMs, durMs);
    _tracker?.maybeScrobble(
      index: index,
      episode: ep,
      seasonEpisode: seasonEpisodeOf(_episodes, ep),
      positionMs: posMs,
      durationMs: durMs,
      force: completed,
    );
    debugPrint('[TvNativePlayer] saved ep=${ep.id} pos=$posMs');
  }

  /// Push a "Watching" Discord presence (show + episode) for [ep]. The native
  /// TV Activity can't reach Discord itself, so the Dart isolate announces on
  /// launch and on every episode switch — same shape as the phone player
  /// (player_controller.dart). No-op when Discord isn't wired up / a title is
  /// missing; the service itself also drops it when disabled/incognito.
  static void _announceWatching(
    Episode ep, {
    int positionMs = 0,
    int durationMs = 0,
    bool playing = true,
  }) {
    if (_showTitle.isEmpty || !sl.isRegistered<DiscordRpc>()) return;
    if (LocalVideoLink.isLocal(_sourceId)) return;
    if (durationMs <= 0) return;
    unawaited(
      sl<DiscordRpc>().setWatching(
        title: _showTitle,
        episodeLabel: discordEpisodeLabel(ep),
        posterUrl: _cover,
        position: Duration(milliseconds: positionMs),
        duration: Duration(milliseconds: durationMs),
        playing: playing,
      ),
    );
  }

  /// Drop Watching when the player exits so the profile status actually
  /// disappears (the detail screen underneath will not re-fire browsing).
  static void _announceBrowsing() {
    if (!sl.isRegistered<DiscordRpc>()) return;
    sl<DiscordRpc>().clear(delay: DiscordRpc.playerExitClearDelay);
  }

  /// Display name of the provider that actually serves episode [index] in
  /// [category]: under Z Mode that is the resolver's winner, not 'zm'. Same
  /// lookup the phone player's info overlay uses. Falls back to the raw id.
  static String _providerName(int index, String category) {
    var id = _sourceId;
    try {
      if (sl.isRegistered<PlaybackResolver>() &&
          index >= 0 &&
          index < _episodes.length) {
        final winner = sl<PlaybackResolver>().resolvedSourceId(
          tvEpisodeUrl(_episodes[index].url, category),
          category: category,
        );
        if (winner != null && winner.isNotEmpty) id = winner;
      }
      if (sl.isRegistered<SourceRepository>()) {
        final name = sl<SourceRepository>().displayName(id);
        if (name.isNotEmpty) return name;
      }
    } catch (_) {}
    return id;
  }

  /// Top-left label under the show title, e.g. "Episode 3 · Real Name".
  static String _episodeLabel(Episode ep) => episodePresenceDetails(ep) ?? '';

  /// Per-index filler flags for the native player (source flags and Tenrai episode numbers).
  static List<bool> _fillerFlags(List<Episode> episodes, Set<int> fillers) => [
    for (final episode in episodes) isFillerEpisode(episode, fillers),
  ];

  /// How long playback will wait on episode-name metadata before giving up.
  /// Warm cache returns instantly; this only bites on a cold, slow fetch.
  static const Duration _metaWait = Duration(seconds: 2);

  static Future<List<Episode>> _enrichEpisodes(
    List<Episode> episodes, {
    int? malId,
    int? tmdbId,
    bool tmdbIsTv = false,
    bool anime = false,
  }) async {
    if (!sl.isRegistered<EpisodeMetadataService>()) return episodes;
    try {
      // Playback waits on this (the native Activity gets its episode labels
      // once, at open), so keep it short — a cold cache on a slow TV would
      // otherwise sit on a black screen. Timing out throws into the catch
      // below and we play with the source's own titles.
      return await sl<EpisodeMetadataService>()
          .enrich(
            episodes: episodes,
            type: anime ? ProviderType.anime : ProviderType.movie,
            malId: malId,
            tmdbId: tmdbId,
            tmdbIsTv: tmdbIsTv,
          )
          .timeout(_metaWait);
    } catch (_) {
      return episodes;
    }
  }

  /// Same container→MIME hinting the Flutter player uses (tokenized URLs have no
  /// extension, so an explicit MIME builds the right MediaSource).
  static String? _mimeFor(VideoSource src) {
    final u = src.url.toLowerCase();
    if (src.container == SourceContainer.hls || u.contains('.m3u8')) {
      return 'application/x-mpegURL';
    }
    if (u.contains('.mpd')) return 'application/dash+xml';
    if (u.contains('.mp4')) return 'video/mp4';
    return null;
  }
}
