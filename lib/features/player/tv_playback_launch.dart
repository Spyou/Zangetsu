// Adapted from PR #232 by Goutam Bohra (frmewtwo).

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';

import '../../core/theme/theme_controller.dart';
import '../../core/di/injector.dart';
import '../../core/metadata/title_logo_service.dart';
import '../../core/models/episode.dart';
import '../../core/models/media_item.dart';
import '../../core/models/video_source.dart';
import '../../core/platform/apple_tv.dart';
import '../../core/playback/tv_playback_helpers.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/playback/resume_store.dart';
import '../../core/repository/source_repository.dart';
import '../../core/tv/tv_load_error_dialog.dart';
import '../../core/tv/tv_playback_failure.dart';
import '../../core/zmode/playback_resolver.dart';
import '../../core/zmode/source_matcher.dart';
import '../../core/nuvio/nuvio_models.dart';
import '../../core/nuvio/nuvio_picker_rows.dart';
import '../../l10n/l10n.dart';
import '../../core/zmode/zmode_ids.dart';
import '../shell/tv_source_picker.dart';
import 'playback_loading_title.dart';
import 'tv_av_native_player.dart';
import 'tv_exo_player_screen.dart';
import 'tv_native_player.dart';

/// Which TV player backend to use.
enum TvPlayerKind {
  /// Stock AVPlayerViewController (Apple TV).
  avPlayerSystem,

  nativeExo,
  exoView,
}

/// How many dead sources to walk past on TV before giving up and asking. The
/// phone player uses the same ceiling (`_maxSourceHops`, player_controller).
const int kMaxTvSourceHops = 3;

/// Pure routing: Apple TV always uses system AVKit; Android TV keeps native
/// Exo vs platform-view.
TvPlayerKind tvPlayerKind({
  required bool appleTv,
  required bool nativeTvPlayer,
}) {
  if (appleTv) return TvPlayerKind.avPlayerSystem;
  if (nativeTvPlayer) return TvPlayerKind.nativeExo;
  return TvPlayerKind.exoView;
}

/// When no playback sources are installed for [showUrl]'s mode, shows the TV
/// install-sources dialog and returns false.
Future<bool> ensureTvPlaybackSourcesOrPrompt(
  BuildContext context, {
  String? showUrl,
}) async {
  debugPrint(
    '[tv-playback] ensureTvPlaybackSourcesOrPrompt · showUrl=$showUrl',
  );
  final failure = noSourcesFailureForPlay(showUrl: showUrl);
  if (failure == null) {
    debugPrint('[tv-playback] ensureTvPlaybackSourcesOrPrompt → sources OK');
    return true;
  }
  debugPrint(
    '[tv-playback] ensureTvPlaybackSourcesOrPrompt → BLOCKED · $failure',
  );
  if (!context.mounted) return false;
  await showTvPlaybackLoadError(context, failure: failure, pinnedSourceId: nuvioPinnedForTv(showUrl));
  return false;
}

