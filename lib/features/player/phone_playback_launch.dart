import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:floating/floating.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'playback_loading_title.dart' show playbackArtworkHeaders;

import '../../core/di/injector.dart';
import '../../core/stremio/stremio_manager.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/stremio/stremio_subtitles.dart';
import '../../core/privacy/incognito_mode.dart';
import '../../core/download/download_manager.dart';
import '../../core/download/download_record.dart';
import '../downloads/episode_download_source_sheet.dart'
    show matchDownloadEpisode, resolveEpisodeDownloadShowId;
import '../../core/repository/catalogue_repository.dart';
import '../../core/discord/discord_rpc.dart';
import '../../core/discord/discord_presence.dart';
import '../../core/share/share_link.dart';
import '../../core/models/provider_info.dart';
import '../../core/models/episode.dart';
import '../../core/models/episode_title.dart';
import '../../core/models/video_source.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/playback/playback_prefetch_service.dart';
import '../../core/playback/title_prefs.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/source_selection.dart';
import '../../core/playback/parental_guide_service.dart';
import '../../core/playback/skip_service.dart';
import '../../core/playback/subtitle_download_service.dart';
import '../../core/playback/subtitle_language.dart';
import '../../core/playback/subtitle_shift.dart';
import '../../core/playback/subtitle_translate_service.dart';
import '../../core/playback/subtitle_encode_skew.dart';
import '../../core/playback/subtitle_font_stage.dart';
import '../../core/playback/tv_track_helpers.dart';
import '../../core/ui/subtitle_language_picker.dart';
import '../../core/playback/watch_history.dart';
import '../../core/playback/tv_playback_helpers.dart' show shouldScrobble;
import '../../core/zmode/playback_resolver.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../core/theme/app_colors.dart';
import '../../core/tracker/tracker_hub.dart';
import '../../core/tracker/simkl_playback_session.dart';
import '../../core/ui/global_messenger.dart';
import 'subtitle_font_service.dart';
import 'next_up_helpers.dart';
import 'player_controls_config.dart';
import 'player_engine_fallback.dart';
import 'player_lifecycle.dart';
import 'player_screen.dart'
    show
        openSubtitleStyleSheet,
        showOnlineSubtitleSheet,
        showTranslateLanguageSheet;
import 'subtitle_style.dart';
import 'watch_page_info.dart';
import 'in_app_mini_player.dart';
import '../../l10n/l10n.dart';
import '../detail/cubit/detail_cubit.dart' show seasonOf;

/// True once the native player has put its first frame on screen. The loading
/// cover Flutter keeps underneath it is only needed until then; afterwards it
/// would show through the player's see-through window while it is dragged.
final phoneNativeStarted = ValueNotifier<bool>(false);

/// True while the native player is the screen in front of the app (not docked,
/// not closed). The app behind it can stop animating then.
final phoneNativeInFront = ValueNotifier<bool>(false);

/// Rejects stale sessions and malformed writes before touching saved controls.
PlayerControlsConfig? phoneControlLayoutForSave(
  Map<String, dynamic>? args, {
  required int sessionId,
  required bool playerOpen,
}) {
  if (!playerOpen || args?['sessionId'] != sessionId) return null;
  List<String>? read(String key) {
    final value = args?[key];
    if (value is! List || value.any((item) => item is! String)) return null;
    return value.cast<String>();
  }

  final top = read('top');
  final left = read('left');
  final right = read('right');
  if (top == null || left == null || right == null) return null;
  return PlayerControlsConfig(top: top, left: left, right: right).sanitised();
}

/// Display-only rows retain the original index used by native episode taps.
Map<String, dynamic> phoneWatchPageData({
  required List<Episode> episodes,
  String? showTitle,
  String? showDescription,
  String? cover,
  bool Function(Episode)? isWatched,
  bool isMovie = false,
}) {
  final rows = watchPageEpisodes(
    episodes: episodes,
    currentIndex: -1,
    isMovie: isMovie,
    showTitle: showTitle,
    coverFallback: cover,
    isWatched: isWatched,
  );
  return {
    'isMovie': isMovie,
    'episodes': rows.map((row) {
      final ep = episodes[row.index];
      final header = resolveWatchPageHeader(
        episode: ep,
        showTitle: showTitle,
        showDescription: showDescription,
        isMovie: isMovie,
      );
      return <String, dynamic>{
        'index': row.index,
        'watched': row.watched,
        'heading': row.heading,
        'label': row.label,
        'thumb': row.thumb,
        'meta': row.meta,
        'synopsis': row.synopsis,
        'number': row.number,
        'season': seasonOf(ep),
        'unavailable': row.unavailableReason,
        'title': header.title,
        'subtitle': header.subtitle,
      };
    }).toList(),
  };
}

int? phoneWatchActionIndex(
  Map<String, dynamic>? args, {
  required int sessionId,
  required int episodeCount,
  required bool playerOpen,
}) {
  final index = args?['index'];
  if (!playerOpen ||
      args?['sessionId'] != sessionId ||
      index is! int ||
      index < 0 ||
      index >= episodeCount) {
    return null;
  }
  return index;
}

/// Container → MIME hint. A tokenised url carries no extension, so without an
/// explicit MIME ExoPlayer builds the wrong MediaSource and never starts.
String? phoneMimeFor(VideoSource source) {
  final u = source.url.toLowerCase();
  if (source.container == SourceContainer.hls || u.contains('.m3u8')) {
    return 'application/x-mpegURL';
  }
  if (u.contains('.mpd')) return 'application/dash+xml';
  if (u.contains('.mp4')) return 'video/mp4';
  return null;
}

String phoneSubtitleMime(String? format, String url) {
  final f = (format ?? '').toLowerCase();
  final u = url.toLowerCase();
  if (f == 'vtt' || f == 'webvtt') return 'text/vtt';
  if (f == 'ass' || f == 'ssa') return 'text/x-ssa';
  if (f == 'ttml' || f == 'dfxp') return 'application/ttml+xml';
  if (f == 'srt' || f == 'subrip') return 'application/x-subrip';
  if (u.contains('.vtt')) return 'text/vtt';
  if (u.contains('.ass') || u.contains('.ssa')) return 'text/x-ssa';
  if (u.contains('.ttml') || u.contains('.dfxp')) {
    return 'application/ttml+xml';
  }
  if (u.contains('.srt')) return 'application/x-subrip';
  return 'text/vtt';
}

/// The provider's own name, else the quality, else a number — never blank.
String phoneMirrorLabel(VideoSource src, int i) {
  final l = src.label?.trim();
  if (l != null && l.isNotEmpty) return l;
  final q = src.quality?.trim();
  if (q != null && q.isNotEmpty) return q;
  return 'Server ${i + 1}';
}

Map<String, dynamic> _phoneSubtitlePayload(VideoSource source) {
  return <String, dynamic>{
    'subUrls': [for (final s in source.subtitles) s.url],
    'subLangs': [for (final s in source.subtitles) s.lang],
    'subLabels': [for (final s in source.subtitles) s.displayLabel],
    'subFormats': [for (final s in source.subtitles) s.format ?? ''],
    'subDefaults': [for (final s in source.subtitles) s.isDefault],
  };
}

/// Auto-downloaded subtitle for a native-player source that carries none.
///
/// Mirrors the built-in player's keyless fallback and the TV player's
/// download-and-attach: the same [SubtitleDownloadService], remote-URL
/// handoff, no temp files. [fetch] is the service call pre-bound by the
/// caller so tests can substitute canned results.
Future<Subtitle?> autoDownloadedPhoneSubtitle({
  required List<Subtitle> existing,
  required bool autoDownload,
  required bool hasIdentifiers,
  required String iso2,
  String? label,
  required Future<List<({String lang, String url})>> Function() fetch,
}) async {
  if (existing.isNotEmpty || !autoDownload || !hasIdentifiers) return null;
  late final List<({String lang, String url})> found;
  try {
    found = await fetch();
  } catch (_) {
    return null;
  }
  if (found.isEmpty) return null;
  final url = found.first.url.trim();
  if (url.isEmpty) return null;
  final lang = found.first.lang.trim();
  final u = url.toLowerCase();
  final format = u.contains('.vtt')
      ? 'vtt'
      : u.contains('.ass') || u.contains('.ssa')
      ? 'ass'
      : 'srt';
  return Subtitle(
    url: url,
    lang: lang.isNotEmpty ? lang : iso2,
    label: label ?? (lang.isNotEmpty ? lang : iso2),
    format: format,
    isDefault: true,
  );
}

Map<String, dynamic> phoneSourceMap(VideoSource source, int index) {
  return <String, dynamic>{
    'label': phoneMirrorLabel(source, index),
    'url': source.url,
    'headers': source.headers ?? const <String, String>{},
    'mimeType': ?phoneMimeFor(source),
    'quality': source.quality ?? '',
    'kind': source.kind.name,
    'audioLang': source.audioLang ?? '',
    // ClearKey: the native player has to be told the key to decrypt.
    if (source.isDrm) ...{'drmKid': source.drmKid, 'drmKey': source.drmKey},
    ..._phoneSubtitlePayload(source),
  };
}

/// Everything [PhonePlayerActivity] needs for one launch, as a flat map.
///
/// Flat on purpose: the Kotlin side reads each value straight off the method
/// call, and [bufferParams] is spread in rather than nested so BufferPresets
/// can read it without knowing this function exists.
Map<String, dynamic> phonePlayerArgs({
  VideoSource? source,
  int positionMs = 0,
  required String title,
  required String episodeLabel,
  required List<String> episodeLabels,
  required int startIndex,
  required int accentColor,
  required bool softwareDecoding,
  String? decoderMode,
  bool nativeCacheEnabled = false,
  int nativeCacheMb = 0,
  bool diskCacheEnabled = false,
  int diskCacheGb = 2,
  bool autoPip = false,
  bool inAppMiniPlayer = true,
  required double defaultSpeed,
  bool holdSpeed = true,
  required Map<String, dynamic> bufferParams,
  required double subtitleScale,
  required int subtitleFgColor,
  required int subtitleBgColor,
  String subtitleOutlineType = 'soft',
  double subtitleOutlineWidth = 2.0,
  required int subtitleEdgeColor,
  required String subtitlePreference,
  int subtitlePosition = 95,
  required bool autoResume,
  required bool keepScreenOn,
  required bool autoplayNext,
  bool showNextEpisodePopup = true,
  int nextEpisodeCountdownSeconds = PlaybackPrefs.nextEpisodeCountdownDefault,
  bool prefetchNextEpisode = true,
  bool cacheNextEpisodeEarly = false,
  required int seekSeconds,
  bool isMovie = false,
  bool stremioSubtitles = false,
  bool autoPlayerFallback = false,
  bool ambientPlayer = true,
  bool megaSkip = true,
  int megaSkipSeconds = 85,
  String? subtitleFontPath,
  String? cover,
  Map<String, String>? coverHeaders,
  String? loadingArtwork,
  String? loadingLogo,
  String playerOrientation = 'landscape',
  bool portraitVideoEdgeToEdge = false,
  Map<String, List<String>>? controlLayout,
  Map<String, dynamic>? watchData,
  String? showDescription,
  List<String>? availableCategories,
  String category = 'sub',
  List<String>? episodeThumbs,
  List<int>? episodeNumbers,
  List<String>? episodeCleanTitles,
  Map<String, int>? nextUpColors,
  Map<String, String>? nextUpStrings,
  int sessionId = 0,
}) {
  final mime = source == null ? null : phoneMimeFor(source);
  return <String, dynamic>{
    if (stremioSubtitles) 'stremioSubtitles': true,
    if (autoPlayerFallback) 'autoPlayerFallback': true,
    'ambientPlayer': ambientPlayer,
    // No url: the Activity opens on its loading screen and asks Dart for the
    // episode over the channel, so the user never waits on a blank route.
    if (source != null) ...{
      'url': source.url,
      'headers': source.headers ?? const <String, String>{},
      'mimeType': ?mime,
      if (source.isDrm) ...{'drmKid': source.drmKid, 'drmKey': source.drmKey},
      'positionMs': positionMs,
      ..._phoneSubtitlePayload(source),
    },
    'title': title,
    'episodeLabel': episodeLabel,
    'episodeLabels': episodeLabels,
    'episodeCount': episodeLabels.length,
    'isMovie': isMovie,
    'startIndex': startIndex,
    'accentColor': accentColor,
    'softwareDecoding': softwareDecoding,
    'decoderMode': decoderMode ?? (softwareDecoding ? 'sw' : 'auto'),
    'nativeCacheEnabled': nativeCacheEnabled,
    'nativeCacheMb': nativeCacheMb.clamp(0, 2000),
    'diskCacheEnabled': diskCacheEnabled,
    'diskCacheGb': diskCacheGb.clamp(1, 20),
    'defaultSpeed': defaultSpeed,
    'holdSpeed': holdSpeed,
    ...bufferParams,
    'autoResume': autoResume,
    'keepScreenOn': keepScreenOn,
    'autoPip': autoPip,
    'inAppMiniPlayer': inAppMiniPlayer,
    'autoplayNext': autoplayNext,
    'showNextEpisodePopup': showNextEpisodePopup,
    'nextEpisodeCountdownSeconds': nextEpisodeCountdownSeconds.clamp(
      PlaybackPrefs.nextEpisodeCountdownMin,
      PlaybackPrefs.nextEpisodeCountdownMax,
    ),
    'prefetchNextEpisode': prefetchNextEpisode,
    'cacheNextEpisodeEarly': cacheNextEpisodeEarly,
    'seekSeconds': seekSeconds,
    'megaSkip': megaSkip,
    'megaSkipSeconds': megaSkipSeconds.clamp(
      PlaybackPrefs.megaSkipMin,
      PlaybackPrefs.megaSkipMax,
    ),
    'subtitleScale': subtitleScale,
    'subtitleFgColor': subtitleFgColor,
    'subtitleBgColor': subtitleBgColor,
    'subtitleOutlineType': subtitleOutlineType,
    'subtitleOutlineWidth': subtitleOutlineWidth,
    'subtitleEdgeColor': subtitleEdgeColor,
    'subtitlePreference': subtitlePreference,
    'subtitlePosition': subtitlePosition.clamp(0, 100),
    'subtitleFontPath': ?subtitleFontPath,
    'cover': ?cover,
    'loadingArtwork': ?loadingArtwork,
    'loadingArtworkHeaders': ?playbackArtworkHeaders(
      loadingArtwork,
      cover,
      coverHeaders,
    ),
    'loadingLogo': ?loadingLogo,
    'coverHeaders': coverHeaders ?? const <String, String>{},
    'playerOrientation': playerOrientation,
    'portraitVideoEdgeToEdge': portraitVideoEdgeToEdge,
    'controlLayout': ?controlLayout,
    'watchData': ?watchData,
    'showDescription': ?showDescription,
    'availableCategories': availableCategories ?? const <String>[],
    'category': category,
    if (episodeThumbs != null) 'episodeThumbs': episodeThumbs,
    if (episodeNumbers != null) 'episodeNumbers': episodeNumbers,
    if (episodeCleanTitles != null) 'episodeCleanTitles': episodeCleanTitles,
    if (nextUpColors != null) 'nextUpColors': nextUpColors,
    if (nextUpStrings != null) 'nextUpStrings': nextUpStrings,
    'sessionId': sessionId,
  };
}

