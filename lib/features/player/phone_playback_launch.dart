import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:floating/floating.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'playback_loading_title.dart' show playbackArtworkHeaders;

import '../../core/di/injector.dart';
import '../../core/profiles/viewer_profile.dart';
import '../auth/auth_cubit.dart';
import '../comments/comments_api.dart';
import '../comments/comments_cubit.dart';
import '../comments/moderation.dart';
import '../comments/phone_comments_bridge.dart';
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
import '../../core/share/local_video_link.dart';
import '../../core/share/share_link.dart';
import '../../core/models/provider_info.dart';
import '../../core/models/episode.dart';
import '../../core/models/episode_title.dart'
    show episodeCardName, episodeNumberInt;
import '../../core/models/video_source.dart';
import '../../core/playback/mpv_renderer.dart';
import '../../core/playback/filler_service.dart';
import '../../core/playback/playback_prefs.dart';
import 'player_controller.dart' show PlayerCubit;
import '../../core/torrent/torrent_prefs.dart';
import '../../core/torrent/torrent_service.dart';
import 'anime_enhance.dart';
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
import '../../core/playback/watch_history.dart';
import '../../core/playback/tv_playback_helpers.dart' show shouldScrobble;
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
        showPlayerSubtitleLanguagePicker,
        showTranslateLanguageSheet;
import 'subtitle_style.dart';
import 'watch_page_info.dart';
import 'in_app_mini_player.dart';
import '../../core/theme/theme_controller.dart';
import '../../l10n/l10n.dart';
import '../../core/ui/performance_prefs.dart';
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
        'cardNumber': isMovie ? null : ep.number,
        'cardName': episodeCardName(ep),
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
  // Lets the mpv screen know to stream this through the torrent engine even when the
  // link is a plain web URL.
  if (source.container == SourceContainer.torrent) {
    return 'application/x-bittorrent';
  }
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

/// The saved quality as the phone player takes it: a height, 0 for auto (or
/// anything unreadable), -1 for highest.
int phoneQualityHeight(String quality) =>
    quality == 'highest' ? -1 : resolutionPx(quality) ?? 0;

/// For each episode, the index Next opens when filler is skipped. Null when
/// skipping is off: Next is then simply the following episode.
List<int>? phoneNextEpisodes(
  List<Episode> episodes,
  Set<int> fillerEps, {
  required bool skipFiller,
}) => !skipFiller
    ? null
    : [
        for (var i = 0; i < episodes.length; i++)
          nextAutoplayIndex(
                currentIndex: i,
                episodes: episodes,
                fillerEps: fillerEps,
                autoSkipFiller: true,
              ) ??
              i + 1,
      ];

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