/// Routes a TV play request to the platform player.
///
/// When [skipOverlay] is true the blocking "Finding …" overlay is suppressed
/// — the caller is already confident the source works (e.g. Continue Watching
/// resume) so there's no need to cover the screen while sources resolve.
Future<void> launchTvPlayback({
  required BuildContext context,
  required String sourceId,
  required List<Episode> episodes,
  required int startIndex,
  required ResumeStore resume,
  required Future<List<VideoSource>> Function(String episodeUrl) resolveSources,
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
  MediaItem? listItem,
  String? synopsis,
  String? year,
  List<String> cast = const [],
  bool skipOverlay = false,

  /// Where the watch history says the [startIndex] episode was left. It is
  /// written as this device's resume mark when there is none (another audio
  /// version or entry) or when it differs (the episode was played on another
  /// device since). A mark the viewer set to "watched" by hand is kept.
  Duration? startPosition,
  Duration? startDuration,

  /// How many dead sources this attempt has already walked past. 0 is a fresh
  /// play; anything higher is an automatic hop and must NOT reset what we
  /// just learned. See the invalidateWinner guard below.
  int sourceHop = 0,
}) async {
  debugPrint(
    '[tv-playback] launchTvPlayback · sourceId=$sourceId '
    'episodes=${episodes.length} startIdx=$startIndex '
    'showUrl=$showUrl showTitle=$showTitle category=$category',
  );
  // Episode tap / Retry — drop any remembered miss and over-budget cooldowns
  // so sources that timed out on the last attempt get another chance. Auto
  // next-episode and probes keep those cooldowns; this path is intentional.
  //
  // NOT on a source hop: invalidateWinner clears the unplayable set too, so
  // hopping through here would forget the dead source we just excluded and
  // the sweep would hand back the same one, forever.
  if (sourceHop == 0 &&
      showUrl != null &&
      ZmodeIds.isZ(showUrl) &&
      startIndex >= 0 &&
      startIndex < episodes.length &&
      sl.isRegistered<PlaybackResolver>()) {
    sl<PlaybackResolver>().invalidateWinner(episodes[startIndex].url);
  }
  final mode = playbackContentMode(showUrl: showUrl);
  if (!await ensureTvPlaybackSourcesOrPrompt(context, showUrl: showUrl)) {
    return;
  }
  if (sourceHop == 0 &&
      startPosition != null &&
      startPosition > Duration.zero &&
      startIndex >= 0 &&
      startIndex < episodes.length) {
    await _seedResumeMark(
      resume,
      sourceId: sourceId,
      showId: showUrl ?? sourceId,
      episodeId: episodes[startIndex].id,
      position: startPosition,
      duration: startDuration ?? Duration.zero,
    );
    if (!context.mounted) return;
  }

  // First hop only — a source retry is the same play, not a new title.
  if (sourceHop == 0) {
    final item =
        listItem ??
        mediaItemForPlayback(
          sourceId: sourceId,
          showUrl: showUrl,
          showTitle: showTitle,
          cover: cover,
          coverHeaders: coverHeaders,
          malId: malId,
          tmdbId: tmdbId,
          tmdbIsTv: tmdbIsTv,
          imdbId: imdbId,
        );
    if (item != null) maybeAutoAddToMyList(item);
  }

  final prefs = sl<PlaybackPrefs>();
  final kind = tvPlayerKind(
    appleTv: isAppleTv,
    nativeTvPlayer: prefs.nativeTvPlayer,
  );
  debugPrint(
    '[tv-playback] launchTvPlayback · playerKind=$kind '
    'appleTv=$isAppleTv nativeTvPlayer=${prefs.nativeTvPlayer}',
  );

  TvPlaybackLoadFailure? resolveFailure;
  Future<List<VideoSource>> trackedResolve(String url) async {
    debugPrint('[tv-playback] resolveSources · $url');
    try {
      final streams = await resolveSources(url);
      debugPrint(
        '[tv-playback] resolveSources → ${streams.length} streams '
        'for $url',
      );
      if (streams.isEmpty) {
        resolveFailure ??= const TvPlaybackLoadFailure(
          TvPlaybackLoadFailureKind.episodeNotAvailable,
        );
        debugPrint('[tv-playback] resolveSources → EMPTY streams');
      }
      return streams;
    } catch (e) {
      resolveFailure ??= classifyPlaybackError(e, mode: mode);
      debugPrint('[tv-playback] resolveSources → ERROR $e');
      rethrow;
    }
  }

  final startupLogo = ThemeController.titleLogo
      ? (loadingLogo ??
            listItem?.titleLogo ??
            (listItem != null && sl.isRegistered<TitleLogoService>()
                ? sl<TitleLogoService>().cachedLogoFor(listItem)
                : null))
      : null;
  VoidCallback? dismissLoading;
  if (!skipOverlay && kind == TvPlayerKind.avPlayerSystem && context.mounted) {
    dismissLoading = showTvPlaybackLoadingOverlay(
      context,
      child: PlaybackLoadingTitle(
        title: showTitle?.trim() ?? '',
        logo: startupLogo,
        status: context.l10n.loading,
      ),
    );
  }

  try {
    if (kind == TvPlayerKind.avPlayerSystem) {
      TvAvNativePlayer.lastFailure = null;
      final started = await TvAvNativePlayer.play(
        sourceId: sourceId,
        episodes: episodes,
        startIndex: startIndex,
        resume: resume,
        resolveSources: trackedResolve,
        showUrl: showUrl,
        showTitle: showTitle,
        cover: cover,
        coverHeaders: coverHeaders,
        loadingArtwork: loadingArtwork ?? listItem?.banner,
        l10n: context.mounted
            ? context.l10n
            : lookupAppLocalizations(const Locale('en')),
        isMovie: isMovie,
        onOpeningPlayer: dismissLoading,
        category: category,
        availableCategories: availableCategories,
        malId: malId,
        scrobbleTitle: scrobbleTitle,
        tmdbId: tmdbId,
        tmdbIsTv: tmdbIsTv,
        imdbId: imdbId,
      );
      if (!started && context.mounted) {
        // Dismiss the loading overlay BEFORE showing the error dialog so
        // the user doesn't see both the overlay and the dialog simultaneously.
        dismissLoading?.call();
        await showTvPlaybackLoadError(
          context,
          pinnedSourceId: nuvioPinnedForTv(showUrl),
          failure:
              TvAvNativePlayer.lastFailure ??
              resolveFailure ??
              TvPlaybackLoadFailure(
                TvPlaybackLoadFailureKind.generic,
                mode: mode,
              ),
        );
      }
      return;
    }

    if (kind == TvPlayerKind.nativeExo) {
      TvNativePlayer.lastFailure = null;
      TvNativePlayer.lastPlaybackErrorCode = null;
      final started = await TvNativePlayer.play(
        sourceId: sourceId,
        episodes: episodes,
        startIndex: startIndex,
        resume: resume,
        resolveSources: trackedResolve,
        pollSources: pollSources,
        showUrl: showUrl,
        showTitle: showTitle,
        cover: cover,
        coverHeaders: coverHeaders,
        loadingArtwork: loadingArtwork ?? listItem?.banner,
        loadingLogo: startupLogo,
        category: category,
        availableCategories: availableCategories,
        malId: malId,
        scrobbleTitle: scrobbleTitle,
        tmdbId: tmdbId,
        tmdbIsTv: tmdbIsTv,
        isMovie: isMovie,
        imdbId: imdbId,
        synopsis: synopsis,
        year: year,
        cast: cast,
      );
      if (!started && context.mounted) {
        dismissLoading?.call();
        await showTvPlaybackLoadError(
          context,
          pinnedSourceId: nuvioPinnedForTv(showUrl),
          failure:
              TvNativePlayer.lastFailure ??
              resolveFailure ??
              TvPlaybackLoadFailure(
                TvPlaybackLoadFailureKind.generic,
                mode: mode,
              ),
        );
        return;
      }
      // A fatal ExoPlayer error (stream resolved, but the player couldn't
      // decode/play it) — offer Try Next Source / Select Source / Close.
      // Only meaningful when the catalogue can sweep other sources (zm
      // metadata); for a direct source there's nothing else to try, so just
      // surface the generic error dialog.
      final errorCode = TvNativePlayer.lastPlaybackErrorCode;
      if (errorCode != null) {
        dismissLoading?.call();
        final isZm = (showUrl != null && ZmodeIds.isZ(showUrl));
        // Replay the episode that failed — the viewer may have moved on from
        // the one this session opened on.
        final reported = TvNativePlayer.lastPlaybackErrorIndex;
        final failedIndex =
            reported != null && reported >= 0 && reported < episodes.length
            ? reported
            : startIndex;
        // The dead source has just been excluded for this episode by
        // TvNativePlayer._handlePlaybackError, so a re-resolve lands on a
        // different one. Walk on silently, the way the phone player does,
        // instead of making the viewer read a dialog and pick "Try Next
        // Source" for something the app can work out on its own. The dialog
        // is still there once the hops run out.
        if (isZm && sourceHop < kMaxTvSourceHops && context.mounted) {
          debugPrint(
            '[tv-playback] playbackError · auto-hop '
            '${sourceHop + 1}/$kMaxTvSourceHops (code=$errorCode)',
          );
          await launchTvPlayback(
            context: context,
            sourceId: sourceId,
            episodes: episodes,
            startIndex: failedIndex,
            resume: resume,
            resolveSources: resolveSources,
            pollSources: pollSources,
            showUrl: showUrl,
            showTitle: showTitle,
            cover: cover,
            coverHeaders: coverHeaders,
            loadingArtwork: loadingArtwork,
            loadingLogo: loadingLogo,
            synopsis: synopsis,
            year: year,
            cast: cast,
            category: category,
            availableCategories: availableCategories,
            malId: malId,
            scrobbleTitle: scrobbleTitle,
            tmdbId: tmdbId,
            tmdbIsTv: tmdbIsTv,
            isMovie: isMovie,
            imdbId: imdbId,
            listItem: listItem,
            sourceHop: sourceHop + 1,
          );
          return;
        }
        if (!isZm && context.mounted) {
          await showTvPlaybackLoadError(
            context,
            pinnedSourceId: nuvioPinnedForTv(showUrl),
            failure: TvPlaybackLoadFailure(
              TvPlaybackLoadFailureKind.generic,
              mode: mode,
            ),
          );
        } else if (context.mounted) {
          await _handleTvPlaybackFailure(
            context,
            errorCode: errorCode,
            showTitle: showTitle ?? showUrl ?? sourceId,
            showUrl: showUrl,
            launchAgain: () => launchTvPlayback(
              context: context,
              sourceId: sourceId,
              episodes: episodes,
              startIndex: failedIndex,
              resume: resume,
              resolveSources: resolveSources,
              pollSources: pollSources,
              showUrl: showUrl,
              showTitle: showTitle,
              cover: cover,
              coverHeaders: coverHeaders,
              loadingArtwork: loadingArtwork,
              loadingLogo: loadingLogo,
              synopsis: synopsis,
              year: year,
              cast: cast,
              category: category,
              availableCategories: availableCategories,
              malId: malId,
              scrobbleTitle: scrobbleTitle,
              tmdbId: tmdbId,
              tmdbIsTv: tmdbIsTv,
              isMovie: isMovie,
              imdbId: imdbId,
              listItem: listItem,
              skipOverlay: true,
              // Still the same play: a fresh hop count would run
              // invalidateWinner and forget the dead sources just excluded,
              // so Try Next Source / Select Source got the same one back.
              sourceHop: sourceHop + 1,
            ),
          );
        }
      }
      return;
    }

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => TvExoPlayerScreen(
          sourceId: sourceId,
          episodes: episodes,
          startIndex: startIndex,
          resume: resume,
          resolveSources: trackedResolve,
          pollSources: pollSources,
          showUrl: showUrl,
          showTitle: showTitle,
          cover: cover,
          coverHeaders: coverHeaders,
          category: category,
          availableCategories: availableCategories,
          malId: malId,
          scrobbleTitle: scrobbleTitle,
          tmdbId: tmdbId,
          tmdbIsTv: tmdbIsTv,
          imdbId: imdbId,
        ),
      ),
    );
  } on NoSourceMatch catch (e) {
    debugPrint('[tv-playback] launchTvPlayback · NoSourceMatch caught · $e');
    if (context.mounted) {
      await showTvPlaybackLoadError(
        context,
        pinnedSourceId: nuvioPinnedForTv(showUrl),
        failure: classifyPlaybackError(e, mode: mode),
      );
    }
  } on EpisodeNotAvailable catch (e) {
    debugPrint(
      '[tv-playback] launchTvPlayback · EpisodeNotAvailable caught · $e',
    );
    if (context.mounted) {
      await showTvPlaybackLoadError(
        context,
        pinnedSourceId: nuvioPinnedForTv(showUrl),
        failure: classifyPlaybackError(e, mode: mode),
      );
    }
  } finally {
    dismissLoading?.call();
  }
}