Future<void> phoneScrobbleOnLaunch({
  required Episode episode,
  required List<Episode> episodes,
  int? malId,
  String? scrobbleTitle,
  int? tmdbId,
  bool tmdbIsTv = false,
  String? imdbId,
  bool peek = false,
  bool auto = true,
  bool simklLive = false,
}) async {
  if (peek) return;
  final number = episode.number;
  if (number == null ||
      !number.isFinite ||
      number <= 0 ||
      number != number.truncateToDouble()) {
    return;
  }
  if (!sl.isRegistered<TrackerHub>()) return;
  unawaited(
    sl<TrackerHub>().scrobble(
      malId: malId,
      title: scrobbleTitle,
      tmdbId: tmdbId,
      tmdbIsTv: tmdbIsTv,
      imdbId: imdbId,
      episode: number.toInt(),
      season: episode.season,
      seasonEpisode: seasonEpisodeOf(episodes, episode),
      auto: auto,
      simklLive: simklLive,
    ),
  );
}

/// Whether the episode now counts as watched on AniList / MAL: the same rule
/// the MPV and TV players use. Past 92%, or the stream ended on its own (covers
/// streams that never report a length). Once per episode, never while peeking.
bool phoneShouldScrobbleOnProgress({
  required bool playerOpen,
  required bool peek,
  required bool alreadyScrobbled,
  required int positionMs,
  required int durationMs,
  required bool ended,
}) =>
    playerOpen &&
    !peek &&
    !alreadyScrobbled &&
    (ended ||
        shouldScrobble(
          positionMs: positionMs,
          durationMs: durationMs,
          alreadyScrobbled: false,
        ));

typedef PhoneSourcesPoll =
    Future<({List<VideoSource> sources, bool done})> Function(
      String episodeUrl,
    );

typedef PhonePlaybackFailure = ({
  List<Episode> episodes,
  int index,
  VideoSource source,
  Duration position,
  String category,
});

/// Opens the native phone player for [episodes] starting at [startIndex].
///
/// Same argument list as the TV launcher so the call site barely changes, but
/// a separate function with its own behaviour: it is laid out for touch, it
/// rotates, and it says so on screen when it has to change source.
Future<bool> launchPhonePlayback({
  required BuildContext context,
  required String sourceId,
  required List<Episode> episodes,
  required int startIndex,
  required ResumeStore resume,
  required Future<List<VideoSource>> Function(String episodeUrl) resolveSources,
  Future<List<VideoSource>?> Function(String episodeUrl)?
  resolveDownloadedSources,
  PhoneSourcesPoll? pollSources,
  int resumePosition = 0,
  bool peek = false,
  String? showUrl,
  String? downloadShowId,
  bool allowDownloads = true,
  String? showTitle,
  String? cover,
  Map<String, String>? coverHeaders,
  String? loadingArtwork,
  String? loadingLogo,
  String category = 'sub',
  List<String> availableCategories = const [],
  String? showDescription,
  WatchHistory? history,
  VideoSource? initialSource,
  int? malId,
  String? scrobbleTitle,
  int? tmdbId,
  bool tmdbIsTv = false,
  String? imdbId,
  bool isMovie = false,
  PlayerEngineFallback? engineFallback,
  void Function(PhonePlaybackFailure)? onEngineFallback,
  bool forceInitialResume = false,
  ({Widget content, VoidCallback restore})? Function()? onDocked,
  void Function(bool reveal)? onMinimizing,
}) async {
  return PhoneNativePlayer.play(
    sourceId: sourceId,
    episodes: episodes,
    startIndex: startIndex,
    resume: resume,
    resolveSources: resolveSources,
    resolveDownloadedSources: resolveDownloadedSources,
    pollSources: pollSources,
    resumePosition: resumePosition,
    peek: peek,
    showUrl: showUrl,
    downloadShowId: downloadShowId,
    allowDownloads: allowDownloads,
    showTitle: showTitle,
    cover: cover,
    coverHeaders: coverHeaders,
    loadingArtwork: loadingArtwork,
    loadingLogo: loadingLogo,
    category: category,
    availableCategories: availableCategories,
    showDescription: showDescription,
    history: history,
    initialSource: initialSource,
    malId: malId,
    scrobbleTitle: scrobbleTitle,
    tmdbId: tmdbId,
    tmdbIsTv: tmdbIsTv,
    imdbId: imdbId,
    isMovie: isMovie,
    engineFallback: engineFallback,
    onEngineFallback: onEngineFallback,
    forceInitialResume: forceInitialResume,
    onDocked: onDocked,
    onMinimizing: onMinimizing,
    nextUpPalette: nextUpPaletteFor(context),
    nextUpStrings: nextUpStringsMap(nextUpL10nFor(context)),
  );
}

/// Drives [PhonePlayerActivity] over `zangetsu/phone_player`.
///
/// Resolution and persistence stay in Dart; the Activity is only a player.
/// Only one player is on screen at a time, so plain statics hold the session.
/// Same-server next-episode resolving and picking is for Stremio only (its
/// bingeGroup means the same release at the same quality), and only while
/// next-episode prefetch is on. Every other source resolves and picks exactly
/// as it did before: `_resolveSources` and `_pickSource`.
@visibleForTesting
bool useSameServerNext({
  required String sourceId,
  required String episodeUrl,
  required bool prefetchOn,
}) =>
    prefetchOn &&
    (sourceId == stremioSourceId || StremioRef.isRef(episodeUrl));

class PhoneNativePlayer {
  static const _ch = MethodChannel('zangetsu/phone_player');
  static ({Widget content, VoidCallback restore})? Function()? _onDocked;

  /// The player started (true) or gave up (false) shrinking into the mini
  /// player, so the page behind it can be shown during the move.
  static void Function(bool reveal)? _onMinimizing;
  static VoidCallback? _restoreDockRoute;
  static int? _dockedSession;
  static Completer<void>? _dockFrame;
  static final _dockPlaying = StreamController<bool>.broadcast();

  static Future<void> _dockCommand(String method, int session) async {
    await _ch.invokeMethod<bool>(method, {'sessionId': session});
  }

  static Future<void> closeDockedPlayback() async {
    final session = _dockedSession;
    if (session == null) return;
    final closed = _closed;
    final closing = await _ch.invokeMethod<bool>('closeDock', {
      'sessionId': session,
    });
    if (closing == true) {
      await closed?.future;
    } else {
      _hideDock(session);
    }
  }

  static void _hideDock(int session, {bool restoreRoute = false}) {
    if (_dockedSession != session) return;
    _dockedSession = null;
    _dockFrame = null;
    if (restoreRoute) _restoreDockRoute?.call();
    _restoreDockRoute = null;
    if (dockedPlayer.value?.key == ValueKey(session)) {
      dockedPlayer.value = null;
    }
  }

  static bool _handlerBound = false;

  /// Completes when the Activity reports it closed, carrying the final
  /// position, duration and episode index.
  static Completer<Map<String, dynamic>?>? _closed;

  static Future<List<VideoSource>> Function(String episodeUrl)? _resolve;
  static Future<List<VideoSource>?> Function(String episodeUrl)?
  _resolveDownloaded;
  static PhoneSourcesPoll? _pollSources;
  static List<Episode> _episodes = const [];
  static String _sourceId = '';
  static String _showId = '';
  static String? _downloadShowId;
  static bool _allowDownloads = true;
  static int _downloadToken = 0;
  static ({
    int token,
    int index,
    String category,
    Episode episode,
    List<VideoSource> sources,
  })?
  _downloadChoice;
  static String? _showUrl;
  static String _showTitle = '';
  static String? _cover;
  static Map<String, String>? _coverHeaders;
  static int? _malId;
  static String? _scrobbleTitle;
  static int? _tmdbId;
  static bool _tmdbIsTv = false;
  static String? _imdbId;
  static String _category = 'sub';
  static List<String> _availableCategories = const [];
  static int _sessionId = 0;
  static String? _showDescription;
  static ResumeStore? _resume;
  static WatchHistory? _history;
  static bool _autoResume = true;
  static bool _peek = false;
  static VideoSource? _seedSource;
  static int _startIndex = 0;
  static int _resumeOverride = 0;
  static bool _seedUsed = false;
  static final Set<int> _scrobbledEpisodes = {};
  static bool _markedWatching = false;
  static SimklPlaybackSession? _simklPlayback;
  static int _simklIndex = -1;
  static bool _isMovie = false;
  static PlayerEngineFallback? _engineFallback;
  static void Function(PhonePlaybackFailure)? _onEngineFallback;
  static PhonePlaybackFailure? _pendingEngineFailure;
  static bool _forceInitialResume = false;
  static final _engineSources = <int, List<VideoSource>>{};
  static final _activeSources = <int, VideoSource>{};
  static final _activeSourceIds = <int, String>{};
  static final _pendingNextSources = <int, List<VideoSource>>{};
  static final _pendingNextPick = <int, VideoSource>{};
  static int _lastPlayingIndex = -1;
  static (int, int, String, Episode)? _mirrorPollScope;

  static List<VideoSource> _rememberEngineSources(
    int index,
    List<VideoSource> sources, {
    required int session,
    required String category,
  }) {
    if (session != _sessionId ||
        category != _category ||
        _closed?.isCompleted != false) {
      return sources;
    }
    _engineSources[index] = sources;
    return _blockedFiltered(index, sources);
  }

  static List<VideoSource> _blockedFiltered(
    int index,
    List<VideoSource> sources,
  ) {
    final blocked = sl<PlaybackPrefs>().autoPlayerFallback
        ? _engineFallback?.blockedUrls(_episodes[index].url, _category) ??
              const <String>{}
        : const <String>{};
    return blocked.isEmpty
        ? sources
        : sources.where((source) => !blocked.contains(source.url)).toList();
  }