/// What the native early start needs for [pick], or null when it can't help:
/// nothing picked, not a plain web link, torrent, or protected content.
@visibleForTesting
Map<String, dynamic>? nextEpisodePrecacheRequest(VideoSource? pick) {
  if (pick == null || pick.isDrm || pick.container == SourceContainer.torrent) {
    return null;
  }
  final scheme = Uri.tryParse(pick.url)?.scheme;
  if (scheme != 'http' && scheme != 'https') return null;
  return <String, dynamic>{
    'url': pick.url,
    'headers': pick.headers ?? const <String, String>{},
    'mimeType': ?phoneMimeFor(pick),
  };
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
  bool gestureControls = true,
  bool swipeSeek = true,
  String closeConfirmation = 'direct',
  Map<String, String>? closeStrings,
  bool showQuality = false,
  String autoTranslateTo = '',
  List<int>? nextEpisodes,
  required Map<String, dynamic> bufferParams,
  required double subtitleScale,
  required int subtitleFgColor,
  required int subtitleBgColor,
  String subtitleOutlineType = 'soft',
  double subtitleOutlineWidth = 2.0,
  required int subtitleEdgeColor,
  required String subtitlePreference,
  int preferredQuality = 0,
  String audioPreference = '',
  int subtitlePosition = 95,
  required bool autoResume,
  required bool keepScreenOn,
  required bool autoplayNext,
  bool showNextEpisodePopup = true,
  int nextEpisodeCountdownSeconds = PlaybackPrefs.nextEpisodeCountdownDefault,
  required int seekSeconds,
  bool isMovie = false,
  bool stremioSubtitles = false,
  bool autoPlayerFallback = false,
  bool serverFailToast = false,
  bool ambientPlayer = true,
  bool ambientLandscape = false,
  String defaultAspect = 'fit',
  String seekbarStyle = PlaybackPrefs.seekbarStyleNormal,
  String playerUiStyle = PlaybackPrefs.playerUiClassic,
  String playerGlassBlur = PlaybackPrefs.playerGlassAuto,
  String playerSheetSide = PlaybackPrefs.playerSheetBottom,
  bool glassTitleLogo = false,
  List<String>? glassEpisodeLabels,
  Map<String, String>? glassStrings,
  bool megaSkip = true,
  int megaSkipSeconds = 85,
  String? subtitleFontPath,
  String? cover,
  Map<String, String>? coverHeaders,
  String? loadingArtwork,
  String? loadingLogo,
  String playerOrientation = 'landscape',
  bool portraitVideoEdgeToEdge = false,
  bool playerRespectNotch = false,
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
  final uiStyle = PlaybackPrefs.normalizePlayerUiStyle(playerUiStyle);
  return <String, dynamic>{
    'playerUiStyle': uiStyle,
    'playerGlassBlur': PlaybackPrefs.normalizePlayerGlassBlur(playerGlassBlur),
    'playerSheetSide': PlaybackPrefs.normalizePlayerSheetSide(playerSheetSide),
    if (uiStyle == PlaybackPrefs.playerUiGlassDock) ...{
      'glassTitleLogo': glassTitleLogo,
      'glassLogoHeaders': ?(glassTitleLogo
          ? playbackArtworkHeaders(loadingLogo, cover, coverHeaders)
          : null),
      'glassEpisodeLabels': ?glassEpisodeLabels,
      'glassStrings': ?glassStrings,
    },
    if (stremioSubtitles) 'stremioSubtitles': true,
    if (autoPlayerFallback) 'autoPlayerFallback': true,
    if (serverFailToast) 'serverFailToast': true,
    'ambientPlayer': ambientPlayer,
    'ambientLandscape': ambientLandscape,
    'defaultAspect': defaultAspect,
    'seekbarStyle': PlaybackPrefs.normalizeSeekbarStyle(seekbarStyle),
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
    'gestureControls': gestureControls,
    'swipeSeek': swipeSeek,
    'closeConfirmation': closeConfirmation,
    'closeStrings': ?closeStrings,
    'showQuality': showQuality,
    'autoTranslateTo': autoTranslateTo,
    'nextEpisodes': ?nextEpisodes,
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
    'preferredQuality': preferredQuality,
    'audioPreference': audioPreference,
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
    'playerRespectNotch': playerRespectNotch,
    'controlLayout': ?controlLayout,
    'watchData': ?watchData,
    'showDescription': ?showDescription,
    'availableCategories': availableCategories ?? const <String>[],
    'category': category,
    'episodeThumbs': ?episodeThumbs,
    'episodeNumbers': ?episodeNumbers,
    'episodeCleanTitles': ?episodeCleanTitles,
    'nextUpColors': ?nextUpColors,
    'nextUpStrings': ?nextUpStrings,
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
  bool mpvEngine = false,
  ({Widget content, VoidCallback restore})? Function()? onDocked,
  void Function(bool reveal)? onMinimizing,
  Map<String, Object> Function()? cardHandoff,
}) async {
  return PhoneNativePlayer.play(
    mpvEngine: mpvEngine,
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
    cardHandoff: cardHandoff,
    glassL10n: nextUpL10nFor(context),
    nextUpPalette: nextUpPaletteFor(context),
    nextUpStrings: nextUpStringsMap(nextUpL10nFor(context)),
  );
}