/// Writes a resume mark at [position] for [episodeId] unless one exists, so
/// every TV player opens the episode there. Players read only the resume
/// store, so this is how a position known from the watch history reaches them.
Future<void> _seedResumeMark(
  ResumeStore resume, {
  required String sourceId,
  required String showId,
  required String episodeId,
  required Duration position,
  required Duration duration,
}) async {
  final mark = resume.get(sourceId, showId, episodeId);
  if (mark != null) {
    // A hand-set "watched" stays as the viewer left it.
    if (mark.markedWatched) return;
    // Resume marks live on this device only; the watch history syncs. The
    // TV players write both at the same moment, so the history is never
    // older than this mark: when they differ, the episode was played on
    // another device (the phone) since, and the history has the newer spot.
    if ((mark.position - position).abs() < const Duration(seconds: 5)) return;
  }
  debugPrint(
    '[tv-playback] seeding resume mark · $episodeId @ ${position.inSeconds}s '
    '(was ${mark?.position.inSeconds}s)',
  );
  await resume.save(sourceId, showId, episodeId, position, duration);
}

/// Handles a fatal playback error from the native player (the stream resolved
/// but ExoPlayer couldn't play it). Asks the user what to do:
///
///  - **Try Next Source**: re-runs resolution. The failed source was already
///    marked unhealthy + its winner cache invalidated by [TvNativePlayer], so
///    the re-resolve sweeps to the next candidate automatically.
///  - **Select Source**: opens the TV source picker; the picked source is made
///    the preferred one (via SourceMatcher), then playback re-launches.
///  - **Close**: just dismisses.
Future<void> _handleTvPlaybackFailure(
  BuildContext context, {
  required String errorCode,
  required String showTitle,
  required String? showUrl,
  required Future<void> Function() launchAgain,
}) async {
  final action = await showTvPlaybackErrorDialog(
    context,
    errorCode: errorCode,
    showTitle: showTitle,
    pinnedSourceId: nuvioPinnedForTv(showUrl),
  );
  debugPrint('[tv-playback] _handleTvPlaybackFailure · action=$action');
  switch (action) {
    case TvPlaybackErrorAction.tryNext:
      debugPrint(
        '[tv-playback] _handleTvPlaybackFailure → relaunch (next source)',
      );
      await launchAgain();
    case TvPlaybackErrorAction.selectSource:
      await _pickSourceAndRelaunch(context, showUrl, showTitle, launchAgain);
    case TvPlaybackErrorAction.close:
      break;
  }
}