  /// What's already resolved for [index], if the episode's own open/switch
  /// already fetched it — null only before anything has resolved at all.
  static List<VideoSource>? _cachedSourcesFor(int index) {
    final raw = _engineSources[index];
    if (raw == null || raw.isEmpty) return null;
    return raw;
  }

  /// Returns false when the Activity cannot be started; stream errors are
  /// shown inside the native player so the user can retry or leave.
  static Future<bool> play({
    required String sourceId,
    required List<Episode> episodes,
    required int startIndex,
    required ResumeStore resume,
    required Future<List<VideoSource>> Function(String episodeUrl)
    resolveSources,
    Future<List<VideoSource>?> Function(String episodeUrl)?
    resolveDownloadedSources,
    PhoneSourcesPoll? pollSources,
    int resumePosition = 0,
    bool peek = false,
    String? showUrl,
    String? downloadShowId,
    bool allowDownloads = true,
    String? showTitle,
    String? cover,
    Map<String, String>? coverHeaders,
    String? loadingArtwork,
    String? loadingLogo,
    String category = 'sub',
    List<String> availableCategories = const [],
    String? showDescription,
    WatchHistory? history,
    VideoSource? initialSource,
    int? malId,
    String? scrobbleTitle,
    int? tmdbId,
    bool tmdbIsTv = false,
    String? imdbId,
    bool isMovie = false,
    PlayerEngineFallback? engineFallback,
    void Function(PhonePlaybackFailure)? onEngineFallback,
    bool forceInitialResume = false,
    ({Widget content, VoidCallback restore})? Function()? onDocked,
    void Function(bool reveal)? onMinimizing,
    NextUpThemePalette? nextUpPalette,
    Map<String, String>? nextUpStrings,
  }) async {
    if (startIndex < 0 || startIndex >= episodes.length) return false;
    await closeDockedPlayback();
    final dock = dockedPlayer.value;
    if (dock != null) {
      dock.onClose();
      await WidgetsBinding.instance.endOfFrame;
      await playerRouteTeardownBarrier.waitUntilIdle();
    }
    _onDocked = onDocked;
    _onMinimizing = onMinimizing;
    _engineFallback = engineFallback;
    _onEngineFallback = onEngineFallback;
    _forceInitialResume = forceInitialResume;
    _pendingEngineFailure = null;
    _engineSources.clear();
    _activeSources.clear();
    _activeSourceIds.clear();
    _pendingNextSources.clear();
    _pendingNextPick.clear();
    _lastPlayingIndex = startIndex;
    _mirrorPollScope = null;
    _resolve = resolveSources;
    _resolveDownloaded = resolveDownloadedSources;
    _pollSources = pollSources;
    _peek = peek;
    _episodes = episodes;
    _sourceId = sourceId;
    _showUrl = showUrl;
    _showId = showUrl ?? sourceId;
    _downloadShowId = downloadShowId;
    _allowDownloads = allowDownloads;
    _downloadChoice = null;
    _downloadToken++;
    _showTitle = showTitle ?? '';
    _cover = cover;
    _coverHeaders = coverHeaders;
    _malId = malId;
    _scrobbleTitle = scrobbleTitle;
    _tmdbId = tmdbId;
    _tmdbIsTv = tmdbIsTv;
    _imdbId = imdbId;
    _category = category;
    _availableCategories = availableCategories;
    _showDescription = showDescription;
    _sessionId++;
    _prefetchedEpisodes.clear();
    _isMovie = isMovie;
    _resume = resume;
    _history = history;
    if (!_handlerBound) {
      _ch.setMethodCallHandler(_onNativeCall);
      _handlerBound = true;
    }

    final ep = _episodes[startIndex];
    final prefs = sl<PlaybackPrefs>();
    _autoResume = prefs.autoResume;
    _seedSource = initialSource;
    _stremioSources.clear();
    _startIndex = startIndex;
    _resumeOverride = resumePosition;
    _seedUsed = false;
    _scrobbledEpisodes.clear();
    _markedWatching = false;
    _simklPlayback?.stop();
    _simklPlayback = null;
    _simklIndex = -1;
    final subFontPath = await _stageSubtitleFont(prefs.subtitleFont);
    final args = phonePlayerArgs(
      title: _showTitle,
      episodeLabel: _episodeLabel(ep),
      episodeLabels: [for (final e in _episodes) _episodeLabel(e)],
      isMovie: _isMovie,
      stremioSubtitles: _sourceId == stremioSourceId,
      autoPlayerFallback:
          engineFallback != null &&
          onEngineFallback != null &&
          prefs.autoPlayerFallback,
      ambientPlayer: prefs.ambientPlayer,
      startIndex: startIndex,
      accentColor: AppColors.accent.toARGB32(),
      softwareDecoding: prefs.videoDecoder == 'sw',
      decoderMode: prefs.videoDecoder,
      nativeCacheEnabled: prefs.phoneNativeCacheEnabled,
      // 0 = automatic (half the safe limit); Custom buffer sets its own.
      nativeCacheMb: prefs.customBufferEnabled ? prefs.customBufMemoryMb : 0,
      diskCacheEnabled: prefs.phoneDiskCacheEnabled,
      diskCacheGb: prefs.phoneDiskCacheGb,
      autoPip: prefs.autoPip,
      inAppMiniPlayer: prefs.inAppMiniPlayer,
      defaultSpeed: prefs.defaultSpeed,
      holdSpeed: prefs.holdSpeed,
      bufferParams: prefs.exoBufferParams,
      subtitleScale: prefs.subtitleScale,
      subtitleFgColor: parseSubtitleHex(
        prefs.subtitleColorHex,
        opacity: prefs.subtitleTextOpacity,
      ).toARGB32(),
      subtitleBgColor: parseSubtitleHex(
        '#000000',
        opacity: prefs.subtitleBgOpacity,
      ).toARGB32(),
      subtitleOutlineType: prefs.subtitleOutlineType,
      subtitleOutlineWidth: prefs.subtitleOutlineWidth,
      subtitleEdgeColor: parseSubtitleHex(
        prefs.subtitleOutlineColorHex,
      ).toARGB32(),
      subtitlePreference: _resolvedSubtitlePreference(),
      subtitlePosition: prefs.subtitlePosition,
      autoResume: prefs.autoResume,
      keepScreenOn: prefs.keepScreenOn,
      autoplayNext: prefs.autoplayNext,
      showNextEpisodePopup: prefs.showNextEpisodePopup,
      nextEpisodeCountdownSeconds: prefs.nextEpisodeCountdownSeconds,
      prefetchNextEpisode: prefs.prefetchNextEpisode,
      cacheNextEpisodeEarly: prefs.cacheNextEpisodeEarly,
      seekSeconds: prefs.seekSeconds,
      megaSkip: prefs.megaSkip,
      megaSkipSeconds: prefs.megaSkipSeconds,
      subtitleFontPath: subFontPath,
      cover: _cover,
      coverHeaders: _coverHeaders,
      loadingArtwork: [
        ep.thumbnail,
        loadingArtwork,
        cover,
      ].whereType<String>().where((url) => url.trim().isNotEmpty).firstOrNull,
      loadingLogo: loadingLogo,
      playerOrientation: prefs.playerOrientation,
      portraitVideoEdgeToEdge: prefs.portraitVideoEdgeToEdge,
      controlLayout: {
        'top': prefs.playerBarTop ?? PlayerControlsConfig.defaultTop,
        'left': prefs.playerBarLeft ?? PlayerControlsConfig.defaultLeft,
        'right': prefs.playerBarRight ?? PlayerControlsConfig.defaultRight,
      },
      watchData: {
        ...phoneWatchPageData(
          episodes: _episodes,
          showTitle: _showTitle,
          showDescription: _showDescription,
          cover: _cover,
          isWatched: (ep) =>
              _resume?.get(_sourceId, _showId, ep.id)?.finished ?? false,
          isMovie: _isMovie,
        ),
        'coverHeaders': _coverHeaders ?? const <String, String>{},
        'canDownload':
            _allowDownloads &&
            (_showUrl?.isNotEmpty ?? false) &&
            !_peek &&
            sl.isRegistered<DownloadManager>() &&
            !ep.url.startsWith('file:') &&
            !ep.url.startsWith('content:'),
        'surface': AppColors.surface2.toARGB32(),
        'episodeSurface': AppColors.surface.toARGB32(),
        'episodeDialogSurface': AppColors.bg.toARGB32(),
        'episodeForeground': AppColors.textPrimary.toARGB32(),
        'downloadSurface': AppColors.surface.toARGB32(),
        'secondary': AppColors.textSecondary.toARGB32(),
      },
      showDescription: _showDescription,
      availableCategories: _availableCategories,
      category: _category,
      episodeThumbs: [
        for (final e in _episodes)
          (e.thumbnail?.trim().isNotEmpty ?? false)
              ? e.thumbnail!.trim()
              : (_cover ?? ''),
      ],
      episodeNumbers: [
        for (var i = 0; i < _episodes.length; i++)
          episodeNumberInt(_episodes[i]) ?? (i + 1),
      ],
      episodeCleanTitles: [
        for (var i = 0; i < _episodes.length; i++)
          cleanNextEpisodeTitleText(
            episode: _episodes[i],
            index: i,
            showTitle: _showTitle,
          ),
      ],
      nextUpColors: (nextUpPalette ?? NextUpThemePalette.defaults())
          .toNativeMap(),
      nextUpStrings: nextUpStrings,
      sessionId: _sessionId,
    );

    phoneNativeStarted.value = false;
    phoneNativeInFront.value = false;
    _closed = Completer<Map<String, dynamic>?>();
    final launched = await _ch.invokeMethod<bool>('launch', args) ?? false;
    if (!launched) {
      _closed = null;
      return false;
    }
    // Entries without a snapshot (anything but Details) enrich once, lazily:
    // the show page is already up, and a changed show or a local file skips.
    unawaited(_pushShowDescription(_sessionId));
    await _closed!.future;
    return true;
  }

  /// One lazy synopsis fetch per session, pushed to the live player only if
  /// it is still the session that asked. Local files never trigger resolution.
  static Future<void> _pushShowDescription(int session) async {
    if ((_showDescription?.trim().isNotEmpty ?? false)) return;
    final url = _showUrl;
    if (url == null || url.isEmpty) return;
    final seed = _seedSource?.url ?? '';
    if (seed.startsWith('file://') || seed.startsWith('content://')) return;
    try {
      final desc =
          (await sl<CatalogueRepository>().detail(
            url,
            sourceId: _sourceId,
          )).description?.trim() ??
          '';
      if (desc.isEmpty || session != _sessionId) return;
      _showDescription = desc;
      await _ch.invokeMethod('updateMetadata', {
        'sessionId': session,
        'showDescription': desc,
      });
    } catch (_) {
      // No synopsis is a hidden section, never a failed launch.
    }
  }

  static final _stremioSources = <int, List<VideoSource>>{};
  static ModalRoute<dynamic>? _subtitleStyleRoute;
  static bool _subtitleStyleOpen = false;