/// Drives [PhonePlayerActivity] over `zangetsu/phone_player`.
///
/// Resolution and persistence stay in Dart; the Activity is only a player.
/// Only one player is on screen at a time, so plain statics hold the session.
class PhoneNativePlayer {
  static String _glassEpisodeLabel(
    AppLocalizations l10n,
    Episode episode,
    int index,
  ) {
    final season = episode.season;
    final number =
        seasonEpisodeOf(_episodes, episode) ?? episodeNumberInt(episode);
    final ordinal = number == null
        ? ''
        : season == null
        ? l10n.playerGlassEpisode('$number')
        : l10n.continueSeasonEpisode(season, '$number');
    final title = cleanNextEpisodeTitleText(
      episode: episode,
      index: index,
      showTitle: _showTitle,
    );
    return [ordinal, title].where((piece) => piece.isNotEmpty).join(' • ');
  }

  static const _ch = MethodChannel('zangetsu/phone_player');
  // Which engine the native screen uses: libmpv (the "mpv" choice) or ExoPlayer.
  static bool _mpvEngine = false;

  static bool get _isAnime => AnimeEnhance.isAnime(
    malId: _malId,
    scrobbleTitle: _scrobbleTitle,
    sourceId: _sourceId,
  );

  /// The same mpv setup the Flutter mpv player applies: renderer, decoder, Anime4K shaders.
  static Future<Map<String, String>> _mpvOptions(PlaybackPrefs prefs) async {
    final fontsDir = await PlayerCubit.subtitleFontsDir();
    final vo = await mpvRenderer();
    return {
      'vo': vo,
      'hwdec': prefs.hwdecValue,
      // Same buffering the Flutter mpv player uses (Settings → Buffer and cache).
      'cache': 'yes',
      'cache-secs': '${prefs.bufferSecs}',
      'demuxer-readahead-secs': '${prefs.bufferSecs}',
      'demuxer-max-bytes': prefs.bufferMaxBytes,
      'demuxer-max-back-bytes': prefs.bufferMaxBackBytes,
      // Scraped HLS often has fake segment extensions; keep the whitelist the plugin sets.
      'demuxer-lavf-o':
          'protocol_whitelist=[file,crypto,data,http,https,tcp,tls],'
          'extension_picky=0,allowed_extensions=ALL,http_persistent=0,'
          'analyzeduration=2000000',
      // Fonts libass can use (bundled, downloaded, user-added) and the saved subtitle style.
      if (fontsDir != null) 'sub-fonts-dir': fontsDir,
      if (fontsDir != null) 'sub-font-provider': 'auto',
      ...PlayerCubit.mpvSubtitleStyle(prefs),
      // Not an mpv option: the native screen reads it (libass draws the subtitles).
      'styledSubtitles': prefs.styledSubtitles ? 'yes' : 'no',
      'glsl-shaders': await AnimeEnhance.mpvValue(prefs, anime: _isAnime),
      'deband': 'no',
      ...mpvScalerOptions(enhancementEnabled: false, highQuality: false),
      ...mpvSmoothMotionOptions(
        on: prefs.smoothMotion,
        refreshRate: currentRefreshRate(),
        vo: vo,
      ),
      'volume-max': '200',
      'cache-pause': 'yes',
      'cache-pause-wait': '2',
    };
  }

  static Future<bool> supportsGlassBlur() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _ch.invokeMethod<bool>('glassBlurSupported') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static ({Widget content, VoidCallback restore})? Function()? _onDocked;

  /// The player started (true) or gave up (false) shrinking into the mini
  /// player, so the page behind it can be shown during the move.
  static void Function(bool reveal)? _onMinimizing;
  static VoidCallback? _restoreDockRoute;
  static int? _dockedSession;
  static Completer<void>? _dockFrame;
  static final _dockPlaying = StreamController<bool>.broadcast();

  static String? _nativeTorrentId;
  static StreamSubscription<TorrentProgress>? _nativeTorrentSub;