/// Opens the TV source picker; the picked source becomes the preferred one for
/// this kind (SourceMatcher), then playback re-launches so the resolver routes
/// through the user's choice.
Future<void> _pickSourceAndRelaunch(
  BuildContext context,
  String? showUrl,
  String showTitle,
  Future<void> Function() launchAgain,
) async {
  if (!context.mounted) return;
  final currentId = sl.isRegistered<SourceRepository>()
      ? sl<SourceRepository>().sourceId
      : '';
  final canonical = showUrl == null ? null : ZmodeIds.parseShow(showUrl);
  await showDialog<void>(
    context: context,
    barrierColor: Colors.black54,
    builder: (ctx) => TvSourcePicker(
      currentId: currentId,
      extraMovieRows: nuvioPickerRows(canonical),
      onPick: (id) async {
        // Make the picked source preferred for this title's kind so the
        // resolver ranks it first (the failed one is already dead).
        final c = showUrl != null ? ZmodeIds.parseShow(showUrl) : null;
        if (c != null && sl.isRegistered<SourceMatcher>()) {
          if (isNuvioId(id)) {
            await sl<SourceMatcher>().pinTitleToSource(c, id, title: showTitle);
          } else {
            await sl<SourceMatcher>().selectSource(c.kind, id);
          }
        }
        Navigator.of(ctx).pop();
        await launchAgain();
      },
    ),
  );
}