  static Future<void> _showSubtitleStyle(int sessionId) async {
    final navigator = rootNavigatorKey.currentState;
    if (navigator == null || _subtitleStyleOpen) return;
    _subtitleStyleOpen = true;
    // Only the sheet and its scrim should paint over the native video.
    final cover = PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => const SizedBox.expand(),
    );
    unawaited(navigator.push(cover));
    String? stagedFont;
    Future<String?>? fontPath;
    var revision = 0;
    try {
      await openSubtitleStyleSheet(
        navigator.context,
        null,
        () {},
        onRoute: (route) => _subtitleStyleRoute = route,
        onStyleChanged: () async {
          final current = ++revision;
          final prefs = sl<PlaybackPrefs>();
          final family = prefs.subtitleFont;
          if (family != stagedFont) {
            stagedFont = family;
            fontPath = _stageSubtitleFont(family);
          }
          final path = await fontPath;
          if (current != revision || sessionId != _sessionId) return;
          await _ch.invokeMethod('updateSubtitleStyle', {
            'sessionId': sessionId,
            'scale': prefs.subtitleScale,
            'position': prefs.subtitlePosition,
            'foreground': parseSubtitleHex(
              prefs.subtitleColorHex,
              opacity: prefs.subtitleTextOpacity,
            ).toARGB32(),
            'background': parseSubtitleHex(
              '#000000',
              opacity: prefs.subtitleBgOpacity,
            ).toARGB32(),
            'outlineType': prefs.subtitleOutlineType,
            'outlineWidth': prefs.subtitleOutlineWidth,
            'edgeColor': parseSubtitleHex(
              prefs.subtitleOutlineColorHex,
            ).toARGB32(),
            'fontPath': path,
          });
        },
      );
      await _subtitleStyleRoute?.completed;
    } finally {
      _subtitleStyleRoute = null;
      _subtitleStyleOpen = false;
      if (navigator.mounted && cover.isActive) navigator.removeRoute(cover);
    }
  }

  /// Same Flutter picker the MPV sheet uses, shown over the native player.
  static Future<void> _pickSubtitleLanguage(int sessionId) async {
    final navigator = rootNavigatorKey.currentState;
    if (navigator == null || _subtitleStyleOpen) return;
    _subtitleStyleOpen = true;
    final cover = PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => const SizedBox.expand(),
    );
    unawaited(navigator.push(cover));
    try {
      final prefs = sl<PlaybackPrefs>();
      final picked = await showSubtitleLanguagePicker(
        navigator.context,
        prefs.subtitlePreference,
        onRoute: (route) => _subtitleStyleRoute = route,
      );
      if (picked != null && sessionId == _sessionId) {
        await prefs.setSubtitlePreference(picked);
        await _ch.invokeMethod('setSubtitlePreference', {
          'sessionId': sessionId,
          'value': picked,
        });
      }
    } finally {
      _subtitleStyleRoute = null;
      _subtitleStyleOpen = false;
      if (navigator.mounted && cover.isActive) navigator.removeRoute(cover);
    }
  }

  /// Online subtitle search over the native player; the chosen file is handed
  /// back to the player as a new track.
  static Future<void> _searchSubtitlesOnline(int sessionId) async {
    final navigator = rootNavigatorKey.currentState;
    if (navigator == null || _subtitleStyleOpen) return;
    _subtitleStyleOpen = true;
    final cover = PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => const SizedBox.expand(),
    );
    unawaited(navigator.push(cover));
    try {
      final title = _showTitle.trim().isNotEmpty
          ? _showTitle.trim()
          : (_scrobbleTitle?.trim() ?? '');
      await showOnlineSubtitleSheet(
        navigator.context,
        initialQuery: title,
        imdbId: _imdbId,
        tmdbId: _tmdbId,
        onRoute: (route) => _subtitleStyleRoute = route,
        onApply: (path) async {
          if (sessionId != _sessionId) return;
          final name = path.split(RegExp(r'[\\/]')).last;
          final dot = name.lastIndexOf('.');
          await _ch.invokeMethod('addLocalSubtitle', {
            'sessionId': sessionId,
            'path': path,
            'label': dot > 0 ? name.substring(0, dot) : name,
          });
        },
      );
    } finally {
      _subtitleStyleRoute = null;
      _subtitleStyleOpen = false;
      if (navigator.mounted && cover.isActive) navigator.removeRoute(cover);
    }
  }

  static Future<void> _toastNative(int sessionId, String text) async {
    if (sessionId != _sessionId) return;
    try {
      await _ch.invokeMethod('showToast', {
        'sessionId': sessionId,
        'text': text,
      });
    } catch (_) {}
  }

  /// Asks for a language over the native player, then translates [url] in the
  /// background and hands the result back as a new track.
  static Future<void> _translateSubtitle(int sessionId, String url) async {
    final navigator = rootNavigatorKey.currentState;
    if (navigator == null || _subtitleStyleOpen) return;
    _subtitleStyleOpen = true;
    final cover = PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => const SizedBox.expand(),
    );
    unawaited(navigator.push(cover));
    String? iso;
    try {
      iso = await showTranslateLanguageSheet(
        navigator.context,
        current: sl<PlaybackPrefs>().translateSubtitleTo,
        onRoute: (route) => _subtitleStyleRoute = route,
      );
    } finally {
      _subtitleStyleRoute = null;
      _subtitleStyleOpen = false;
      if (navigator.mounted && cover.isActive) navigator.removeRoute(cover);
    }
    if (iso == null || sessionId != _sessionId) return;
    unawaited(sl<PlaybackPrefs>().setTranslateSubtitleTo(iso));
    unawaited(_runTranslation(sessionId, url, iso));
  }

  /// The text of a subtitle the native player is showing: a cached file, or a
  /// web address.
  static Future<String> _readSubtitleText(String url) async {
    final uri = Uri.parse(url);
    if (uri.scheme == 'file') return File(uri.toFilePath()).readAsString();
    final response = await sl<Dio>().get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        validateStatus: (_) => true,
      ),
    );
    return response.data ?? '';
  }

  /// A copy of the subtitle at [url] moved by [deltaMs], as a local file path
  /// (null when it can't be read).
  static Future<String?> _shiftedSubtitle(String url, int deltaMs) async {
    try {
      final shifted = shiftSubtitle(await _readSubtitleText(url), deltaMs);
      if (shifted.trim().isEmpty) return null;
      final dir = await getTemporaryDirectory();
      final path = Uri.parse(url).path;
      final dot = path.lastIndexOf('.');
      final ext = dot > 0 && path.length - dot <= 5
          ? path.substring(dot + 1)
          : 'srt';
      final out = File(
        '${dir.path}/shifted_${DateTime.now().millisecondsSinceEpoch}.$ext',
      );
      await out.writeAsString(shifted, flush: true);
      return out.path;
    } catch (e) {
      debugPrint('[subtitle-shift] failed: $e');
      return null;
    }
  }

  static Future<void> _runTranslation(
    int sessionId,
    String url,
    String iso,
  ) async {
    final String content;
    try {
      content = await _readSubtitleText(url);
    } catch (_) {
      await _toastNative(sessionId, "Couldn't load the subtitle");
      return;
    }
    if (content.trim().isEmpty) {
      await _toastNative(sessionId, 'Subtitle is empty');
      return;
    }
    await _toastNative(sessionId, 'Translating subtitles…');
    try {
      var lastTenth = -1;
      final srt = await SubtitleTranslateService.instance.translate(
        content,
        iso,
        onProgress: (p) {
          final tenth = (p * 10).floor();
          if (tenth != lastTenth && tenth > 0 && tenth < 10) {
            lastTenth = tenth;
            unawaited(_toastNative(sessionId, 'Translating… ${tenth * 10}%'));
          }
        },
      );
      if (sessionId != _sessionId) return;
      final dir = await getTemporaryDirectory();
      final out = File('${dir.path}/translated_${iso}_$sessionId.srt');
      await out.writeAsString(srt, flush: true);
      await _ch.invokeMethod('addLocalSubtitle', {
        'sessionId': sessionId,
        'path': out.path,
        'label': 'Translated (${languageByPref(iso)?.name ?? iso})',
        'language': iso,
      });
      await _toastNative(sessionId, 'Subtitles translated');
    } catch (e) {
      debugPrint(
        '[subtitle-translate] failed: $e '
        '(starts "${content.trimLeft().substring(0, content.trimLeft().length.clamp(0, 12))}")',
      );
      await _toastNative(sessionId, "Couldn't translate subtitles");
    }
  }

  static Future<dynamic> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'minimizeStart':
      case 'minimizeCancel':
        if (_callArgs(call)?['sessionId'] == _sessionId) {
          _onMinimizing?.call(call.method == 'minimizeStart');
        }
        return null;
      case 'playerDocked':
        phoneNativeInFront.value = false;
        final args = _callArgs(call);
        if (args?['sessionId'] != _sessionId || _closed?.isCompleted != false) {
          return null;
        }
        final context = rootNavigatorKey.currentContext;
        if (context == null) return null;
        final labels = context.l10n;
        final session = _sessionId;
        final playing = args?['playing'] == true;
        _dockedSession = session;
        final frame = _dockFrame = Completer<void>();
        final handoff = _onDocked?.call();
        _restoreDockRoute = handoff?.restore;
        dockedPlayer.value = InAppMiniPlayer(
          key: ValueKey(session),
          retainedRoute: handoff?.content,
          entranceReady: frame.future,
          entranceAnimated: args?['morphed'] != true,
          video: AndroidView(
            viewType: 'zangetsu/phone_player_dock',
            creationParams: session,
            creationParamsCodec: const StandardMessageCodec(),
          ),
          playing: playing,
          playingChanges: _dockPlaying.stream,
          systemPipChanges: Floating().pipStatusStream.map(
            (status) => status == PiPStatus.enabled,
          ),
          playPauseLabel: playing ? labels.pause : labels.play,
          playLabel: labels.play,
          pauseLabel: labels.pause,
          closeLabel: labels.close,
          restoreLabel: labels.openingLayoutFullscreen,
          onTogglePlayback: () =>
              unawaited(_dockCommand('toggleDockPlayback', session)),
          onClose: () => unawaited(closeDockedPlayback()),
          onRestore: () => unawaited(_dockCommand('restoreDock', session)),
        );
        if (args?['morphed'] == true) {
          // The native card stays up until this mini player is really on
          // screen, so there is no gap where nothing shows.
          unawaited(
            frame.future
                .timeout(const Duration(milliseconds: 450), onTimeout: () {})
                .then((_) async {
                  // The mini player's video surface stays black for a few
                  // frames after it reports ready; let it fill in first.
                  await Future<void>.delayed(const Duration(milliseconds: 300));
                  await WidgetsBinding.instance.endOfFrame;
                  if (_dockedSession == session) {
                    await _ch.invokeMethod('dockShown', {'sessionId': session});
                  }
                }),
          );
        }
        return null;
      case 'dockPlayingChanged':
        final args = _callArgs(call);
        if (_dockedSession != null && args?['sessionId'] == _dockedSession) {
          _dockPlaying.add(args?['playing'] == true);
        }
        return null;
      case 'playerPip':
        final args = _callArgs(call);
        if (args?['sessionId'] == _sessionId && _dockedSession != _sessionId) {
          // In a PiP window the app behind is on screen and must animate.
          phoneNativeInFront.value = args?['inPip'] != true;
        }
        return null;
      case 'playerUndocked':
        final session = (_callArgs(call)?['sessionId'] as num?)?.toInt();
        if (session != null) _hideDock(session, restoreRoute: true);
        phoneNativeInFront.value = true;
        return null;
      case 'rememberStremioLink':
      case 'addonSubtitles':
        final args = _callArgs(call);
        final index = (args?['index'] as num?)?.toInt() ?? -1;
        if (_sourceId != stremioSourceId ||
            _closed?.isCompleted != false ||
            args?['sessionId'] != _sessionId ||
            index < 0 ||
            index >= _episodes.length) {
          return null;
        }
        final url = args?['url'] as String?;
        VideoSource? selected;
        for (final source in _stremioSources[index] ?? const <VideoSource>[]) {
          if (source.url == url) {
            selected = source;
            break;
          }
        }
        if (selected == null) return null;
        if (call.method == 'rememberStremioLink') {
          if (!_peek &&
              !IncognitoMode.on &&
              sl.isRegistered<TitlePrefsStore>()) {
            final store = sl<TitlePrefsStore>();
            await store.rememberStremioLink(_episodes[index].url, selected);
            final show = _showUrl;
            if (show != null && show.isNotEmpty) {
              await store.rememberStremioBingeGroup(show, selected.bingeGroup);
            }
          }
          return null;
        }
        if (!sl.isRegistered<StremioManager>() ||
            !StremioRef.isRef(_episodes[index].url)) {
          return null;
        }
        final session = _sessionId;
        final enriched = await stremioSourceWithSubtitles(
          sl<StremioManager>(),
          StremioRef.parse(_episodes[index].url),
          selected,
        );
        if (session != _sessionId || _closed?.isCompleted != false) return null;
        return _phoneSubtitlePayload(enriched);
      case 'openSubtitleStyle':
        final args = _callArgs(call);
        if (_closed?.isCompleted != false || args?['sessionId'] != _sessionId) {
          return null;
        }
        await _showSubtitleStyle(_sessionId);
        return null;
      case 'shiftSubtitle':
        final shiftArgs = _callArgs(call);
        final shiftUrl = shiftArgs?['url'] as String?;
        final deltaMs = (shiftArgs?['deltaMs'] as num?)?.toInt();
        if (_closed?.isCompleted != false ||
            shiftArgs?['sessionId'] != _sessionId ||
            shiftUrl == null ||
            deltaMs == null) {
          return null;
        }
        return _shiftedSubtitle(shiftUrl, deltaMs);
      case 'openTranslateSubtitles':
        final translateArgs = _callArgs(call);
        final subtitleUrl = translateArgs?['url'] as String?;
        if (_closed?.isCompleted != false ||
            translateArgs?['sessionId'] != _sessionId ||
            subtitleUrl == null ||
            subtitleUrl.isEmpty) {
          return null;
        }
        await _translateSubtitle(_sessionId, subtitleUrl);
        return null;
      case 'openOnlineSubtitles':
        final onlineArgs = _callArgs(call);
        if (_closed?.isCompleted != false ||
            onlineArgs?['sessionId'] != _sessionId) {
          return null;
        }
        await _searchSubtitlesOnline(_sessionId);
        return null;
      case 'openSubtitleLanguage':
        final args = _callArgs(call);
        if (_closed?.isCompleted != false || args?['sessionId'] != _sessionId) {
          return null;
        }
        await _pickSubtitleLanguage(_sessionId);
        return null;
      case 'closeSubtitleStyle':
        final route = _subtitleStyleRoute;
        if (_callArgs(call)?['sessionId'] == _sessionId &&
            route?.isActive == true) {
          route?.navigator?.removeRoute(route);
        }
        return null;
      case 'setVideoDecoder':
        final args = _callArgs(call);
        final mode = args?['mode'];
        if (_closed?.isCompleted == false &&
            args?['sessionId'] == _sessionId &&
            mode is String &&
            const {'copy', 'direct', 'sw', 'auto'}.contains(mode)) {
          await sl<PlaybackPrefs>().setVideoDecoder(mode);
        }
        return null;
      case 'rememberSubtitle':
        final args = _callArgs(call);
        if (_closed?.isCompleted != false ||
            args?['sessionId'] != _sessionId ||
            _peek ||
            IncognitoMode.on) {
          return null;
        }
        final choice = args?['choice'] as String?;
        final show = _showUrl;
        if (choice == null ||
            choice.isEmpty ||
            show == null ||
            show.isEmpty ||
            !sl.isRegistered<TitlePrefsStore>()) {
          return null;
        }
        await sl<TitlePrefsStore>().setSubtitleChoice(_sourceId, show, choice);
        return null;
      case 'skipsFor':
        final args = _callArgs(call);
        final index = (args?['index'] as num?)?.toInt() ?? -1;
        final durationMs = (args?['durationMs'] as num?)?.toInt() ?? 0;
        if (_closed?.isCompleted != false ||
            args?['sessionId'] != _sessionId ||
            index < 0 ||
            index >= _episodes.length ||
            durationMs <= 0) {
          return null;
        }
        final prefs = sl<PlaybackPrefs>();
        if (!prefs.skipIntro &&
            !prefs.autoSkipOp &&
            !prefs.autoSkipRecap &&
            !prefs.autoSkipEd &&
            !prefs.showNextEpisodePopup &&
            !prefs.autoplayNext) {
          return null;
        }
        final ep = _episodes[index];
        final duration = Duration(milliseconds: durationMs);
        final service = sl<SkipService>();
        final useIntroDb =
            _scrobbleTitle == null &&
            _malId == null &&
            (_imdbId != null || _tmdbId != null);
        final List<SkipInterval> skips;
        if (useIntroDb) {
          skips = await service.introDbTimes(
            imdbId: _imdbId,
            tmdbId: _tmdbId,
            isTv: !_isMovie,
            season: ep.season,
            episode: ep.number,
            duration: duration,
          );
        } else {
          if (_scrobbleTitle == null && _malId == null) return null;
          final title = _scrobbleTitle ?? _showTitle;
          final number = ep.number?.toInt();
          if (title.isEmpty || number == null) return null;
          skips = await service.skipTimes(
            title: title,
            episode: number,
            duration: duration,
            malId: _malId,
          );
        }
        return {
          'manual': prefs.skipIntro,
          'segments': [
            for (final skip in skips)
              {
                'start': skip.start.inMilliseconds,
                'end': skip.end.inMilliseconds,
                'type': skip.type,
                'auto': isRecapSkip(skip.type)
                    ? prefs.autoSkipRecap
                    : isEndingSkip(skip.type)
                    ? prefs.autoSkipEd
                    : prefs.autoSkipOp,
              },
          ],
        };
      case 'parentalGuideFor':
        final gArgs = _callArgs(call);
        final gIndex = (gArgs?['index'] as num?)?.toInt() ?? -1;
        if (_closed?.isCompleted != false ||
            gArgs?['sessionId'] != _sessionId ||
            gIndex < 0 ||
            gIndex >= _episodes.length ||
            !sl<PlaybackPrefs>().parentalGuide) {
          return null;
        }
        // Anime has no IMDb entry; skip the lookup rather than guess.
        if (_malId != null || _scrobbleTitle != null) return null;
        final warnings = await sl<ParentalGuideService>().warnings(
          imdbId: _imdbId,
          tmdbId: _tmdbId,
          isTv: !_isMovie,
        );
        return [for (final w in warnings) w.toJson()];
      case 'resolveEpisode':
        final rArgs = _callArgs(call);
        final index = (rArgs?['index'] as num?)?.toInt() ?? -1;
        if (index < 0 || index >= _episodes.length) return null;
        return _resolveEpisode(index);
      case 'resolveNextEpisode':
        final rArgs = _callArgs(call);
        final index = (rArgs?['index'] as num?)?.toInt() ?? -1;
        if (_closed?.isCompleted != false ||
            rArgs?['sessionId'] != _sessionId ||
            index < 0 ||
            index >= _episodes.length) {
          return null;
        }
        return _resolveNextEpisodePayload(index);
      case 'commitNextEpisode':
        final cArgs = _callArgs(call);
        final index = (cArgs?['index'] as num?)?.toInt() ?? -1;
        if (_closed?.isCompleted != false ||
            cArgs?['sessionId'] != _sessionId ||
            index < 0 ||
            index >= _episodes.length) {
          return false;
        }
        _commitNextEpisode(index, cArgs?['url'] as String?);
        return true;
      case 'activeMirrorSelected':
        final mArgs = _callArgs(call);
        final index = (mArgs?['index'] as num?)?.toInt() ?? -1;
        final url = mArgs?['url'] as String?;
        if (_closed?.isCompleted != false ||
            mArgs?['sessionId'] != _sessionId ||
            index < 0 ||
            index >= _episodes.length ||
            url == null ||
            url.isEmpty) {
          return null;
        }
        for (final source in _engineSources[index] ?? const <VideoSource>[]) {
          if (source.url == url) {
            _activeSources[index] = source;
            break;
          }
        }
        _prefetchedEpisodes.remove((index, _category));
        if (index + 1 < _episodes.length) {
          _pendingNextSources.remove(index + 1);
          _pendingNextPick.remove(index + 1);
          if (sl.isRegistered<PlaybackPrefetchService>()) {
            unawaited(sl<PlaybackPrefetchService>().cancelNextPrecache());
          }
        }
        return null;
      case 'playbackStarted':
        final args = _callArgs(call);
        if (args?['sessionId'] == _sessionId) {
          phoneNativeStarted.value = true;
          // A first frame on the dock's view means it is minimized, not in front.
          phoneNativeInFront.value = args?['docked'] != true;
        }
        final frame = _dockFrame;
        if (frame != null &&
            !frame.isCompleted &&
            args?['docked'] == true &&
            args?['sessionId'] == _dockedSession) {
          frame.complete();
        }
        final index = (args?['index'] as num?)?.toInt() ?? -1;
        if (args?['sessionId'] == _sessionId &&
            _closed?.isCompleted == false &&
            index >= 0 &&
            index < _episodes.length) {
          final scope = (_sessionId, index, _category, _episodes[index]);
          if (_pollSources != null && scope != _mirrorPollScope) {
            _mirrorPollScope = scope;
            unawaited(_pollLateMirrors(scope));
          }
        }
        // Like the MPV player: starting only marks the title as "watching".
        // The episode itself counts as watched later, past 92% (see
        // _saveProgress), so opening and closing straight away changes nothing.
        if (!_markedWatching &&
            !_peek &&
            _closed?.isCompleted == false &&
            sl.isRegistered<TrackerHub>() &&
            (_malId != null ||
                (_scrobbleTitle?.isNotEmpty ?? false) ||
                _tmdbId != null ||
                (_imdbId?.isNotEmpty ?? false))) {
          _markedWatching = true;
          unawaited(
            sl<TrackerHub>().markWatching(
              malId: _malId,
              title: _scrobbleTitle,
              tmdbId: _tmdbId,
              tmdbIsTv: _tmdbIsTv,
              imdbId: _imdbId,
              simklLive: true,
            ),
          );
        }
        return null;
      case 'watchDownloadOptions':
      case 'watchDownloadChoose':
      case 'watchDownloadAction':
        final args = _callArgs(call);
        final index = phoneWatchActionIndex(
          args,
          sessionId: _sessionId,
          episodeCount: _episodes.length,
          playerOpen: _closed?.isCompleted == false && !_peek,
        );
        if (index == null ||
            !_allowDownloads ||
            (_showUrl?.isEmpty ?? true) ||
            !sl.isRegistered<DownloadManager>()) {
          return null;
        }
        final original = _episodes[index];
        if (original.url.startsWith('file:') ||
            original.url.startsWith('content:') ||
            (original.unavailable?.isNotEmpty ?? false)) {
          return null;
        }
        final manager = sl<DownloadManager>();
        final downloadSession = _sessionId;
        final requestToken = call.method == 'watchDownloadOptions'
            ? ++_downloadToken
            : null;
        if (requestToken != null) _downloadChoice = null;
        final downloadShowId = await resolveEpisodeDownloadShowId(
          sourceId: _sourceId,
          showUrl: _showUrl!,
          knownId: _downloadShowId,
          downloads: manager.all,
          loadShowId: () async => (await sl<CatalogueRepository>().detail(
            _showUrl!,
            sourceId: _sourceId,
          )).id,
        );
        if (downloadSession != _sessionId ||
            _closed?.isCompleted != false ||
            (requestToken != null && requestToken != _downloadToken)) {
          return null;
        }
        _downloadShowId = downloadShowId;
        final record = manager.recordFor(
          _sourceId,
          downloadShowId,
          original.id,
        );
        final active =
            record != null &&
            {
              DownloadStatus.downloading,
              DownloadStatus.paused,
              DownloadStatus.queued,
              DownloadStatus.resolving,
            }.contains(record.status);
        if (call.method == 'watchDownloadAction') {
          if (!active) return false;
          switch (args?['action']) {
            case 'pause':
              await manager.pause(record);
              return true;
            case 'resume':
              await manager.resume(record);
              return true;
            case 'cancel':
              await manager.cancel(record);
              return true;
            default:
              return false;
          }
        }
        if (call.method == 'watchDownloadChoose') {
          final choice = _downloadChoice;
          final source = args?['source'];
          if (active ||
              choice == null ||
              choice.index != index ||
              args?['token'] != choice.token ||
              source is! int ||
              source < 0 ||
              source >= choice.sources.length) {
            return false;
          }
          _downloadChoice = null;
          final selected = choice.sources[source];
          await manager.enqueueSource(
            sourceId: _sourceId,
            showId: downloadShowId,
            showTitle: _showTitle,
            cover: _cover,
            coverHeaders: _coverHeaders,
            showUrl: _showUrl ?? _showId,
            category: choice.category,
            episode: choice.episode,
            source: selected,
            qualityLabel: selected.quality ?? 'auto',
            fallbacks: choice.sources,
            nowMs: DateTime.now().millisecondsSinceEpoch,
            malId: _malId,
          );
          return true;
        }
        if (active) return {'status': record.status.name};
        final requestedCategory = args?['category'];
        if (requestedCategory != null && requestedCategory is! String) {
          return null;
        }
        final category = requestedCategory as String? ?? _category;
        if (category != _category && !_availableCategories.contains(category)) {
          return null;
        }
        final session = _sessionId;
        final token = requestToken!;
        _downloadChoice = null;
        Episode? episode = original;
        final repo = sl<CatalogueRepository>();
        if (category != _category) {
          episode = matchDownloadEpisode(
            original,
            await repo.episodes(
              _showUrl ?? _showId,
              sourceId: _sourceId,
              category: category,
            ),
          );
        }
        final sources = episode == null
            ? <VideoSource>[]
            : DownloadManager.sourcesForDownloadCategory(
                await repo.sources(
                  episode.url,
                  sourceId: _sourceId,
                  fast: false,
                ),
                category,
              );
        if (session != _sessionId ||
            token != _downloadToken ||
            _closed?.isCompleted != false) {
          return null;
        }
        if (episode != null) {
          _downloadChoice = (
            token: token,
            index: index,
            category: category,
            episode: episode,
            sources: sources,
          );
        }
        return {
          'token': token,
          'category': category,
          'categories': _availableCategories,
          'sources': [
            for (var i = 0; i < sources.length; i++)
              phoneSourceMap(sources[i], i),
          ],
        };
      case 'watchEpisodeState':
      case 'setWatchEpisodeWatched':
      case 'watchEpisodeMirrors':
        final args = _callArgs(call);
        final index = phoneWatchActionIndex(
          args,
          sessionId: _sessionId,
          episodeCount: _episodes.length,
          playerOpen: _closed?.isCompleted == false && !_peek,
        );
        if (index == null) return null;
        final session = _sessionId;
        final requestCategory = _category;
        final ep = _episodes[index];
        if (call.method == 'watchEpisodeState') {
          return {
            'watched':
                _resume?.get(_sourceId, _showId, ep.id)?.finished ?? false,
          };
        }
        if (call.method == 'setWatchEpisodeWatched') {
          final watched = args?['watched'];
          if (watched is! bool || _resume == null) return false;
          await _resume!.setWatched(
            _sourceId,
            _showId,
            ep.id,
            watched: watched,
          );
          if (session != _sessionId || _closed?.isCompleted != false) {
            return false;
          }
          if (watched) {
            unawaited(
              phoneScrobbleOnLaunch(
                episode: ep,
                episodes: _episodes,
                malId: _malId,
                scrobbleTitle: _scrobbleTitle ?? _showTitle,
                tmdbId: _tmdbId,
                tmdbIsTv: _tmdbIsTv,
                imdbId: _imdbId,
                auto: false,
              ),
            );
          }
          return true;
        }
        final sources = sl.isRegistered<CatalogueRepository>()
            ? await sl<CatalogueRepository>().sources(
                tvEpisodeUrl(ep.url, _category),
                sourceId: _sourceId,
                fast: false,
              )
            : await _resolveSources(ep);
        final prepared = _rememberEngineSources(
          index,
          await _prepareSources(sources),
          session: session,
          category: requestCategory,
        );
        if (session != _sessionId || _closed?.isCompleted != false) return null;
        if (_sourceId == stremioSourceId) _stremioSources[index] = prepared;
        return [
          for (var i = 0; i < prepared.length; i++)
            {
              ...phoneSourceMap(prepared[i], i),
              'positionMs': _autoResume ? _resumePosition(ep) : 0,
              'episodeLabel': _episodeLabel(ep),
            },
        ];
      case 'tryOtherPlayer':
        final args = _callArgs(call);
        final index = phoneWatchActionIndex(
          args,
          sessionId: _sessionId,
          episodeCount: _episodes.length,
          playerOpen: _closed?.isCompleted == false,
        );
        if (index == null ||
            _onEngineFallback == null ||
            _engineFallback == null) {
          return false;
        }
        final url = args?['url'];
        VideoSource? source;
        for (final candidate
            in _engineSources[index] ?? const <VideoSource>[]) {
          if (candidate.url == url) {
            source = candidate;
            break;
          }
        }
        if (source == null) return false;
        // A torrent can never play natively — yield to mpv even when the
        // auto-switch toggle is off. Anything else needs the toggle, unless
        // the user tapped Switch Player themselves.
        final manual = args?['manual'] == true;
        if (!manual &&
            !isNativeBlockedTorrent(source) &&
            !sl<PlaybackPrefs>().autoPlayerFallback) {
          return false;
        }
        // A manual switch isn't a failure — recording it in the shared
        // fallback tracker would make the SECOND manual switch for the same
        // episode permanently a no-op (next() is one-shot per engine/source).
        if (!manual &&
            _engineFallback!.next(
                  enabled: true,
                  failedEngine: PlaybackEngine.nativePlayer,
                  episodeUrl: _episodes[index].url,
                  category: _category,
                  source: source,
                ) !=
                PlaybackEngine.mpv) {
          return false;
        }
        final position = (args?['positionMs'] as num?)?.toInt() ?? 0;
        _pendingEngineFailure = (
          episodes: List.of(_episodes),
          index: index,
          source: source,
          position: Duration(milliseconds: position < 0 ? 0 : position),
          category: _category,
        );
        return true;
      case 'sourcesFor':
        final args = _callArgs(call);
        final index = (args?['index'] as num?)?.toInt() ?? -1;
        if (index < 0 || index >= _episodes.length) return const <Map>[];
        final refresh = args?['refresh'] == true;
        final requestedSession = args?['sessionId'];
        if ((refresh || requestedSession != null) &&
            requestedSession != _sessionId) {
          return const <Map>[];
        }
        final session = _sessionId;
        final requestCategory = _category;
        final ep = _episodes[index];
        final cached = _cachedSourcesFor(index);
        final existing = cached ?? const <VideoSource>[];
        List<VideoSource> arrivals = const [];
        if (refresh) {
          if (sl.isRegistered<PlaybackPrefetchService>()) {
            sl<PlaybackPrefetchService>().invalidate(
              sourceId: _sourceId,
              episodeUrl: tvEpisodeUrl(ep.url, requestCategory),
              category: requestCategory,
              allowTorrent: false,
            );
          }
          try {
            if (sl.isRegistered<CatalogueRepository>()) {
              arrivals = await sl<CatalogueRepository>()
                  .sources(
                    tvEpisodeUrl(ep.url, requestCategory),
                    sourceId: _sourceId,
                    fast: false,
                  )
                  .timeout(const Duration(seconds: 15));
            } else {
              arrivals = await _resolveSources(
                ep,
              ).timeout(const Duration(seconds: 15));
            }
          } catch (_) {
            return const <Map>[];
          }
        } else if (cached == null ||
            (_sourceId == stremioSourceId &&
                index == _startIndex &&
                cached.length == 1 &&
                cached.single.url == _seedSource?.url)) {
          final canPoll = _canPollZmodeUrl(
            tvEpisodeUrl(ep.url, requestCategory),
            requestCategory,
          );
          arrivals = await _resolveSources(
            ep,
            preferPolled: cached == null && canPoll,
          );
        } else if (_pollSources != null &&
            _canPollZmodeUrl(
              tvEpisodeUrl(ep.url, requestCategory),
              requestCategory,
            )) {
          final poll = _pollSources!;
          // Read the running resolve's snapshot without queuing another scrape.
          try {
            arrivals = (await poll(
              tvEpisodeUrl(ep.url, requestCategory),
            ).timeout(const Duration(seconds: 2))).sources;
          } catch (_) {
            // Keep the mirrors already available.
          }
        }
        if (session != _sessionId ||
            requestCategory != _category ||
            _closed?.isCompleted != false) {
          return const <Map>[];
        }
        final seen = existing.map((source) => source.url).toSet();
        final additions = await _prepareSources(
          arrivals.where((source) => seen.add(source.url)).toList(),
        );
        if (session != _sessionId ||
            requestCategory != _category ||
            _closed?.isCompleted != false) {
          return const <Map>[];
        }
        final prepared = _blockedFiltered(
          index,
          _appendMirrorSources(index, additions),
        );
        if (_sourceId == stremioSourceId) _stremioSources[index] = prepared;
        return [
          for (var i = 0; i < prepared.length; i++)
            phoneSourceMap(prepared[i], i),
        ];
      case 'switchCategory':
        {
          // Native Audio menu's Sub/Dub row. Same episode, same list, Dart's
          // normal resolution path — a failed resolve returns null and the
          // player keeps playing instead of jumping anywhere.
          final args = _callArgs(call);
          final cat = args?['category'] as String?;
          final index = (args?['index'] as num?)?.toInt() ?? -1;
          if (cat == null ||
              !_availableCategories.contains(cat) ||
              index < 0 ||
              index >= _episodes.length) {
            return null;
          }
          final previous = _category;
          _category = cat;
          final payload = await _resolveEpisode(index);
          if (payload == null) {
            _category = previous;
            return null;
          }
          payload['positionMs'] =
              (args?['positionMs'] as num?)?.toInt() ?? payload['positionMs'];
          return payload;
        }
      case 'setAutoplayNext':
        {
          final value = _callArgs(call)?['value'] as bool?;
          if (value == null) return null;
          await sl<PlaybackPrefs>().setAutoplayNext(value);
          return null;
        }
      case 'setAmbientPlayer':
        {
          final value = _callArgs(call)?['value'] as bool?;
          if (value == null) return null;
          await sl<PlaybackPrefs>().setAmbientPlayer(value);
          return null;
        }
      case 'saveControlLayout':
        {
          final layout = phoneControlLayoutForSave(
            _callArgs(call),
            sessionId: _sessionId,
            playerOpen: _closed?.isCompleted == false,
          );
          if (layout == null) return false;
          await sl<PlaybackPrefs>().setPlayerBar(
            layout.top,
            layout.left,
            layout.right,
          );
          return true;
        }
      case 'discordPresence':
        final args = _callArgs(call);
        _syncSimkl(args);
        _pushDiscordPresence(args);
        return null;
      case 'saveProgress':
        final args = _callArgs(call);
        await _saveProgress(args, flush: args?['periodic'] != true);
        _preheatNearEnd(args);
        return null;
      case 'playerClosed':
        final closingArgs = _callArgs(call);
        final closingGeneration = _sessionId;
        final closingSession = closingArgs?['sessionId'];
        if (closingSession != null && closingSession != _sessionId) return null;
        final restoreForFallback =
            closingArgs?['engineFallback'] == true &&
            _pendingEngineFailure != null &&
            _restoreDockRoute != null;
        _hideDock(_sessionId, restoreRoute: restoreForFallback);
        if (restoreForFallback) await WidgetsBinding.instance.endOfFrame;
        if (closingGeneration != _sessionId) return null;
        _onDocked = null;
        _onMinimizing = null;
        if (closingSession == _sessionId) {
          _syncSimkl({
            ...?closingArgs,
            'index': closingArgs?['episodeIndex'],
            'actualPlaying': false,
            'completed': true,
          });
          _simklPlayback?.stop();
        }
        if (!_peek &&
            _closed?.isCompleted == false &&
            sl.isRegistered<DiscordRpc>()) {
          sl<DiscordRpc>().clear(delay: DiscordRpc.playerExitClearDelay);
        }
        final args = closingArgs;
        await _saveProgress(args, flush: true);
        if (closingGeneration != _sessionId) return null;
        final failure = _pendingEngineFailure;
        if (args?['sessionId'] == _sessionId &&
            args?['engineFallback'] == true &&
            failure != null &&
            args?['episodeIndex'] == failure.index &&
            args?['url'] == failure.source.url) {
          _onEngineFallback?.call(failure);
        }
        _pendingEngineFailure = null;
        _engineSources.clear();
        _activeSources.clear();
        _activeSourceIds.clear();
        _pendingNextSources.clear();
        _pendingNextPick.clear();
        _lastPlayingIndex = -1;
        _onEngineFallback = null;
        _engineFallback = null;
        if (_closed?.isCompleted == false) _closed!.complete(args);
        _closed = null;
        phoneNativeStarted.value = false;
        phoneNativeInFront.value = false;
        _prefetchedEpisodes.clear();
        if (sl.isRegistered<PlaybackPrefetchService>()) {
          unawaited(sl<PlaybackPrefetchService>().cancelNextPrecache());
        }
        _downloadChoice = null;
        _downloadToken++;
        return null;
    }
    return null;
  }

  static void _syncSimkl(Map<String, dynamic>? args) {
    if (_peek ||
        _closed?.isCompleted != false ||
        args?['sessionId'] != _sessionId ||
        !sl.isRegistered<TrackerHub>()) {
      return;
    }
    final index = (args?['index'] as num?)?.toInt() ?? -1;
    if (index < 0 || index >= _episodes.length) return;
    if (index != _simklIndex) {
      _simklPlayback?.stop();
      _simklPlayback = null;
      _simklIndex = index;
    }
    final ep = _episodes[index];
    final n = ep.number;
    _simklPlayback ??= sl<TrackerHub>().simklPlayback(
      malId: _malId,
      tmdbId: _tmdbId,
      tmdbIsTv: _tmdbIsTv,
      imdbId: _imdbId,
      episode: n != null && n.isFinite && n > 0 && n == n.truncateToDouble()
          ? n.toInt()
          : null,
      season: ep.season,
      seasonEpisode: seasonEpisodeOf(_episodes, ep),
    );
    _simklPlayback?.update(
      positionMs: (args?['positionMs'] as num?)?.toInt() ?? 0,
      durationMs: (args?['durationMs'] as num?)?.toInt() ?? 0,
      playing: args?['actualPlaying'] == true,
      completed: args?['completed'] == true,
    );
  }

  static void _pushDiscordPresence(Map<String, dynamic>? args) {
    if (_closed?.isCompleted != false ||
        _peek ||
        args == null ||
        !sl.isRegistered<DiscordRpc>()) {
      return;
    }
    final index = (args['index'] as num?)?.toInt() ?? -1;
    final duration = (args['durationMs'] as num?)?.toInt() ?? 0;
    final title = _showTitle.isNotEmpty ? _showTitle : _scrobbleTitle ?? '';
    if (index < 0 ||
        index >= _episodes.length ||
        duration <= 0 ||
        title.isEmpty) {
      return;
    }
    unawaited(
      sl<DiscordRpc>().setWatching(
        title: title,
        episodeLabel: discordEpisodeLabel(
          _episodes[index],
          fallbackNumber: index + 1,
        ),
        posterUrl: _cover,
        position: Duration(
          milliseconds: ((args['positionMs'] as num?)?.toInt() ?? 0).clamp(
            0,
            1 << 62,
          ),
        ),
        duration: Duration(milliseconds: duration),
        playing: args['playing'] == true,
        openUrl: ShareLink.watchUrl(
          sourceId: _sourceId,
          url: _showUrl,
          title: title,
          type: (_scrobbleTitle != null || _malId != null)
              ? ProviderType.anime
              : ProviderType.movie,
          cover: _cover,
        ),
      ),
    );
  }

  static Map<String, dynamic>? _callArgs(MethodCall call) {
    final raw = call.arguments;
    return raw is Map ? raw.cast<String, dynamic>() : null;
  }

  static bool _sameServerNext(String epUrl) =>
      sl.isRegistered<PlaybackPrefetchService>() &&
      sl.isRegistered<PlaybackPrefs>() &&
      useSameServerNext(
        sourceId: _sourceId,
        episodeUrl: epUrl,
        prefetchOn: sl<PlaybackPrefs>().prefetchNextEpisode,
      );

  static bool _canPollZmodeUrl(String url, String category) {
    if (!ZmodeIds.isZ(url)) return true;
    if (!sl.isRegistered<PlaybackResolver>()) return false;
    return sl<PlaybackResolver>().resolvedSourceId(url, category: category) !=
        null;
  }

  static void _recordActiveEpisodeSourceId(int index, String epUrl) {
    if (index < 0) return;
    if (sl.isRegistered<PlaybackPrefetchService>()) {
      final winner = sl<PlaybackPrefetchService>().resolvedSourceIdFor(
        sourceId: _sourceId,
        episodeUrl: epUrl,
        category: _category,
        showUrl: _showUrl,
        allowTorrent: false,
      );
      if (winner != null && winner.isNotEmpty) {
        _activeSourceIds[index] = winner;
        return;
      }
    }
    if (ZmodeIds.isZ(epUrl) && sl.isRegistered<PlaybackResolver>()) {
      final winner = sl<PlaybackResolver>().resolvedSourceId(
        epUrl,
        category: _category,
      );
      if (winner != null && winner.isNotEmpty) {
        _activeSourceIds[index] = winner;
      }
    }
  }

  static ({String? url, VideoSource? source, String? sourceId})
  _predecessorFor(int index, String category) {
    final prevIdx = _lastPlayingIndex >= 0 && _lastPlayingIndex != index
        ? _lastPlayingIndex
        : (index > 0 ? index - 1 : -1);
    if (prevIdx < 0 || prevIdx >= _episodes.length) {
      return (url: null, source: null, sourceId: null);
    }
    final prevUrl = tvEpisodeUrl(_episodes[prevIdx].url, category);
    final prevSourceId =
        _activeSourceIds[prevIdx] ??
        (sl.isRegistered<PlaybackPrefetchService>()
            ? sl<PlaybackPrefetchService>().resolvedSourceIdFor(
                sourceId: _sourceId,
                episodeUrl: prevUrl,
                category: category,
                showUrl: _showUrl,
                allowTorrent: false,
              )
            : null);
    return (
      url: prevUrl,
      source: _activeSources[prevIdx],
      sourceId: prevSourceId,
    );
  }

  static Future<Map<String, dynamic>?> _resolveEpisode(int index) async {
    final session = _sessionId;
    final category = _category;
    final ep = _episodes[index];
    final epUrl = tvEpisodeUrl(ep.url, category);
    final seed = !_seedUsed && _seedSource != null && index == _startIndex
        ? _seedSource
        : null;
    if (seed != null) _seedUsed = true;

    List<VideoSource>? pendingSources;
    VideoSource? pendingPick;
    if (seed == null) {
      final pending = _pendingNextSources.remove(index);
      final pick = _pendingNextPick.remove(index);
      if (pending != null && pending.isNotEmpty) {
        pendingSources = pending;
        pendingPick = pick;
      }
    }

    late final List<VideoSource> prepared;
    if (pendingSources != null) {
      prepared = _rememberEngineSources(
        index,
        pendingSources,
        session: session,
        category: category,
      );
    } else {
      List<VideoSource> sources;
      if (seed != null) {
        List<VideoSource>? cached;
        if (sl.isRegistered<PlaybackPrefetchService>()) {
          cached = await sl<PlaybackPrefetchService>().joinOrCached(
            sourceId: _sourceId,
            episodeUrl: epUrl,
            category: category,
            allowTorrent: false,
          );
        }
        sources = (cached != null && cached.isNotEmpty)
            ? <VideoSource>[
                seed,
                for (final s in cached)
                  if (s.url != seed.url) s,
              ]
            : <VideoSource>[seed];
      } else {
        final downloaded = _resolveDownloaded != null
            ? await _resolveDownloaded!(ep.url)
            : null;
        if (session != _sessionId || category != _category) return null;
        if (downloaded != null && downloaded.isNotEmpty) {
          sources = downloaded;
        } else if (index != _lastPlayingIndex &&
            _lastPlayingIndex >= 0 &&
            _sameServerNext(epUrl)) {
          final svc = sl<PlaybackPrefetchService>();
          final prev = _predecessorFor(index, category);
          sources =
              await svc.joinOrCached(
                sourceId: _sourceId,
                episodeUrl: epUrl,
                category: category,
                allowTorrent: false,
              ) ??
              await svc.prefetchNextEpisode(
                sourceId: _sourceId,
                nextEpisodeUrl: epUrl,
                currentEpisodeUrl: prev.url,
                showUrl: _showUrl,
                category: category,
                availableCategories: _availableCategories,
                activeSource: prev.source,
                activeSourceId: prev.sourceId,
                serverName: prev.source?.label,
                bingeGroup: prev.source?.bingeGroup,
                allowTorrent: false,
                allowEarlyCache: false,
                force: true,
              );
          if (sources.isEmpty) {
            sources = await _resolveSources(ep);
          }
        } else {
          sources = await _resolveSources(ep);
        }
      }
      prepared = _rememberEngineSources(
        index,
        await _prepareSources(sources),
        session: session,
        category: category,
      );
    }
    if (session != _sessionId || category != _category || prepared.isEmpty) {
      return null;
    }
    if (_sourceId == stremioSourceId) _stremioSources[index] = prepared;
    final predecessor = _predecessorFor(index, category).source;
    final src0 = seed != null
        ? prepared.first
        : pendingPick ??
              (_sameServerNext(epUrl)
                  ? sl<PlaybackPrefetchService>().pickPredictedSource(
                      sources: prepared,
                      sourceId: _sourceId,
                      episodeUrl: epUrl,
                      showUrl: _showUrl,
                      category: category,
                      availableCategories: _availableCategories,
                      activeSource: predecessor,
                      serverName: predecessor?.label,
                      bingeGroup: predecessor?.bingeGroup,
                      allowTorrent: false,
                    )
                  : null) ??
              _pickSource(prepared, ep);
    if (src0 == null) return null;
    var src = src0;
    _activeSources[index] = src;
    _lastPlayingIndex = index;
    _recordActiveEpisodeSourceId(index, epUrl);
    if (pendingPick == null) {
      final enriched = await _attachAutoDownloadedSubtitle(
        src,
        ep,
        session: session,
        category: category,
      );
      if (enriched == null) return null;
      src = enriched;
    }
    final position = index == _startIndex && _forceInitialResume
        ? _resumeOverride
        : index == _startIndex
        ? (_autoResume
              ? (_resumeOverride > 0 ? _resumeOverride : _resumePosition(ep))
              : 0)
        : _resumePosition(ep);
    if (index == _startIndex) _forceInitialResume = false;
    return {
      ...phoneSourceMap(src, seed == null ? _indexOfSource(prepared, src) : 0),
      'positionMs': position,
      'episodeLabel': _episodeLabel(ep),
    };
  }

  static Future<VideoSource?> _attachAutoDownloadedSubtitle(
    VideoSource src,
    Episode ep, {
    required int session,
    required String category,
  }) async {
    final scheme = Uri.tryParse(src.url)?.scheme;
    if ((scheme != 'http' && scheme != 'https') ||
        src.subtitles.isNotEmpty ||
        !sl<PlaybackPrefs>().autoDownloadSubtitles) {
      return src;
    }
    final prefLang = languageByPref(
      sl<PlaybackPrefs>().preferredSubtitleLanguage,
    );
    if (prefLang == null) return src;
    final epNum = ep.number?.toInt();
    final dl = await autoDownloadedPhoneSubtitle(
      existing: src.subtitles,
      autoDownload: true,
      hasIdentifiers:
          (_imdbId?.isNotEmpty ?? false) ||
          _tmdbId != null ||
          _showTitle.isNotEmpty,
      iso2: prefLang.iso2,
      label: prefLang.name,
      fetch: () => SubtitleDownloadService().find(
        imdbId: _imdbId,
        tmdbId: _tmdbId,
        isTv: _tmdbIsTv,
        season: _tmdbIsTv ? 1 : null,
        episode: _tmdbIsTv ? epNum : null,
        title: _showTitle.isNotEmpty ? _showTitle : null,
        iso2: prefLang.iso2,
        iso1: prefLang.iso1,
      ),
    );
    if (session != _sessionId || category != _category) return null;
    return dl != null ? src.withSubtitles([dl]) : src;
  }

  static Future<Map<String, dynamic>?> _resolveNextEpisodePayload(
    int index,
  ) async {
    final session = _sessionId;
    final category = _category;
    final ep = _episodes[index];
    final prev = _predecessorFor(index, category);
    List<VideoSource> raw = const [];
    final downloaded = await _resolveDownloaded?.call(ep.url);
    if (session != _sessionId || category != _category) return null;
    if (downloaded != null && downloaded.isNotEmpty) {
      raw = downloaded;
    } else if (_sameServerNext(tvEpisodeUrl(ep.url, category))) {
      final svc = sl<PlaybackPrefetchService>();
      final nextUrl = tvEpisodeUrl(ep.url, category);
      raw =
          await svc.joinOrCached(
            sourceId: _sourceId,
            episodeUrl: nextUrl,
            category: category,
            allowTorrent: false,
          ) ??
          await svc.prefetchNextEpisode(
            sourceId: _sourceId,
            nextEpisodeUrl: nextUrl,
            currentEpisodeUrl: prev.url,
            showUrl: _showUrl,
            category: category,
            availableCategories: _availableCategories,
            activeSource: prev.source,
            activeSourceId: prev.sourceId,
            serverName: prev.source?.label,
            bingeGroup: prev.source?.bingeGroup,
            allowTorrent: false,
            allowEarlyCache: false,
            force: true,
          );
    } else {
      raw = await _resolveSources(ep);
    }
    if (session != _sessionId || category != _category || raw.isEmpty) {
      return null;
    }
    final prepared = _blockedFiltered(index, await _prepareSources(raw));
    if (session != _sessionId || category != _category || prepared.isEmpty) {
      return null;
    }
    final predecessor = prev.source;
    final picked =
        (_sameServerNext(tvEpisodeUrl(ep.url, category))
            ? sl<PlaybackPrefetchService>().pickPredictedSource(
                sources: prepared,
                sourceId: _sourceId,
                episodeUrl: tvEpisodeUrl(ep.url, category),
                showUrl: _showUrl,
                category: category,
                availableCategories: _availableCategories,
                activeSource: predecessor,
                serverName: predecessor?.label,
                bingeGroup: predecessor?.bingeGroup,
                allowTorrent: false,
              )
            : null) ??
        _pickSource(prepared, ep);
    if (picked == null) return null;
    if (isNativeBlockedTorrent(picked)) {
      return <String, dynamic>{
        'torrent': true,
        'sourceLabel': phoneMirrorLabel(picked, 0),
      };
    }
    final enriched = await _attachAutoDownloadedSubtitle(
      picked,
      ep,
      session: session,
      category: category,
    );
    if (enriched == null || session != _sessionId || category != _category) {
      return null;
    }
    _pendingNextSources[index] = prepared;
    _pendingNextPick[index] = enriched;
    final idxInList = _indexOfSource(prepared, enriched);
    return {
      ...phoneSourceMap(enriched, idxInList),
      'positionMs': _resumePosition(ep),
      'episodeLabel': _episodeLabel(ep),
      'sourceLabel': phoneMirrorLabel(enriched, idxInList),
    };
  }

  static void _commitNextEpisode(int index, String? url) {
    final prepared = _pendingNextSources.remove(index);
    final picked = _pendingNextPick.remove(index);
    if (prepared != null && prepared.isNotEmpty) {
      _engineSources[index] = prepared;
      if (_sourceId == stremioSourceId) _stremioSources[index] = prepared;
    }
    final active =
        picked ??
        prepared?.firstWhere(
          (s) => s.url == url,
          orElse: () => prepared.first,
        );
    if (active != null) {
      _activeSources[index] = active;
      _lastPlayingIndex = index;
      _recordActiveEpisodeSourceId(index, tvEpisodeUrl(_episodes[index].url, _category));
      if (_sourceId == stremioSourceId &&
          !_peek &&
          !IncognitoMode.on &&
          sl.isRegistered<TitlePrefsStore>()) {
        final store = sl<TitlePrefsStore>();
        unawaited(store.rememberStremioLink(_episodes[index].url, active));
        final show = _showUrl;
        if (show != null && show.isNotEmpty) {
          unawaited(store.rememberStremioBingeGroup(show, active.bingeGroup));
        }
      }
    }
  }

  static VideoSource? _pickSource(List<VideoSource> sources, Episode episode) {
    if (_sourceId == stremioSourceId && sl.isRegistered<TitlePrefsStore>()) {
      final saved = sl<TitlePrefsStore>().preferredStremioLink(
        episode.url,
        sources,
        showUrl: _showUrl,
      );
      if (saved != null) return saved;
    }
    if (sl.isRegistered<PlaybackPrefs>() &&
        sl<PlaybackPrefs>().autoSelectFirstPrefetchedLink) {
      final first = PlaybackPrefetchService.pickFirstPlayableSource(
        sources,
        allowTorrent: false,
      );
      if (first != null) return first;
    }
    return pickDefault(
      sources,
      prefer: _category == 'dub' ? AudioKind.dub : AudioKind.sub,
      preferQuality: _preferredQuality(),
    );
  }

  static String _preferredQuality() {
    final url = _showUrl;
    return (url != null && url.isNotEmpty && sl.isRegistered<TitlePrefsStore>()
            ? sl<TitlePrefsStore>().quality(_sourceId, url)
            : null) ??
        sl<PlaybackPrefs>().defaultQuality;
  }

  static String _resolvedSubtitlePreference() {
    final show = _showUrl;
    if (show != null && show.isNotEmpty && sl.isRegistered<TitlePrefsStore>()) {
      final remembered = sl<TitlePrefsStore>().subtitleChoice(_sourceId, show);
      if (remembered != null) return remembered;
    }
    return sl<PlaybackPrefs>().subtitlePreference;
  }

  static final _prefetchedEpisodes = <(int, String)>{};

  static void _preheatNearEnd(Map<String, dynamic>? args) {
    if (_peek || _closed?.isCompleted != false || args == null) return;
    if (sl.isRegistered<PlaybackPrefs>() &&
        !sl<PlaybackPrefs>().prefetchNextEpisode) {
      return;
    }
    final index = (args['index'] as num?)?.toInt() ?? -1;
    final position = (args['positionMs'] as num?)?.toInt() ?? 0;
    final duration = (args['durationMs'] as num?)?.toInt() ?? 0;
    final bufferedAhead = (args['bufferedAheadMs'] as num?)?.toInt() ?? -1;
    final isPlaying = args['playing'] as bool? ?? true;
    final isBuffering = args['isBuffering'] as bool? ?? false;
    final inOutro = args['inOutro'] as bool? ?? false;
    if (index < 0 || index + 1 >= _episodes.length) return;
    final svc = sl.isRegistered<PlaybackPrefetchService>()
        ? sl<PlaybackPrefetchService>()
        : null;
    final ready = svc != null
        ? svc.shouldPreheatNextEpisode(
            positionMs: position,
            durationMs: duration,
            bufferedAheadMs: bufferedAhead,
            isPlaying: isPlaying,
            isBuffering: isBuffering,
            inOutro: inOutro,
          )
        : (isPlaying && !isBuffering && duration > 0 && position >= duration * 0.85);
    if (!ready) return;
    if (!_prefetchedEpisodes.add((index, _category))) return;
    if (svc != null) {
      final currentUrl = tvEpisodeUrl(_episodes[index].url, _category);
      _recordActiveEpisodeSourceId(index, currentUrl);
      final activeSrc = _activeSources[index];
      unawaited(
        svc
            .prefetchNextEpisode(
              sourceId: _sourceId,
              nextEpisodeUrl: tvEpisodeUrl(_episodes[index + 1].url, _category),
              currentEpisodeUrl: currentUrl,
              showUrl: _showUrl,
              category: _category,
              availableCategories: _availableCategories,
              activeSource: activeSrc,
              activeSourceId: _activeSourceIds[index],
              serverName: activeSrc?.label,
              bingeGroup: activeSrc?.bingeGroup,
              allowTorrent: false,
              allowEarlyCache: true,
            )
            .catchError((_) => const <VideoSource>[]),
      );
      return;
    }
    unawaited(
      _resolveSources(
        _episodes[index + 1],
      ).catchError((_) => const <VideoSource>[]),
    );
  }

  static int _indexOfSource(List<VideoSource> sources, VideoSource target) {
    final index = sources.indexWhere((source) => source.url == target.url);
    return index < 0 ? 0 : index;
  }

  static Future<void> _pollLateMirrors(
    (int, int, String, Episode) scope,
  ) async {
    final (session, index, category, episode) = scope;
    final poll = _pollSources;
    if (poll == null) return;
    final url = tvEpisodeUrl(episode.url, category);
    if (!_canPollZmodeUrl(url, category)) return;
    bool current() =>
        _mirrorPollScope == scope &&
        _sessionId == session &&
        _closed?.isCompleted == false &&
        _category == category &&
        index < _episodes.length &&
        identical(_episodes[index], episode);
    const delays = [
      900,
      1000,
      2000,
      3000,
      5000,
      8000,
      10000,
      10000,
      10000,
      10000,
    ];
    try {
      for (final delay in delays) {
        await Future<void>.delayed(Duration(milliseconds: delay));
        if (!current()) return;
        final snapshot = await poll(url);
        if (!current()) return;
        final seen = (_engineSources[index] ?? const <VideoSource>[])
            .map((source) => source.url)
            .toSet();
        final extra = snapshot.sources
            .where((source) => seen.add(source.url))
            .toList();
        if (extra.isNotEmpty) {
          final additions = await _prepareSources(extra);
          if (!current()) return;
          _appendMirrorSources(index, additions);
        }
        if (snapshot.done) return;
      }
    } catch (_) {
      // The first batch remains available if the background resolve fails.
    }
  }

  static List<VideoSource> _appendMirrorSources(
    int index,
    List<VideoSource> additions,
  ) {
    final current = _engineSources[index] ?? const <VideoSource>[];
    final seen = current.map((source) => source.url).toSet();
    return _engineSources[index] = [
      ...current,
      ...additions.where((source) => seen.add(source.url)),
    ];
  }

  static Future<List<VideoSource>> _resolveSources(
    Episode ep, {
    bool preferPolled = false,
  }) async {
    final url = tvEpisodeUrl(ep.url, _category);
    final resolveDownloaded = _resolveDownloaded;
    if (resolveDownloaded != null) {
      final session = _sessionId;
      final category = _category;
      final downloaded = await resolveDownloaded(ep.url);
      if (session != _sessionId || category != _category) return const [];
      if (downloaded != null && downloaded.isNotEmpty) return downloaded;
    }
    if (preferPolled && _pollSources != null && _canPollZmodeUrl(url, _category)) {
      try {
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        var latest = const <VideoSource>[];
        while (true) {
          final polled = await _pollSources!(url);
          latest = polled.sources;
          if (polled.done || DateTime.now().isAfter(deadline)) {
            if (latest.isNotEmpty) return latest;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
      } catch (e) {
        debugPrint('[PhoneNativePlayer] poll failed · $e');
      }
    }
    try {
      if (sl.isRegistered<PlaybackPrefetchService>()) {
        return await sl<PlaybackPrefetchService>().resolveOrJoin(
          sourceId: _sourceId,
          episodeUrl: url,
          category: _category,
          allowTorrent: false,
          freshResolve: () => _resolve!(url),
        );
      }
      return await _resolve!(url);
    } catch (e) {
      debugPrint('[PhoneNativePlayer] resolve failed · $e');
      return const [];
    }
  }

  static Future<List<VideoSource>> _prepareSources(
    List<VideoSource> sources,
  ) async {
    final prepared = <VideoSource>[];
    for (final source in sources) {
      if ((source.subtitleSkewSeconds ?? 0).abs() < 0.05) {
        prepared.add(source);
      } else {
        prepared.add(await materializeSkewedSubtitles(source));
      }
    }
    return prepared;
  }

  static Future<String?> _stageSubtitleFont(String family) async {
    if (family.isEmpty) return null;
    if (!await SubtitleFontService.instance.ensure(family)) return null;
    return stageSubtitleFont(family);
  }

  static int _resumePosition(Episode ep) {
    if (!_autoResume) return 0;
    return _resume?.get(_sourceId, _showId, ep.id)?.position.inMilliseconds ??
        0;
  }

  static Future<void> _saveProgress(
    Map<String, dynamic>? args, {
    required bool flush,
  }) async {
    if (args == null || _peek) return;
    final index = (args['index'] ?? args['episodeIndex']) as num?;
    final position = args['positionMs'] as num?;
    final duration = args['durationMs'] as num?;
    if (index == null || position == null) return;
    final i = index.toInt();
    if (i < 0 || i >= _episodes.length) return;
    final positionMs = position.toInt().clamp(0, 1 << 62);
    final durationMs = duration?.toInt().clamp(0, 1 << 62) ?? 0;
    if (durationMs <= 0 && positionMs <= 0) return;
    final ep = _episodes[i];
    await _resume?.save(
      _sourceId,
      _showId,
      ep.id,
      Duration(milliseconds: positionMs),
      Duration(milliseconds: durationMs),
    );
    if (phoneShouldScrobbleOnProgress(
      playerOpen: _closed?.isCompleted == false,
      peek: _peek,
      alreadyScrobbled: _scrobbledEpisodes.contains(i),
      positionMs: positionMs,
      durationMs: durationMs,
      ended: args['ended'] == true,
    )) {
      _scrobbledEpisodes.add(i);
      unawaited(
        phoneScrobbleOnLaunch(
          episode: ep,
          episodes: _episodes,
          malId: _malId,
          scrobbleTitle: _scrobbleTitle,
          tmdbId: _tmdbId,
          tmdbIsTv: _tmdbIsTv,
          imdbId: _imdbId,
          // Simkl follows the live session already; a second write would
          // count the episode twice.
          simklLive: _simklPlayback != null && durationMs > 0,
        ),
      );
    }
    final history = _history;
    if (history != null && _showTitle.isNotEmpty) {
      unawaited(
        history.save(
          HistoryEntry(
            sourceId: _sourceId,
            showId: _showId,
            showTitle: _showTitle,
            cover: _cover,
            coverHeaders: _coverHeaders,
            thumbnail: ep.thumbnail,
            showUrl: _showUrl ?? '',
            category: _category,
            episodeId: ep.id,
            episodeNumber: ep.number,
            episodeUrl: ep.url,
            position: Duration(milliseconds: positionMs),
            duration: Duration(milliseconds: durationMs),
            updatedAt: DateTime.now().millisecondsSinceEpoch,
            malId: _malId,
          ),
          flush: flush,
        ),
      );
    }
  }

  static String _episodeLabel(Episode ep) {
    if (_isMovie) {
      if (_episodes.length == 1 && _showTitle.trim().isNotEmpty) {
        return _showTitle.trim();
      }
      final t = ep.title.trim();
      return t.isNotEmpty ? t : _showTitle;
    }
    final n = ep.number;
    final base = n == null ? '' : 'Episode ${n % 1 == 0 ? n.toInt() : n}';
    // Episode.title is non-nullable (episode.dart:31) but can be empty.
    final t = ep.title.trim();
    final lower = t.toLowerCase();
    if (t.isEmpty ||
        lower == base.toLowerCase() ||
        lower == _showTitle.trim().toLowerCase()) {
      return base;
    }
    return base.isEmpty ? t : '$base · $t';
  }
}