  static Future<Map<String, String>> _startNativeTorrent(
    String url,
    int? fileIndex,
    int session,
  ) async {
    await _stopNativeTorrent();
    void say(String text) => _ch.invokeMethod<bool>('torrentStatus', {
      'sessionId': session,
      'text': text,
    });
    // Looked up per message, so a language change mid-stream still shows.
    final l10n = rootNavigatorKey.currentContext?.l10n;
    say(l10n?.playerTorrentFindingPeers ?? 'Finding peers…');
    final sub = sl<TorrentService>().events().listen((p) {
      final t = rootNavigatorKey.currentContext?.l10n ?? l10n;
      if (t == null) return;
      say(switch (p.state) {
        TorrentState.finding => t.playerTorrentFindingPeers,
        TorrentState.buffering =>
          t.playerTorrentBuffering(
                (p.bufferPct * 100).clamp(0, 100).toStringAsFixed(0),
              ) +
              (p.peers > 0 ? ' · ${t.peerCount(p.peers)}' : ''),
        TorrentState.ready => t.playerTorrentStarting,
        TorrentState.error => t.playerTorrentFindingPeers,
      });
    });
    _nativeTorrentSub = sub;
    try {
      final t = await sl<TorrentService>().startStream(
        url,
        allowMobileData: sl<TorrentPrefs>().allowMobileData,
        fileIndex: fileIndex,
      );
      await sub.cancel();
      // The player was closed (or another torrent took over) while peers were still being
      // found: stop this one now, or it keeps downloading in the background.
      if (!identical(_nativeTorrentSub, sub)) {
        unawaited(sl<TorrentService>().stop(t.id));
        throw PlatformException(code: 'torrent_cancelled');
      }
      _nativeTorrentSub = null;
      _nativeTorrentId = t.id;
      return {'url': t.localUrl};
    } catch (e) {
      await sub.cancel();
      if (identical(_nativeTorrentSub, sub)) _nativeTorrentSub = null;
      throw PlatformException(
        code: 'torrent_failed',
        message: (e is PlatformException && e.code == 'wifi_only')
            ? (rootNavigatorKey.currentContext?.l10n.playerTorrentWifiOnly ??
                  'Torrents are set to Wi-Fi only.')
            : (rootNavigatorKey.currentContext?.l10n.playerTorrentFailed ??
                  "Couldn't stream this torrent."),
      );
    }
  }

