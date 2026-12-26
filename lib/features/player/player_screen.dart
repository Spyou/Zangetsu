// Adapted from PR #232 by Goutam Bohra (frmewtwo).
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'engine/z_types.dart' show AudioTrack, SubtitleTrack, Track;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PaintingContext, RenderProxyBox;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:floating/floating.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/cache/app_image_cache.dart';
import '../../core/ui/copy_playback_link.dart';
import '../../core/ui/settings_search_target.dart';
import '../settings/settings_scaffold.dart';
import '../../core/di/injector.dart';
import '../../core/models/provider_info.dart';
import '../../core/profiles/viewer_profile.dart';
import '../auth/auth_cubit.dart';
import '../comments/comment_imdb.dart';
import '../comments/comments_api.dart';
import '../comments/comments_cubit.dart';
import '../comments/comments_gate.dart';
import '../comments/comments_subject.dart';
import '../comments/comments_tab.dart';
import '../../core/metadata/title_logo_service.dart';
import '../../core/playback/tv_playback_helpers.dart' show mediaItemForPlayback;
import '../../core/theme/theme_controller.dart';
import '../../core/playback/filler_service.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/repository/source_repository.dart';
import '../../core/zmode/playback_resolver.dart';
import '../../core/tracker/tracker_hub.dart';
import '../../core/playback/external_player.dart';
import '../../core/logging/app_logger.dart';
import 'native_mpv_route.dart';
import 'phone_playback_launch.dart';
import 'episode_player_route.dart';
import 'in_app_mini_player.dart';
import 'player_engine_fallback.dart';
import 'landscape_ambient_glow.dart';
import 'wavy_seekbar.dart';
import '../../core/download/download_manager.dart';
import '../../core/download/download_record.dart';
import '../downloads/episode_download_icon.dart';
import '../downloads/episode_download_source_sheet.dart';
import '../../core/playback/playback_prefs.dart';
import 'subtitle_style.dart';
import 'subtitle_font_service.dart';
import 'player_lifecycle.dart';
import '../../core/torrent/torrent_util.dart';
import '../../core/models/episode.dart';
import '../../core/models/film.dart';
import '../../core/models/episode_title.dart';
import '../../core/models/video_source.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/tv_track_helpers.dart' show tvEpisodeUrl;
import '../../core/ui/episode_player_sheet.dart' show showMirrorSheet;
import '../../core/stremio/stremio_manager.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/stremio/stremio_stream_mapping.dart';
import '../detail/stremio_episode_links_sheet.dart';
import '../../core/ui/app_toast.dart';
import '../../core/playback/parental_guide_service.dart';
import '../../core/playback/skip_service.dart';
import '../../core/playback/source_selection.dart';
import '../../core/playback/subtitle_language.dart';
import '../../core/playback/subtitle_search_service.dart';
import '../../core/playback/watch_history.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/episode_unavailable_dialog.dart';
import '../../core/ui/badge.dart';
import 'episode_loading_card.dart';
import 'playback_loading_title.dart';
import '../../core/ui/frosted_surface.dart';
import '../detail/cubit/detail_cubit.dart' show seasonOf, seasonsOf;
import '../../core/cast/cast_controller.dart';
import '../../core/cast/cast_proxy.dart';
import '../watch_together/watch_together_controller.dart';
import '../watch_together/ui/room_panel.dart';
import '../../core/app_mode.dart';
import '../../core/tv/tv_focusable.dart';
import '../settings/settings_screen.dart';
import '../companion/companion_settings_screen.dart';
import '../companion/remote_session.dart';
import '../companion/tv_remote_settings.dart';
import 'gesture_math.dart';
import 'next_up_helpers.dart';
import 'next_up_pill.dart';
import 'player_controller.dart';
import 'player_glass_icons.dart';
import 'player_watch_page.dart';
import 'watch_page_motion.dart';
import 'watch_page_info.dart';
import 'player_controls_config.dart';
import 'player_tv_controls.dart';
import 'parental_guide_card.dart';
import 'seek_preview.dart';
import 'color_profiles.dart';
import 'shader_presets.dart';
import 'drm_player_screen.dart';
import '../../l10n/l10n.dart';
import '../../l10n/ui_strings.dart';
import 'package:watch_app/core/ui/sized_cached_image.dart';
import 'package:watch_app/core/cache/playback_memory.dart';

part 'player_cast_panel.dart';
part 'player_overlays.dart';
part 'player_controls_overlay.dart';
part 'player_glass_dock.dart';
part 'player_seek_bar.dart';
part 'player_controls_widgets.dart';
part 'player_episodes_panel.dart';
part 'player_sheets.dart';

/// Fullscreen player: a live [Video] with a tap-to-toggle
/// overlay (auto-hiding), configurable double-tap seek, long-press 2x speed, a
/// stream-bound seek slider, and Speed / Audio / Quality / Source / Next
/// controls. Forces landscape + immersive UI while open and restores portrait
/// on dispose.
/// External players that forward HTTP request headers (Referer/Origin/Cookie)
/// to the stream. Players NOT on this list (VLC, SPlayer, LeePlayer, …) ignore
/// them, so a header-gated source 403s — for those, `_launchExternalThenPop`
/// hands the player the local header-injecting proxy URL instead (which adds
/// the headers upstream). Prefix-matched to cover package variants (e.g. MX
/// Player free `.ad` + `.pro`).
const List<String> kHeaderForwardingPlayers = [
  'com.mxtech.videoplayer', // MX Player (free .ad + pro)
  'com.brouken.player', // Just Player
];

/// True when [headers] carry a gating header (Referer/Origin/Cookie) that the
/// chosen external player [pkg] cannot forward — so the stream would 403 and we
/// should use the built-in player instead. Pure so it is unit-testable.
@visibleForTesting
bool headerGatedButPlayerCant(Map<String, String>? headers, String pkg) {
  if (headers == null || headers.isEmpty || pkg.isEmpty) return false;
  final gated = headers.keys.any((k) {
    final lk = k.toLowerCase();
    return lk == 'referer' || lk == 'origin' || lk == 'cookie';
  });
  if (!gated) return false;
  return !kHeaderForwardingPlayers.any(pkg.startsWith);
}

@visibleForTesting
bool useGlassDockForPresentation({
  required String style,
  required Orientation orientation,
  required PlayerPresentation presentation,
}) =>
    style == PlaybackPrefs.playerUiGlassDock &&
    orientation == Orientation.landscape &&
    presentation == PlayerPresentation.fullscreen;

/// Physical turns switch between the portrait page and landscape fullscreen.
/// Returns null when nothing should change.
@visibleForTesting
PlayerPresentation? rotationPresentation({
  required Orientation? last,
  required Orientation current,
  required PlayerPresentation presentation,
  bool portraitFullscreen = false,
}) {
  if (portraitFullscreen || last == null || last == current) {
    return null;
  }
  if (current == Orientation.landscape &&
      presentation == PlayerPresentation.watchPage) {
    return PlayerPresentation.fullscreen;
  }
  if (current == Orientation.portrait &&
      presentation == PlayerPresentation.fullscreen) {
    return PlayerPresentation.watchPage;
  }
  return null;
}

@visibleForTesting
PlayerPresentation initialPresentation({
  required bool isTv,
  required String orientation,
  required bool isLandscape,
}) {
  if (isTv ||
      (orientation != 'portrait' && (orientation != 'system' || isLandscape))) {
    return PlayerPresentation.fullscreen;
  }
  return PlayerPresentation.watchPage;
}

/// True when [url] is already served by a local proxy (localhost / 127.0.0.1) —
/// e.g. a CloudStream extractor's own proxy.
///
/// No longer gates the external-player hand-off. It used to: such URLs were
/// passed through untouched because they were assumed to be header-injected
/// already. They aren't — an extractor's proxy forwards whatever UA called it,
/// so VLC's UA reached Cloudflare and drew a 403. They now go through our proxy
/// like any other header-gated source.
@visibleForTesting
bool isLocalStreamUrl(String url) {
  final u = url.toLowerCase();
  return u.startsWith('http://localhost') ||
      u.startsWith('http://127.0.0.1') ||
      u.startsWith('https://localhost') ||
      u.startsWith('https://127.0.0.1');
}

/// True when [url] is an MPEG-DASH manifest (`.mpd`, ignoring any query string).
/// External players can't reliably play header-gated DASH and our proxy only
/// rewrites HLS, so these route to the built-in player.
@visibleForTesting
bool isDashUrl(String url) =>
    url.toLowerCase().split('?').first.endsWith('.mpd');

/// The speed a hold-to-speed gesture goes back to when the finger lifts:
/// whatever was playing when the hold began.
///
/// It used to be a hard-coded 1.0, so holding for a second threw away a speed
/// the viewer had chosen by hand — pick 2x, hold, let go, and you were at 1x
/// with nothing saying why.
///
/// [current] is guarded because mpv reports a rate of 0 in the moment a track
/// is still opening. Restoring that would leave the video stopped with no
/// obvious way back, so anything not positive falls back to normal speed.
double rateToRestoreAfterHold(double current) => current > 0 ? current : 1.0;

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.sourceId,
    required this.resume,
    required this.resolveSources,
    this.resolveDownloadedSources,
    this.localOnly = false,
    this.pollSources,
    this.episodes = const [],
    this.startIndex = 0,
    this.episodesResolver,
    this.resumeEpisodeId,
    this.resumeEpisodeNumber,
    this.resumePosition = Duration.zero,
    this.history,
    this.showTitle,
    this.showDescription,
    this.cover,
    this.coverHeaders,
    this.loadingLogo,
    this.loadingBackdrop,
    this.showUrl,
    this.downloadShowId,
    this.category,
    this.malId,
    this.scrobbleTitle,
    this.tmdbId,
    this.tmdbIsTv = false,
    this.imdbId,
    this.peek = false,
    this.availableCategories = const [],
    this.joinRoomCode,
    this.playerOverride,
    this.initialSource,
    this.engineFallback,
    this.onEngineChange,
    this.engineRecovery = false,
    this.cardHandoff,
    bool? isMovie,
  }) : _isMovie = isMovie;

  /// A mirror picked from the episode list's long-press menu, opened instead
  /// of the adaptive default. One-shot: the cubit clears it after the first
  /// episode so nothing later is affected.
  final VideoSource? initialSource;
  final PlayerEngineFallback? engineFallback;
  final void Function(PlaybackEngine, PhonePlaybackFailure, Future<void>)?
  onEngineChange;
  final bool engineRecovery;

  /// The state of the episode card already on screen (Continue Watching), read when
  /// the Android player opens so its own card carries on from there.
  final Map<String, Object> Function()? cardHandoff;

  /// Uses movie wording without changing the playable entries.
  final bool? _isMovie;
  bool get isMovie =>
      _isMovie ??
      isFilmContent(
        episodes: episodes,
        showTitle: showTitle,
        tmdbId: tmdbId,
        tmdbIsTv: tmdbIsTv,
        zmUrl: showUrl,
      );

  /// Set by the episode list's long-press sheet: play this one episode here,
  /// ignoring the Settings default. Empty string means the built-in player
  /// even when an external one is configured. Null keeps today's behaviour of
  /// reading [PlaybackPrefs.externalPlayerPackage].
  final String? playerOverride;

  final String? downloadShowId;
  final String sourceId;
  final ResumeStore resume;
  final Future<List<VideoSource>> Function(String episodeUrl) resolveSources;

  /// Resolves a finished local download for an episode, if one exists.
  /// Checked before Z-mode's progressive online resolver.
  final Future<List<VideoSource>?> Function(String episodeUrl)?
  resolveDownloadedSources;

  /// A Downloads-screen session must never substitute an online stream if its
  /// local file disappears between the tile check and player startup.
  final bool localOnly;

  /// Optional reader for links that finish resolving AFTER [resolveSources]
  /// returned. That call comes back on the first usable link so playback starts
  /// quickly, while the rest keep resolving natively instead of being cancelled;
  /// this is how the Sources sheet ends up complete without anything having
  /// waited. Null keeps the previous behaviour exactly.
  final Future<({List<VideoSource> sources, bool done})> Function(
    String episodeUrl,
  )?
  pollSources;

  /// Either pass [episodes] directly, or an [episodesResolver] that the player
  /// awaits behind its branded loader (so navigation is instant — no blocking
  /// spinner before pushing). [resumeEpisodeId] picks the start index once
  /// resolved.
  final List<Episode> episodes;
  final int startIndex;
  final Future<List<Episode>> Function()? episodesResolver;
  final String? resumeEpisodeId;

  /// Episode number of the entry being resumed, used to re-find the episode
  /// when [resumeEpisodeId] no longer matches (a provider regenerated the
  /// opaque episode id between sessions).
  final double? resumeEpisodeNumber;

  /// Position the Continue Watching entry recorded — a reliable fallback when
  /// the per-episode ResumeStore key no longer matches. Zero (the default) for
  /// fresh plays, which fall back to the normal ResumeStore lookup.
  final Duration resumePosition;

  // Optional show-context threaded into history (Continue Watching feed).
  final WatchHistory? history;
  final String? showTitle;
  final String? showDescription;
  final String? cover;
  final Map<String, String>? coverHeaders;
  final String? loadingLogo;
  final String? loadingBackdrop;
  final String? showUrl;
  final String? category;

  /// MyAnimeList id (anime) for AniList auto-scrobble. Null = no scrobbling.
  final int? malId;

  /// Anime title used to resolve the AniList entry when [malId] is absent.
  /// Non-null only for anime.
  final String? scrobbleTitle;

  /// TMDB id (movies/series) for Simkl tracking; [tmdbIsTv] selects namespace.
  final int? tmdbId;
  final bool tmdbIsTv;

  /// Opened just to look, not as the current place — nothing is persisted.
  /// Passed straight through to the cubit, which owns every write.
  final bool peek;

  /// IMDb id (movies/series) for Simkl tracking when no TMDB id is exposed.
  final String? imdbId;

  /// Sub/Dub categories this title offers. When length <= 1 the player hides
  /// the Version (Sub/Dub) section. Switching re-resolves the current episode
  /// in the chosen language (see [PlayerCubit.switchCategory]).
  final List<String> availableCategories;

  /// When non-null the player auto-joins this Watch Together room code after
  /// the session is wired. Used by the Join-from-anywhere flow in the sheet.
  final String? joinRoomCode;

  /// Whether a launch with these fields goes to the paired TV ('Play on TV')
  /// instead of playing here: a phone with remote mode on and a live TV
  /// connection, and not a local or shared file (a 'local:' source), a
  /// downloaded/offline episode ([localOnly] or [downloaded]), an explicit
  /// mirror ([initialSource]) or player ([playerOverride]) choice, or a Watch
  /// Together launch (a room code to join, or already in a room as host or
  /// viewer). Those always play on the phone, as does every launch while no
  /// TV is connected. Shared with the detail screen so its link sheets step
  /// aside exactly when this screen sends the play to the TV.
  static bool sendsToTv({
    required String sourceId,
    String? joinRoomCode,
    bool localOnly = false,
    bool downloaded = false,
    VideoSource? initialSource,
    String? playerOverride,
  }) =>
      (Platform.isAndroid || Platform.isIOS) &&
      !sl<AppMode>().isTv &&
      RemoteSession.instance.remoteMode &&
      RemoteSession.instance.connected &&
      initialSource == null &&
      playerOverride == null &&
      !sourceId.startsWith('local:') &&
      !localOnly &&
      !downloaded &&
      joinRoomCode == null &&
      sl<WatchTogetherController>().room == null;

  @override
  // Recovery keeps a stable host while replacing only the player session.
  // ignore: no_logic_in_create_state
  State<PlayerScreen> createState() {
    final preferred = routedPlayer(
      stremioPlayerPackage(
        sourceId,
        initialSource,
        playerOverride ?? sl<PlaybackPrefs>().externalPlayerPackage,
      ),
    );
    // Not gated on autoPlayerFallback: a torrent must yield native→mpv even
    // with the toggle off (see tryOtherPlayer), and only this host actually
    // performs the swap via onEngineChange. Without it that handoff silently
    // no-ops — the native player closes and nothing replaces it.
    if (engineFallback == null &&
        Platform.isAndroid &&
        !sl<AppMode>().isTv &&
        (preferred.isEmpty || preferred == PlaybackPrefs.androidPlayerId)) {
      return _PlayerEngineHostState();
    }
    return _PlayerScreenState();
  }
}

// Keep the route alive so returning to Detail still refreshes watched progress.
class _PlayerEngineHostState extends State<PlayerScreen> {
  final _fallback = PlayerEngineFallback();
  PhonePlaybackFailure? _failure;
  PlaybackEngine? _engine;
  int _generation = 0;
  bool _changing = false;