  static Future<void> _stopNativeTorrent() async {
    final id = _nativeTorrentId;
    final sub = _nativeTorrentSub;
    _nativeTorrentId = null;
    _nativeTorrentSub = null;
    try {
      await Future.wait<void>([
        if (id != null) sl<TorrentService>().stop(id),
        if (sub != null) sub.cancel(),
      ]);
    } catch (_) {}
  }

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
    bool mpvEngine = false,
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
    Map<String, Object> Function()? cardHandoff,
    AppLocalizations? glassL10n,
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
    _mpvEngine = mpvEngine;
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
      serverFailToast: prefs.serverFailToast,
      ambientPlayer: prefs.ambientPlayer,
      ambientLandscape: prefs.ambientLandscape,
      defaultAspect: prefs.defaultAspect,
      seekbarStyle: prefs.seekbarStyle,
      playerUiStyle: prefs.playerUiStyle,
      playerGlassBlur: prefs.playerGlassBlur,
      playerSheetSide: prefs.playerSheetSide,
      glassTitleLogo:
          prefs.playerUiStyle == PlaybackPrefs.playerUiGlassDock &&
          ThemeController.titleLogo,
      glassEpisodeLabels:
          prefs.playerUiStyle == PlaybackPrefs.playerUiGlassDock &&
              !_isMovie &&
              glassL10n != null
          ? [
              for (var i = 0; i < _episodes.length; i++)
                _glassEpisodeLabel(glassL10n, _episodes[i], i),
            ]
          : null,
      glassStrings: glassL10n == null
          ? null
          : {
              'endsAt': glassL10n.playerGlassEndsAt('%1\$s'),
              'rewind': glassL10n.rewind10Seconds,
              'forward': glassL10n.forward10Seconds,
            },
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
      defaultSpeed:
          _titlePref((t, show) => t.speed(_sourceId, show)) ??
          prefs.defaultSpeed,
      holdSpeed: prefs.holdSpeed,
      gestureControls: prefs.gestureControls,
      swipeSeek: prefs.swipeSeek,
      closeConfirmation: prefs.closeConfirmation,
      closeStrings: glassL10n == null
          ? null
          : {
              'title': glassL10n.closeVideo,
              'message': glassL10n.areYouSureYouWantToCloseTheVideo,
              'close': glassL10n.close,
              'cancel': glassL10n.cancel,
              'again': glassL10n.pressBackAgainToExit,
            },
      showQuality: prefs.alwaysShowQuality,
      autoTranslateTo: prefs.autoTranslateSubtitles
          ? prefs.translateSubtitleTo
          : '',
      nextEpisodes: _nextEpisodes(),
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
      preferredQuality: phoneQualityHeight(_preferredQuality()),
      audioPreference:
          _titlePref((t, show) => t.audioTrack(_sourceId, show)) ?? '',
      subtitlePosition: prefs.subtitlePosition,
      autoResume: prefs.autoResume,
      keepScreenOn: prefs.keepScreenOn,
      autoplayNext: prefs.autoplayNext,
      showNextEpisodePopup: prefs.showNextEpisodePopup,
      nextEpisodeCountdownSeconds: prefs.nextEpisodeCountdownSeconds,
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
      playerRespectNotch: prefs.playerRespectNotch,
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
        'still': PerformancePrefs.enabled,
        ...?cardHandoff?.call(),
        'coverHeaders': _coverHeaders ?? const <String, String>{},
        'comments': !LocalVideoLink.isLocal(_sourceId),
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
      // Only for the Up Next card, and the show cover is not repeated per
      // episode (the player falls back to it), so a long series stays small.
      episodeThumbs: !prefs.showNextEpisodePopup
          ? null
          : [
              for (final e in _episodes)
                (e.thumbnail?.trim().isNotEmpty ?? false)
                    ? e.thumbnail!.trim()
                    : '',
            ],
      episodeNumbers: !prefs.showNextEpisodePopup
          ? null
          : [
              for (var i = 0; i < _episodes.length; i++)
                episodeNumberInt(_episodes[i]) ?? (i + 1),
            ],
      episodeCleanTitles: !prefs.showNextEpisodePopup
          ? null
          : [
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
    args['engine'] = _mpvEngine ? 'mpv' : 'exo';
    if (_mpvEngine) args['mpvOptions'] = await _mpvOptions(prefs);
    // The player's Anime4K menu, and the shaders ExoPlayer runs.
    args['animeOptions'] = {
      'upscale': prefs.animeUpscale,
      'sharpen': prefs.animeSharpen,
      'mode': prefs.animeSharpenMode,
      'anime': _isAnime,
      'shaders': await AnimeEnhance.mpvValue(prefs, anime: _isAnime),
    };
    final launched = await _ch.invokeMethod<bool>('launch', args) ?? false;
    if (!launched) {
      _closed = null;
      return false;
    }
    // Entries without a snapshot (anything but Details) enrich once, lazily:
    // the show page is already up, and a changed show or a local file skips.
    unawaited(_pushShowDescription(_sessionId));
    unawaited(_pushFiller(_sessionId));
    await _closed!.future;
    return true;
  }

  static List<int>? _nextEpisodes() {
    final id = _malId;
    return phoneNextEpisodes(
      _episodes,
      (id == null ? null : FillerService.instance.peekCache(id)) ?? const {},
      skipFiller: !_isMovie && sl<PlaybackPrefs>().autoSkipFiller,
    );
  }

  /// The filler list may still be loading at launch: send it once it is in.
  static Future<void> _pushFiller(int session) async {
    final id = _malId;
    if (id == null ||
        _isMovie ||
        !sl<PlaybackPrefs>().autoSkipFiller ||
        FillerService.instance.peekCache(id) != null) {
      return;
    }
    try {
      final fillers = await FillerService.instance.fillerEpisodes(id);
      if (fillers.isEmpty || session != _sessionId) return;
      await _ch.invokeMethod('setNextEpisodes', {
        'sessionId': session,
        'nextEpisodes': phoneNextEpisodes(_episodes, fillers, skipFiller: true),
      });
    } catch (_) {
      // Without the list, Next opens the following episode as usual.
    }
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
      final picked = await showPlayerSubtitleLanguagePicker(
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
  static Future<void> _searchSubtitlesOnline(
    int sessionId, {
    int? index,
  }) async {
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
      final ep = (index != null && index >= 0 && index < _episodes.length)
          ? _episodes[index]
          : null;
      await showOnlineSubtitleSheet(
        navigator.context,
        initialQuery: title,
        imdbId: _imdbId,
        tmdbId: _tmdbId,
        isTv: _tmdbIsTv && ep != null,
        season: _tmdbIsTv && ep != null ? (seasonOf(ep) ?? 1) : null,
        episode: _tmdbIsTv ? ep?.number?.toInt() : null,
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
  static Future<void> _translateSubtitle(
    int sessionId,
    String url,
    int? index,
  ) async {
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
    unawaited(_runTranslation(sessionId, url, iso, index: index));
  }

  /// The text of a subtitle the native player is showing: a cached file, or a
  /// web address.
  static Future<String> readSubtitleText(String url) async {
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
      final shifted = shiftSubtitle(await readSubtitleText(url), deltaMs);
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
    String iso, {
    int? index,
    bool automatic = false,
  }) async {
    final String content;
    try {
      content = await readSubtitleText(url);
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
          if (automatic) return; // nobody asked, so no running commentary
          if (tenth != lastTenth && tenth > 0 && tenth < 10) {
            lastTenth = tenth;
            unawaited(_toastNative(sessionId, 'Translating… ${tenth * 10}%'));
          }
        },
      );
      if (sessionId != _sessionId) return;
      final dir = await getTemporaryDirectory();
      final out = File(
        '${dir.path}/translated_${iso}_${sessionId}_${index ?? 0}.srt',
      );
      await out.writeAsString(srt, flush: true);
      final added = await _ch.invokeMethod<bool>('addLocalSubtitle', {
        'sessionId': sessionId,
        'index': ?index,
        'automatic': automatic,
        'path': out.path,
        'label': 'Translated (${languageByPref(iso)?.name ?? iso})',
        'language': iso,
      });
      if (added == false) return; // the episode changed meanwhile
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
        await _translateSubtitle(
          _sessionId,
          subtitleUrl,
          (translateArgs?['index'] as num?)?.toInt(),
        );
        return null;
      case 'autoTranslateSubtitle':
        final autoArgs = _callArgs(call);
        final autoUrl = autoArgs?['url'] as String?;
        final to = autoArgs?['to'] as String?;
        if (_closed?.isCompleted != false ||
            autoArgs?['sessionId'] != _sessionId ||
            autoUrl == null ||
            to == null) {
          return null;
        }
        unawaited(
          _runTranslation(
            _sessionId,
            autoUrl,
            to,
            index: (autoArgs?['index'] as num?)?.toInt(),
            automatic: true,
          ),
        );
        return null;
      case 'openOnlineSubtitles':
        final onlineArgs = _callArgs(call);
        if (_closed?.isCompleted != false ||
            onlineArgs?['sessionId'] != _sessionId) {
          return null;
        }
        await _searchSubtitlesOnline(
          _sessionId,
          index: (onlineArgs?['index'] as num?)?.toInt(),
        );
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
      case 'setAnimeEnhance':
        final args = _callArgs(call);
        if (_closed?.isCompleted != false || args?['sessionId'] != _sessionId) {
          return null;
        }
        final prefs = sl<PlaybackPrefs>();
        final mode = args?['mode'];
        await prefs.setAnimeUpscale(args?['upscale'] == true);
        await prefs.setAnimeSharpen(args?['sharpen'] == true);
        if (AnimeEnhance.modes.contains(mode)) {
          await prefs.setAnimeSharpenMode(mode as String);
        }
        return AnimeEnhance.mpvValue(prefs, anime: _isAnime);
      case 'setStyledSubtitles':
        final styledArgs = _callArgs(call);
        if (_closed?.isCompleted == false &&
            styledArgs?['sessionId'] == _sessionId &&
            styledArgs?['value'] is bool) {
          await sl<PlaybackPrefs>().setStyledSubtitles(
            styledArgs!['value'] as bool,
          );
        }
        return null;
      case 'rememberQuality':
        final args = _callArgs(call);
        final height = (args?['quality'] as num?)?.toInt();
        if (_closed?.isCompleted != false ||
            args?['sessionId'] != _sessionId ||
            _peek ||
            IncognitoMode.on ||
            height == null ||
            height < 0) {
          return null;
        }
        // Per title, and as the default for new ones, like the built-in player.
        final label = height == 0 ? 'auto' : '${height}p';
        final show = _showUrl;
        if (show != null &&
            show.isNotEmpty &&
            sl.isRegistered<TitlePrefsStore>()) {
          await sl<TitlePrefsStore>().setQuality(_sourceId, show, label);
        }
        await sl<PlaybackPrefs>().setDefaultQuality(label);
        return null;
      case 'rememberAudio':
      case 'rememberSpeed':
        final args = _callArgs(call);
        if (_closed?.isCompleted != false ||
            args?['sessionId'] != _sessionId ||
            _peek ||
            IncognitoMode.on) {
          return null;
        }
        final audio = args?['choice'] as String?;
        final speed = (args?['speed'] as num?)?.toDouble();
        await _titlePref<Future<void>>(
          (t, show) => call.method == 'rememberAudio'
              ? (audio == null ? null : t.setAudioTrack(_sourceId, show, audio))
              : (speed == null || speed <= 0
                    ? null
                    : t.setSpeed(_sourceId, show, speed)),
        );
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
            !prefs.autoSkipEd) {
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
      case 'commentsCall':
        final ca = _callArgs(call);
        if (ca == null || ca['sessionId'] != _sessionId) return null;
        final ci = ca['index'];
        final cep = ci is int && ci >= 0 && ci < _episodes.length
            ? _episodes[ci]
            : null;
        final profile = sl<ViewerProfileStore>().activeProfile;
        return PhoneCommentsBridge(
          api: sl<CommentsApi>(),
          account: sl<CommentsAccountCubit>(),
          moderation: sl<ModerationApi>(),
        ).handle(
          ca,
          PhoneCommentsContext(
            malId: _malId,
            tmdbId: _tmdbId,
            imdbId: _imdbId,
            isMovie: _isMovie,
            number: cep?.number,
            season: cep?.season,
            profileId: profile.id,
            isKids: profile.isKids,
            signedIn: sl<AuthCubit>().state.isLoggedIn,
          ),
        );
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
          // The user's own files never reach the trackers.
          if (watched && !LocalVideoLink.isLocal(_sourceId)) {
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
      case 'stopTorrent':
        await _stopNativeTorrent();
        return true;
      case 'resolveTorrent':
        // The native mpv screen can't open a magnet: start the torrent here and hand back
        // the local stream. Progress goes down as short status lines.
        final args = _callArgs(call);
        final session = args?['sessionId'];
        final url = args?['url'] as String?;
        if (url == null || (session != null && session != _sessionId)) {
          throw PlatformException(code: 'bad_request');
        }
        int? fileIndex;
        for (final list in _engineSources.values) {
          for (final candidate in list) {
            if (candidate.url == url) fileIndex = candidate.torrentFileIndex;
          }
        }
        return _startNativeTorrent(url, fileIndex, _sessionId);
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
          arrivals = await _resolveSources(ep, preferPolled: cached == null);
        } else if (_pollSources case final poll?) {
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
      case 'setAmbientLandscape':
        {
          final value = _callArgs(call)?['value'] as bool?;
          if (value == null) return null;
          await sl<PlaybackPrefs>().setAmbientLandscape(value);
          return null;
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
      case 'preheatNext':
        _prefetchNext((_callArgs(call)?['index'] as num?)?.toInt() ?? -1);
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
        unawaited(
          _stopNativeTorrent(),
        ); // don't hold the close result on a slow stop
        _onEngineFallback = null;
        _engineFallback = null;
        if (_closed?.isCompleted == false) _closed!.complete(args);
        _closed = null;
        phoneNativeStarted.value = false;
        phoneNativeInFront.value = false;
        _prefetchedEpisodes.clear();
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
        LocalVideoLink.isLocal(_sourceId) ||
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

  static Future<Map<String, dynamic>?> _resolveEpisode(int index) async {
    final session = _sessionId;
    final category = _category;
    final ep = _episodes[index];
    final seed = !_seedUsed && _seedSource != null && index == _startIndex
        ? _seedSource
        : null;
    if (seed != null) _seedUsed = true;
    final sources = seed == null
        ? await _resolveSources(ep)
        : <VideoSource>[seed];
    final prepared = _rememberEngineSources(
      index,
      await _prepareSources(sources),
      session: session,
      category: category,
    );
    if (session != _sessionId || category != _category || prepared.isEmpty) {
      return null;
    }
    if (_sourceId == stremioSourceId) _stremioSources[index] = prepared;
    final src0 = seed == null ? _pickSource(prepared, ep) : prepared.first;
    if (src0 == null) return null;
    var src = src0;
    // Keyless auto-download for subtitle-less sources: the native player has
    // no fetch of its own, so mirror the built-in player's silent fallback
    // here at resolve time (URL-handed, like the TV player — no temp files).
    final scheme = Uri.tryParse(src.url)?.scheme;
    if ((scheme == 'http' || scheme == 'https') &&
        src.subtitles.isEmpty &&
        sl<PlaybackPrefs>().autoDownloadSubtitles) {
      final prefLang = languageByPref(
        sl<PlaybackPrefs>().preferredSubtitleLanguage,
      );
      if (prefLang != null) {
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
        if (dl != null) src = src.withSubtitles([dl]);
      }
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

  static VideoSource? _pickSource(List<VideoSource> sources, Episode episode) {
    if (_sourceId == stremioSourceId && sl.isRegistered<TitlePrefsStore>()) {
      final saved = sl<TitlePrefsStore>().preferredStremioLink(
        episode.url,
        sources,
        showUrl: _showUrl,
      );
      if (saved != null) return saved;
    }
    return pickDefault(
      sources,
      prefer: _category == 'dub' ? AudioKind.dub : AudioKind.sub,
      preferQuality: _preferredQuality(),
    );
  }

  /// What this show has saved, or null when there is no show to look up.
  static T? _titlePref<T>(T? Function(TitlePrefsStore t, String show) read) {
    final show = _showUrl;
    return show != null && show.isNotEmpty && sl.isRegistered<TitlePrefsStore>()
        ? read(sl<TitlePrefsStore>(), show)
        : null;
  }

  static String _preferredQuality() =>
      _titlePref((t, show) => t.quality(_sourceId, show)) ??
      sl<PlaybackPrefs>().defaultQuality;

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
    final index = (args['index'] as num?)?.toInt() ?? -1;
    final position = (args['positionMs'] as num?)?.toInt() ?? 0;
    final duration = (args['durationMs'] as num?)?.toInt() ?? 0;
    if (index < 0 ||
        index + 1 >= _episodes.length ||
        duration <= 0 ||
        position < duration * 0.85) {
      return;
    }
    _prefetchNext(index);
  }

  /// Resolves the next episode's links ahead of time, once per episode. Runs
  /// near the end of an episode and when the viewer taps Next.
  static void _prefetchNext(int index) {
    if (_peek ||
        _closed?.isCompleted != false ||
        index < 0 ||
        index + 1 >= _episodes.length) {
      return;
    }
    if (!_prefetchedEpisodes.add((index, _category))) return;
    final next = _episodes[_nextEpisodes()?[index] ?? index + 1];
    final session = _sessionId;
    unawaited(
      _resolveSources(next)
          .catchError((_) => const <VideoSource>[])
          .then((sources) => _warmNextEpisode(sources, next, session)),
    );
  }

  /// Optional early start: once the next episode's links are in, hand the link
  /// Play will pick (same picker) to the native side to download its first
  /// bytes. Off unless the user turned it on; never changes the choice.
  static Future<void> _warmNextEpisode(
    List<VideoSource> sources,
    Episode next,
    int session,
  ) async {
    try {
      if (sources.isEmpty ||
          session != _sessionId ||
          _closed?.isCompleted != false ||
          !sl<PlaybackPrefs>().cacheNextEpisodeEarly) {
        return;
      }
      final request = nextEpisodePrecacheRequest(_pickSource(sources, next));
      if (request != null) await _ch.invokeMethod('precacheNext', request);
    } catch (_) {
      // Best effort: Play resolves and starts exactly as it would without this.
    }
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
    if (preferPolled && _pollSources != null) {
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