  @override
  Widget build(BuildContext context) {
    // Opaque, not blank: the native Activity already finished by the time
    // this shows, so an empty widget lets Detail flash through underneath
    // for a frame. A full-bleed loader reads as "switching player", not
    // "closed".
    if (_changing) {
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: SizedBox(
            width: 36,
            height: 36,
            child: CircularProgressIndicator(
              color: AppColors.accent,
              strokeWidth: 2.5,
            ),
          ),
        ),
      );
    }
    final failure = _failure;
    return PlayerScreen(
      key: ValueKey(_generation),
      sourceId: widget.sourceId,
      resume: widget.resume,
      resolveSources: widget.resolveSources,
      resolveDownloadedSources: widget.resolveDownloadedSources,
      localOnly: widget.localOnly,
      pollSources: widget.pollSources,
      episodes: failure?.episodes ?? widget.episodes,
      startIndex: failure?.index ?? widget.startIndex,
      episodesResolver: failure == null ? widget.episodesResolver : null,
      resumeEpisodeId: failure == null ? widget.resumeEpisodeId : null,
      resumeEpisodeNumber: failure == null ? widget.resumeEpisodeNumber : null,
      resumePosition: failure?.position ?? widget.resumePosition,
      history: widget.history,
      showTitle: widget.showTitle,
      showDescription: widget.showDescription,
      cover: widget.cover,
      coverHeaders: widget.coverHeaders,
      loadingLogo: widget.loadingLogo,
      loadingBackdrop: widget.loadingBackdrop,
      showUrl: widget.showUrl,
      downloadShowId: widget.downloadShowId,
      category: failure?.category ?? widget.category,
      malId: widget.malId,
      scrobbleTitle: widget.scrobbleTitle,
      tmdbId: widget.tmdbId,
      tmdbIsTv: widget.tmdbIsTv,
      imdbId: widget.imdbId,
      peek: widget.peek,
      availableCategories: widget.availableCategories,
      joinRoomCode: widget.joinRoomCode,
      playerOverride: _engine == null
          ? widget.playerOverride
          : _engine == PlaybackEngine.mpv
          ? ''
          : PlaybackPrefs.androidPlayerId,
      initialSource: failure == null
          ? widget.initialSource
          : _fallback
                .blockedUrls(
                  failure.episodes[failure.index].url,
                  failure.category,
                )
                .contains(failure.source.url)
          ? null
          : failure.source,
      engineFallback: _fallback,
      engineRecovery: failure != null,
      cardHandoff: failure == null ? widget.cardHandoff : null,
      onEngineChange: (engine, request, teardown) async {
        if (!mounted || _changing) return;
        setState(() => _changing = true);
        // Wait only for this session, not another paused player underneath it.
        await teardown;
        if (!mounted) return;
        setState(() {
          _engine = engine;
          _failure = request;
          _generation++;
          _changing = false;
        });
      },
      isMovie: widget.isMovie,
    );
  }
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  /// Bumped when the comments sheet closes so the card re-reads the thread.
  int _commentsRev = 0;

  late final Future<bool> _glassBlurSupported =
      PhoneNativePlayer.supportsGlassBlur();

  /// Which player this screen should hand off to: the episode list's one-off
  /// pick when there is one, otherwise the standing Settings default.
  ///
  /// Resolved in a single place because three separate branches consult it —
  /// the initState hand-off, the header-gated proxy path, and the launch call.
  /// Reading prefs directly in each is how an override gets honoured by two of
  /// them and silently dropped by the third.
  String get _rawPlayer => stremioPlayerPackage(
    widget.sourceId,
    widget.initialSource,
    widget.playerOverride ?? sl<PlaybackPrefs>().externalPlayerPackage,
  );
  String get _chosenPlayer => routedPlayer(_rawPlayer);

  /// The "mpv" choice on an Android phone: the native screen, with mpv inside.
  bool get _nativeMpv => isNativeMpvChoice(_rawPlayer);

  late final PlayerEngineFallback _engineFallback =
      widget.engineFallback ?? PlayerEngineFallback();
  bool _switchingEngine = false;
  Completer<void>? _engineTeardown;
  PhonePlaybackFailure? _nativeEngineFailure;

  bool get _canTryOtherPlayer =>
      widget.onEngineChange != null &&
      Platform.isAndroid &&
      !sl<AppMode>().isTv &&
      sl<PlaybackPrefs>().autoPlayerFallback &&
      (_chosenPlayer.isEmpty || _chosenPlayer == PlaybackPrefs.androidPlayerId);

  late final PlayerCubit _c;
  final WatchTogetherController _room = sl<WatchTogetherController>();

  // Stored so we can remove it in dispose() — the singleton outlives this screen.
  late final VoidCallback _roomListener;
  bool _attached = false; // true only after _wireRoom() runs

  // Position sampled down to whole seconds. The always-mounted Skip / Next-episode
  // pills only care about second-granularity, but the raw position stream fires
  // ~once per decoded frame — so a StreamBuilder on it rebuilt (and forced a
  // Flutter frame) every ~1/60s the whole time the video played, pinning the
  // panel at 60 even for 24fps video. Sampling to seconds lets Flutter fall back
  // to redrawing only when the video texture actually updates. Broadcast (mpv's
  // position stream is), so both pills can share this one subscription.
  late final Stream<Duration> _positionBySecond = _c.player.stream.position
      .map((p) => Duration(seconds: p.inSeconds))
      .distinct();

  bool _controlsVisible = true;
  bool _holding = false; // long-press 2x active

  /// The speed to go back to when a hold ends. Captured at the start of the
  /// hold, because the release used to pass a literal 1.0 — so holding for a
  /// second silently threw away a speed the viewer had picked by hand.
  double _rateBeforeHold = 1.0;
  Timer? _hideTimer;

  // Double-tap seek indicator (accumulates on rapid taps, shows a running total).
  Timer? _seekLabelTimer;
  int _seekAccum = 0; // accumulated seconds in the current burst
  int _seekSide = 0; // -1 = left/rewind, +1 = right/forward, 0 = hidden
  int _seekTick = 0; // bumps each tap → re-keys the indicator so it replays
  // The real seek is debounced: rapid taps bump the indicator instantly but the
  // player only jumps once, after tapping stops — one smooth jump instead of a
  // buffer-stutter per tap. Signed pending seconds, not yet applied.
  Timer? _seekDebounceTimer;
  int _pendingSeek = 0;

  // Tap-zone burst tracking. The side zones used to hand double-tap-seek to
  // GestureDetector.onDoubleTapDown, but that recognizer holds the gesture
  // arena for kDoubleTapTimeout (300ms) on every FIRST tap — so a plain tap on
  // the left/right third sat there for 300ms before the controls showed or hid,
  // while the centre third (tap-only) and the locked screen resolved on lift.
  // A tap that looks ignored gets retried, and the retry landed inside that
  // window and became a seek, so the controls never toggled at all. Spotting
  // the double tap here instead keeps the arena free — see [_tapZone] for how
  // hide and show are split so a seek never flashes the bars.
  static const Duration _tapBurstWindow = Duration(milliseconds: 280);
  DateTime? _lastZoneTapAt;
  int _lastZoneTapSide = 0; // -1 = left, 0 = centre, +1 = right
  int _zoneTapCount = 0; // taps so far in the current burst
  Timer? _showTimer; // queued reveal, dropped if the tap turns into a seek

  // ── Pinch-to-zoom (continuous, CloudStream-style: 1×–4×, pan + snap-back) ──
  // Driven by a passive Listener watching raw pointers (NOT a scale recognizer),
  // so the existing 1-finger brightness/volume/scrub gestures stay untouched —
  // a 2-finger pinch just sets _pinching, which those handlers bail on.
  double _zoom = 1.0; // current video zoom (1.0 = fit-to-screen)
  Offset _zoomPan = Offset.zero; // pan offset while zoomed in
  int _zoomIndex = -1; // episode this zoom belongs to (reset on episode change)
  bool _pinching = false; // 2 fingers down → suppress the 1-finger swipes
  double? _fullscreenExitStartY;
  final _fullscreenRotationPull = ValueNotifier(0.0);
  final Map<int, Offset> _pointers = {}; // live pointers tracked for the pinch
  double _pinchBaseDist = 0; // finger spread when the pinch started
  double _pinchBaseZoom = 1.0;
  Offset _pinchBaseFocal = Offset.zero;
  Offset _pinchBasePan = Offset.zero;

  // Duration tracked off the stream so the slider has a max even before
  // a position event arrives.
  Duration _duration = Duration.zero;

  // User's preferred double-tap seek step (±5/10/15/30s), read once at session
  // start. Backed by PlaybackPrefs.doubleTapSeconds.
  final int _seekSeconds = sl<PlaybackPrefs>().doubleTapSeconds;

  // ── Brightness / volume swipe gestures ──────────────────────────────────
  final bool _gesturesEnabled = sl<PlaybackPrefs>().gestureControls;
  // Horizontal drag-to-seek. Its own switch, not part of [_gesturesEnabled],
  // which only ever meant the vertical brightness/volume swipes.
  final bool _swipeSeekEnabled = sl<PlaybackPrefs>().swipeSeek;
  final bool _holdSpeedEnabled = sl<PlaybackPrefs>().holdSpeed;
  final _glassSkipPlacementKey = GlobalKey();
  bool _skipIntroEnabled = sl<PlaybackPrefs>().skipIntro;
  // Fields for the in-player info overlay (read once). Shown on demand via the
  // ⓘ button in the top bar, NOT auto with the controls.
  final List<String> _infoFields = sl<PlaybackPrefs>().playerInfoFields;
  bool _infoPanelOpen = false;
  bool _flashing = false; // brief white flash on screenshot capture
  // Always-on plain-text quality label (top-right), independent of the ⓘ panel.
  final bool _alwaysShowQuality = sl<PlaybackPrefs>().alwaysShowQuality;
  // MegaSkip — manual jump-forward button (Aniyomi-style). Read once at open
  // (the player is recreated per session, like the other prefs above).
  bool _megaSkipEnabled = sl<PlaybackPrefs>().megaSkip;
  int _megaSkipSeconds = sl<PlaybackPrefs>().megaSkipSeconds;
  bool _megaFlash = false; // brief "+Ns" flash shown right after a MegaSkip tap
  Timer? _megaFlashTimer;
  bool _dragIsBrightness = false; // left half = brightness, right half = volume
  double _dragValue = 0; // running 0..1 value during a vertical drag
  int _lastHudPct = -1; // last HUD %, to haptic-tick when crossing a landmark
  // HUD shown while adjusting (Netflix-style brightness/volume indicator).
  bool _hudVisible = false;
  double _hudValue = 0;
  bool _hudIsBrightness = false;
  Timer? _hudTimer;

  // ── Lock / zoom / drag-seek / up-next ─────────────────────────────────────
  bool _locked = false; // controls + gestures disabled
  // Aspect cycle: Fit (contain) → Fill (cover) → Stretch (fill).
  static const List<(BoxFit, String)> _fits = [
    (BoxFit.contain, 'Fit'),
    (BoxFit.cover, 'Fill'),
    (BoxFit.fill, 'Stretch'),
  ];
  int _fitIndex = 0;
  // Horizontal drag-to-seek.
  bool _hSeeking = false;
  Duration _hSeekStart = Duration.zero;
  Duration _hSeekTarget = Duration.zero;
  // "Up next" auto-advance card.
  Timer? _upNextTimer;
  int _upNextLeft = 0;
  bool _upNext = false;
  // Up Next pill: shows when the credits start, counts down, then plays the
  // next episode. Separate from the card above, which still covers an episode
  // that ends without it (dismissed, or the setting off).
  StreamSubscription<Duration>? _pillPosSub;
  Timer? _pillTimer;
  final ValueNotifier<int> _pillRemainingMs = ValueNotifier<int>(0);
  int _pillTotalMs = 6000;
  int _pillEndAtMs = 0;
  int _pillIndex = -1;
  int _pillDismissedIndex = -1;
  bool _pillShown = false;

  /// The card was opened by tapping Next (not by the credits): it ignores
  /// pause and the credits position, and cancelling it does not stop the
  /// end-of-episode card.
  bool _pillManual = false;

  // Sleep timer.
  Timer? _sleepTimer;
  bool _sleepActive = false; // a timer or end-of-episode stop is armed
  bool _sleepEndOfEpisode = false;
  bool _sleepCloseApp = false; // when it fires, exit the app (not just pause)

  /// When the running sleep timer fires; null when none. Reported to the
  /// phone remote.
  DateTime? _sleepEndsAt;

  bool _chatOpen = false; // in-room chat panel visible

  // ── Chromecast ────────────────────────────────────────────────────────────
  CastState _prevCastState = CastState.unavailable;
  // Soft-sub the user picked for the receiver. Null = no captions on the TV.
  Subtitle? _castSubtitle;

  // TV bar visibility — only used when [AppMode.isTv] is true.
  // Stored here so [PopScope] can gate it at the Scaffold level.
  bool _tvBarVisible = true;

  bool _ready = false; // the player session (cubit) is built
  /// Remote mode is on: show the 'Play on TV' form instead of a player.
  bool _remotePlayback = false;

  /// An openFromPhone request to the TV is in flight.
  bool _sendingToTv = false;

  /// Why the last send to the TV failed, shown on the 'Play on TV' form.
  String? _remoteError;

  /// Phone-remote hook for this screen's mpv player, registered on Android TV
  /// when the in-app player starts.
  _ScreenRemotePlayer? _remoteHook;
  PlayerRouteTeardownLease? _routeTeardownLease;
  // Set when a Watch Together join can't resolve the room's source on this
  // device — show a clear message instead of silently bouncing to a portrait
  // home screen.
  String? _loadError;

  // Android uses its activity window. iOS uses the mpv video texture.
  // `floating` powers the manual button + the status poll; auto-PiP-on-leave is
  // done natively (MainActivity) because the plugin's OnLeavePiP only works on
  // Android 12+ and silently no-ops on older devices.
  final Floating _floating = Floating();
  static const MethodChannel _pipChannel = MethodChannel('zangetsu/pip');
  static const _iosPipChannel = MethodChannel('zangetsu/ios_pip');
  bool _pipSupported = false; // device supports PiP + we're on Android
  bool _inPip = false; // currently rendering inside the PiP window
  StreamSubscription<PiPStatus>? _pipSub;
  StreamSubscription<bool>? _iosPipPlaying;
  // Playing / video-size listeners that keep the PiP window's buttons and
  // aspect ratio current. PiP-only — they don't feed anything else.
  final List<StreamSubscription<dynamic>> _pipStateSubs = [];

  /// Set while the dead-end dialog is up, so a stream of error states can't
  /// stack a second copy of it.
  bool _handlingDeadEnd = false;

  Future<void> _handleDeadEnd(String message) async {
    if (_handlingDeadEnd || !mounted) return;
    _handlingDeadEnd = true;
    AppLogger.instance.log(
      '[player-route] dead-end dialog open loading=${_c.state.loadingSources} '
      'error=${message.split('\n').first}',
    );
    final again = await showPlaybackDeadEnd(context, message);
    if (!mounted) return;
    _handlingDeadEnd = false;
    AppLogger.instance.log(
      '[player-route] dead-end dialog closed retry=$again',
    );
    if (again) {
      _c.openEpisode(_c.state.currentIndex);
      return;
    }
    // maybePop, not pop: the player is not always the top route (a sheet may
    // still be closing), and popping the wrong one would take the whole screen
    // out from under them.
    await Navigator.of(context).maybePop();
  }

  @override
  void initState() {
    super.initState();
    _card.begin();
    _fitIndex = switch (sl<PlaybackPrefs>().defaultAspect) {
      'zoom' => 1, // BoxFit.cover
      'stretch' => 2, // BoxFit.fill
      _ => 0,
    };
    _appResumed =
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
        AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    // iPhone only: free picture memory while the video plays.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) PlaybackMemory.trimForPlayback(context);
    });
    // Refresh the "enhancement shaders downloaded?" flag so the in-player picker
    // gates correctly (they're fetched on demand from Settings). Fire-and-forget.
    unawaited(ShaderPresets.refreshDownloaded());
    // Downloads always pass resolveDownloadedSources (even with an online
    // fallback, when localOnly is false), so it marks a downloaded launch.
    if (PlayerScreen.sendsToTv(
      sourceId: widget.sourceId,
      joinRoomCode: widget.joinRoomCode,
      localOnly: widget.localOnly,
      downloaded: widget.resolveDownloadedSources != null,
      initialSource: widget.initialSource,
      playerOverride: widget.playerOverride,
    )) {
      _remotePlayback = true;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _sendRemotePlayback(),
      );
      return;
    }
    _startLocalPlayback();
  }

  /// Picks the phone player route, closes any docked player and starts
  /// playback here. Shared by initState and the remote 'Watch on this phone'.
  void _startLocalPlayback() {
    // Routed through resolvePhonePlayerRoute (unit-tested): the external
    // branch matches any non-empty id, so the native choice must never fall
    // through into it — that pops straight back to Detail.
    switch (resolvePhonePlayerRoute(
      isAndroid: Platform.isAndroid,
      chosenPlayer: _chosenPlayer,
      initialSource: widget.initialSource,
      nativeMpv: _nativeMpv,
    )) {
      case PhonePlayerRoute.exo:
        _launchExoThenPop();
        return;
      case PhonePlayerRoute.external:
        _launchExternalThenPop();
        return;
      case PhonePlayerRoute.inApp:
        break;
    }
    if (dockedPlayer.value == null) {
      _initInApp();
    } else {
      unawaited(_initAfterClosingDock());
    }
    if (Platform.isAndroid &&
        !sl<AppMode>().isTv &&
        _followSensor &&
        _orientationTurns == null) {
      _orientationTurns = const EventChannel('zangetsu/player_orientation')
          .receiveBroadcastStream()
          .listen(
            (turn) {
              if (!mounted ||
                  _isPortraitFullscreen ||
                  ModalRoute.of(context)?.isCurrent != true) {
                return;
              }
              _followSensor = true;
              // The observer only reports a settled posture (dead zone between),
              // so hold it until the next turn; opening all four sides lets the
              // system flip on a small tilt. 2 = Configuration.ORIENTATION_LANDSCAPE.
              SystemChrome.setPreferredOrientations(
                turn == 2
                    ? const [
                        DeviceOrientation.landscapeLeft,
                        DeviceOrientation.landscapeRight,
                      ]
                    : const [DeviceOrientation.portraitUp],
              );
            },
            onError: (Object error) {
              AppLogger.instance.log(
                '[player] Orientation sensor unavailable: $error',
              );
            },
          );
    }
  }

  /// Watching upright (the ⟳ button). Starts from the saved Default
  /// orientation — landscape unless the user picked otherwise.
  bool _portraitMode = sl<PlaybackPrefs>().playerOrientation == 'portrait';

  /// The saved orientation selects the opening layout; Auto follows rotation.
  PlayerPresentation _presentation = PlayerPresentation.fullscreen;

  bool get _isPortraitFullscreen =>
      _presentation == PlayerPresentation.fullscreen &&
      _portraitMode &&
      !_followSensor;

  /// Season filter for the watch-page episode list. Null = all seasons; a
  /// new episode resets it so the list always opens on what is playing.
  int? _watchSeason;

  bool get _watchPageEnabled =>
      !sl<AppMode>().isTv && (!Platform.isAndroid || _chosenPlayer.isEmpty);

  /// Live frames for the watch-page ambient glow. Sampled slowly from the
  /// playing texture (a blurred backdrop needs no frame rate), only while
  /// the page is visible, never in background.
  Timer? _ambientTimer;
  Timer? _ambientSeekDebounce;
  Duration? _ambientTimerInterval;
  final StreamController<Uint8List?> _ambientFrames =
      StreamController<Uint8List?>.broadcast();

  /// Set once a glow color is up. A paused frame never changes, so there is
  /// nothing new to sample — sampling only runs while the picture moves.
  bool _ambientGlowReady = false;
  bool _ambientForceSample = false;
  bool _ambientSamplingInFlight = false;

  /// Permanent give-up kept killing the glow when the player was just slow
  /// to produce its first frame. Now misses only back the sampler off for
  /// a minute instead — slow sources still get their glow eventually.
  int _ambientSkip = 0;
  int _ambientMisses = 0;
  int _ambientEp = -1;
  int _ambientFirstFrameEp = -1;

  bool _isLandscape = false;
  bool _appResumed = true;
  AmbientEdgeColors? _lastAmbientColors;

  bool get _isLandscapeAmbientActive => shouldShowLandscapeAmbient(
    ambientEnabled: sl<PlaybackPrefs>().ambientLandscape,
    isTv: sl<AppMode>().isTv,
    isWatchPage: _presentation == PlayerPresentation.watchPage,
    portraitMode: _portraitMode,
    isLandscape: _isLandscape,
    inPip: _inPip,
    docked: _docked,
    appResumed: _appResumed,
    fit: _fits[_fitIndex].$1,
  );

  bool get _shouldSampleAmbient =>
      _ready &&
      _appResumed &&
      !_inPip &&
      !_docked &&
      ((_presentation == PlayerPresentation.watchPage &&
              sl<PlaybackPrefs>().ambientPlayer) ||
          _isLandscapeAmbientActive);

  Duration get _desiredAmbientInterval => _isLandscapeAmbientActive
      ? kLandscapeAmbientInterval
      : const Duration(seconds: 6);

  void _syncAmbientSampler() {
    if (!_shouldSampleAmbient) {
      _stopAmbientSampler();
      return;
    }
    final interval = _desiredAmbientInterval;
    if ((_ambientTimer?.isActive ?? false) &&
        _ambientTimerInterval == interval) {
      return;
    }
    if (_isLandscapeAmbientActive) _ambientForceSample = true;
    _startAmbientSampler();
  }

  void _triggerImmediateAmbientSample({bool force = true}) {
    if (!mounted || !_shouldSampleAmbient) return;
    if (force) _ambientForceSample = true;
    unawaited(_sampleAmbientFrame());
  }

  void _triggerSeekAmbientSample() {
    if (!mounted || !_shouldSampleAmbient) return;
    _ambientSeekDebounce?.cancel();
    _ambientSeekDebounce = Timer(const Duration(milliseconds: 150), () {
      if (mounted) _triggerImmediateAmbientSample();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _appResumed) return;
    if (mounted) {
      setState(() => _appResumed = resumed);
    } else {
      _appResumed = resumed;
    }
    _syncAmbientSampler();
  }

  void _startAmbientSampler() {
    final interval = _desiredAmbientInterval;
    if (!_shouldSampleAmbient ||
        ((_ambientTimer?.isActive ?? false) &&
            _ambientTimerInterval == interval)) {
      return;
    }
    _stopAmbientSampler();
    _ambientTimerInterval = interval;
    _ambientTimer = Timer.periodic(interval, (_) {
      _sampleAmbientFrame();
    });
    _sampleAmbientFrame();
  }

  void _stopAmbientSampler() {
    _ambientTimer?.cancel();
    _ambientTimer = null;
    _ambientSeekDebounce?.cancel();
    _ambientSeekDebounce = null;
    _ambientTimerInterval = null;
  }

  Future<void> _sampleAmbientFrame() async {
    if (!mounted || !_shouldSampleAmbient || _ambientSamplingInFlight) {
      return;
    }
    if (_ambientEp != _c.state.currentIndex) {
      _ambientEp = _c.state.currentIndex;
      _ambientMisses = 0;
      _ambientSkip = 0;
    }
    final forced = _ambientForceSample;
    _ambientForceSample = false;
    // Paused with a glow up: the frame is frozen, sampling it again only
    // burns battery for identical bytes (unless a seek/rotation just landed).
    if (!_c.player.state.playing && _ambientGlowReady && !forced) return;
    if (!forced && _ambientSkip > 0) {
      _ambientSkip--;
      return;
    }
    if (!forced && _ambientMisses >= 3) {
      // No readable frame three times in a row — back off a minute and
      // try again instead of giving up for the whole episode.
      _ambientMisses = 0;
      _ambientSkip = 10;
      return;
    }
    _ambientSamplingInFlight = true;
    final sw = Stopwatch()..start();
    try {
      final bytes = await _c.player.screenshot();
      sw.stop();
      if (!mounted) return;
      if (bytes == null || bytes.isEmpty) {
        _ambientMisses++;
        AppLogger.instance.log(
          '[watch-ambient] frame missed (${_ambientMisses}x) — '
          'hw buffers often unreadable, stills carry the glow',
        );
        return;
      }
      if (_isLandscapeAmbientActive) {
        if (sw.elapsedMilliseconds > 100) _ambientSkip = 1;
      } else {
        if (sw.elapsedMilliseconds > 800) _ambientSkip = 2;
      }
      _ambientMisses = 0;
      _ambientGlowReady = true;
      if (!_ambientFrames.isClosed) _ambientFrames.add(bytes);
    } catch (e) {
      if (!mounted) return;
      _ambientMisses++;
      AppLogger.instance.log('[watch-ambient] frame error: $e');
    } finally {
      _ambientSamplingInFlight = false;
    }
  }

  void _applyPlayerSystemUi() {
    final watchPage =
        _watchPageEnabled && _presentation == PlayerPresentation.watchPage;
    SystemChrome.setEnabledSystemUIMode(
      watchPage ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
    );
    if (watchPage) {
      SystemChrome.setSystemUIOverlayStyle(
        const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          statusBarBrightness: Brightness.dark,
        ),
      );
    }
  }

  void _enterFullscreen({bool fromRotation = false, bool portrait = false}) {
    if (!fromRotation) _followSensor = false;
    _lastOrientation = MediaQuery.orientationOf(context);
    setState(() {
      _duration = _c.player.state.duration;
      _portraitMode = portrait;
      _presentation = PlayerPresentation.fullscreen;
    });
    _syncAmbientSampler();
    _applyPlayerSystemUi();
    // Fullscreen holds the saved orientation, or follows the sensor.
    unawaited(_lockOrientation());
  }

  void _enterWatchPage({bool fromRotation = false}) {
    if (!fromRotation) _followSensor = false;
    _lastOrientation = MediaQuery.orientationOf(context);
    setState(() => _presentation = PlayerPresentation.watchPage);
    _portraitMode = true;
    _syncAmbientSampler();
    _applyPlayerSystemUi();
    unawaited(_lockOrientation());
  }

  /// Physical orientation the last presentation decision was made for. Manual
  /// switches record it so the sensor hook below doesn't flip straight back.
  Orientation? _lastOrientation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = MediaQuery.orientationOf(context);
    _isLandscape = current == Orientation.landscape;
    // The remote 'Play on TV' form stays portrait with no player behind it.
    if (_remotePlayback || !_watchPageEnabled || _docked) {
      _syncAmbientSampler();
      return;
    }
    if (_lastOrientation == null) {
      _applyInitialPresentation(current);
      return;
    }
    final next = rotationPresentation(
      last: _lastOrientation,
      current: current,
      presentation: _presentation,
      portraitFullscreen: _isPortraitFullscreen,
    );
    _lastOrientation = current;
    if (next == PlayerPresentation.watchPage) {
      _enterWatchPage(fromRotation: true);
    } else if (next == PlayerPresentation.fullscreen) {
      _enterFullscreen(fromRotation: true);
    } else {
      _syncAmbientSampler();
    }
  }

  /// Opening layout and orientation for the in-app player, set up once.
  void _applyInitialPresentation(Orientation current) {
    _lastOrientation = current;
    final initial = initialPresentation(
      isTv: false,
      orientation: sl<PlaybackPrefs>().playerOrientation,
      isLandscape: current == Orientation.landscape,
    );
    _presentation = initial;
    _applyPlayerSystemUi();
    if (initial == PlayerPresentation.watchPage) {
      _portraitMode = true;
      _syncAmbientSampler();
      unawaited(_lockOrientation());
    } else {
      _syncAmbientSampler();
      _applyOrientationWhenCovered();
    }
  }

  /// Leaves the remote 'Play on TV' form and plays here instead.
  void _watchRemoteOnPhone() {
    RemoteSession.instance.setRemoteMode(false);
    setState(() => _remotePlayback = false);
    _startLocalPlayback();
    // didChangeDependencies skipped this while the remote form was up.
    if (_watchPageEnabled && !_docked && _lastOrientation == null) {
      _applyInitialPresentation(MediaQuery.orientationOf(context));
    }
  }

  /// Fullscreen Back lands on the watch page instead of leaving the player;
  /// the page's own Back uses the normal close guard.
  void _handlePlayerBack() {
    if (_watchPageEnabled && _presentation == PlayerPresentation.fullscreen) {
      _enterWatchPage();
      return;
    }
    Navigator.of(context).maybePop();
  }

  /// Sends the chosen episode to the TV ('openFromPhone' with title, source,
  /// episode number/season, category and resume position), then polls the
  /// remote playback state for up to ~60 s and swaps to the Remote screen
  /// once the TV plays it. Errors land in [_remoteError].
  Future<void> _sendRemotePlayback() async {
    if (_sendingToTv || !mounted) return;
    setState(() {
      _sendingToTv = true;
      _remoteError = null;
    });
    final remote = RemoteSession.instance;
    try {
      if (!remote.connected) await remote.reconnect();
      if (!remote.connected)
        throw StateError('Open the Remote tab and connect your TV first.');
      var episodes = widget.episodes;
      if (episodes.isEmpty && widget.episodesResolver != null)
        episodes = await widget.episodesResolver!();
      if (episodes.isEmpty) throw StateError('No episodes are available.');
      var index = widget.startIndex.clamp(0, episodes.length - 1);
      if (widget.resumeEpisodeId != null) {
        final match = episodes.indexWhere(
          (e) =>
              e.id == widget.resumeEpisodeId ||
              e.number == widget.resumeEpisodeNumber,
        );
        if (match >= 0) index = match;
      }
      final episode = episodes[index];
      // The TV takes over, so stop any mini-player still playing here.
      await PhoneNativePlayer.closeDockedPlayback();
      dockedPlayer.value?.onClose();
      final result = await remote.command('openFromPhone', {
        'title': widget.showTitle ?? '',
        'sourceId': widget.sourceId,
        if (widget.showUrl?.startsWith('zm://') == true)
          'canonical': widget.showUrl,
        'number': episode.number,
        'season': episode.season,
        'category': widget.category,
        'positionMs': widget.resumePosition.inMilliseconds,
      });
      for (var attempt = 0; attempt < 120 && mounted; attempt++) {
        final state = remote.playback.value;
        if (state['active'] == true &&
            state['title'] == result['title'] &&
            state['episodeIndex'] == result['index'] &&
            state['buffering'] != true) {
          if (mounted)
            Navigator.of(context).pushReplacement(
              MaterialPageRoute<void>(
                builder: (_) => const CompanionSettingsScreen(),
              ),
            );
          return;
        }
        if (state['playbackError'] != null)
          throw StateError(state['playbackError'].toString());
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      throw StateError(
        'The TV is still loading. Check the Remote tab for its status.',
      );
    } catch (e) {
      if (mounted)
        setState(
          () => _remoteError = e.toString().replaceFirst('Bad state: ', ''),
        );
    } finally {
      if (mounted) setState(() => _sendingToTv = false);
    }
  }

  /// Follow the device sensor instead of locking, when the saved default is
  /// 'system'. The ⟳ button still locks to one side for the session.
  StreamSubscription<dynamic>? _orientationTurns;
  bool _followSensor = sl<PlaybackPrefs>().playerOrientation == 'system';

  /// The orientation this player holds right now. Single source of truth: the
  /// screen pins orientation in more than one place (open, and either side of
  /// the Settings trip), and hardcoding landscape at each of them is what would
  /// throw you back to landscape after a detour.
  List<DeviceOrientation> get _orientationLock => sl<AppMode>().isTv
      ? const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]
      : _followSensor
      ? DeviceOrientation.values
      : PlaybackPrefs.orientationLockFor(
          _portraitMode ? 'portrait' : 'landscape',
        );

  static const MethodChannel _deviceChannel = MethodChannel(
    'com.spyou.watch_app/device',
  );

  /// Applies [_orientationLock]. Flutter turns "landscape left + right" into
  /// USER_LANDSCAPE, which obeys the phone's Auto-rotate toggle, so with it off
  /// the player never flips to the other landscape side. On a phone in plain
  /// landscape we then ask Android for SENSOR_LANDSCAPE, like the Android
  /// player, so it flips either way.
  Future<void> _lockOrientation() async {
    await SystemChrome.setPreferredOrientations(_orientationLock);
    // Re-read after the await: a later call (portrait toggle, closing the
    // player) may have changed the lock, and must not be overridden here.
    final lock = _orientationLock;
    final bothLandscapes =
        lock.length == 2 &&
        lock.contains(DeviceOrientation.landscapeLeft) &&
        lock.contains(DeviceOrientation.landscapeRight);
    if (!mounted ||
        !Platform.isAndroid ||
        sl<AppMode>().isTv ||
        !bothLandscapes) {
      return;
    }
    try {
      await _deviceChannel.invokeMethod<void>('sensorLandscape');
    } catch (_) {
      // Older native build: keep Flutter's landscape lock as it was.
    }
  }

  /// Manual layout changes hold that orientation for this session.
  /// The saved orientation preference is unchanged.
  void _toggleOrientation() {
    if (_watchPageEnabled) {
      if (_presentation == PlayerPresentation.fullscreen) {
        _enterWatchPage();
      } else {
        _enterFullscreen();
      }
      _bumpControls();
      return;
    }
    setState(() {
      _followSensor = false;
      _portraitMode = !_portraitMode;
    });
    _syncAmbientSampler();
    unawaited(_lockOrientation());
    _bumpControls();
  }

  /// Prevents the initial orientation request from being applied twice.
  bool _orientationApplied = false;

  void _applyOrientation() {
    if (_orientationApplied || !mounted || _docked) return;
    _orientationApplied = true;
    unawaited(_lockOrientation());
  }

  /// Apply orientation after the opening transition so its snapshot cannot
  /// bleed into the player while Android animates the turn.
  ///
  /// Android takes a snapshot of the window when a rotation is requested and
  /// composites it into the rotation animation. Asking from initState means
  /// that snapshot is the screen we came from, at full opacity, and it gets
  /// drawn mixed into this player for as long as the animation runs. That is
  /// about 17ms on Android 14, too fast to see; on Android 17 it is about
  /// 350ms and reads as two screens at once.
  ///
  /// So wait for this player to be the only thing on screen. It fades in over
  /// `Interval(0.0, 0.75)` of the transition (see
  /// [FadeForwardsPageTransitionsBuilder]), and it is opaque black behind its
  /// video, so past that point nothing underneath contributes to the frame.
  ///
  /// Measured on Android 17, not assumed: at 0.3 the screen behind was still
  /// fully drawn with this player faint on top of it, which is the bug itself.
  /// The outgoing page does not fade here — that only happens through a
  /// delegated transition, which this route does not get.
  void _applyOrientationWhenCovered() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final opening = ModalRoute.of(context)?.animation;
      if (opening == null || opening.status == AnimationStatus.completed) {
        _applyOrientation();
        return;
      }
      void turnOnceCovered() {
        if (opening.value < 0.8) return;
        opening.removeListener(turnOnceCovered);
        _applyOrientation();
      }

      opening.addListener(turnOnceCovered);
      // If that value never arrives — the transition is interrupted, the route
      // is swapped underneath us — the player would sit in portrait for good,
      // which is worse than the thing this avoids.
      Future.delayed(const Duration(milliseconds: 600), _applyOrientation);
    });
  }

  Future<void> _initAfterClosingDock() async {
    // This State may have been created during a build of the navigator.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await PhoneNativePlayer.closeDockedPlayback();
    final dock = dockedPlayer.value;
    if (dock != null) {
      dock.onClose();
      await WidgetsBinding.instance.endOfFrame;
      await playerRouteTeardownBarrier.waitUntilIdle();
    }
    if (mounted) _initInApp();
  }

  void _initInApp() {
    if (Platform.isAndroid && sl<AppMode>().isTv && _remoteHook == null) {
      _remoteHook = _ScreenRemotePlayer(this);
      TvRemotePlayers.register(_remoteHook!);
    }
    _routeTeardownLease ??= playerRouteTeardownBarrier.acquire();
    if (!_watchPageEnabled) _applyOrientationWhenCovered();
    _applyPlayerSystemUi();
    // Wake-lock is bound to playback in _startSession, once the player exists.
    // The volume swipe sets the real system volume; hide the OS volume bar so
    // only our own HUD shows (CloudStream draws its own too). Restored on exit.
    if (_gesturesEnabled) {
      FlutterVolumeController.updateShowSystemUI(false);
    }
    _setupPip();
    // Cast state listener — wired here so it is active even before the episode
    // list resolves. The callbacks are guarded on _ready (session built) and on
    // state.active != null, so they are always safe to call.
    _prevCastState = sl<CastController>().state;
    sl<CastController>().removeListener(_onCastStateChanged); // idempotent
    sl<CastController>().addListener(_onCastStateChanged);
    if (widget.episodesResolver != null && widget.episodes.isEmpty) {
      _resolveThenStart(); // instant nav: resolve behind the branded loader
    } else {
      _startSession(widget.episodes, widget.startIndex);
    }
  }

  // Enable the wake-lock while playing/buffering, release it on pause. Only
  // toggles on an actual change so it never spams the platform channel, and
  // respects the keepScreenOn pref (off → never held).
  void _syncWakelock() {
    final want =
        sl<PlaybackPrefs>().keepScreenOn &&
        (_c.player.state.playing || _c.player.state.buffering);
    if (want == _wakelockOn) return;
    _wakelockOn = want;
    if (want) {
      WakelockPlus.enable();
    } else {
      WakelockPlus.disable();
    }
  }

  // ── Chromecast handoff / disconnect-resume ────────────────────────────────

  void _onCastStateChanged() {
    if (!mounted) return;
    final castCtrl = sl<CastController>();
    final newState = castCtrl.state;
    final prev = _prevCastState;
    _prevCastState = newState;

    if (!_ready) return; // session not built yet; nothing to pause/resume

    // --- Handoff: local → cast ---
    if (newState == CastState.connected && prev != CastState.connected) {
      final active = _c.state.active;
      if (active == null) return;
      if (_c.player.state.playing) _c.player.pause(); // pause local mpv first
      _castHandoff(active); // async: start proxy → load onto the receiver
      if (mounted) setState(() {}); // show the "Casting to <TV>" panel
      return;
    }

    // --- Disconnect-resume: cast → local ---
    if (prev == CastState.connected && newState != CastState.connected) {
      sl<CastProxyServer>().stop(); // tear down the LAN proxy
      final resumePos = castCtrl.position;
      if (resumePos > Duration.zero) _c.seekTo(resumePos);
      _c.player.play();
      if (mounted) setState(() {}); // restore the normal player UI
      return;
    }

    // ProgressListener ticks ~1s while playing so resume keeps up.
    if (newState == CastState.connected) {
      _c.syncExternalProgress(castCtrl.position, castCtrl.duration);
    }
  }

  /// Route the current stream through the on-device proxy so the Chromecast
  /// can fetch header-locked HLS (Referer / UA / cookies the Cast receiver
  /// can't send itself), then load it onto the receiver at the current
  /// position. Falls back to the direct URL when no LAN proxy is available —
  /// casting then works only for un-protected streams.
  Future<void> _castHandoff(VideoSource active) async {
    final castCtrl = sl<CastController>();
    final proxy = sl<CastProxyServer>();
    // Prefer the TV's clock once a session is live (source/caption recast).
    final startAt = castCtrl.position > Duration.zero
        ? castCtrl.position
        : _c.currentPosition;
    final duration = castCtrl.duration > Duration.zero
        ? castCtrl.duration
        : _c.player.state.duration;
    // The proxy URL carries no extension, so send the real mime explicitly.
    final mime = castMimeFor(active.container, active.url);

    var url = active.url;
    try {
      final proxied = await proxy.serve(active.url, active.headers);
      if (proxied != null) url = proxied;
    } catch (_) {
      // Proxy failed to start — fall through with the direct URL.
    }
    if (!mounted) return;

    // One VTT track, or none. DMR rejects SRT/ASS/untyped tracks with
    // Invalid Request / 2001; the proxy converts SRT → VTT.
    final chosen = _matchCastSub(active.subtitles);
    _castSubtitle = chosen;
    final tracks = <Subtitle>[];
    if (chosen != null && canCastSubtitle(chosen)) {
      final proxiedSub = proxy.proxify(chosen.url);
      tracks.add(
        Subtitle(
          url: proxiedSub ?? chosen.url,
          lang: chosen.lang,
          label: chosen.label,
          format: 'vtt',
        ),
      );
    }

    castCtrl.loadCurrent(
      url: url,
      container: active.container,
      mime: mime,
      // Headers are injected by the proxy now (the native side ignores them).
      title: widget.showTitle,
      poster: widget.cover,
      subtitles: tracks,
      startAt: startAt,
      duration: duration,
      hlsSegmentFormat: proxy.lastHlsSegmentFormat,
      hlsVideoSegmentFormat: proxy.lastHlsVideoSegmentFormat,
    );
  }

  /// Soft-sub intended for the receiver, rematched after a source change.
  Subtitle? _matchCastSub(List<Subtitle> list) {
    final want = _castSubtitle;
    if (want == null) return null;
    for (final s in list) {
      if (s.url == want.url) return s;
    }
    for (final s in list) {
      if (s.lang == want.lang) return s;
    }
    return want;
  }

  /// Re-send the active stream after the user picks a source or caption.
  Future<void> _maybeRecast() async {
    final castCtrl = sl<CastController>();
    if (castCtrl.state != CastState.connected) return;
    final active = _c.state.active;
    if (active == null) return;
    if (_c.player.state.playing) _c.player.pause();
    await _castHandoff(active);
  }

  // ── Picture-in-Picture ────────────────────────────────────────────────────

  /// Detect PiP support (Android only), then arm auto-PiP on app-leave and
  /// track the PiP status so the UI can collapse to video-only inside the
  /// floating window. Best-effort — any failure just leaves PiP disabled.
  Future<void> _setupPip() async {
    if (Platform.isIOS && !sl<AppMode>().isTv) {
      try {
        final supported = await _iosPipChannel.invokeMethod<bool>('supported');
        if (mounted && supported == true) setState(() => _pipSupported = true);
      } on PlatformException {
        // PiP is optional on this device.
      } on MissingPluginException {
        // This host has no iOS PiP bridge.
      }
      return;
    }
    if (!Platform.isAndroid) return;
    try {
      final available = await _floating.isPipAvailable;
      if (!mounted || !available) return;
      setState(() => _pipSupported = true);
      _pipSub = _floating.pipStatusStream.listen((status) {
        if (!mounted) return;
        final inPip = status == PiPStatus.enabled;
        if (inPip != _inPip) {
          debugPrint(
            '[pip] ${inPip ? 'entered' : 'left'} · '
            'ep=${_c.state.currentIndex} '
            'pos=${_c.player.state.position.inSeconds}s',
          );
          setState(() => _inPip = inPip);
          _syncAmbientSampler();
          if (!inPip && _docked) {
            SystemChrome.setPreferredOrientations(const [
              DeviceOrientation.portraitUp,
            ]);
          }
        }
        // Re-push on entry. The stream listeners below only fire on CHANGE,
        // and playback usually starts before this async setup finishes — so
        // the playing stream has already emitted and won't again, leaving the
        // window's icon stuck at whatever the first read happened to catch.
        // This is the one moment the icon is definitely about to be seen.
        if (inPip) _pushPipState();
      });
      // Arm auto-PiP-on-leave natively (works on Android 8.0+, unlike the
      // plugin's OnLeavePiP which needs 12+) — gated by the Playback setting.
      // The manual PiP button is unaffected by this toggle.
      await _pipChannel.invokeMethod('setAutoPip', sl<PlaybackPrefs>().autoPip);

      // The PiP window's own buttons come back up this channel. They call the
      // same controller methods the on-screen transport does — no separate
      // playback path, nothing here changes how the player itself behaves.
      _pipChannel.setMethodCallHandler((call) async {
        if (!mounted) return null;
        switch (call.method) {
          case 'play_pause':
            _c.togglePlay();
          case 'rewind':
            _c.seekBy(const Duration(seconds: -10));
          case 'forward':
            _c.seekBy(const Duration(seconds: 10));
          case 'dismissed':
            if (_ready) await _c.player.pause();
        }
        return null;
      });

      _pushPipState();
      _pipStateSubs.addAll([
        _c.player.stream.playing.listen((_) => _pushPipState()),
        // Fires on the first decoded frame and on every source/quality switch,
        // so the window re-sizes when the video actually changes shape.
        _c.player.stream.height.listen((_) => _pushPipState()),
      ]);
    } catch (_) {
      /* PiP just stays off */
    }
  }

  /// Hand the PiP window the current playback state and video size.
  ///
  /// Android bakes the play/pause icon into the window's action list, so there
  /// is no way to update a single button — the whole set has to be rebuilt and
  /// re-sent. The size rides along on the same call, which is what lets the
  /// window match the real aspect instead of assuming 16:9.
  void _pushPipState() {
    if (!mounted || !_pipSupported || !_ready) return;
    _pipChannel
        .invokeMethod('setState', {
          'playing': _c.player.state.playing,
          'width': _c.player.state.width ?? 0,
          'height': _c.player.state.height ?? 0,
        })
        .catchError((_) => null);
  }

  /// Enter PiP immediately (the player's PiP button).
  Future<void> _enterPip() async {
    if (!_pipSupported) return;
    if (Platform.isIOS) {
      if (!_ready) return;
      final id = _c.player.textureId;
      if (id == null) return;
      _iosPipChannel.setMethodCallHandler((call) async {
        if (!mounted) return;
        if (call.method == 'setPlaying' && call.arguments is bool) {
          if (_c.player.state.playing != call.arguments) _c.togglePlay();
        } else if (call.method == 'skip') {
          final seconds = call.arguments;
          if (seconds is num && seconds.isFinite) {
            _c.seekBy(Duration(milliseconds: (seconds * 1000).round()));
          }
        } else if (call.method == 'stopped') {
          await _iosPipPlaying?.cancel();
          _iosPipPlaying = null;
        }
      });
      try {
        final started = await _iosPipChannel.invokeMethod<bool>('start', {
          'textureId': id,
          'playing': _c.player.state.playing,
        });
        if (mounted && started == true) {
          await _iosPipPlaying?.cancel();
          _iosPipPlaying = _c.player.stream.playing.listen((playing) {
            _iosPipChannel
                .invokeMethod<void>('playing', playing)
                .catchError((_) {});
          });
        }
      } on PlatformException {
        // Playback can continue in the watch page.
      }
      return;
    }
    try {
      await _floating.enable(
        const ImmediatePiP(aspectRatio: Rational.landscape()),
      );
    } catch (_) {}
  }

  bool _docked = false;

  /// Set while the page reopens from the mini player so it can animate out
  /// of the dock; cleared after that first frame.
  bool _restoredFromDock = false;

  /// Back asks the watch page to minimize with its own morph.
  final _minimizeRequests = ValueNotifier<int>(0);

  bool get _supportsMinimize =>
      (Platform.isAndroid || Platform.isIOS) &&
      !sl<AppMode>().isTv &&
      sl<PlaybackPrefs>().inAppMiniPlayer &&
      ModalRoute.of(context) is EpisodePlayerRoute;

  VoidCallback? get _minimizeAction =>
      _supportsMinimize && _ready && !_inPip && _c.state.active != null
      ? _minimize
      : null;

  /// [morphed]: the watch page already carried the video to the dock's spot,
  /// so the mini player appears there as-is instead of fading in.
  void _minimize({bool morphed = false}) {
    final route = ModalRoute.of(context);
    if (route is! EpisodePlayerRoute ||
        !route.isCurrent ||
        !_ready ||
        _c.state.active == null ||
        _inPip) {
      return;
    }
    final labels = context.l10n;
    route.dock((video, restore) {
      setState(() => _docked = true);
      _stopAmbientSampler();
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      return InAppMiniPlayer(
        video: video,
        entranceReady: morphed ? null : _c.player.firstFrame,
        playing: _c.player.state.playing,
        playingChanges: _c.player.stream.playing,
        systemPipChanges: Platform.isAndroid && _pipSupported
            ? _floating.pipStatusStream.map(
                (status) => status == PiPStatus.enabled,
              )
            : null,
        playPauseLabel: _c.player.state.playing ? labels.pause : labels.play,
        playLabel: labels.play,
        pauseLabel: labels.pause,
        closeLabel: labels.close,
        restoreLabel: labels.openingLayoutFullscreen,
        onTogglePlayback: _c.togglePlay,
        onClose: _leavePlayer,
        onRestore: () {
          _lastOrientation = MediaQuery.orientationOf(context);
          setState(() {
            _docked = false;
            _restoredFromDock = true;
          });
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _restoredFromDock = false,
          );
          _orientationApplied = false;
          if (_presentation == PlayerPresentation.fullscreen) {
            _applyOrientationWhenCovered();
          }
          _syncAmbientSampler();
          _applyPlayerSystemUi();
          restore();
        },
      );
    });
  }

  /// Open the native ExoPlayer activity, then leave this screen. Source errors
  /// stay in that player so the user can retry or go back.
  ///
  /// Uses the very player the TV build ships ([launchTvPlayback] →
  /// TvPlayerActivity): a separate Activity with its own SurfaceView, so there
  /// is no media_kit, no libmpv and no Flutter platform view involved. It
  /// carries resume, history, the episode list, the server picker and
  /// subtitles, so switching to it gives up far less than embedding a view
  /// here would.
  ///
  /// Runs INSTEAD of [_initInApp], never after it: that builds a [PlayerCubit]
  /// whose constructor makes a media_kit `Player`, which is exactly what throws
  /// on a device where libmpv never loaded.
  ///
  /// A launch failure is reported here; playback failures are handled by the
  /// native player's retry screen.
  Future<void> _launchExoThenPop() async {
    try {
      var eps = widget.episodes;
      if (eps.isEmpty && widget.episodesResolver != null) {
        eps = await widget.episodesResolver!();
      }
      if (eps.isEmpty) throw StateError('no episodes');
      var idx = widget.startIndex;
      if (widget.resumeEpisodeId != null) {
        var i = eps.indexWhere((e) => e.id == widget.resumeEpisodeId);
        if (i < 0 && widget.resumeEpisodeNumber != null) {
          i = eps.indexWhere((e) => e.number == widget.resumeEpisodeNumber);
        }
        if (i >= 0) idx = i;
      }
      if (!mounted) return;
      final opened = await launchPhonePlayback(
        context: context,
        sourceId: widget.sourceId,
        episodes: eps,
        startIndex: idx.clamp(0, eps.length - 1),
        resume: widget.resume,
        resolveSources: widget.resolveSources,
        resolveDownloadedSources: widget.resolveDownloadedSources,
        pollSources: widget.pollSources,
        resumePosition: widget.resumePosition.inMilliseconds,
        peek: widget.peek,
        showUrl: widget.showUrl,
        downloadShowId: widget.downloadShowId,
        allowDownloads: !widget.localOnly,
        showTitle: widget.showTitle,
        showDescription: widget.showDescription,
        cover: widget.cover,
        coverHeaders: widget.coverHeaders,
        loadingArtwork: widget.loadingBackdrop,
        loadingLogo: _loadingLogo,
        category: widget.category ?? 'sub',
        availableCategories: widget.availableCategories,
        history: widget.history,
        initialSource: widget.initialSource,
        malId: widget.malId,
        scrobbleTitle: widget.scrobbleTitle,
        tmdbId: widget.tmdbId,
        tmdbIsTv: widget.tmdbIsTv,
        imdbId: widget.imdbId,
        isMovie: widget.isMovie,
        // Passed untoggled: the handler yields torrents to mpv even with the
        // auto-switch toggle off (native can never play them); everything
        // else still needs the toggle. See tryOtherPlayer.
        engineFallback: _engineFallback,
        mpvEngine: _nativeMpv,
        forceInitialResume: widget.engineRecovery,
        onEngineFallback: (failure) => _nativeEngineFailure = failure,
        cardHandoff: widget.cardHandoff,
        onDocked: () {
          if (!mounted) return null;
          final route = ModalRoute.of(context);
          return route is EpisodePlayerRoute ? route.detachForDock() : null;
        },
        onMinimizing: (reveal) {
          if (!mounted) return;
          final route = ModalRoute.of(context);
          if (route is EpisodePlayerRoute) route.revealBehind(reveal);
        },
      );
      final failure = _nativeEngineFailure;
      if (mounted && failure != null) {
        await _replacePlayerEngine(
          // From the mpv screen the "other player" is ExoPlayer, and the reverse.
          engine: _nativeMpv ? PlaybackEngine.nativePlayer : PlaybackEngine.mpv,
          episodes: failure.episodes,
          index: failure.index,
          source: failure.source,
          position: failure.position,
          category: failure.category,
        );
        return;
      }
      if (!opened) {
        if (await _recoverUnavailableNative()) return;
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.androidPlayerUnavailable)),
        );
        _leavePlayer();
        return;
      }
      _leavePlayer();
    } catch (e, st) {
      AppLogger.instance.logError(e, st);
      if (await _recoverUnavailableNative()) return;
      if (!mounted) return;
      Navigator.of(context).maybePop();
    }
  }

  Future<bool> _recoverUnavailableNative() async {
    final source = widget.initialSource;
    final index = widget.startIndex;
    // The native mpv screen failing to open must not recover into itself.
    if (!mounted ||
        _nativeMpv ||
        !widget.engineRecovery ||
        !_canTryOtherPlayer ||
        source == null ||
        source.isDrm ||
        isTorrentUrl(source.url) ||
        index < 0 ||
        index >= widget.episodes.length) {
      return false;
    }
    _engineFallback.next(
      enabled: true,
      failedEngine: PlaybackEngine.nativePlayer,
      episodeUrl: widget.episodes[index].url,
      category: widget.category ?? 'sub',
      source: source,
    );
    await _replacePlayerEngine(
      engine: PlaybackEngine.mpv,
      episodes: widget.episodes,
      index: index,
      source: source,
      position: widget.resumePosition,
      category: widget.category ?? 'sub',
    );
    return true;
  }

  Future<bool> _onMpvSourceFailure(
    VideoSource source,
    Duration position,
  ) async {
    if (!mounted || _switchingEngine || !_canTryOtherPlayer) return false;
    final target = _engineFallback.next(
      enabled: true,
      failedEngine: PlaybackEngine.mpv,
      episodeUrl: _c.currentEpisode.url,
      category: _c.activeCategory,
      source: source,
    );
    if (target == null) return false;
    await _replacePlayerEngine(
      engine: target,
      episodes: _c.episodes,
      index: _c.state.currentIndex,
      source: source,
      position: position,
      category: _c.activeCategory,
    );
    return true;
  }

  Future<void> _replacePlayerEngine({
    required PlaybackEngine engine,
    required List<Episode> episodes,
    required int index,
    required VideoSource source,
    required Duration position,
    required String category,
  }) async {
    if (!mounted || _switchingEngine) return;
    _switchingEngine = true;
    _engineTeardown = Completer<void>();
    widget.onEngineChange?.call(engine, (
      episodes: episodes,
      index: index,
      source: source,
      position: position,
      category: category,
    ), _engineTeardown!.future);
  }

  /// Manual switch back to the native player from mpv. Only for sources the
  /// native engine can actually open — a torrent or DRM stays in mpv.
  bool get _canSwitchToNative {
    final active = _c.state.active;
    return widget.onEngineChange != null &&
        Platform.isAndroid &&
        !sl<AppMode>().isTv &&
        active != null &&
        !active.isDrm &&
        !isNativeBlockedTorrent(active);
  }

  Future<void> _switchToNativePlayer() async {
    final source = _c.state.active;
    if (!mounted || _switchingEngine || source == null || !_canSwitchToNative) {
      return;
    }
    await _replacePlayerEngine(
      engine: PlaybackEngine.nativePlayer,
      episodes: _c.episodes,
      index: _c.state.currentIndex,
      source: source,
      position: _c.player.state.position,
      category: _c.activeCategory,
    );
  }

  Future<void> _launchExternalThenPop() async {
    try {
      var eps = widget.episodes;
      if (eps.isEmpty && widget.episodesResolver != null) {
        eps = await widget.episodesResolver!();
      }
      if (eps.isEmpty) throw StateError('no episodes');
      var idx = widget.startIndex;
      if (widget.resumeEpisodeId != null) {
        var i = eps.indexWhere((e) => e.id == widget.resumeEpisodeId);
        if (i < 0 && widget.resumeEpisodeNumber != null) {
          i = eps.indexWhere((e) => e.number == widget.resumeEpisodeNumber);
        }
        if (i >= 0) idx = i;
      }
      final ep = eps[idx.clamp(0, eps.length - 1)];
      final sources =
          stremioSeedSources(widget.sourceId, widget.initialSource) ??
          await widget.resolveSources(ep.url);
      final prefer = widget.category == 'dub' ? AudioKind.dub : AudioKind.sub;
      final src = pickDefault(sources, prefer: prefer);
      if (src == null) throw StateError('no source');
      // A torrent can't be handed to an external player as a magnet — stream it
      // through our engine via the in-app player instead.
      if (isTorrentUrl(src.url)) {
        _initInApp();
        if (mounted) setState(() {});
        return;
      }
      // Header-gated source + a player that can't forward headers. Two cases:
      //  • DASH (.mpd): our proxy only rewrites HLS and external players can't do
      //    header-gated DASH → play in the built-in player (mpv handles it).
      //  • otherwise (remote HLS, or an extractor's own localhost proxy): hand
      //    the player our localhost proxy URL (no headers — the proxy injects
      //    them upstream).
      // Extractor-local URLs used to be passed through untouched, on the
      // assumption they were already header-injected. They aren't: those proxies
      // forward whatever UA called them, so mpv (source UA) played fine while VLC
      // (VLC/3.0.23) drew a 403 off Cloudflare and the extractor answered 500.
      // Fetching through our proxy puts the source UA back on the wire.
      // MX/Just Player (header-forwarding) and non-header-gated sources never
      // reach this branch — the unchanged direct hand-off below covers them.
      final extPkg = _chosenPlayer;
      var playUrl = src.url;
      var launchHeaders = src.headers ?? const <String, String>{};
      if (headerGatedButPlayerCant(src.headers, extPkg)) {
        if (isDashUrl(src.url)) {
          _initInApp(); // DASH → built-in (external can't do header-gated DASH)
          if (mounted) {
            setState(() {});
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(context.l10n.usingTheBuiltInPlayerForThisSource),
              ),
            );
          }
          return;
        }
        final local = await ExternalPlayer().proxyStreamUrl(
          src.url,
          src.headers!,
        );
        if (!mounted) return;
        if (local == null) {
          _initInApp(); // proxy unavailable → built-in (never a black screen)
          setState(() {});
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                context.l10n.thisSourceNeedsSpecialHeadersUsingBuiltIn,
              ),
            ),
          );
          return;
        }
        // Play the proxied URL; headers are injected upstream, so none are
        // needed on the intent (VLC/SPlayer ignore them anyway).
        playUrl = local;
        launchHeaders = const <String, String>{};
      }
      // External players give no progress callback and the in-app scrobbler
      // never runs for them — so scrobble the episode at hand-off (the only
      // reliable signal). Anime-gated + de-duped inside the service.
      final epNum = ep.number;
      if (epNum != null && epNum > 0 && epNum == epNum.truncateToDouble()) {
        sl<TrackerHub>().scrobble(
          malId: widget.malId,
          title: widget.scrobbleTitle,
          tmdbId: widget.tmdbId,
          tmdbIsTv: widget.tmdbIsTv,
          imdbId: widget.imdbId,
          episode: epNum.toInt(),
          season: ep.season,
          seasonEpisode: seasonEpisodeOf(widget.episodes, ep),
        );
      }
      final subs = src.subtitles
          .map(
            (s) => {
              'url': s.url,
              'name': s.label ?? s.lang,
              'default': s.isDefault.toString(),
            },
          )
          .toList();
      final title = [
        widget.showTitle,
        ep.title,
      ].whereType<String>().where((s) => s.isNotEmpty).join(' • ');
      final res = await ExternalPlayer().launch(
        url: playUrl,
        package: _chosenPlayer,
        title: title.isEmpty ? null : title,
        headers: launchHeaders,
        subtitles: subs,
        positionMs: 0,
      );
      if (!mounted) return;
      // If the player LAUNCHED, trust it — it took the stream. Many players
      // (VLC especially) open the video in their own task and return to us
      // immediately with no progress report, so `played` is NOT a reliable
      // failure signal; using it made the app spuriously fall back to the
      // built-in player (double playback) even while the external player was
      // playing fine. Only a genuine launch failure (not installed / no
      // activity) falls back to the built-in player.
      if (res.launched) {
        _leavePlayer();
      } else {
        _initInApp(); // not installed / no activity → built-in
        setState(() {});
      }
    } catch (_) {
      if (mounted) {
        _initInApp();
        setState(() {});
      }
    }
  }

  StreamSubscription<bool>? _completedSub;
  // Wake-lock bound to playback: screen stays on while playing OR buffering and
  // is released on pause, so a paused-and-forgotten player lets the screen time
  // out instead of burning battery at full brightness. Mirrors CloudStream.
  StreamSubscription<bool>? _playingSub;

  // Content-warnings card: asked for once per episode, when its first frame is up.
  StreamSubscription<int?>? _guideSub;
  List<ParentalWarning> _guide = const [];
  int _guideKey = 0;
  int _guideForIndex = -1;

  Future<void> _maybeShowGuide() async {
    final index = _c.state.currentIndex;
    if (_guideForIndex == index) return;
    _guideForIndex = index;
    // Anime has no IMDb entry; skip the lookup rather than guess.
    if (widget.malId != null ||
        widget.scrobbleTitle != null ||
        !sl<PlaybackPrefs>().parentalGuide) {
      return;
    }
    final found = await sl<ParentalGuideService>().warnings(
      imdbId: widget.imdbId,
      tmdbId: widget.tmdbId,
      isTv: !widget.isMovie,
    );
    if (!mounted || found.isEmpty || index != _c.state.currentIndex) return;
    setState(() {
      _guide = found;
      _guideKey++;
    });
  }

  StreamSubscription<bool>? _bufferingSub;
  bool _wakelockOn = false;

  // A DRM (clearkey CENC/DASH) source can't play in mpv, so the controller calls
  // this instead of opening it: open the ExoPlayer-backed [DrmPlayerScreen] (which
  // does clearkey natively) for this episode's sources, then leave this
  // never-played mpv screen. mpv itself is untouched — it just never opens a DRM url.
  bool _drmHandedOff = false;
  Future<void> _handoffToNativeDrm(VideoSource drm) async {
    if (_drmHandedOff)
      return; // _open can fire more than once (switch/failover)
    _drmHandedOff = true;
    await _c.player
        .pause(); // don't buffer the idle mpv player behind the DRM one
    if (!mounted) return;
    // push (NOT pushReplacement): keep this mpv screen alive underneath so its
    // dispose() — which resets phones to portrait — doesn't run mid-DRM-playback
    // and flip the DRM player out of landscape. It never opened media, so it's
    // inert. When the DRM screen closes, leave this screen too (back to Home/Detail).
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DrmPlayerScreen(
          sources: _c.state.sources,
          initial: drm,
          title: widget.showTitle,
          subtitle: _episodeLabelOrNull(),
        ),
      ),
    );
    _leavePlayer();
  }

  String? _episodeLabelOrNull() {
    final eps = _c.episodes;
    final i = _c.state.currentIndex;
    if (i < 0 || i >= eps.length) return null;
    final e = eps[i];
    return e.title.isNotEmpty ? e.title : null;
  }

  // ── Episode card ─────────────────────────────────────────────────────────

  final _card = EpisodeCardRun();
  final List<StreamSubscription<dynamic>> _cardSubs = [];
  int _cardIndex = -1;
  bool _cardLoading = false;
  bool _cardFirst = true;
  Duration? _cardPosition;

  /// The player reports episode 0 until it really opens the one asked for.
  Episode get _cardEpisode => _cardIndex < 0
      ? _c.episodes[widget.startIndex.clamp(0, _c.episodes.length - 1)]
      : _c.currentEpisode;

  void _wireCard() {
    // The list just arrived: the logo makes way for the card.
    if (widget.episodes.isEmpty) _card.begin();
    _cardSubs.addAll([
      _c.stream.listen(_cardState),
      _c.player.stream.width.listen((_) => _cardCheck()),
      _c.player.stream.position.listen((_) => _cardCheck()),
    ]);
  }

  void _cardState(PlayerState state) {
    if (_cardIndex < 0) {
      if (!state.loadingSources && state.error == null) return;
      _cardIndex = state.currentIndex;
    }
    final started = state.loadingSources && !_cardLoading;
    final found = !state.loadingSources && _cardLoading;
    final changed = state.currentIndex != _cardIndex;
    _cardLoading = state.loadingSources;
    if (state.error != null) {
      _card.dismiss();
    } else if (changed || (started && !_card.active)) {
      _cardFirst = (_c.player.state.width ?? 0) <= 0;
      _cardPosition = null;
      _card.begin(
        from: changed
            ? episodeCardNumber(_c.episodes[_cardIndex].number)
            : null,
        solid: _cardFirst,
      );
      // The old episode must not play on under the new one's card.
      if (!_cardFirst) unawaited(_c.player.pause());
    } else if (found && _card.active && mounted) {
      // The buttons make way for the card; a tap brings them back over it.
      setState(() => _controlsVisible = false);
    }
    _cardIndex = state.currentIndex;
    _cardCheck();
  }

  /// The very first picture shows as soon as it has a size. After that the
  /// engine keeps the old size, so a later episode has to be seen moving.
  void _cardCheck() {
    if (!_card.active ||
        _cardIndex < 0 ||
        _c.state.loadingSources ||
        _c.state.torrentPhase != null ||
        !_c.newFileLoaded) {
      return;
    }
    if (_cardFirst && (_c.player.state.width ?? 0) > 0) return _card.leave();
    final position = _c.player.state.position;
    final before = _cardPosition;
    _cardPosition = position;
    if (before != null && position > Duration.zero && position != before) {
      _card.leave();
    }
  }

  void _startSession(List<Episode> eps, int startIndex) {
    _c = PlayerCubit(
      sourceId: widget.sourceId,
      episodes: eps,
      resume: widget.resume,
      resolveSources: widget.resolveSources,
      resolveDownloadedSources: widget.resolveDownloadedSources,
      localOnly: widget.localOnly,
      pollSources: widget.pollSources,
      dio: sl<Dio>(),
      history: widget.history,
      showTitle: widget.showTitle,
      cover: widget.cover,
      coverHeaders: widget.coverHeaders,
      showUrl: widget.showUrl,
      category: widget.category,
      malId: widget.malId,
      scrobbleTitle: widget.scrobbleTitle,
      tmdbId: widget.tmdbId,
      tmdbIsTv: widget.tmdbIsTv,
      imdbId: widget.imdbId,
      peek: widget.peek,
      availableCategories: widget.availableCategories,
      initialResume: widget.resumePosition,
      initialSource: widget.initialSource,
      onDrmSource: _handoffToNativeDrm,
      onSourceFailure: _canTryOtherPlayer ? _onMpvSourceFailure : null,
      engineFallback: _canTryOtherPlayer ? _engineFallback : null,
      forceInitialResume: widget.engineRecovery,
    )..init(startIndex);
    _wireCard();

    // Bind the wake-lock to playback now that the player exists: on while
    // playing/buffering, released on pause. Set up here (not _initInApp) because
    // _c isn't built until this point.
    _playingSub = _c.player.stream.playing.listen((_) => _syncWakelock());
    _c.onUserSeek = _triggerSeekAmbientSample;
    unawaited(
      _c.player.firstFrame.then((_) {
        if (mounted) _triggerImmediateAmbientSample();
      }),
    );
    _guideSub = _c.player.stream.width.listen((w) {
      if ((w ?? 0) > 0) {
        _maybeShowGuide();
        if (_ambientFirstFrameEp != _c.state.currentIndex) {
          _ambientFirstFrameEp = _c.state.currentIndex;
          _triggerImmediateAmbientSample();
        }
      }
    });
    _bufferingSub = _c.player.stream.buffering.listen((_) => _syncWakelock());
    _syncWakelock();

    _room.attachPlayer(
      localPosition: () => _c.player.state.position,
      onApplyRemote: (playing, pos, rate) =>
          _c.applyRemote(playing: playing, position: pos, rate: rate),
      onEpisodeChange: (r) {
        // Follow the host to their episode within the show we already loaded.
        // Position is then re-synced by the controller's applyRemote tick, so
        // we only need to switch episodes here. Cross-show following is out of
        // scope for v1 — if no episode matches the room state, do nothing.
        var i = _c.episodes.indexWhere((e) => e.id == r.episodeId);
        if (i < 0 && r.episodeNumber != null) {
          i = _c.episodes.indexWhere((e) => e.number == r.episodeNumber);
        }
        if (i >= 0 && i != _c.state.currentIndex)
          _c.openEpisode(i, fromRoom: true);
      },
      content: {
        'sourceId': _c.sourceId,
        'sourceLabel': widget.showTitle ?? '',
        'showUrl': widget.showUrl ?? '',
        'showTitle': widget.showTitle ?? '',
        'cover': widget.cover ?? '',
        'episodeId': _c.currentEpisode.id,
        'episodeNumber': _c.currentEpisode.number,
        'episodeUrl': _c.currentEpisode.url,
        'category': widget.category ?? 'sub',
        'malId': widget.malId,
        'tmdbId': widget.tmdbId,
        'positionMs': _c.player.state.position.inMilliseconds,
      },
    );
    _wireRoom(_room);
    if (widget.joinRoomCode != null) _room.join(widget.joinRoomCode!);

    // Drive the "Up next" card on episode completion (the controller no longer
    // auto-advances; we show a 5s countdown card instead).
    _completedSub = _c.player.stream.completed.listen((done) {
      if (done) _onEpisodeComplete();
    });
    _pillPosSub = _c.player.stream.position.listen(_syncNextUpPill);
    if (mounted) setState(() => _ready = true);
    _syncAmbientSampler();
    _scheduleHide();
  }

  void _wireRoom(WatchTogetherController room) {
    if (!WatchTogetherController.isEnabled) return;
    _roomListener = () {
      _c.roomRole = room.role;
      if (mounted) setState(() {});
    };
    room.addListener(_roomListener);
    _attached = true;
    _c.onLocalPlayback = (event, pos) {
      switch (event) {
        case 'play':
          room.broadcastPlay(pos);
          break;
        case 'pause':
          room.broadcastPause(pos);
          break;
        case 'seek':
          room.broadcastSeek(pos);
          break;
        case 'episode':
          final ep = _c.currentEpisode;
          room.broadcastEpisode(
            episodeId: ep.id,
            number: ep.number,
            episodeUrl: ep.url,
          );
          break;
      }
    };
  }

  Future<void> _resolveThenStart() async {
    try {
      final eps = await widget.episodesResolver!();
      if (!mounted) return;
      if (eps.isEmpty) {
        _failJoinOrPop();
        return;
      }
      var idx = 0;
      if (widget.resumeEpisodeId != null) {
        var i = eps.indexWhere((e) => e.id == widget.resumeEpisodeId);
        if (i < 0 && widget.resumeEpisodeNumber != null) {
          i = eps.indexWhere((e) => e.number == widget.resumeEpisodeNumber);
        }
        if (i >= 0) idx = i;
      }
      _startSession(eps, idx);
    } catch (_) {
      if (mounted) _failJoinOrPop();
    }
  }

  /// When a Watch Together join can't resolve the room's source on this device
  /// (e.g. it's a CloudStream plugin the joiner hasn't installed), show a clear
  /// message rather than silently bouncing back. A normal launch keeps the pop.
  ///
  /// Two distinct cases:
  ///  - Source NOT installed → guide the user to install it.
  ///  - Source IS installed but episode resolution returned empty/failed →
  ///    transient failure message (provider-side issue, not a missing source).
  void _failJoinOrPop() {
    if (widget.joinRoomCode != null) {
      final sourceInstalled = sl<SourceRepository>().hasSource(widget.sourceId);
      setState(
        () => _loadError = sourceInstalled
            ? "Couldn't load this show right now.\n\n"
                  "The source is available on your device, but the episode list "
                  'came back empty. Tap Back and try again.'
            : "Couldn't open this room's video source on your device.\n\n"
                  "The host is watching on a source you don't have installed. Add it "
                  'from Settings → Add CloudStream repository, or ask the host to use a '
                  'built-in source.',
      );
    } else {
      _leavePlayer();
    }
  }

  // Last back press for the "double back to exit" close mode.
  DateTime? _lastBackPress;

  // Imperative "leave the player now". Uses pop() (not maybePop) so it slips
  // past the close-confirmation PopScope — for programmatic exits (external /
  // DRM handoff, load failure) and once the user has confirmed a close.
  void _leavePlayer() {
    if (!mounted) return;
    if (_docked) {
      dockedPlayer.value = null;
      return;
    }
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
  }

  // A user-initiated close (back button, system back, cast-panel back). Applies
  // the Settings → Playback → Close confirmation choice: 'direct' never reaches
  // here (PopScope lets it pop straight through); 'confirm' asks first;
  // 'double_back' needs a second back within 2s.
  Future<void> _handleCloseRequest() async {
    // Nothing playing yet — the "Finding…" spinner has no close to confirm.
    // Leaving must be instant, not gated behind double-back/confirm.
    if (_c.state.loadingSources) {
      _leavePlayer();
      return;
    }
    switch (sl<PlaybackPrefs>().closeConfirmation) {
      case 'confirm':
        final ok = await AppDialog.confirm(
          context,
          title: context.l10n.closeVideo,
          message: context.l10n.areYouSureYouWantToCloseTheVideo,
          confirmLabel: context.l10n.close,
        );
        if (ok == true) _leavePlayer();
      case 'direct':
        _leavePlayer();
      default: // 'double_back'
        final now = DateTime.now();
        if (_lastBackPress != null &&
            now.difference(_lastBackPress!) < const Duration(seconds: 2)) {
          _leavePlayer();
          return;
        }
        _lastBackPress = now;
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(context.l10n.pressBackAgainToExit),
              duration: Duration(seconds: 2),
              behavior: SnackBarBehavior.floating,
            ),
          );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _fullscreenRotationPull.dispose();
    _minimizeRequests.dispose();
    _orientationTurns?.cancel();
    if (_remoteHook != null) TvRemotePlayers.unregister(_remoteHook!);
    AppLogger.instance.log(
      '[player-route] dispose ready=$_ready '
      'loading=${_ready ? _c.state.loadingSources : 'uninitialized'} '
      'active=${_ready ? _c.state.active?.label ?? _c.state.active?.url : 'none'} '
      'deadEnd=$_handlingDeadEnd',
    );
    // Leaving before a source answered: stop the sweep instead of letting it
    // ask the rest of the list. Those calls run on the UI isolate, so they
    // went on blocking a screen that no longer exists — see
    // [PlaybackResolver.abortSweeps]. A no-op when nothing is sweeping, which
    // is every normal exit.
    if (sl.isRegistered<PlaybackResolver>()) {
      sl<PlaybackResolver>().abortSweeps();
    }
    _hideTimer?.cancel();
    _showTimer?.cancel();
    _seekLabelTimer?.cancel();
    _seekDebounceTimer?.cancel();
    _hudTimer?.cancel();
    _upNextTimer?.cancel();
    _pillTimer?.cancel();
    _pillPosSub?.cancel();
    _pillRemainingMs.dispose();
    _megaFlashTimer?.cancel();
    _sleepTimer?.cancel();
    _completedSub?.cancel();
    _playingSub?.cancel();
    _guideSub?.cancel();
    for (final s in _cardSubs) {
      unawaited(s.cancel());
    }
    _card.dispose();
    _stopAmbientSampler();
    _ambientFrames.close();
    _bufferingSub?.cancel();
    _pipSub?.cancel();
    for (final s in _pipStateSubs) {
      s.cancel();
    }
    _pipStateSubs.clear();
    sl<CastController>().removeListener(_onCastStateChanged);
    // Disarm auto-PiP so leaving the closed player can't trigger it, and drop
    // the handler so a stray window button can't reach a dead controller.
    if (_pipSupported && Platform.isIOS) {
      _iosPipPlaying?.cancel();
      _iosPipChannel.setMethodCallHandler(null);
      _iosPipChannel.invokeMethod<void>('stop').catchError((_) {});
    } else if (_pipSupported) {
      _pipChannel.setMethodCallHandler(null);
      _pipChannel.invokeMethod('setAutoPip', false);
    }
    // Hand brightness back to the system when leaving the player.
    if (_gesturesEnabled) {
      ScreenBrightness.instance.resetApplicationScreenBrightness().catchError(
        (_) {},
      );
      // Re-enable the OS volume bar for the rest of the app.
      FlutterVolumeController.updateShowSystemUI(true);
    }
    WakelockPlus.disable();
    final routeLease = _routeTeardownLease;
    if (_ready) {
      _c.onUserSeek = null;
      _c.close();
      unawaited(
        _c.nativeTeardown.whenComplete(() {
          routeLease?.release();
          _engineTeardown?.complete();
        }),
      );
    } else {
      routeLease?.release();
      _engineTeardown?.complete();
    }
    // Detach from the app-level party controller (nulls out player hooks and,
    // if this client is host, marks the room lobby). Does NOT leave the party —
    // closing the player keeps the party alive in the background.
    if (_attached) {
      _room.removeListener(_roomListener);
      _room.detachPlayer();
    }
    // On TV the app is always landscape — restoring portrait here (correct for
    // phones) would squish the 10-foot layout into a narrow strip after exiting
    // the player. So on TV we restore landscape; phones keep portrait as before.
    SystemChrome.setPreferredOrientations(
      sl<AppMode>().isTv
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [DeviceOrientation.portraitUp],
    );
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ── Controls visibility ─────────────────────────────────────────────────

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      // Don't hide while paused (no auto-hide when not playing).
      if (mounted && _c.player.state.playing) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHide();
  }

  /// Keep controls up and reset the auto-hide timer after any interaction.
  void _bumpControls() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _scheduleHide();
  }

  /// A tap landing on one of the three zones — sorts "toggle the controls" from
  /// "start a double-tap seek" without a recognizer stalling the arena.
  ///
  /// Hide and show are handled differently on purpose. Hiding runs on the spot:
  /// it's the direction you feel, and if the tap turns out to be a seek then
  /// hidden is where the bars wanted to be anyway. Showing waits out
  /// [_tapBurstWindow] first, because a reveal that the next tap has to take
  /// back is the blink you see mid-jump. The centre zone can't seek, so it
  /// skips the wait entirely and is instant both ways.
  void _tapZone(int dir) {
    final now = DateTime.now();
    final last = _lastZoneTapAt;
    final chained =
        last != null &&
        _lastZoneTapSide == dir &&
        now.difference(last) < _tapBurstWindow;
    _lastZoneTapAt = now;
    _lastZoneTapSide = dir;
    _zoneTapCount = chained ? _zoneTapCount + 1 : 1;

    if (dir == 0) {
      _cancelPendingShow();
      _toggleControls();
      return;
    }
    // Second (or later) tap on the same side: a seek. Rapid taps keep stacking
    // (−10s, −20s…) YouTube-style via _accumSeek.
    if (_zoneTapCount >= 2) {
      _cancelPendingShow();
      _seekZone(dir);
      return;
    }
    if (_controlsVisible) {
      _toggleControls();
    } else {
      _showTimer?.cancel();
      _showTimer = Timer(_tapBurstWindow, () {
        if (mounted) _bumpControls();
      });
    }
  }

  void _cancelPendingShow() {
    _showTimer?.cancel();
    _showTimer = null;
  }

  /// Double-tap one side to seek; rapid taps accumulate (−10s, −20s, −30s…)
  /// and the indicator shows on that side, YouTube-style.
  void _accumSeek(int dir) {
    HapticFeedback.lightImpact(); // tactile tick on each seek tap
    if (_seekSide != dir) {
      // Direction flipped mid-burst: commit whatever was pending the old way
      // first, then start a fresh count on the new side.
      _flushPendingSeek();
      _seekAccum = 0;
    }
    _seekSide = dir;
    _seekAccum += _seekSeconds;
    _pendingSeek += dir * _seekSeconds;
    _seekTick++; // re-key the indicator so its slide/fade replays each tap
    _seekLabelTimer?.cancel();
    setState(() {}); // the indicator updates instantly for immediate feedback
    // Debounce the real jump: only seek once tapping settles, so rapid taps are
    // one smooth jump instead of a re-buffer per tap.
    _seekDebounceTimer?.cancel();
    _seekDebounceTimer = Timer(
      const Duration(milliseconds: 350),
      _flushPendingSeek,
    );
    _seekLabelTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) {
        setState(() {
          _seekSide = 0;
          _seekAccum = 0;
        });
      }
    });
    // Don't pop the full controls on a double-tap seek — show only the seek
    // indicator so the video/subtitles stay unobstructed (YouTube-style). Keep
    // the controls alive only if they were already showing.
    if (_controlsVisible) _scheduleHide();
  }

  /// Apply the accumulated (debounced) double-tap seek as a single jump.
  void _flushPendingSeek() {
    _seekDebounceTimer?.cancel();
    if (_pendingSeek != 0) {
      _c.seekBy(Duration(seconds: _pendingSeek));
      _pendingSeek = 0;
    }
  }

  // ── Gestures ────────────────────────────────────────────────────────────

  /// Double-tap a side zone to seek. dir −1 = left/rewind, +1 = right/forward.
  void _seekZone(int dir) => _accumSeek(dir);

  /// Height of the strip left to the system at the top of the player, so a
  /// pull-down there opens the notification shade rather than dragging
  /// brightness or volume.
  static const double _kEdgeBand = 48;

  /// The same at the bottom, asked of the device rather than guessed: the home
  /// bar is a different height across phones, and in landscape it is not where
  /// a portrait guess would put it. Floored so a device reporting nothing
  /// still leaves a band.
  double _bottomBand(BuildContext context) {
    final system = MediaQuery.systemGestureInsetsOf(context).bottom;
    return system > 24 ? system : 24;
  }

  // The center of landscape video is reserved for returning to the watch page.
  // The sides adjust brightness and volume. Each drag seeds from the current value, then
  // tracks finger movement; a swipe across ~70% of the height covers 0→100%.
  void _onVDragDown(DragDownDetails d) {
    final width = MediaQuery.sizeOf(context).width;
    final x = d.localPosition.dx;
    if (_watchPageEnabled &&
        MediaQuery.orientationOf(context) == Orientation.landscape &&
        x >= width / 3 &&
        x <= width * 2 / 3) {
      _fullscreenExitStartY = _pinching ? double.infinity : d.globalPosition.dy;
    } else {
      _fullscreenExitStartY = null;
    }
  }

  Future<void> _onVDragStart(DragStartDetails d) async {
    if (_fullscreenExitStartY != null || !_gesturesEnabled) return;
    _lastHudPct = -1; // fresh swipe → don't tick on the first sample
    _dragIsBrightness =
        d.localPosition.dx < MediaQuery.of(context).size.width / 2;
    if (_dragIsBrightness) {
      try {
        _dragValue = await ScreenBrightness.instance.application;
      } catch (_) {
        _dragValue = 0.5;
      }
    } else {
      // CloudStream-style: the 0–200% slider maps 0–100% to the REAL system
      // volume and 100–200% to mpv's software boost. Seed from whichever is
      // active so the drag continues from the current level (1.0 = 200%).
      final boost =
          sl<PlaybackPrefs>().volumeBoost; // 100..200 (100 = no boost)
      final double combined = boost > 100
          ? boost /
                100.0 // boosted → 1..2
          : (await FlutterVolumeController.getVolume()) ?? 0.5; // system → 0..1
      _dragValue = (combined / 2).clamp(0.0, 1.0);
    }
  }

  void _onVDragUpdate(DragUpdateDetails d) {
    final start = _fullscreenExitStartY;
    if (start != null) {
      final distance = d.globalPosition.dy - start;
      _fullscreenRotationPull.value = distance > 0 ? distance : 0;
      return;
    }
    if (!_gesturesEnabled || _pinching) return;
    final h = MediaQuery.of(context).size.height;
    // Drag up (negative delta) increases the value.
    _dragValue =
        (_dragValue +
                slideDelta(
                  -d.primaryDelta!,
                  h,
                  _dragIsBrightness
                      ? brightnessSlideHeights
                      : volumeSlideHeights,
                ))
            .clamp(0.0, 1.0);
    if (_dragIsBrightness) {
      ScreenBrightness.instance
          .setApplicationScreenBrightness(_dragValue)
          .catchError((_) {});
    } else {
      // 0–200% slider: 0–100% drives the REAL system volume; >100% pins the
      // system at max and adds mpv's software gain (CloudStream's model).
      final combined = (_dragValue * 2).clamp(0.0, 2.0); // 0..2
      FlutterVolumeController.setVolume(combined.clamp(0.0, 1.0));
      final boost = combined <= 1.0 ? 100 : (combined * 100).round();
      if (boost != sl<PlaybackPrefs>().volumeBoost) _c.setVolumeBoost(boost);
    }
    // Haptic tick when the value crosses a landmark (min / system-max / boost).
    final pct = ((_dragIsBrightness ? 1 : 2) * _dragValue * 100).round();
    if (_lastHudPct >= 0) {
      for (final b
          in (_dragIsBrightness ? const [0, 100] : const [0, 100, 200])) {
        if ((_lastHudPct - b) * (pct - b) <= 0 && _lastHudPct != pct) {
          HapticFeedback.selectionClick();
          break;
        }
      }
    }
    _lastHudPct = pct;
    setState(() {
      _hudVisible = true;
      _hudValue = _dragValue;
      _hudIsBrightness = _dragIsBrightness;
    });
  }

  void _onVDragEnd(DragEndDetails d) {
    final start = _fullscreenExitStartY;
    _fullscreenExitStartY = null;
    _fullscreenRotationPull.value = 0;
    if (start != null) {
      if (d.globalPosition.dy - start >= watchPageRotationSwipeDistance) {
        _enterWatchPage();
      }
      return;
    }
    if (!_gesturesEnabled) return;
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) setState(() => _hudVisible = false);
    });
  }

  // Horizontal swipe across the surface scrubs the position; a time bubble shows
  // the target while dragging, and the seek commits on release.
  void _onHDragStart(DragStartDetails d) {
    if (!_swipeSeekEnabled) return;
    if (_duration <= Duration.zero) return; // can't scrub without a duration
    _hSeekStart = _c.player.state.position;
    _hSeekTarget = _hSeekStart;
    setState(() => _hSeeking = true);
  }

  void _onHDragUpdate(DragUpdateDetails d) {
    if (!_hSeeking || _pinching) return;
    final w = MediaQuery.of(context).size.width;
    // Full width is a minute or a few (see gesture_math.dart), so a swipe is a
    // fine move; the seek bar is for long jumps.
    final deltaMs = scrubDeltaMs(d.primaryDelta!, w, _duration.inMilliseconds);
    var t = _hSeekTarget.inMilliseconds + deltaMs;
    t = t.clamp(0, _duration.inMilliseconds);
    setState(() => _hSeekTarget = Duration(milliseconds: t));
  }

  void _onHDragEnd(DragEndDetails d) {
    if (!_hSeeking) return;
    _c.seekTo(_hSeekTarget);
    setState(() => _hSeeking = false);
    _bumpControls();
  }

  // ── Pinch-to-zoom — raw-pointer driven so it never fights the 1-finger
  // gestures above. Two fingers down → start; their spread sets the zoom and
  // their midpoint pans; releasing a finger ends it (snapping back to fit when
  // near 1×). The video is scaled by [_zoom]/[_zoomPan] in build(). ──────────
  void _onPointerDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.position;
    if (_pointers.length > 1 && _fullscreenExitStartY != null) {
      _fullscreenExitStartY = double.infinity;
      _fullscreenRotationPull.value = 0;
    }
    if (_pointers.length == 2 && !_locked) _startPinch();
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.position;
    if (_pinching && _pointers.length >= 2) _updatePinch();
  }

  void _onPointerUp(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length < 2 && _pinching) _endPinch();
  }

  void _startPinch() {
    final p = _pointers.values.toList();
    _pinchBaseDist = (p[0] - p[1]).distance;
    _pinchBaseFocal = Offset((p[0].dx + p[1].dx) / 2, (p[0].dy + p[1].dy) / 2);
    _pinchBaseZoom = _zoom;
    _pinchBasePan = _zoomPan;
    setState(() {
      _pinching = true;
      _hSeeking = false; // cancel any 1-finger scrub the first finger started
      _hudVisible = false; // and any brightness/volume HUD
    });
  }

  void _updatePinch() {
    if (_pinchBaseDist <= 0) return;
    final p = _pointers.values.toList();
    final dist = (p[0] - p[1]).distance;
    final focal = Offset((p[0].dx + p[1].dx) / 2, (p[0].dy + p[1].dy) / 2);
    final z = (_pinchBaseZoom * dist / _pinchBaseDist).clamp(1.0, 4.0);
    setState(() {
      _zoom = z;
      _zoomPan = _clampPan(_pinchBasePan + (focal - _pinchBaseFocal), z);
    });
  }

  void _endPinch() {
    setState(() {
      _pinching = false;
      if (_zoom < 1.08) {
        // pinched back near fit → snap cleanly to 1× and recentre
        _zoom = 1.0;
        _zoomPan = Offset.zero;
      }
    });
  }

  /// Keep the panned, zoomed video from sliding past its own edges.
  Offset _clampPan(Offset pan, double zoom) {
    final size = MediaQuery.of(context).size;
    final maxX = (zoom - 1) * size.width / 2;
    final maxY = (zoom - 1) * size.height / 2;
    return Offset(
      pan.dx.clamp(-maxX, maxX).toDouble(),
      pan.dy.clamp(-maxY, maxY).toDouble(),
    );
  }

  // ── Lock / zoom / up-next ─────────────────────────────────────────────────

  /// The user's control arrangement, re-read each build so a change made in
  /// Settings is live the moment you come back to the player.
  PlayerControlsConfig get _barConfig {
    final p = sl<PlaybackPrefs>();
    return PlayerControlsConfig(
      top: p.playerBarTop ?? PlayerControlsConfig.defaultTop,
      left: p.playerBarLeft ?? PlayerControlsConfig.defaultLeft,
      right: p.playerBarRight ?? PlayerControlsConfig.defaultRight,
    ).sanitised();
  }

  /// Settings, from the top bar. Pushed over the player rather than replacing
  /// it, so the session, position and resolved source survive — coming back
  /// picks up exactly where it left off.
  ///
  /// Playback is paused on the way in: the video is hidden behind the route,
  /// and audio carrying on under a settings list reads as a bug. It resumes
  /// on return only if it was actually playing when you left.
  Future<void> _openSettings() async {
    final wasPlaying = _c.player.state.playing;
    if (wasPlaying) _c.togglePlay();
    // Settings is built for portrait, but the player pins landscape and hides
    // the system bars — leaving that in place renders it sideways with no
    // status bar. Hand both back for the trip, then take them again on return.
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (!mounted) return;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
    if (!mounted) return;
    // Back to whichever orientation you were watching in — not landscape by
    // default, or a portrait session would end up sideways after a settings trip.
    await _lockOrientation();
    _applyPlayerSystemUi();
    if (!mounted) return;
    if (wasPlaying && !_c.player.state.playing) _c.togglePlay();
    _bumpControls();
  }

  void _toggleLock() {
    setState(() {
      _locked = !_locked;
      if (_locked) {
        _controlsVisible = false;
      } else {
        _controlsVisible = true;
        _scheduleHide();
      }
    });
  }

  void _cycleFit() {
    setState(() => _fitIndex = (_fitIndex + 1) % _fits.length);
    _syncAmbientSampler();
    _bumpControls(); // the top-bar zoom label reflects the new mode
  }

  bool _usesGlassHud(BuildContext context) => useGlassDockForPresentation(
    style: sl<PlaybackPrefs>().playerUiStyle,
    orientation: MediaQuery.orientationOf(context),
    presentation: _presentation,
  );

  /// A manual skip action for the detected segment at [pos].
  Widget? _skipButtonFor(Duration pos, {required bool controlsVisible}) {
    if (!_skipIntroEnabled) return null;
    for (final iv in _c.currentSkips) {
      // Hide a beat before the interval ends so it doesn't flicker at the edge.
      if (pos >= iv.start && pos < iv.end - const Duration(seconds: 1)) {
        return PlayerSegmentSkipButton(
          key: ValueKey((_c.state.currentIndex, iv.start, iv.type)),
          label: skipLabel(iv.type),
          controlsVisible: controlsVisible,
          onTap: () {
            _c.seekTo(iv.end);
            _bumpControls();
          },
        );
      }
    }
    return null;
  }

  /// Re-reads the Skip Intro / MegaSkip prefs after the phone remote changed
  /// them on this TV, so the skip pill and MegaSkip button follow at once.
  void _reloadSkipPrefs() {
    final p = sl<PlaybackPrefs>();
    setState(() {
      _skipIntroEnabled = p.skipIntro;
      _megaSkipEnabled = p.megaSkip;
      _megaSkipSeconds = p.megaSkipSeconds;
    });
  }

  /// MegaSkip: jump forward by the configured seconds (clamped to the end) and
  /// flash a brief "+Ns" indicator (Aniyomi-style). Independent of the accurate
  /// AniSkip OP/ED skip above.
  void _megaSkip() {
    _c.seekBy(Duration(seconds: _megaSkipSeconds));
    _bumpControls();
    _megaFlashTimer?.cancel();
    setState(() => _megaFlash = true);
    _megaFlashTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _megaFlash = false);
    });
  }

  Future<void> _captureScreenshot() async {
    // Instant camera-flash feedback. It's a Flutter overlay (not in the mpv
    // frame), so it never corrupts the captured image.
    setState(() => _flashing = true);
    Future.delayed(const Duration(milliseconds: 130), () {
      if (mounted) setState(() => _flashing = false);
    });
    await _c.captureScreenshot(); // saves to gallery + toasts the result
    _bumpControls();
  }

  void _onEpisodeComplete() {
    // Sleep timer set to "end of episode" — stop here instead of advancing.
    if (_sleepEndOfEpisode) {
      _c.player.pause();
      setState(() {
        _sleepActive = false;
        _sleepEndOfEpisode = false;
      });
      if (_sleepCloseApp) SystemNavigator.pop(); // exit the app
      return;
    }
    if (!_c.hasPlayableNext) return;
    if (!sl<PlaybackPrefs>().autoplayNext) return;
    if (_pillShown)
      return; // the pill is already counting down to the same switch
    _upNextTimer?.cancel();
    setState(() {
      _upNext = true;
      _upNextLeft = 5;
      _controlsVisible = false;
    });
    _upNextTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _upNextLeft -= 1);
      if (_upNextLeft <= 0) {
        t.cancel();
        _playUpNext();
      }
    });
  }

  /// Position tick: show the pill when the credits start, hide it when the
  /// user seeks back before them or the episode changes.
  void _syncNextUpPill(Duration pos) {
    if (!mounted || !_ready) return;
    final index = _c.state.currentIndex;
    if (_pillShown) {
      if (_pillIndex != index) {
        _hideNextUpPill();
        return;
      }
      final trigger = _pillTrigger();
      if (!_pillManual &&
          trigger != null &&
          pos.inMilliseconds + 3000 < trigger) {
        _hideNextUpPill();
      }
      return;
    }
    if (_pillDismissedIndex == index || _upNext || _locked) return;
    final prefs = sl<PlaybackPrefs>();
    if (!prefs.showNextEpisodePopup || !prefs.autoplayNext) return;
    if (sl<AppMode>().isTv || _sleepEndOfEpisode || !_c.hasPlayableNext) return;
    if (!_c.player.state.playing) return;
    final trigger = _pillTrigger();
    if (trigger == null || pos.inMilliseconds < trigger) return;
    _showNextUpPill(index);
  }

  int? _pillTrigger() => nextUpTriggerMs(
    skips: _c.currentSkips,
    durationMs: _c.player.state.duration.inMilliseconds,
    countdownSeconds: sl<PlaybackPrefs>().nextEpisodeCountdownSeconds,
  );

  void _showNextUpPill(int index, {bool manual = false}) {
    _pillIndex = index;
    _pillManual = manual;
    _pillTotalMs = sl<PlaybackPrefs>().nextEpisodeCountdownSeconds * 1000;
    _pillEndAtMs = DateTime.now().millisecondsSinceEpoch + _pillTotalMs;
    _pillRemainingMs.value = _pillTotalMs;
    setState(() => _pillShown = true);
    _pillTimer?.cancel();
    _pillTimer = Timer.periodic(const Duration(milliseconds: 100), (t) {
      if (!mounted || !_pillShown) {
        t.cancel();
        return;
      }
      // Another episode was opened (Next, Previous, the list), or the sleep
      // timer is set to stop here: this card no longer applies.
      if (_pillIndex != _c.state.currentIndex || _sleepEndOfEpisode) {
        _hideNextUpPill();
        return;
      }
      // Paused, locked or buffering: the countdown waits instead of running out.
      if (!_pillManual && (_locked || !_c.player.state.playing)) {
        _pillEndAtMs += 100;
        return;
      }
      final left = _pillEndAtMs - DateTime.now().millisecondsSinceEpoch;
      _pillRemainingMs.value = left < 0 ? 0 : left;
      if (left <= 0) {
        t.cancel();
        _playFromPill();
      }
    });
  }

  void _hideNextUpPill() {
    _pillTimer?.cancel();
    _pillManual = false;
    if (_pillShown && mounted) setState(() => _pillShown = false);
  }

  void _playFromPill() {
    final stale = _pillIndex != _c.state.currentIndex;
    _hideNextUpPill();
    if (stale) return;
    _c.playNext(auto: true); // same switch as the Up next card and Next button
  }

  void _dismissNextUpPill() {
    if (!_pillManual) _pillDismissedIndex = _pillIndex;
    _hideNextUpPill();
  }

  Widget _buildNextUpPill() {
    // The episode playNext will actually open (it skips filler when asked to).
    final nextIdx = _upNextIndex() ?? _c.state.currentIndex + 1;
    final next = nextIdx < _c.episodes.length ? _c.episodes[nextIdx] : null;
    final l10n = context.l10n;
    final epNum = next != null
        ? (episodeNumberInt(next) ?? (nextIdx + 1))
        : (nextIdx + 1);
    final prefix = l10n.nextUpEpisodePrefix('$epNum');
    final name = next == null
        ? ''
        : cleanNextEpisodeTitleText(
            episode: next,
            index: nextIdx,
            showTitle: widget.showTitle,
          );
    final thumb = (next?.thumbnail?.trim().isNotEmpty ?? false)
        ? next!.thumbnail!.trim()
        : (widget.cover ?? '');
    return NextUpPill(
      remainingMs: _pillRemainingMs,
      totalMs: _pillTotalMs,
      header: l10n.nextUpHeader,
      title: name.isEmpty ? prefix : '$prefix · $name',
      thumbUrl: thumb,
      thumbHeaders: widget.coverHeaders,
      onPlay: _playFromPill,
      onDismiss: _dismissNextUpPill,
    );
  }

  /// Full-screen layout: bottom-left, above the control bar when it is up.
  Widget _buildNextUpPillFullscreen() => Positioned(
    left: 16,
    bottom: _controlsVisible ? 110 : 24,
    child: SafeArea(child: _buildNextUpPill()),
  );

  /// Next button: with the Up Next card on, it opens the card first and plays
  /// when its countdown ends (or Play is tapped); otherwise it skips at once.
  void _onNextTap() {
    if (_upNext) {
      // The older 5s "Up next" countdown is running: Next means now.
      _playUpNext();
      return;
    }
    if (_pillShown) {
      // A card the credits opened: Next means "now". A card Next opened is
      // already on its way, so a second tap does nothing.
      if (!_pillManual) _c.playNext();
      return;
    }
    final prefs = sl<PlaybackPrefs>();
    if (!prefs.showNextEpisodePopup ||
        sl<AppMode>().isTv ||
        _sleepEndOfEpisode ||
        _locked ||
        !_c.hasPlayableNext) {
      _c.playNext();
      return;
    }
    _c.prefetchNextNow();
    _showNextUpPill(_c.state.currentIndex, manual: true);
  }

  void _playUpNext() {
    _upNextTimer?.cancel();
    setState(() => _upNext = false);
    _c.playNext(auto: true); // binge / Next both honour "Auto-skip filler"
  }

  void _dismissUpNext() {
    _upNextTimer?.cancel();
    setState(() => _upNext = false);
  }

  // ── Anime4K enhancement (real-time GLSL upscaler) ─────────────────────────
  void _openEnhanceSheet() {
    if (Platform.isAndroid) {
      _openAnimeSwitches();
      return;
    }
    // Shaders are downloaded on demand from Settings; if they aren't on disk
    // yet, point the user there instead of showing an inert list.
    if (!ShaderPresets.downloaded) {
      _sheet<void>(
        _SheetColumn(
          header: context.l10n.anime4kEnhancement,
          children: [
            _SheetRow(
              label: context.l10n.downloadInSettings,
              subtitle: context.l10n.getTheAnime4KShaders06MBThenTurnItOn,
              active: false,
              onTap: () => Navigator.pop(context),
            ),
          ],
        ),
      );
      return;
    }
    final prefs = sl<PlaybackPrefs>();
    final currentStyle = prefs.videoShaderStyle;
    final currentTier = prefs.videoShaderTier;
    _sheet<void>(
      _SheetColumn(
        header: context.l10n.anime4kEnhancement,
        children: [
          for (final s in ShaderPresets.styles)
            _SheetRow(
              label: s.label,
              subtitle: s.description,
              active: s.id == currentStyle,
              onTap: () {
                Navigator.pop(context);
                _c.setShaderStyle(s.id);
                if (mounted) setState(() {}); // refresh the More icon state
                _bumpControls();
              },
            ),
          // GPU tier — how heavy the upscaler runs. Shown with what each does.
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
            child: Text(
              context.l10n.gpuTIER,
              style: AppText.caption.copyWith(
                color: AppColors.textTertiary,
                letterSpacing: 1.2,
              ),
            ),
          ),
          for (final t in ShaderPresets.tiers)
            _SheetRow(
              label: ShaderPresets.tierLabel(t),
              subtitle: ShaderPresets.tierDescription(t),
              active: t == currentTier,
              onTap: () {
                Navigator.pop(context);
                _c.setShaderTier(t);
                if (mounted) setState(() {});
                _bumpControls();
              },
            ),
        ],
      ),
    );
  }

  /// Android: the upscale and sharpen switches, applied while playing.
  void _openAnimeSwitches() {
    final prefs = sl<PlaybackPrefs>();
    final l10n = context.l10n;
    Future<void> change(Future<void> Function() save) async {
      Navigator.pop(context);
      await save();
      await _c.refreshShaders();
      if (!mounted) return;
      setState(() {}); // refresh the More icon state
      _bumpControls();
    }

    _sheet<void>(
      _SheetColumn(
        header: l10n.anime4kEnhancement,
        children: [
          _SheetRow(
            label: l10n.animeUpscale,
            subtitle: l10n.animeUpscaleDescription,
            active: prefs.animeUpscale,
            onTap: () =>
                change(() => prefs.setAnimeUpscale(!prefs.animeUpscale)),
          ),
          _SheetRow(
            label: l10n.animeSharpen,
            subtitle: l10n.animeSharpenDescription,
            active: prefs.animeSharpen,
            onTap: () =>
                change(() => prefs.setAnimeSharpen(!prefs.animeSharpen)),
          ),
          if (prefs.animeSharpen)
            for (final (mode, label) in animeSharpenModeOptions(l10n))
              _SheetRow(
                label: label,
                active: prefs.animeSharpenMode == mode,
                onTap: () => change(() => prefs.setAnimeSharpenMode(mode)),
              ),
        ],
      ),
    );
  }

  // ── Colour adjustment (mpv equalizer sliders + quick presets) ─────────────
  void _openColorProfileSheet() {
    _sheet<void>(_ColorSheet(controller: _c, onInteract: _bumpControls));
  }

  // ── Episodes picker — slides in from the right (CloudStream-style) ─────────
  void _openEpisodesPanel() {
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Episodes',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (ctx, _, _) => Align(
        alignment: AlignmentDirectional.centerEnd,
        child: _EpisodesPanel(
          episodes: _c.episodes,
          currentIndex: _c.state.currentIndex,
          cover: widget.cover,
          coverHeaders: widget.coverHeaders,
          fillerEps: _c.fillerEpisodes.value,
          onSelect: (i) {
            Navigator.pop(ctx);
            if (i != _c.state.currentIndex) _c.openEpisode(i);
            _bumpControls();
          },
        ),
      ),
      transitionBuilder: (ctx, anim, _, child) => SlideTransition(
        position: Tween(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
        child: child,
      ),
    );
  }

  // ── Sleep timer ───────────────────────────────────────────────────────────
  void _openSleepSheet() {
    void choose(Duration? d, {bool endOfEpisode = false}) {
      Navigator.pop(context);
      _setSleep(d, endOfEpisode: endOfEpisode);
    }

    _sheet<void>(
      StatefulBuilder(
        builder: (context, setSheet) => _SheetColumn(
          header: context.l10n.sleepTimer,
          children: [
            _SheetRow(
              label: context.l10n.off,
              active: !_sleepActive,
              onTap: () => choose(null),
            ),
            for (final m in const [5, 15, 30, 45, 60])
              _SheetRow(
                label: context.l10n.timerMinutes(m),
                active: false,
                onTap: () => choose(Duration(minutes: m)),
              ),
            _SheetRow(
              label: context.l10n.endOfEpisode,
              active: _sleepEndOfEpisode,
              onTap: () => choose(null, endOfEpisode: true),
            ),
            _SheetRow(
              label: context.l10n.closeAppWhenTimerEnds,
              subtitle: context.l10n.exitTheAppToSaveBattery,
              active: false,
              toggleValue: _sleepCloseApp,
              onTap: () => setSheet(() => _sleepCloseApp = !_sleepCloseApp),
            ),
          ],
        ),
      ),
    );
  }

  void _setSleep(Duration? d, {bool endOfEpisode = false}) {
    _sleepTimer?.cancel();
    setState(() {
      _sleepEndOfEpisode = endOfEpisode;
      _sleepActive = endOfEpisode || d != null;
    });
    _sleepEndsAt = d == null ? null : DateTime.now().add(d);
    if (d != null) {
      _sleepTimer = Timer(d, () {
        _sleepEndsAt = null;
        if (!mounted) return;
        _c.player.pause();
        setState(() => _sleepActive = false);
        if (_sleepCloseApp) SystemNavigator.pop(); // exit the app
      });
    }
    // Confirm what was armed — otherwise there's no sign the timer is on.
    final msg = endOfEpisode
        ? 'Sleep timer: end of this episode'
        : d != null
        ? 'Sleep timer set for ${d.inMinutes} min'
              '${_sleepCloseApp ? ' · closes the app' : ''}'
        : 'Sleep timer off';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
      );
    _bumpControls();
  }

  static String _fmtDur(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  /// The one stable video surface: the live texture plus the poster that
  /// covers it until the first frame decodes. Shared by fullscreen and the
  /// portrait watch page — the [Video] widget re-attaches to the same
  /// controller, so switching layouts never re-opens the stream.
  Widget _buildVideoSurface() {
    return Stack(
      fit: StackFit.expand,
      children: [
        // The video. NoVideoControls disables media_kit's built-in
        // controls (which include their own buffering spinner + gestures)
        // so only our custom controls show — fixes the duplicate
        // spinner / double controls.
        Center(
          child: ValueListenableBuilder<int>(
            valueListenable: _c.subtitleStyleRev,
            builder: (context, _, _) => Transform.translate(
              // Pinch-zoom: scale about centre, then pan. Overflow is
              // clipped by the Stack so a zoomed frame crops to screen.
              offset: _zoomPan,
              child: Transform.scale(
                scale: _zoom,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _c.player.buildVideo(
                      fit: _fits[_fitIndex].$1,
                      fill: _isLandscapeAmbientActive
                          ? Colors.transparent
                          : Colors.black,
                    ),
                    if (!_c.styledSubtitlesOn)
                      StreamBuilder<List<String>>(
                        stream: _c.player.stream.subtitle,
                        initialData: _c.player.state.subtitle,
                        builder: (context, snapshot) {
                          final prefs = sl<PlaybackPrefs>();
                          return PositionedSubtitle(
                            text: (snapshot.data ?? const <String>[])
                                .where((line) => line.trim().isNotEmpty)
                                .join('\n'),
                            position: prefs.subtitlePosition,
                            style: buildSubtitleTextStyle(
                              prefs,
                              fontSize: 32 * prefs.subtitleScale,
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),

        Positioned.fill(
          child: ValueListenableBuilder<Duration>(
            valueListenable: _c.startingAt,
            builder: (context, at, _) => _episodeCard(
              _c.state.torrentPhase ??
                  (_c.state.loadingSources || _cardIndex < 0
                      ? context.l10n.playerCardFinding
                      : at >= const Duration(seconds: 10)
                      ? context.l10n.playerCardResuming(_fmtDur(at))
                      : context.l10n.playerCardStarting),
              _cardEpisode,
              dimmed:
                  _controlsVisible &&
                  _presentation != PlayerPresentation.watchPage,
            ),
          ),
        ),
        if (_guide.isNotEmpty)
          // Lines up with the back arrow (32 margin + 12 icon padding). Sits
          // under the title block while the controls are up, and floats to the
          // corner once they hide.
          AnimatedPositioned(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            // Portrait card: the surface already starts below the status bar and
            // its back button is a 32px circle at 6 (arrow glyph at 13), so use
            // card-relative offsets there.
            top:
                _watchPageEnabled &&
                    _presentation == PlayerPresentation.watchPage
                ? (_controlsVisible ? 46 : 12)
                : MediaQuery.paddingOf(context).top +
                      (_controlsVisible ? 68 : 24),
            left:
                _watchPageEnabled &&
                    _presentation == PlayerPresentation.watchPage
                ? 13
                : 44,
            child: IgnorePointer(
              child: ParentalGuideCard(
                key: ValueKey(_guideKey),
                warnings: _guide,
                onDone: () {
                  if (mounted) setState(() => _guide = const []);
                },
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildUpNextCard() {
    final nextIdx = _c.state.currentIndex + 1;
    final next = nextIdx < _c.episodes.length ? _c.episodes[nextIdx] : null;
    final epNum = next?.number?.toInt() ?? (nextIdx + 1);
    final name = next?.title.trim() ?? '';
    final hasName = name.isNotEmpty && name.toLowerCase() != 'episode $epNum';
    // Thumbnail for the up-next episode (falls back to the show cover).
    final img = (next?.thumbnail?.trim().isNotEmpty ?? false)
        ? next!.thumbnail!.trim()
        : (widget.cover ?? '');
    return Align(
      alignment: const Alignment(0.95, 0.7),
      child: Container(
        width: 260,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.82),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.hairline, width: 0.5),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (img.isNotEmpty) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: SizedCachedImage(
                    imageUrl: img,
                    httpHeaders: widget.coverHeaders,
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => Container(color: Colors.white10),
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
            Text(
              'Up next in $_upNextLeft',
              style: AppText.caption.copyWith(color: Colors.white70),
            ),
            const SizedBox(height: 4),
            Text(
              hasName ? 'E$epNum · $name' : 'Episode $epNum',
              style: AppText.headline.copyWith(color: Colors.white),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    onTap: _playUpNext,
                    child: Container(
                      height: 38,
                      decoration: BoxDecoration(
                        color: AppColors.accent,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      alignment: Alignment.center,
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                          SizedBox(width: 4),
                          Text(
                            'Play now',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Semantics(
                  button: true,
                  label: context.l10n.dismiss,
                  child: GestureDetector(
                    onTap: _dismissUpNext,
                    child: Container(
                      height: 38,
                      width: 38,
                      decoration: BoxDecoration(
                        color: AppColors.surface2,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      alignment: Alignment.center,
                      child: const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // Compact "Next Episode" pill shown bottom-right during the last ~75s, so the
  // user can advance manually before the auto "Up next" card kicks in. This is a
  // manual action, so it ignores the autoplayNext pref.
  Widget _buildOutroNextButton() {
    if (!_c.hasPlayableNext) return const SizedBox.shrink();
    return StreamBuilder<Duration>(
      stream: _positionBySecond,
      builder: (context, snap) {
        final pos = snap.data ?? Duration.zero;
        final dur = _c.player.state.duration;
        final remaining = dur - pos;
        final show =
            dur > Duration.zero && remaining <= const Duration(seconds: 75);
        if (!show) return const SizedBox.shrink();
        return Positioned(
          bottom: 16,
          right: 16,
          child: GestureDetector(
            onTap: _onNextTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppColors.hairline, width: 0.5),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.skip_next, color: Colors.white, size: 20),
                  SizedBox(width: 6),
                  Text(
                    'Next Episode',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ── Portrait watch page ────────────────────────────────────────────────

  /// Key of the show the lazy description fetch was requested for. Entries
  /// without a detail snapshot enrich once per show, lazily, and never delay
  /// playback: a new show (or a changed key) re-arms, anything else reuses.
  String? _descKey;
  String? _enrichedDescription;

  /// Show synopsis for entries that arrived without one (anything but Details
  /// and offline downloads). Fire-and-forget with arrival guards: a changed
  /// show, a disposed screen, or a failed fetch just leaves the section
  /// hidden — the title and episodes were already on screen.
  void _maybeEnrichDescription() {
    if (widget.localOnly) return;
    final url = widget.showUrl?.trim() ?? '';
    if (url.isEmpty) return;
    if ((widget.showDescription?.trim().isNotEmpty ?? false)) return;
    final key = '${widget.sourceId}::$url';
    if (_descKey == key) return;
    _descKey = key;
    final requestedKey = key;
    unawaited(
      sl<CatalogueRepository>()
          .detail(url, sourceId: widget.sourceId)
          .then((d) {
            if (!mounted || _descKey != requestedKey) return;
            final desc = d.description?.trim() ?? '';
            if (desc.isEmpty || _enrichedDescription == desc) return;
            setState(() => _enrichedDescription = desc);
          })
          .catchError((_) {}),
    );
  }

  /// The autoplay target under the same rule the Next button and autoplay use
  /// (auto-skip filler when that pref is on). Null = no next episode.
  int? _upNextIndex() => nextAutoplayIndex(
    currentIndex: _c.state.currentIndex,
    episodes: _c.episodes,
    fillerEps: _c.fillerEpisodes.value,
    autoSkipFiller: sl<PlaybackPrefs>().autoSkipFiller,
  );

  /// The top comment of the playing episode, for the Comments card. Quiet on
  /// every failure: the card just shows its title.
  Future<({String name, String text, int count, String? photo})?>
  _commentPreview() async {
    if (!sl<AuthCubit>().state.isLoggedIn) return null;
    var tmdb = widget.tmdbId;
    var film = widget.isMovie;
    if (tmdb == null && widget.malId == null && widget.imdbId != null) {
      final r = await tmdbForImdb(widget.imdbId!);
      if (r != null) {
        tmdb = r.id;
        film = !r.isTv;
      }
    }
    final eps = _c.episodes;
    final i = _c.state.currentIndex;
    final ep = i >= 0 && i < eps.length ? eps[i] : null;
    final target = CommentTarget(
      type: widget.malId != null ? ProviderType.anime : ProviderType.movie,
      malId: widget.malId,
      tmdbId: tmdb,
      isFilm: film,
    );
    final subject = target.subject(number: ep?.number, season: ep?.season);
    if (subject == null) return null;
    final api = sl<CommentsApi>();
    final page = await api.list(subject, sort: 'top', limit: 5);
    var count = 0;
    try {
      final show = target.showKey;
      if (show != null) count = (await api.counts(show))[subject] ?? 0;
    } catch (_) {}
    final c = page.pinned.firstOrNull ?? page.items.firstOrNull;
    if (c == null)
      return (name: '', text: 'No comments yet', count: 0, photo: null);
    final body = c.body.replaceAll(RegExp(r'\s+'), ' ').trim();
    final text = c.isSpoiler
        ? 'Spoiler hidden'
        : (body.isEmpty && c.gifUrl != null ? 'GIF' : body);
    return text.isEmpty
        ? null
        : (
            name: c.author.name,
            text: text,
            count: count,
            photo: c.author.photoUrl,
          );
  }

  /// The comments for the episode being watched, in a sheet over the player.
  Future<void> _openCommentsSheet() async {
    var tmdb = widget.tmdbId;
    var film = widget.isMovie;
    // A Stremio title may carry only an IMDb id; comments hang on TMDB ids.
    if (tmdb == null && widget.malId == null && widget.imdbId != null) {
      final r = await tmdbForImdb(widget.imdbId!);
      if (r != null) {
        tmdb = r.id;
        film = !r.isTv;
      }
    }
    if (!mounted) return;
    final eps = _c.episodes;
    final i = _c.state.currentIndex;
    final ep = i >= 0 && i < eps.length ? eps[i] : null;
    final profile = sl<ViewerProfileStore>().activeProfile;
    final height = MediaQuery.sizeOf(context).height * 0.75;
    // "EP 12" beside the title, like the native sheet; films have no number.
    final n = ep?.number;
    final epLabel = film || n == null
        ? null
        : 'EP ${n == n.roundToDouble() ? n.round() : n}';
    final tab = CommentsTab(
      target: CommentTarget(
        type: widget.malId != null ? ProviderType.anime : ProviderType.movie,
        malId: widget.malId,
        tmdbId: tmdb,
        isFilm: film,
      ),
      episodes: [(number: ep?.number, season: ep?.season)],
      showChips: false,
      sheetTabs: true,
      profileId: profile.id,
      isKids: profile.isKids,
      signedIn: sl<AuthCubit>().state.isLoggedIn,
    );
    // Its own sheet, not _sheet: the menu card pads every side, and comments
    // want to run edge to edge with the composer at the bottom.
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _m3Surface,
      showDragHandle: true,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetContext) => SizedBox(
        height: height,
        child: Material(
          color: Colors.transparent,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 8, 4),
                child: Row(
                  children: [
                    Text(
                      sheetContext.l10n.watchComments,
                      style: AppText.title.copyWith(color: Colors.white),
                    ),
                    const Spacer(),
                    if (epLabel != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          epLabel,
                          style: AppText.caption.copyWith(
                            color: AppColors.accent,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Comment guidelines',
                      icon: const Icon(Icons.info_outline_rounded),
                      color: AppColors.textSecondary,
                      onPressed: () => showRulesSheet(
                        sheetContext,
                        sl<CommentsAccountCubit>(),
                        readOnly: true,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      color: AppColors.textSecondary,
                      onPressed: () => Navigator.pop(sheetContext),
                    ),
                  ],
                ),
              ),
              Expanded(child: tab),
            ],
          ),
        ),
      ),
    );
    // They may have posted: let the Comments card ask again.
    if (mounted) setState(() => _commentsRev++);
  }

  Future<void> _setAutoplayNext(bool value) async {
    await sl<PlaybackPrefs>().setAutoplayNext(value);
    if (mounted) setState(() {});
  }

  void _openWatchMorePanel({bool fromGlass = false}) {
    _ControlsOverlay.showPlayerMorePanel(
      context: context,
      animatePortraitEntrance: !fromGlass,
      onFullscreen: fromGlass ? null : () => _enterFullscreen(portrait: true),
      onInteract: _bumpControls,
      decoderLabel: _shortDecoder(_c.decoderMode),
      enhanceActive: sl<PlaybackPrefs>().anime4kOn,
      onDecoder: _openDecoderSheet,
      onEnhance: _openEnhanceSheet,
      onColorProfile: _openColorProfileSheet,
      onScreenshot: _captureScreenshot,
      sleepActive: _sleepActive,
      onSleep: _openSleepSheet,
      onMinimize: _minimizeAction,
      onPip: _pipSupported ? _enterPip : null,
      onSwitchPlayer: _canSwitchToNative ? _switchToNativePlayer : null,
      ambientActive:
          sl<PlaybackPrefs>().ambientPlayer ||
          sl<PlaybackPrefs>().ambientLandscape,
      onAmbientToggle: _toggleAmbientPlayer,
    );
  }

  /// Flips the "Ambient player screen" setting from the player's own More
  /// sheet — same pref both engines read, so Settings stays in sync too.
  Future<void> _toggleAmbientPlayer() async {
    final prefs = sl<PlaybackPrefs>();
    final current =
        (prefs.ambientPlayer ? 1 : 0) + (prefs.ambientLandscape ? 2 : 0);
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Ambient glow'),
        children: [
          for (final (value, label) in const [
            (0, 'Off'),
            (1, 'Portrait'),
            (2, 'Landscape'),
            (3, 'Portrait and landscape'),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, value),
              child: Row(
                children: [
                  Expanded(child: Text(label)),
                  if (value == current) const Icon(Icons.check_rounded),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked == null) return;
    await prefs.setAmbientPlayer(picked & 1 != 0);
    await prefs.setAmbientLandscape(picked & 2 != 0);
    _syncAmbientSampler();
    if (mounted) setState(() {});
  }

  /// Portrait watch page: the stable surface on top, episode info below.
  /// Rebuilt from cubit state, so episode changes refresh the header and
  /// Up-next — but position ticks never reach here (they stay inside the
  /// seek row's own StreamBuilders).
  bool _watchEpisodeWatched(int index) =>
      index >= 0 &&
      index < _c.episodes.length &&
      (widget.resume
              .get(
                widget.sourceId,
                widget.showUrl ?? widget.sourceId,
                _c.episodes[index].id,
              )
              ?.finished ??
          false);

  Future<void> _setWatchEpisodeWatched(int index, bool watched) async {
    if (index < 0 || index >= _c.episodes.length) return;
    final ep = _c.episodes[index];
    try {
      await widget.resume.setWatched(
        widget.sourceId,
        widget.showUrl ?? widget.sourceId,
        ep.id,
        watched: watched,
      );
      if (!mounted) return;
      setState(() {});
      showAppToast(
        context,
        watched ? context.l10n.markedAsWatched : context.l10n.markedUnwatched,
      );
      // The user's own files never reach the trackers.
      if (watched && !widget.sourceId.startsWith('local:')) {
        unawaited(
          phoneScrobbleOnLaunch(
            episode: ep,
            episodes: _c.episodes,
            malId: widget.malId,
            scrobbleTitle: widget.scrobbleTitle ?? widget.showTitle,
            tmdbId: widget.tmdbId,
            tmdbIsTv: widget.tmdbIsTv,
            imdbId: widget.imdbId,
            auto: false,
          ),
        );
      }
    } catch (_) {
      if (mounted) showAppToast(context, 'Could not update watched status');
    }
  }

  Future<void> _playWatchEpisodeMirror(int index) async {
    if (index < 0 || index >= _c.episodes.length || _c.isClosed) return;
    final ep = _c.episodes[index];
    final playingIndex = _c.state.currentIndex;
    // Stremio titles keep their own links sheet.
    if (widget.sourceId == stremioSourceId &&
        StremioRef.isRef(ep.url) &&
        sl.isRegistered<StremioManager>()) {
      final manager = sl<StremioManager>();
      final ref = StremioRef.parse(ep.url);
      if (!manager.canOpen(ref)) return;
      final stremioPick = await showStremioEpisodeLinksSheet(
        context,
        manager: manager,
        ref: ref,
        title: ep.title.isEmpty ? (widget.showTitle ?? '') : ep.title,
        nuvioHints: nuvioLinksAvailable
            ? StremioNuvioHints(
                tmdbId: widget.tmdbId,
                imdbId: widget.imdbId,
                malId: widget.malId,
                isTv: widget.tmdbIsTv ? true : null,
                season: ep.season,
                episode: seasonEpisodeOf(_c.episodes, ep) ?? ep.number?.toInt(),
                title: widget.showTitle,
              )
            : null,
      );
      if (stremioPick == null ||
          !mounted ||
          _c.isClosed ||
          _c.state.currentIndex != playingIndex) {
        return;
      }
      await _applyMirrorPick(index, ep, stremioPick);
      return;
    }
    final url = _c.categories.length > 1
        ? tvEpisodeUrl(ep.url, _c.activeCategory)
        : ep.url;
    final navigator = Navigator.of(context, rootNavigator: true);
    final loading = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    var done = false;
    var canceled = false;
    unawaited(
      navigator.push(loading).then((_) {
        if (!done) canceled = true;
      }),
    );
    List<VideoSource> sources;
    try {
      sources = sl.isRegistered<CatalogueRepository>()
          ? await sl<CatalogueRepository>().sources(
              url,
              sourceId: widget.sourceId,
              fast: false,
            )
          : await widget.resolveSources(url);
    } catch (_) {
      sources = const [];
    } finally {
      if (!loading.isActive) canceled = true;
      done = true;
      if (loading.isActive) navigator.removeRoute(loading);
    }
    if (!mounted ||
        canceled ||
        _c.isClosed ||
        _c.state.currentIndex != playingIndex) {
      return;
    }
    if (sources.isEmpty) {
      showAppToast(context, context.l10n.noSourcesFoundForThisEpisode);
      return;
    }
    final picked = await showMirrorSheet(
      context,
      episodeLabel: ep.title,
      sources: sources,
    );
    if (picked == null ||
        !mounted ||
        _c.isClosed ||
        _c.state.currentIndex != playingIndex) {
      return;
    }
    await _applyMirrorPick(index, ep, picked);
  }

  Future<void> _applyMirrorPick(
    int index,
    Episode ep,
    VideoSource picked,
  ) async {
    if (index == _c.state.currentIndex) {
      await _c.switchSource(picked);
    } else {
      setState(() => _watchSeason = seasonOf(ep));
      await _c.openEpisode(index, sourceOverride: picked);
    }
  }

  String? _resolvedWatchDownloadId;
  bool _watchDownloadPending = false;

  Future<void> _downloadWatchEpisode(int index) async {
    if (_watchDownloadPending ||
        index < 0 ||
        index >= _c.episodes.length ||
        widget.localOnly ||
        (widget.showUrl?.isEmpty ?? true)) {
      return;
    }
    _watchDownloadPending = true;
    try {
      final manager = sl<DownloadManager>();
      final episode = _c.episodes[index];
      final category = _c.activeCategory;
      final episodeId = episode.id;
      final downloadShowId = await resolveEpisodeDownloadShowId(
        sourceId: widget.sourceId,
        showUrl: widget.showUrl!,
        knownId: widget.downloadShowId ?? _resolvedWatchDownloadId,
        downloads: manager.all,
        loadShowId: () async => (await sl<CatalogueRepository>().detail(
          widget.showUrl!,
          sourceId: widget.sourceId,
        )).id,
      );
      if (!mounted) return;
      setState(() => _resolvedWatchDownloadId = downloadShowId);
      final record = manager.recordFor(
        widget.sourceId,
        downloadShowId,
        episodeId,
      );
      if (record != null &&
          {
            DownloadStatus.downloading,
            DownloadStatus.paused,
            DownloadStatus.queued,
            DownloadStatus.resolving,
          }.contains(record.status)) {
        EpisodeDownloadIcon.showDownloadMenu(context, manager, record);
        return;
      }
      final choice = await showModalBottomSheet<SingleEpisodeDownloadChoice>(
        context: context,
        backgroundColor: AppColors.surface,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (_) => EpisodeDownloadSourceSheet(
          title: episode.title,
          episode: episode,
          category: category,
          availableCategories: _c.categories,
          resolveEpisodes: (cut) async {
            final episodes = await sl<CatalogueRepository>().episodes(
              widget.showUrl ?? widget.sourceId,
              sourceId: widget.sourceId,
              category: cut,
            );
            return {
              for (final season
                  in episodes.map((ep) => seasonOf(ep) ?? 1).toSet())
                season: episodes
                    .where((ep) => (seasonOf(ep) ?? 1) == season)
                    .toList(),
            };
          },
          resolve: (ep) => sl.isRegistered<CatalogueRepository>()
              ? sl<CatalogueRepository>().sources(
                  ep.url,
                  sourceId: widget.sourceId,
                  fast: false,
                )
              : widget.resolveSources(ep.url),
        ),
      );
      if (choice == null || !mounted) return;
      await manager.enqueueSource(
        sourceId: widget.sourceId,
        showId: downloadShowId,
        showTitle: widget.showTitle ?? '',
        cover: widget.cover,
        coverHeaders: widget.coverHeaders,
        showUrl: widget.showUrl ?? widget.sourceId,
        category: choice.category,
        episode: choice.episode,
        source: choice.chosen,
        qualityLabel: choice.chosen.quality ?? 'auto',
        fallbacks: choice.all,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        malId: widget.malId,
      );
      if (mounted) showAppToast(context, context.l10n.addedToDownloads);
    } catch (_) {
      if (mounted) {
        showAppToast(context, context.l10n.couldntLoadDownloadOptions);
      }
    } finally {
      _watchDownloadPending = false;
    }
  }

  Widget _buildWatchPage(PlayerState state) {
    final prefs = sl<PlaybackPrefs>();
    _maybeEnrichDescription();
    final header = resolveWatchPageHeader(
      episode: _c.currentEpisode,
      showTitle: widget.showTitle,
      showDescription: widget.showDescription ?? _enrichedDescription,
      isMovie: widget.isMovie,
    );
    final seasonSet = seasonsOf(_c.episodes);
    final seasons = seasonSet.length > 1 ? (seasonSet.toList()..sort()) : null;
    final nextIdx = _upNextIndex();
    Episode? next;
    if (nextIdx != null &&
        nextIdx >= 0 &&
        nextIdx < _c.episodes.length &&
        nextIdx != state.currentIndex) {
      next = _c.episodes[nextIdx];
    }
    final nextNum = next == null ? null : episodeNumberInt(next);
    return PlayerWatchPage(
      video: _buildVideoSurface(),
      skipOverlay: state.loadingSources || state.torrentPhase != null
          ? null
          : (controlsVisible) => StreamBuilder<Duration>(
              stream: _positionBySecond,
              initialData: _c.player.state.position,
              builder: (context, snap) =>
                  _skipButtonFor(
                    snap.data ?? Duration.zero,
                    controlsVisible: controlsVisible,
                  ) ??
                  const SizedBox.shrink(),
            ),
      nextUpOverlay: (_) => _pillShown && !_upNext && !_locked
          ? _buildNextUpPill()
          : const SizedBox.shrink(),
      edgeToEdge: prefs.portraitVideoEdgeToEdge,
      header: header,
      isMovie: widget.isMovie,
      coverHeaders: widget.coverHeaders,
      coverUrl: (_c.currentEpisode.thumbnail?.trim().isNotEmpty ?? false)
          ? _c.currentEpisode.thumbnail!.trim()
          : widget.cover,
      loading: state.loadingSources || state.torrentPhase != null,
      loadingStatus: state.torrentPhase,
      bufferingStream: _c.player.stream.buffering,
      initialBuffering: _c.player.state.buffering,
      firstFrameStream: _c.player.stream.width,
      initialFirstFrame: _c.player.state.width ?? 0,
      ambientFrameStream: _ambientFrames.stream,
      ambientEnabled: sl<PlaybackPrefs>().ambientPlayer,
      wavySeekbar:
          sl<PlaybackPrefs>().seekbarStyle == PlaybackPrefs.seekbarStyleWavy,
      positionStream: _c.player.stream.position,
      bufferStream: _c.player.stream.buffer,
      // The video surface carries the card itself. This only tells the page that
      // its title and buttons wait for the first picture.
      loadingOverlay: const SizedBox.shrink(),
      loadingCard: _card,
      previewSource: () {
        final uri = _c.previewUri;
        if (uri == null) return null;
        if (_c.isLocalMedia) {
          return (uri: uri, headers: _c.previewHeaders, local: true);
        }
        final online =
            (Platform.isAndroid || Platform.isIOS) &&
            !sl<AppMode>().isTv &&
            (uri.startsWith('http'));
        return online
            ? (uri: uri, headers: _c.previewHeaders, local: false)
            : null;
      },
      durationStream: _c.player.stream.duration,
      playingStream: _c.player.stream.playing,
      initialPlaying: _c.player.state.playing,
      initialPosition: _c.player.state.position,
      initialDuration: _c.player.state.duration,
      hasPrevious: state.currentIndex > 0,
      nextThumb: (next?.thumbnail?.trim().isNotEmpty ?? false)
          ? next!.thumbnail!.trim()
          : null,
      nextLabel: next == null || nextNum == null
          ? null
          : (next.season != null ? 'S${next.season} E$nextNum' : 'E$nextNum'),
      nextTitle: next == null
          ? null
          : (episodeDisplayTitle(next, number: nextNum) ??
                (nextNum != null ? 'Episode $nextNum' : next.title)),
      autoplay: prefs.autoplayNext,
      episodes: watchPageEpisodes(
        episodes: _c.episodes,
        currentIndex: state.currentIndex,
        isMovie: widget.isMovie,
        showTitle: widget.showTitle,
        coverFallback: widget.cover,
        season: _watchSeason ?? seasonOf(_c.currentEpisode),
        isWatched: (ep) =>
            widget.resume
                .get(widget.sourceId, widget.showUrl ?? widget.sourceId, ep.id)
                ?.finished ??
            false,
      ),
      seasons: seasons,
      selectedSeason:
          _watchSeason ?? seasonOf(_c.currentEpisode) ?? seasons?.first,
      onSelectSeason: (s) => setState(() => _watchSeason = s),
      serverName: _c.state.active?.label,
      onTogglePlay: _c.togglePlay,
      onSeek: (d) {
        _c.player.seek(d);
        _triggerSeekAmbientSample();
      },
      onSeekBy: _locked ? null : _c.seekBy,
      doubleTapSeconds: _seekSeconds,
      onHoldSpeedChanged: !_holdSpeedEnabled || _locked
          ? null
          : (holding) {
              if (_c.isClosed) return;
              if (holding) {
                _rateBeforeHold = rateToRestoreAfterHold(_c.player.state.rate);
                _c.setRate(2.0);
              } else {
                _c.setRate(_rateBeforeHold);
              }
            },
      onPrevious: () => _c.playPrevious(),
      onNext: _onNextTap,
      onFullscreen: _enterFullscreen,
      onMinimize: _minimizeAction == null
          ? null
          // With animations off nothing carried the card to the dock, so the
          // mini player keeps its first-frame wait.
          : () => _minimize(morphed: !MediaQuery.disableAnimationsOf(context)),
      startMinimized: _restoredFromDock,
      minimizeRequests: _minimizeRequests,
      onBack: _minimizeAction ?? _handleCloseRequest,
      onServer: _openSourceSheet,
      onAudio: () => _openAudioSubsSheet(focus: AudioSubsFocus.audio),
      onSubtitles: () => _openAudioSubsSheet(focus: AudioSubsFocus.subtitles),
      onMore: _openWatchMorePanel,
      onSetWatched: _setWatchEpisodeWatched,
      onPlayMirror: widget.localOnly ? null : _playWatchEpisodeMirror,
      downloadButton:
          widget.localOnly ||
              (widget.showUrl?.isEmpty ?? true) ||
              !sl.isRegistered<DownloadManager>()
          ? null
          : (ep) => EpisodeDownloadIcon(
              sourceId: widget.sourceId,
              showId:
                  widget.downloadShowId ??
                  _resolvedWatchDownloadId ??
                  widget.showUrl ??
                  widget.sourceId,
              episodeId: _c.episodes[ep.index].id,
              onTap: () => _downloadWatchEpisode(ep.index),
            ),
      isEpisodeWatched: _watchEpisodeWatched,
      onOpenEpisode: (i) {
        setState(() => _watchSeason = seasonOf(_c.episodes[i]));
        _c.openEpisode(i);
      },
      onComments: widget.sourceId.startsWith('local:')
          ? null
          : _openCommentsSheet,
      loadCommentPreview: _commentPreview,
      commentsRev: _commentsRev,
      onAutoplayChanged: _setAutoplayNext,
    );
  }

  // ── Sheets ──────────────────────────────────────────────────────────────

  Future<T?> _sheet<T>(Widget child) {
    final portraitMotion =
        _presentation == PlayerPresentation.watchPage &&
        MediaQuery.orientationOf(context) == Orientation.portrait;
    return showModalBottomSheet<T>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      // Lifts the route's 640 limit so a side-docked menu can reach the screen edge.
      constraints: const BoxConstraints(maxWidth: double.infinity),
      sheetAnimationStyle:
          portraitMotion && MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (_) {
        final surface = _SheetSurface(
          child: SafeArea(top: false, child: child),
        );
        return portraitMotion ? WatchPageMenuEntrance(child: surface) : surface;
      },
    );
  }

  void _openSpeedSheet() {
    const rates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0];
    final current = _c.player.state.rate;
    // Chips, not a list. Six rows at 52px each came to 388 — on a 393px-tall
    // landscape phone that's the entire screen, so you were picking a speed
    // with the video completely hidden behind the sheet. One wrapping row is
    // about a fifth of that, and you can see what the speed is doing to the
    // picture while you choose.
    _sheet<void>(
      _SheetChips(
        header: context.l10n.playbackSpeed,
        labels: [
          for (final r in rates) r == 1.0 ? context.l10n.normalSpeed : '${r}x',
        ],
        selected: rates.indexWhere((r) => (current - r).abs() < 0.01),
        onSelect: (i) {
          Navigator.pop(context);
          _c.setRateRemembered(rates[i]);
          _bumpControls();
        },
      ),
    );
  }

  /// Short label for the in-player decoder button.
  static String _shortDecoder(String mode) => switch (mode) {
    'direct' => 'HW',
    'sw' => 'SW',
    'auto' => 'AUTO',
    _ => 'HW+', // copy
  };

  /// In-player decoder switch (top-right). Applies LIVE — mpv re-inits the
  /// decoder in place, so a stuttering/green/black stream can be fixed without
  /// leaving the video.
  void _openDecoderSheet() {
    const modes = [
      ('copy', 'Hardware+ (recommended)'),
      ('direct', 'Hardware (faster)'),
      ('sw', 'Software (most compatible)'),
      ('auto', 'Auto'),
    ];
    final current = _c.decoderMode;
    _sheet<void>(
      _SheetColumn(
        header: context.l10n.videoDecoder,
        children: [
          for (final (mode, label) in modes)
            _SheetRow(
              label: label,
              active: current == mode,
              onTap: () {
                Navigator.pop(context);
                _c.setDecoder(mode);
                _bumpControls();
                if (mounted) setState(() {});
              },
            ),
        ],
      ),
    );
  }

  /// Netflix-style combined Audio | Subtitles panel (two columns, live
  /// selection without closing). Portrait chips pass [focus] to open on one
  /// column; fullscreen passes nothing and keeps the pair.
  void _openAudioSubsSheet({bool castMode = false, AudioSubsFocus? focus}) {
    final portraitMotion =
        _presentation == PlayerPresentation.watchPage &&
        MediaQuery.orientationOf(context) == Orientation.portrait;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      // Lifts the route's 640 limit so a side-docked menu can reach the screen edge.
      constraints: const BoxConstraints(maxWidth: double.infinity),
      sheetAnimationStyle:
          portraitMotion && MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (_) {
        final surface = _SheetSurface(
          child: SafeArea(
            top: false,
            child: _AudioSubsSheet(
              controller: _c,
              focus: focus,
              onInteract: _bumpControls,
              castMode: castMode,
              onSoftSubPicked: (s) => _castSubtitle = s,
              onSubtitlesOff: () => _castSubtitle = null,
              onAfterChange: () {
                unawaited(_maybeRecast());
              },
              onLoadFile: () {
                Navigator.pop(context);
                _loadSubtitleFromFile();
              },
              onSearchOnline: () {
                Navigator.pop(context);
                _openOnlineSubtitleSheet();
              },
              onTranslate: () {
                Navigator.pop(context);
                _openTranslateSheet();
              },
            ),
          ),
        );
        return portraitMotion ? WatchPageMenuEntrance(child: surface) : surface;
      },
    );
  }

  // ── Translate the active subtitle into a chosen language ──────────────────
  void _openTranslateSheet() {
    final pref = sl<PlaybackPrefs>().translateSubtitleTo;
    _sheet<void>(
      _SheetColumn(
        header: context.l10n.translateSubtitlesTo,
        children: [
          for (final lang in kSubtitleLanguages)
            _SheetRow(
              label: lang.name,
              active: lang.iso1 == pref,
              onTap: () {
                Navigator.pop(context);
                sl<PlaybackPrefs>().setTranslateSubtitleTo(lang.iso1);
                _c.translateCurrentSub(lang.iso1);
                _bumpControls();
              },
            ),
        ],
      ),
    );
  }

  Future<void> _loadSubtitleFromFile() async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['srt', 'vtt', 'ass', 'ssa', 'sub'],
      );
      final path = file?.path;
      if (path != null) {
        await _c.setSubtitleFromFile(path);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.couldNotLoadSubtitle(e.toString())),
          ),
        );
      }
    }
    _bumpControls();
  }

  /// Online subtitle search (OpenSubtitles). Prefills with the show title and,
  /// on tap, downloads the chosen subtitle then applies it to the player.
  void _openOnlineSubtitleSheet() {
    final initialQuery = (widget.showTitle?.trim().isNotEmpty ?? false)
        ? widget.showTitle!.trim()
        : (widget.scrobbleTitle?.trim() ?? '');
    final ep = _c.currentEpisode;
    showOnlineSubtitleSheet(
      context,
      initialQuery: initialQuery,
      imdbId: widget.imdbId,
      tmdbId: widget.tmdbId,
      isTv: widget.tmdbIsTv,
      season: widget.tmdbIsTv ? (seasonOf(ep) ?? 1) : null,
      episode: widget.tmdbIsTv ? ep.number?.toInt() : null,
      onApply: (path) async {
        await _c.setSubtitleFromFile(path);
        _bumpControls();
      },
    );
  }

  void _openQualitySheet() {
    // Prefer adaptive HLS-master variants when present (Auto + variants);
    // otherwise fall back to the distinct per-source qualities (e.g. AllAnime
    // mp4/clock sources that each carry a resolution but no HLS master).
    final List<Widget> rows;
    if (_c.state.qualities.isNotEmpty) {
      rows = [
        _SheetRow(
          label: context.l10n.auto,
          active: _c.state.activeQuality == null,
          onTap: () {
            Navigator.pop(context);
            _c.chooseQuality(null);
            _bumpControls();
          },
        ),
        for (final v in _c.state.qualities)
          _SheetRow(
            label: v.quality,
            active: _c.state.activeQuality?.url == v.url,
            onTap: () {
              Navigator.pop(context);
              _c.chooseQuality(v);
              _bumpControls();
            },
          ),
      ];
    } else if (_c.mediaVideoTracks.length > 1) {
      // No HLS ladder, but mpv found renditions inside the stream itself —
      // this is how a DASH (.mpd) source gets a quality list, since it has no
      // #EXT-X-STREAM-INF lines for us to parse.
      rows = [
        for (final t in _c.mediaVideoTracks)
          _SheetRow(
            label: '${t.h}p',
            active: _c.selectedVideoTrack?.id == t.id,
            onTap: () {
              Navigator.pop(context);
              _c.selectVideoTrack(t);
              _bumpControls();
            },
          ),
      ];
    } else {
      // Neither an HLS ladder nor renditions inside the stream: this file has
      // exactly one video track, so there is no quality to switch. The other
      // resolved sources are separate files on separate servers — they belong
      // in the Sources sheet, not here.
      return;
    }
    if (rows.isEmpty) return;
    _sheet<void>(_SheetColumn(header: context.l10n.quality, children: rows));
  }

  Future<void> _openStremioSourceSheet() async {
    final index = _c.state.currentIndex;
    final episode = _c.currentEpisode;
    final picked = await showStremioEpisodeLinksSheet(
      context,
      manager: sl<StremioManager>(),
      ref: StremioRef.parse(episode.url),
      title: episode.title,
      nuvioHints: nuvioLinksAvailable
          ? StremioNuvioHints(
              tmdbId: widget.tmdbId,
              imdbId: widget.imdbId,
              malId: widget.malId,
              isTv: widget.tmdbIsTv ? true : null,
              season: episode.season,
              episode:
                  seasonEpisodeOf(_c.episodes, episode) ??
                  episode.number?.toInt(),
              title: widget.showTitle,
            )
          : null,
    );
    if (picked == null ||
        !mounted ||
        _c.isClosed ||
        _c.state.currentIndex != index) {
      return;
    }
    await _c.selectSource(picked);
    await _maybeRecast();
    _bumpControls();
  }

  void _openSourceSheet() {
    if (widget.sourceId == stremioSourceId && !widget.localOnly) {
      unawaited(_openStremioSourceSheet());
      return;
    }
    final kinds = availableKinds(_c.state.sources);
    _sheet<void>(
      _SheetColumn(
        header: context.l10n.sources,
        children: [
          for (final k in kinds)
            for (final s in sortByQuality(sourcesForKind(_c.state.sources, k)))
              _SheetRow(
                // Prefer the provider's own per-mirror name (e.g. a HubCloud
                // server) AND append its resolution (e.g. "… · 1080p"), matching
                // how CloudStream shows it; fall back to kind + quality/container
                // when the source has no name of its own.
                label: s.label?.isNotEmpty == true
                    ? _sourceLabelWithQuality(s.label!, s.quality)
                    // Only prefix the audio kind when it's a real sub/dub — an
                    // `unknown` kind (e.g. Aniyomi sources) would otherwise read
                    // as a stray "UNKNOWN •".
                    : '${k != AudioKind.unknown ? '${k.name.toUpperCase()} • ' : ''}'
                          '${s.quality?.isNotEmpty == true ? s.quality : s.container.name}',
                active: s == _c.state.active,
                onLongPress: () => copyPlaybackLink(context, s.url),
                onTap: () async {
                  Navigator.pop(context);
                  await _c.selectSource(
                    s,
                  ); // remembers this source for the title
                  await _maybeRecast();
                  _bumpControls();
                },
              ),
        ],
      ),
    );
  }

  // ── Build ───────────────────────────────────────────────────────────────

  String? get _loadingLogo {
    if (!ThemeController.titleLogo) return null;
    final supplied = widget.loadingLogo;
    if (supplied != null && supplied.trim().isNotEmpty) return supplied;
    if (!sl.isRegistered<TitleLogoService>()) return null;
    final item = mediaItemForPlayback(
      sourceId: widget.sourceId,
      showTitle: widget.showTitle,
      showUrl: widget.showUrl,
      tmdbId: widget.tmdbId,
      tmdbIsTv: widget.tmdbIsTv,
    );
    return item == null ? null : sl<TitleLogoService>().cachedLogoFor(item);
  }

  double? _lastCacheBytes;
  DateTime? _lastCacheAt;

  /// Bytes/s for the startup loader. `cache-speed` is 0 for HLS (ffmpeg does
  /// the fetching, not mpv's stream layer), so fall back to how fast the
  /// demuxer cache is growing between two polls.
  Future<String?> _loadingSpeed() async {
    final direct = double.tryParse(await _c.mpvStat('cache-speed') ?? '') ?? 0;
    if (direct > 0) return '$direct';
    final fw = double.tryParse(
      await _c.mpvStat('demuxer-cache-state/fw-bytes') ?? '',
    );
    final now = DateTime.now();
    final prev = _lastCacheBytes;
    final at = _lastCacheAt;
    _lastCacheBytes = fw;
    _lastCacheAt = now;
    if (fw == null || prev == null || at == null || fw < prev) return null;
    final secs = now.difference(at).inMilliseconds / 1000;
    return secs <= 0 ? null : '${(fw - prev) / secs}';
  }

  /// The loading card for [episode]. Every place that can be loading shows the same [_card] run.
  Widget _episodeCard(String status, Episode? episode, {bool dimmed = false}) =>
      EpisodeLoadingCard(
        run: _card,
        info: EpisodeCardInfo.of(
          context,
          show: widget.showTitle ?? '',
          isMovie: widget.isMovie,
          episode: episode,
        ),
        status: status,
        artwork: _loadingArtwork(episode?.thumbnail),
        speed: _ready ? _loadingSpeed : null,
        dimmed: dimmed,
      );

  Widget _loadingArtwork(String? thumb) {
    final backdrop = (widget.loadingBackdrop ?? '').trim();
    final cover = (widget.cover ?? '').trim();
    final thumbnail = (thumb ?? '').trim();

    Widget artwork(String url, {required Widget fallback}) {
      if (url.isEmpty) return fallback;
      return CachedNetworkImage(
        imageUrl: url,
        httpHeaders: playbackArtworkHeaders(url, cover, widget.coverHeaders),
        fit: BoxFit.cover,
        alignment: Alignment.topCenter,
        memCacheWidth: 1080,
        errorWidget: (_, _, _) => fallback,
      );
    }

    // Show backdrop first, then the episode frame, then the cover.
    return artwork(
      backdrop,
      fallback: artwork(
        thumbnail == backdrop ? '' : thumbnail,
        fallback: artwork(
          cover == backdrop || cover == thumbnail ? '' : cover,
          fallback: const SizedBox.shrink(),
        ),
      ),
    );
  }

  /// The logo loader: shown while the episode list is still on the wire (Continue
  /// Watching, history, search). The card takes over once the episode is known.
  Widget _logoLoader(String status) => Stack(
    fit: StackFit.expand,
    children: [
      const ColoredBox(color: Colors.black),
      _loadingArtwork(null),
      // Light at the top, heavy at the bottom, so the logo and status stay
      // legible while the artwork still reads.
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: [0, 0.35, 0.7, 1],
            colors: [
              Color(0x4D000000),
              Color(0x99000000),
              Color(0xCC000000),
              Color(0xE6000000),
            ],
          ),
        ),
      ),
      PlaybackLoadingTitle(
        title: widget.showTitle ?? '',
        logo: _loadingLogo,
        status: status,
      ),
    ],
  );

  Widget _watchPageLoadingShell() {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: SizedBox(
                  height: ((MediaQuery.sizeOf(context).width - 24) * 9 / 16)
                      .clamp(0.0, MediaQuery.sizeOf(context).height * 0.38),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _logoLoader(context.l10n.playerCardFinding),
                      Positioned(
                        top: 6,
                        left: 6,
                        child: WatchPlayerButton(
                          icon: Icons.arrow_back_ios_new_rounded,
                          label: context.l10n.back,
                          size: 32,
                          iconSize: 18,
                          onTap: () => Navigator.of(context).maybePop(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              // Placeholder bar, never the title: the loader above carries the
              // logo / show name, and a second copy here was the stray title.
              child: const _ShellBar(width: 220, height: 18),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: _ShellBar(width: 140, height: 12),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: _ShellBar(width: 110, height: 16),
            ),
            Expanded(
              child: ListView.builder(
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                itemCount: 5,
                itemBuilder: (_, _) => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      _ShellBar(width: 116, height: 65, radius: 10),
                      SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _ShellBar(width: double.infinity, height: 14),
                            SizedBox(height: 6),
                            _ShellBar(width: 120, height: 12),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Remote mode: a small 'Play on TV' status form with retry / play here.
    if (_remotePlayback)
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Play on TV')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_sendingToTv)
                  const CircularProgressIndicator()
                else
                  const Icon(Icons.connected_tv_rounded, size: 48),
                const SizedBox(height: 20),
                Text(
                  _remoteError ??
                      'Opening ${widget.showTitle ?? 'your episode'} on TV…',
                  textAlign: TextAlign.center,
                ),
                if (!_sendingToTv) ...[
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _sendRemotePlayback,
                    child: const Text('Try again'),
                  ),
                  TextButton(
                    onPressed: _watchRemoteOnPhone,
                    child: const Text('Watch on this phone'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    if (_docked) return _buildVideoSurface();
    final route = ModalRoute.of(context);
    // Callers that hand us a resolver (Continue Watching, history, search…)
    // need a visible instant "loading" state: the episode list is still on the
    // wire, so the handoff route alone would leave a dead, silent screen.
    // Cover art + spinner on BLACK — the native player's own loading look —
    // until its Activity covers this route. Detail passes episodes directly
    // and keeps the invisible handoff (no flash).
    if (_chosenPlayer == PlaybackPrefs.androidPlayerId &&
        widget.episodesResolver != null &&
        !_ready) {
      // Gone once the native player shows its first frame: from then on the
      // window above is see-through while dragged, and this must not show.
      return ValueListenableBuilder<bool>(
        valueListenable: phoneNativeStarted,
        builder: (context, started, _) => started
            ? const SizedBox.shrink()
            : Scaffold(
                backgroundColor: Colors.black,
                body: _logoLoader(context.l10n.loading),
              ),
      );
    }
    if (_chosenPlayer == PlaybackPrefs.androidPlayerId &&
        ((route is EpisodePlayerRoute && route.nativeHandoff) ||
            widget.onEngineChange != null)) {
      return const SizedBox.shrink();
    }
    // A Watch Together join that couldn't resolve the room's source — explain
    // it clearly instead of a blank/bouncing screen.
    if (_loadError != null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.cloud_off, color: Colors.white54, size: 44),
                  const SizedBox(height: 14),
                  Text(
                    _loadError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, height: 1.4),
                  ),
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: Text(context.l10n.back),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    // Still resolving the episode list (instant-nav path) — the portrait
    // shell in watch mode (same boxed surface + skeleton rows, no fullscreen
    // cover interlude), the branded loader otherwise. Either way we never
    // touch the not-yet-created cubit.
    if (!_ready) {
      if (_watchPageEnabled) return _watchPageLoadingShell();
      return Scaffold(
        backgroundColor: Colors.black,
        body: _logoLoader(context.l10n.loading),
      );
    }
    // One tooltip style for everything in the player, set here rather than on
    // each Tooltip: the top bar's stock IconButtons build their own from the
    // `tooltip:` property, so per-widget styling would leave those on Material's
    // default grey while ours were dark. Theming the whole subtree catches both.
    final scaffold = TooltipTheme(
      data: TooltipThemeData(
        decoration: BoxDecoration(
          // Same family as the control chips, just opaque enough to stay
          // readable over a bright frame — 0.3 like the bars would vanish.
          color: Colors.black.withValues(alpha: 0.82),
          borderRadius: BorderRadius.circular(10),
        ),
        textStyle: AppText.caption.copyWith(
          color: Colors.white,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          height: 1.2,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        margin: const EdgeInsets.symmetric(horizontal: 12),
      ),
      child: Scaffold(
        // The watch page paints its own black and fades it while it is dragged
        // into the mini player; a black Scaffold under it would hide the app
        // that is meant to show through.
        backgroundColor:
            _presentation == PlayerPresentation.watchPage &&
                _c.state.error == null
            ? Colors.transparent
            : Colors.black,
        body: BlocConsumer<PlayerCubit, PlayerState>(
          bloc: _c,
          // Nothing ever played: this episode is a dead end, so say so in a
          // dialog and hand the viewer back where they came from rather than
          // leaving them on a black screen they have to press Back on. A
          // failure PARTWAY through keeps the in-place error below — they are
          // already watching something, and yanking them out would lose it.
          listener: (context, state) {
            if (state.error != null && !_c.everStarted) {
              _handleDeadEnd(state.error!);
            }
          },
          builder: (context, state) {
            // Inside the PiP window: render ONLY the video — no overlay, no
            // gestures, no controls. The same controller keeps the texture live.
            if (_inPip) {
              return Center(
                child: _c.player.buildVideo(
                  fit: BoxFit.contain,
                  showEngineSubtitles: true,
                ),
              );
            }
            // Portrait watch page (phone only): the stable surface on top,
            // episode info below. It stays up through source resolves — the
            // loading spinner sits on the mini player instead of a black
            // loader screen, and the header is already the new episode
            // (the cubit emits the index before resolving). Torrent progress
            // stays in the miniplayer; errors keep their screen below.
            if (_presentation == PlayerPresentation.watchPage &&
                state.error == null) {
              return _buildWatchPage(state);
            }
            if (state.loadingSources) {
              return _episodeCard(
                context.l10n.playerCardFinding,
                _c.currentEpisode,
              );
            }
            // Torrent source buffering: "Finding peers…" / "Buffering N%".
            if (state.torrentPhase != null) {
              return _episodeCard(state.torrentPhase!, _c.currentEpisode);
            }
            if (state.error != null) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 40,
                        color: AppColors.textTertiary,
                      ),
                      const SizedBox(height: 12),
                      // First line is the headline, the rest is what actually
                      // happened. Kept as one string in the state and split here
                      // so the controller stays free of presentation — and so a
                      // message with no second line still renders fine.
                      Text(
                        state.error!.split('\n').first,
                        style: AppText.title.copyWith(fontSize: 17),
                        textAlign: TextAlign.center,
                      ),
                      if (state.error!.contains('\n')) ...[
                        const SizedBox(height: 6),
                        Text(
                          state.error!.split('\n').skip(1).join('\n'),
                          style: AppText.body.copyWith(
                            color: AppColors.textSecondary,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                      const SizedBox(height: 16),
                      TextButton(
                        onPressed: () => _c.openEpisode(state.currentIndex),
                        child: Text(
                          'Try again',
                          style: AppText.body.copyWith(color: AppColors.accent),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }
            // Reset any pinch-zoom when the episode changes.
            if (_zoomIndex != state.currentIndex) {
              _zoomIndex = state.currentIndex;
              _zoom = 1.0;
              _zoomPan = Offset.zero;
            }
            // Passive Listener tracks raw pointers for pinch-to-zoom so it never
            // competes with the 1-finger gesture detector inside the Stack.
            return Listener(
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerUp,
              onPointerCancel: _onPointerUp,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: LandscapeAmbientGlow(
                      active: _isLandscapeAmbientActive,
                      frameStream: _ambientFrames.stream,
                      initialColors: _lastAmbientColors,
                      onColorsChanged: (c) => _lastAmbientColors = c,
                    ),
                  ),
                  WatchPageRotationPreview(
                    pull: _fullscreenRotationPull,
                    child: _buildVideoSurface(),
                  ),

                  // 2. Input layer — D-pad on TV; touch gestures on phone.
                  // On TV: PlayerTvControls owns the Focus/key-handler + bottom bar.
                  // On phone: existing gesture surface (unchanged).
                  if (sl<AppMode>().isTv)
                    Positioned.fill(
                      child: PlayerTvControls(
                        onTogglePlay: _c.togglePlay,
                        onSeekBy: _c.seekBy,
                        onSpeed: _openSpeedSheet,
                        onAudioSubs: _openAudioSubsSheet,
                        onQuality: _openQualitySheet,
                        showQuality:
                            state.qualities.isNotEmpty ||
                            _c.mediaVideoTracks.length > 1,
                        onSources: _openSourceSheet,
                        onFit: _cycleFit,
                        onNext: _c.hasPlayableNext ? _onNextTap : null,
                        onBack: () => Navigator.of(context).maybePop(),
                        onInfo: _infoFields.isEmpty
                            ? null
                            : () => setState(
                                () => _infoPanelOpen = !_infoPanelOpen,
                              ),
                        showInfo: _infoFields.isNotEmpty,
                        infoOpen: _infoPanelOpen,
                        playingStream: _c.player.stream.playing,
                        initialPlaying: _c.player.state.playing,
                        barVisible: _tvBarVisible,
                        onBarChange: (v) => setState(() => _tvBarVisible = v),
                        positionStream: _c.player.stream.position,
                        durationStream: _c.player.stream.duration,
                        initialPosition: _c.player.state.position,
                        initialDuration: _c.player.state.duration,
                        skipInfoFor: (pos) {
                          for (final iv in _c.currentSkips) {
                            if (pos >= iv.start &&
                                pos < iv.end - const Duration(seconds: 1)) {
                              return (
                                label: isRecapSkip(iv.type)
                                    ? 'Skip recap'
                                    : iv.type == 'ed'
                                    ? 'Skip ending'
                                    : 'Skip opening',
                                onSkip: () => _c.seekTo(iv.end),
                              );
                            }
                          }
                          return null;
                        },
                      ),
                    )
                  else if (_locked)
                    // Locked: a single tap reveals the unlock button, nothing else.
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _toggleControls,
                      ),
                    )
                  else
                    // Phone: drags + long-press live on a bottom layer; taps live on
                    // three zones stacked ABOVE it. Keeping tap off the drag detector
                    // is the fix — a tap no longer competes with (and loses to) a pan
                    // in the gesture arena, so show/hide is instant and reliable. The
                    // centre zone is tap-only (instant toggle); the side zones add
                    // double-tap-to-seek. Vertical = brightness/volume, horizontal =
                    // scrub, long-press = 2× speed.
                    Positioned.fill(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          // Drag + long-press layer (opaque, no tap handler).
                          //
                          // Inset from the top and bottom rather than filling
                          // the screen. Opaque means this claims a swipe before
                          // the system sees it, and filling the screen turned a
                          // pull-down from the top edge into a brightness or
                          // volume drag instead of the notification shade, with
                          // the picture dimming to nothing on the way. Same at
                          // the bottom against the home bar.
                          //
                          // Leaving those two bands uncovered is the only thing
                          // that works: by the time [_onVDragStart] could turn
                          // the touch down, this recognizer has already won the
                          // gesture arena and the swipe is eaten either way.
                          //
                          // Taps are untouched. They are their own translucent
                          // layer below this one, still covering the whole
                          // screen, so show/hide and double-tap seek still work
                          // right up to the edges.
                          Positioned(
                            left: 0,
                            right: 0,
                            top: _kEdgeBand,
                            bottom: _bottomBand(context),
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onLongPressStart: _holdSpeedEnabled
                                  ? (_) {
                                      _rateBeforeHold = rateToRestoreAfterHold(
                                        _c.player.state.rate,
                                      );
                                      _c.setRate(2.0);
                                      setState(() => _holding = true);
                                    }
                                  : null,
                              onLongPressEnd: _holdSpeedEnabled
                                  ? (_) {
                                      _c.setRate(_rateBeforeHold);
                                      setState(() => _holding = false);
                                    }
                                  : null,
                              onVerticalDragDown: _onVDragDown,
                              onVerticalDragStart: _onVDragStart,
                              onVerticalDragUpdate: _onVDragUpdate,
                              onVerticalDragEnd: _onVDragEnd,
                              onVerticalDragCancel: () {
                                _fullscreenExitStartY = null;
                                _fullscreenRotationPull.value = 0;
                              },
                              // Nulled rather than no-op'd when the setting is off:
                              // a live recognizer still joins the gesture arena and
                              // would swallow any tap that drifted sideways, so the
                              // controls would stop toggling on a slightly sloppy tap.
                              onHorizontalDragStart: _swipeSeekEnabled
                                  ? _onHDragStart
                                  : null,
                              onHorizontalDragUpdate: _swipeSeekEnabled
                                  ? _onHDragUpdate
                                  : null,
                              onHorizontalDragEnd: _swipeSeekEnabled
                                  ? _onHDragEnd
                                  : null,
                            ),
                          ),
                          // Tap zones — translucent so drags still reach the layer
                          // below. Thirds match the old seek trigger areas. The
                          // SizedBox.expand gives each zone a full-height hit area.
                          // All three carry a bare onTap (no double-tap recognizer,
                          // which would hold the arena and stall every single tap by
                          // 300ms); _tapZone sorts toggle from seek itself.
                          Row(
                            children: [
                              Expanded(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.translucent,
                                  onTap: () => _tapZone(-1),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                              Expanded(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.translucent,
                                  onTap: () => _tapZone(0),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                              Expanded(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.translucent,
                                  onTap: () => _tapZone(1),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),

                  // 3. Buffering spinner when controls are hidden. Faded in/out
                  // (not hard-popped) so a quick stall doesn't flash the spinner.
                  StreamBuilder<bool>(
                    stream: _c.player.stream.buffering,
                    builder: (context, snap) {
                      final show =
                          (snap.data ?? _c.player.state.buffering) &&
                          (_c.player.state.width ?? 0) > 0 &&
                          !_controlsVisible;
                      return IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: show ? 1 : 0,
                          duration: const Duration(milliseconds: 150),
                          // The spinner is kept mounted (so it can fade), but a
                          // CircularProgressIndicator spins forever via a repeating
                          // ticker — which scheduled a Flutter frame every vsync and
                          // pinned the whole player at 60fps even while invisible and
                          // the video sat idle. TickerMode freezes it unless it's
                          // actually showing, letting the panel fall to the video's
                          // real rate. The AnimatedOpacity's own ticker is outside
                          // this, so the fade still plays.
                          child: TickerMode(
                            enabled: show,
                            child: Center(
                              child: SizedBox(
                                width: 36,
                                height: 36,
                                child: CircularProgressIndicator(
                                  color: AppColors.accent,
                                  strokeWidth: 2.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),

                  // 3b. Transient status toast (e.g. auto-failover "Switching
                  // server…" when a started source stalls), pinned near the top.
                  ValueListenableBuilder<String?>(
                    valueListenable: _c.toast,
                    builder: (context, msg, _) {
                      if (msg == null) return const SizedBox.shrink();
                      return Positioned(
                        top: 16,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.8),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                msg,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),

                  // 4. Double-tap seek indicator: an edge gradient
                  // wash on the tapped side + an icon disc + the running total,
                  // sliding/fading in. Re-keyed per tap so it replays each time.
                  if (_seekSide != 0)
                    _SeekIndicator(
                      key: ValueKey(_seekTick),
                      side: _seekSide,
                      accumSeconds: _seekAccum,
                    ),

                  // 4b. Brightness / volume HUD (MX/CloudStream-style) while swiping —
                  // a side-rail bar pinned to the half being swiped; fades out on
                  // release (auto-hide).
                  IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: _hudVisible ? 1 : 0,
                      duration: Duration(milliseconds: _hudVisible ? 120 : 260),
                      curve: Curves.easeOut,
                      child: Align(
                        // Show the indicator on the OPPOSITE side to the swiping
                        // finger, so your hand doesn't cover it: brightness (left
                        // swipe) → right rail; volume (right swipe) → left rail.
                        alignment: _hudIsBrightness
                            ? const Alignment(
                                0.88,
                                0.0,
                              ) // brightness → RIGHT rail
                            : const Alignment(-0.88, 0.0), // volume → LEFT rail
                        child: _AdjustHud(
                          value: _hudValue,
                          isBrightness: _hudIsBrightness,
                        ),
                      ),
                    ),
                  ),

                  // 5. 2x-hold chip (top-center). Same translucent-black chip as
                  // the bottom bar rather than the old opaque surface2 block with
                  // accent text. Carried a little more alpha than those, though:
                  // holding for 2x doesn't raise the controls, so this sits on raw
                  // video with no scrim under it to help legibility.
                  if (_holding)
                    Positioned(
                      top: 12,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.5),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(10, 6, 12, 6),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.fast_forward_rounded,
                                  color: Colors.white,
                                  size: 18,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '2×',
                                  style: AppText.caption.copyWith(
                                    color: Colors.white,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    height: 1.1,
                                    letterSpacing: 0.3,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 4c. Horizontal drag-to-seek time bubble.
                  if (_hSeeking)
                    Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                          child: Text(
                            '${_fmtDur(_hSeekTarget)} / ${_fmtDur(_duration)}',
                            style: AppText.headline.copyWith(
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 6. Controls overlay (phone only — TV uses PlayerTvControls above).
                  if (!sl<AppMode>().isTv && !_locked && _usesGlassHud(context))
                    _GlassDock(
                      screen: this,
                      visible: _controlsVisible && !_inPip,
                    )
                  else if (!sl<AppMode>().isTv && !_locked)
                    AnimatedOpacity(
                      opacity: _controlsVisible ? 1 : 0,
                      // Snappy pop-in, gentle fade-out; eased so it reads as fast.
                      duration: Duration(
                        milliseconds: _controlsVisible ? 160 : 240,
                      ),
                      curve: Curves.easeOutCubic,
                      child: IgnorePointer(
                        ignoring: !_controlsVisible,
                        child: _ControlsOverlay(
                          controller: _c,
                          state: state,
                          visible: _controlsVisible,
                          showTitle: widget.showTitle,
                          duration: _duration,
                          zoomLabel: _fits[_fitIndex].$2,
                          onDurationChanged: (d) {
                            if (mounted && d != _duration) {
                              setState(() => _duration = d);
                            }
                          },
                          onInteract: _bumpControls,
                          onRotate: _toggleOrientation,
                          portraitMode: _portraitMode,
                          onBack: _handlePlayerBack,
                          onSpeed: _openSpeedSheet,
                          onAudioSubs: _openAudioSubsSheet,
                          onQuality: _openQualitySheet,
                          onSources: _openSourceSheet,
                          onLock: _toggleLock,
                          onSettings: _openSettings,
                          barConfig: _barConfig,
                          onZoom: _cycleFit,
                          onMinimize: _minimizeAction,
                          onPip: _pipSupported ? _enterPip : null,
                          onSwitchPlayer: _canSwitchToNative
                              ? _switchToNativePlayer
                              : null,
                          onTranslate: _c.canTranslateSub
                              ? _openTranslateSheet
                              : null,
                          onSleep: _openSleepSheet,
                          sleepActive: _sleepActive,
                          decoderLabel: _shortDecoder(_c.decoderMode),
                          onDecoder: _openDecoderSheet,
                          onEpisodes: _c.episodes.length > 1
                              ? _openEpisodesPanel
                              : null,
                          onNext: _onNextTap,
                          onPrev: _c.state.currentIndex > 0
                              ? () {
                                  _c.playPrevious();
                                  _bumpControls();
                                }
                              : null,
                          megaSkipEnabled: _megaSkipEnabled,
                          megaSkipSeconds: _megaSkipSeconds,
                          onMegaSkip: _megaSkip,
                          onChat: (_room.room != null)
                              ? () => setState(() => _chatOpen = !_chatOpen)
                              : null,
                          onInfo: _infoFields.isEmpty
                              ? null
                              : () {
                                  setState(
                                    () => _infoPanelOpen = !_infoPanelOpen,
                                  );
                                  _bumpControls();
                                },
                          infoOpen: _infoPanelOpen,
                          showQuality: _alwaysShowQuality,
                          onScreenshot: _captureScreenshot,
                          onEnhance: _openEnhanceSheet,
                          enhanceActive:
                              sl<PlaybackPrefs>().anime4kOn,
                          onColorProfile: _openColorProfileSheet,
                          ambientActive:
                              sl<PlaybackPrefs>().ambientPlayer ||
                              sl<PlaybackPrefs>().ambientLandscape,
                          onAmbientToggle: _toggleAmbientPlayer,
                        ),
                      ),
                    )
                  else if (!sl<AppMode>()
                      .isTv) // phone locked: show unlock button
                    AnimatedOpacity(
                      opacity: _controlsVisible ? 1 : 0,
                      duration: Duration(
                        milliseconds: _controlsVisible ? 160 : 240,
                      ),
                      curve: Curves.easeOutCubic,
                      child: IgnorePointer(
                        ignoring: !_controlsVisible,
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _RoundIconButton(
                                icon: Icons.lock_rounded,
                                onTap: _toggleLock,
                                semanticLabel: 'Unlock controls',
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Tap to unlock',
                                style: AppText.caption.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                  // 6b. Player info overlay ("stats for nerds") — the fields the
                  // user ticked in Settings, toggled by the ⓘ button (top-left,
                  // below the top bar on phone; Info button in the bar on TV).
                  // Persists until toggled off.
                  if (!_locked && _infoPanelOpen && _infoFields.isNotEmpty)
                    Positioned(
                      left: 16,
                      top: MediaQuery.of(context).padding.top + 58,
                      child: IgnorePointer(
                        child: _InfoOverlay(
                          controller: _c,
                          fields: _infoFields,
                        ),
                      ),
                    ),

                  // 6b-iii. Camera flash on screenshot capture.
                  Positioned.fill(
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: _flashing ? 0.85 : 0,
                        duration: const Duration(milliseconds: 110),
                        child: const ColoredBox(color: Colors.white),
                      ),
                    ),
                  ),

                  // 6c. Manual skip action for the current segment.
                  if (!_locked &&
                      !_upNext &&
                      !sl<AppMode>().isTv &&
                      (!_usesGlassHud(context) || !_controlsVisible))
                    StreamBuilder<Duration>(
                      stream: _positionBySecond,
                      builder: (context, snap) {
                        final btn = _skipButtonFor(
                          snap.data ?? Duration.zero,
                          controlsVisible: _controlsVisible,
                        );
                        if (btn == null) return const SizedBox.shrink();
                        // Sit low (Netflix-style) while watching; slide up above the
                        // seek bar when the controls are showing so they never clash.
                        return AnimatedAlign(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOut,
                          alignment: Alignment(
                            0.94,
                            _controlsVisible ? 0.4 : 0.74,
                          ),
                          child: _usesGlassHud(context)
                              ? KeyedSubtree(
                                  key: _glassSkipPlacementKey,
                                  child: btn,
                                )
                              : btn,
                        );
                      },
                    ),

                  // 6c-ii. MegaSkip lives in the control bar (above the seek bar)
                  // inside _ControlsOverlay — see its `megaSkip*` params below.

                  // 6c-iii. Brief centered "+Ns" flash right after a MegaSkip tap.
                  if (_megaFlash)
                    IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.keyboard_double_arrow_right_rounded,
                                color: Colors.white,
                                size: 22,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '+${_megaSkipSeconds}s',
                                style: AppText.headline.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                  // 6d. Outro "Next Episode" pill — lets the user jump ahead near
                  // the end of the episode before the auto "Up next" card appears.
                  // Only when controls are hidden — the control bar already has a
                  // Next button, and this pill would overlap the bottom seek bar.
                  if (!_locked && !_upNext && !_controlsVisible)
                    _buildOutroNextButton(),

                  // 7. Up-next card (auto-advance countdown).
                  if (_upNext) _buildUpNextCard(),
                  if (_pillShown && !_upNext && !_locked)
                    _buildNextUpPillFullscreen(),

                  // 8. In-room chat panel — slides in from the right when _chatOpen.
                  // Gated on an active room; collapsed when leaving.
                  if (_room.room != null && _chatOpen)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      right: 0,
                      child: SafeArea(
                        left: false,
                        right: false,
                        child: RoomChatPanel(
                          controller: _room,
                          onClose: () => setState(() => _chatOpen = false),
                        ),
                      ),
                    ),

                  // 9. Cast remote panel — replaces the normal gesture + controls
                  // layer while a Chromecast session is active. Consumes all taps so
                  // the gesture layer underneath is inert during casting.
                  AnimatedBuilder(
                    animation: sl<CastController>(),
                    builder: (context, _) {
                      final castCtrl = sl<CastController>();
                      if (castCtrl.state != CastState.connected) {
                        return const SizedBox.shrink();
                      }
                      return Positioned.fill(
                        child: _CastRemotePanel(
                          deviceName: castCtrl.deviceName ?? 'TV',
                          showTitle: widget.showTitle,
                          cover: widget.cover,
                          loadError: castCtrl.loadError,
                          onBack: () => Navigator.of(context).maybePop(),
                          onStop: () => castCtrl.stop(),
                          onSources: _openSourceSheet,
                          onAudioSubs: () =>
                              _openAudioSubsSheet(castMode: true),
                        ),
                      );
                    },
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    // On TV: wrap with a PopScope so the first Back press hides the bar
    // (and only the second press pops the route). On phone this is unchanged.
    if (sl<AppMode>().isTv) {
      return PopScope(
        canPop: !_tvBarVisible,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _tvBarVisible) setState(() => _tvBarVisible = false);
        },
        child: scaffold,
      );
    }
    // Phone: guard the close with the user's Close-confirmation setting.
    // 'direct' pops straight through (canPop true); the other two are vetoed
    // and routed to _handleCloseRequest. This catches the back button, the
    // system/gesture back, and the cast-panel back — all of which maybePop().
    // Back goes from fullscreen to the watch page, then docks eligible
    // playback on the mobile app.
    return PopScope(
      canPop:
          !(_presentation == PlayerPresentation.fullscreen &&
              _watchPageEnabled) &&
          !_supportsMinimize &&
          sl<PlaybackPrefs>().closeConfirmation == 'direct',
      onPopInvokedWithResult: (didPop, _) {
        AppLogger.instance.log(
          '[player-route] pop didPop=$didPop loading=${_c.state.loadingSources} '
          'closeMode=${sl<PlaybackPrefs>().closeConfirmation} '
          'deadEnd=$_handlingDeadEnd',
        );
        if (didPop) return;
        if (_presentation == PlayerPresentation.fullscreen &&
            _watchPageEnabled) {
          _enterWatchPage();
          return;
        }
        final minimize = _minimizeAction;
        if (minimize != null) {
          // On the watch page Back plays the same morph as dragging down.
          if (_presentation == PlayerPresentation.watchPage) {
            _minimizeRequests.value++;
          } else {
            minimize();
          }
        } else {
          _handleCloseRequest();
        }
      },
      child: scaffold,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ─────────────────────────────────────────────────────────────────────────────
// Cast remote panel — shown full-screen while a Chromecast session is active.
// Hides the Video widget behind it and provides a seek bar + play/pause / ±10s
// / Stop casting controls bound to CastController's live position/duration.
// ─────────────────────────────────────────────────────────────────────────────

/// One static skeleton bar for the portrait loading shell.
class _ShellBar extends StatelessWidget {
  const _ShellBar({required this.width, required this.height, this.radius = 6});

  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: AppColors.surface2,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// Phone-remote adapter for this screen's mpv player on Android TV.
///
/// Reports the shared player state keys and runs the phone's playback
/// commands and TV settings through the same controller calls the in-player
/// controls and sheets make. Registered with [TvRemotePlayers] only on
/// Android TV.
class _ScreenRemotePlayer implements TvRemotePlayer {
  /// Wraps the player screen [s].
  _ScreenRemotePlayer(this.s);

  /// The player screen whose mpv player this adapter drives.
  final _PlayerScreenState s;

  @override
  String get kind => 'mpv';

  /// True once the screen is mounted and its player session exists.
  bool get _isReady => s.mounted && s._ready;

  /// Audio tracks offered to the phone, the same list as the in-player audio
  /// sheet (no 'auto' / 'no' entries).
  List<AudioTrack> get _audio => s._c.mediaAudioTracks;

  /// Subtitle tracks offered to the phone, the same list as the in-player
  /// subtitle sheet (no 'auto' / 'no' entries).
  List<SubtitleTrack> get _subs => s._c.mediaSubtitleTracks;

  /// Reads a JSON number (or numeric string) as an int, 0 when missing.
  static int _int(Object? v) =>
      v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;

  /// Episode label in the in-player episodes panel's style:
  /// `Episode N · title`, or `Episode N` when there is no real name.
  static String _episodeLabel(Episode e, int i) {
    final n = e.number?.toInt() ?? (i + 1);
    final title = episodeDisplayTitle(e, number: n) ?? '';
    return title.isEmpty ? 'Episode $n' : 'Episode $n · $title';
  }

  /// The detected skip interval under [pos], or null when there is none.
  SkipInterval? _skipAt(Duration pos) {
    for (final iv in s._c.currentSkips) {
      if (pos >= iv.start && pos < iv.end) return iv;
    }
    return null;
  }

  /// Opaque fingerprint of the episode, stream and track lists, so a source
  /// or track pick made from a stale phone list is refused.
  String _optionsVersion() {
    final st = s._c.state;
    return '${identityHashCode(this)}:${st.currentIndex}:'
        '${st.active?.url.hashCode}:'
        '${Object.hashAll([for (final t in _audio) t.id, for (final t in _subs) t.id, for (final q in st.qualities) q.quality])}';
  }

  /// Refuses a source or track pick made from an older list or episode.
  void _guardOptions(Map<String, dynamic> cmd, String list) {
    if (cmd['optionsVersion'] != _optionsVersion()) {
      throw StateError('Player options changed. Open the $list list again.');
    }
    if (_int(cmd['episodeIndex']) != s._c.state.currentIndex) {
      throw StateError('Episode changed. Refresh and try again.');
    }
  }

  /// Refuses a seek while the stream has no known length.
  void _guardSeek() {
    if (s._c.player.state.duration <= Duration.zero) {
      throw StateError('This stream cannot seek');
    }
  }

  @override
  Map<String, dynamic> state() {
    if (!_isReady) return {'active': false};
    final c = s._c;
    final st = c.state;
    final ps = c.player.state;
    final episodes = [
      for (final (i, e) in c.episodes.indexed) _episodeLabel(e, i),
    ];
    final index = st.currentIndex;
    final skip = s._skipIntroEnabled ? _skipAt(ps.position) : null;
    final audio = _audio;
    final subs = _subs;
    return {
      'active': true,
      'playerForeground': ModalRoute.of(s.context)?.isCurrent == true,
      'title': s.widget.showTitle ?? 'Zangetsu',
      'episodeLabel': index >= 0 && index < episodes.length
          ? episodes[index]
          : '',
      'episodeIndex': index,
      'episodes': episodes,
      'optionsVersion': _optionsVersion(),
      'positionMs': ps.position.inMilliseconds,
      'durationMs': ps.duration.inMilliseconds < 0
          ? 0
          : ps.duration.inMilliseconds,
      'playing': ps.playing,
      'buffering': st.loadingSources || ps.buffering,
      'volume': ps.volume.round().clamp(0, 100),
      'playbackError': st.error,
      'megaSkipEnabled': s._megaSkipEnabled,
      'megaSkipSeconds': s._megaSkipSeconds,
      'canSkipIntro': skip != null,
      'skipLabel': skip != null ? skipLabel(skip.type) : 'Skip Intro',
      'qualitySelection': st.qualities.isNotEmpty,
      'sources': [
        for (final (i, src) in st.sources.indexed)
          {
            'index': i,
            'label': src.label ?? 'Source ${i + 1}',
            // Optional extras: older phones ignore them.
            'selected': st.active != null && src.url == st.active!.url,
            if (src.kind != AudioKind.unknown) 'kind': src.kind.name,
          },
      ],
      'tracks': [
        for (final (i, t) in audio.indexed)
          {
            'group': i,
            'track': 0,
            'type': 1,
            'label': t.title ?? t.language ?? 'Track ${i + 1}',
            'selected': t.id == ps.track.audio.id,
          },
        for (final (i, q) in st.qualities.indexed)
          {
            'group': i,
            'track': 0,
            'type': 2,
            'label': q.quality,
            'selected': identical(q, st.activeQuality),
          },
        for (final (i, t) in subs.indexed)
          {
            'group': i,
            'track': 0,
            'type': 3,
            'label': t.title ?? t.language ?? 'Track ${i + 1}',
            'selected': t.id == ps.track.subtitle.id,
          },
      ],
    };
  }

  @override
  Future<void> command(Map<String, dynamic> cmd) async {
    if (cmd['action'] == 'closePlayer') {
      // The phone's Stop button, or a catalogue 'play' that needs the TV free.
      if (!s.mounted) return;
      final route = ModalRoute.of(s.context);
      if (route == null) return;
      if (route.isCurrent) {
        unawaited(Navigator.of(s.context).maybePop());
      } else {
        Navigator.of(s.context).removeRoute(route);
      }
      return;
    }
    if (!_isReady) throw StateError('Player is not ready');
    final c = s._c;
    final st = c.state;
    switch (cmd['action']) {
      case 'toggle':
        c.togglePlay();
      case 'playing':
        if ((cmd['value'] == true) != c.player.state.playing) c.togglePlay();
      case 'rewind':
        _guardSeek();
        c.seekBy(const Duration(seconds: -10));
      case 'forward':
        _guardSeek();
        c.seekBy(const Duration(seconds: 10));
      case 'seek':
        _guardSeek();
        final dur = c.player.state.duration.inMilliseconds;
        c.seekTo(Duration(milliseconds: _int(cmd['positionMs']).clamp(0, dur)));
      case 'seekBy':
        _guardSeek();
        c.seekBy(
          Duration(milliseconds: _int(cmd['deltaMs']).clamp(-60000, 60000)),
        );
      case 'volume':
        await c.player.setVolume(_int(cmd['value']).clamp(0, 100).toDouble());
      case 'previous':
        if (st.loadingSources) {
          throw StateError('An episode is already loading');
        }
        if (st.currentIndex <= 0) {
          throw StateError('No episode in that direction');
        }
        unawaited(c.playPrevious());
      case 'next':
        if (st.loadingSources) {
          throw StateError('An episode is already loading');
        }
        if (!c.hasPlayableNext) {
          throw StateError('No episode in that direction');
        }
        unawaited(c.playNext());
      case 'episode':
        final index = _int(cmd['index']);
        if (index < 0 || index >= c.episodes.length) {
          throw StateError('No episode in that direction');
        }
        if (st.loadingSources) {
          throw StateError('An episode is already loading');
        }
        unawaited(c.openEpisode(index));
      case 'skipIntro':
        if (!s._skipIntroEnabled) {
          throw StateError('Skip Intro is disabled in settings.');
        }
        final iv = _skipAt(c.player.state.position);
        // Nothing under the playhead is a quiet no-op, like the native player.
        if (iv != null) c.seekTo(iv.end);
      case 'megaSkip':
        if (!s._megaSkipEnabled) {
          throw StateError('Mega Skip is disabled in settings.');
        }
        s._megaSkip();
      case 'source':
        _guardOptions(cmd, 'source');
        final index = _int(cmd['index']);
        if (index < 0 || index >= st.sources.length) {
          throw StateError('Source unavailable');
        }
        unawaited(c.selectSource(st.sources[index]));
      case 'track':
        _guardOptions(cmd, 'track');
        final group = _int(cmd['group']);
        switch (_int(cmd['type'])) {
          case 1:
            final audio = _audio;
            if (group == -1) {
              await c.setAudioTrack(AudioTrack.auto());
            } else if (group >= 0 && group < audio.length) {
              await c.setAudioTrack(audio[group]);
            } else {
              throw StateError('Track list changed');
            }
          case 3:
            final subs = _subs;
            if (group == -1) {
              await c.subtitlesOff();
            } else if (group >= 0 && group < subs.length) {
              await c.setSubtitle(subs[group]);
            } else {
              throw StateError('Track list changed');
            }
          case 2:
            if (group == -1) {
              unawaited(c.chooseQuality(null));
            } else if (group >= 0 && group < st.qualities.length) {
              unawaited(c.chooseQuality(st.qualities[group]));
            } else {
              throw StateError('Track list changed');
            }
          default:
            throw StateError('Track list changed');
        }
      default:
        throw StateError('Unknown playback command');
    }
  }

  @override
  Map<String, dynamic> liveValues() {
    if (!_isReady) return {};
    final c = s._c;
    final ends = s._sleepEndsAt;
    var sleepMinutes = 0;
    if (s._sleepEndOfEpisode) {
      sleepMinutes = -1;
    } else if (ends != null) {
      final left = (ends.difference(DateTime.now()).inSeconds + 59) ~/ 60;
      sleepMinutes = left < 1 ? 1 : left;
    }
    return {
      'speed': c.player.state.rate,
      'subtitleDelayMs': c.subtitleDelay.inMilliseconds,
      'audioDelayMs': c.audioDelay.inMilliseconds,
      'sleepMinutes': sleepMinutes,
    };
  }

  @override
  Future<void> applySetting(String key, Object value) async {
    if (!s.mounted) return;
    final p = sl<PlaybackPrefs>();
    switch (key) {
      case 'subtitleScale':
      case 'subtitlePosition':
      case 'subtitleFont':
      case 'subtitleColorHex':
      case 'subtitleTextOpacity':
      case 'subtitleOutlineColorHex':
      case 'subtitleOutlineType':
      case 'subtitleOutlineWidth':
      case 'subtitleBgOpacity':
        // Already saved by TvRemoteSettings; the next open picks it up.
        if (s._ready) await s._c.applySubtitleStyle();
        return;
      case 'skipIntro':
      case 'megaSkip':
      case 'megaSkipSeconds':
        s._reloadSkipPrefs();
        return;
    }
    if (!s._ready) throw StateError('Player is not ready');
    final c = s._c;
    switch (key) {
      case 'styledSubtitles':
        if (value != p.styledSubtitles) await c.toggleStyledSubtitles();
      case 'audioNormalize':
        if (value != p.audioNormalize) await c.toggleAudioNormalize();
      case 'subtitleDelayMs':
        await c.setSubtitleDelay(Duration(milliseconds: _int(value)));
      case 'audioDelayMs':
        await c.setAudioDelay(Duration(milliseconds: _int(value)));
      case 'speed':
        c.setRateRemembered((value as num).toDouble());
      case 'sleepMinutes':
        final minutes = _int(value);
        if (minutes == 0) {
          s._setSleep(null);
        } else if (minutes == -1) {
          s._setSleep(null, endOfEpisode: true);
        } else {
          s._setSleep(Duration(minutes: minutes));
        }
      default:
        throw StateError('Unknown setting');
    }
  }
}
