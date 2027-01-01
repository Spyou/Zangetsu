// Adapted from PR #232 by Goutam Bohra (frmewtwo).
import '../../core/ui/performance_prefs.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:cue/cue.dart';
import 'package:flutter/cupertino.dart' show CupertinoPicker;
import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform, TargetPlatform, listEquals;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:video_player/video_player.dart' as preview;
import '../player/native_mpv_route.dart';
import '../player/engine/z_types.dart' show Media;
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/zmode/season_chain.dart';
import '../../core/zmode/metadata_provider_prefs.dart';
import '../../core/ui/adaptive_layout.dart';
import '../../core/ui/poster_card.dart';
import '../../core/metadata/title_badges.dart';
import 'letterbox_detector.dart';
import '../../core/ui/backdrop_focus.dart';
import '../../core/ui/image_fade.dart';
import '../../core/ui/detail_prefs.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/poster_palette.dart';
import '../../core/ui/mobile_hero_art.dart';
import '../player/engine/z_player.dart';
import '../player/engine/z_player_factory.dart';
import '../../core/ui/tmdb_hero_banner.dart';
import '../../core/metadata/synopsis.dart';
import '../../core/models/film.dart';
import '../../core/mode/content_mode_cubit.dart';
import '../../core/zmode/metadata_filters.dart';
import '../../core/zmode/zmode_module.dart';
import '../../core/zmode/zmode_prefs.dart';
import '../../core/theme/theme_controller.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/app_toast.dart';
import '../../core/download/download_size_estimate.dart';
import '../../core/download/download_prefs.dart';
import '../../core/storage/storage_info.dart';
import 'open_related.dart';
import '../../core/ui/episode_unavailable_dialog.dart';
import '../../core/zmode/playback_resolver.dart';
import 'episode_sources_sheet.dart';
import '../downloads/downloads_screen.dart';
import '../downloads/episode_download_icon.dart';
import '../downloads/episode_download_source_sheet.dart';
import '../auth/auth_cubit.dart';
import 'epub_export_sheet.dart';
import 'chapter_download_range_sheet.dart';
import 'stremio_episode_links_sheet.dart';
import 'chapter_download_selection.dart';
import '../../core/ui/jump_prompt.dart';
import '../../core/app_mode.dart';
import '../../core/cache/app_image_cache.dart';
import '../../core/di/injector.dart';
import '../../core/discord/discord_rpc.dart';
import '../../core/mihon/mihon_extension_service.dart';
import '../../core/mangayomi/mangayomi_cloudflare.dart';
import '../../core/metadata/episode_metadata_service.dart';
import '../../core/metadata/metadata_enrichment.dart';
import '../../core/metadata/title_logo_service.dart';
import '../../core/notify/cs_notify.dart';
import '../../core/notify/notification_service.dart';
import '../../core/notify/subscription_store.dart';
import '../../core/share/share_link.dart';
import '../../core/download/chapter_download.dart';
import '../../core/download/chapter_download_store.dart';
import '../../core/download/chapter_downloader.dart';
import '../../core/download/download_manager.dart';
import '../../core/mode/content_mode.dart';
import '../../core/models/episode.dart';
import '../../core/models/episode_title.dart';
import '../../core/models/media_detail.dart';
import 'chapter_meta.dart';
import 'episode_filter.dart';
import '../player/player_lifecycle.dart';
import 'trailer_route_lifecycle.dart';
import '../../core/models/media_item.dart';
import '../../core/models/media_extras.dart';
import '../../core/models/person.dart';
import '../home/search_screen.dart';
import 'title_search_popup.dart';
import '../people/person_page.dart';
import '../../core/models/video_source.dart';
import '../../core/models/provider_info.dart';
import '../../core/models/watch_status.dart';
import '../../core/playback/filler_service.dart';
import '../../core/playback/list_status_store.dart';
import '../../core/privacy/incognito_mode.dart';
import '../../core/playback/my_list.dart';
import '../../core/ui/episode_player_sheet.dart';
import '../../core/ui/list_status_sheet.dart';
import '../../core/ui/tracker_list_sheet.dart';
import '../../core/ui/tracker_sync_sheet.dart';
import '../../core/tracker/airing_countdown.dart';
import '../../core/tracker/tracker.dart';
import '../../core/tracker/tracker_binding_store.dart';
import '../../core/tracker/tracker_hub.dart';
import '../../core/stremio/stremio_manager.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/stremio/stremio_stream_mapping.dart';
import '../../core/playback/playback_prefs.dart';
import '../player/mpv_player_pool.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/title_prefs.dart';
import '../../core/playback/watch_history.dart';
import '../../core/provider/cf_solve_needed.dart';
import '../../core/provider/cloudstream_provider.dart';
import '../../core/provider/provider_manager.dart';
import '../../core/provider/provider_registry.dart';
import '../../core/reading/chapter_nav.dart';
import '../../core/reading/read_history.dart';
import '../../core/reading/read_store.dart';
import '../../core/logging/app_logger.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/repository/source_actions.dart' as source_actions;
import '../../core/repository/source_repository.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/trailer/trailer_service.dart';
import '../../core/tv/tv_adapt.dart';
import '../../core/tv/tv_art.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/tv/tv_smooth_scroll.dart';
import '../../core/tv/tv_list_focusable.dart';
import '../../core/zmode/metadata_repository.dart';
import '../../core/zmode/source_matcher.dart';
import '../../core/ui/source_switcher.dart';
import '../sources/zangetsu_sources_screen.dart';
import '../../core/zmode/match_store.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../core/aniyomi/aniyomi_image_provider.dart';
import '../../core/mihon/mihon_image_provider.dart';
import '../../core/ui/badge.dart';
import '../../core/ui/route_observer.dart';
import '../../core/ui/states.dart';
import '../player/player_screen.dart';
import '../companion/remote_session.dart';
import '../player/episode_player_route.dart';
import '../player/tv_playback_launch.dart';
import '../reader/manga_reader_screen.dart';
import '../reader/novel_reader_screen.dart';
import '../trailer/trailer_screen.dart';
import 'cubit/detail_cubit.dart';
import 'wrong_title_sheet.dart';
import '../../core/profiles/viewer_profile.dart';
import '../comments/comment_counts.dart';
import '../comments/comment_imdb.dart';
import '../comments/comment_mangabaka.dart';
import '../comments/comments_api.dart';
import '../comments/comments_subject.dart';
import '../comments/comments_tab.dart';
import '../../l10n/l10n.dart';
import 'package:watch_app/core/ui/sized_cached_image.dart';

part 'detail_hero.dart';
part 'detail_native_trailer.dart';
part 'detail_info.dart';
part 'detail_episodes.dart';
part 'detail_sheets.dart';
part 'detail_tabs.dart';
part 'detail_skeleton.dart';

part 'detail_screen_tv.dart';
part 'detail_screen_tv_layout.dart';

Future<void> _changeEpisodeVersion(
  BuildContext context,
  String category,
) async {
  final switched = await context.read<DetailCubit>().setCategory(category);
  if (!switched && context.mounted) {
    showAppToast(context, context.l10n.somethingWentWrong);
  }
}

/// Last-resort friendly name for a [sourceId] that's neither a loaded JS nor CS
/// provider (e.g. its source was uninstalled): drop the `cs:` prefix and the
/// `@version@tag` file-id suffix so the detail screen never shows "cs:X@31".
String _friendlySourceId(String sourceId) {
  var s = sourceId.startsWith('cs:')
      ? sourceId.substring(3)
      : sourceId.startsWith('ani:')
      ? sourceId.substring(4)
      : sourceId;
  final at = s.indexOf('@');
  if (at > 0) s = s.substring(0, at);
  return s;
}

/// "Source · Repo" label for the detail screen, so the user can see which repo
/// a source came from. Falls back to just the name when no repo is resolvable.
/// The catalogue behind a recorded origin name, or null when it names a source
/// (or a provider this build does not know).
PreferredProvider? _preferFromName(String? name) => switch (name) {
  'AniList' => PreferredProvider.anilist,
  'MyAnimeList' => PreferredProvider.mal,
  'TMDB' => PreferredProvider.tmdb,
  'Simkl' => PreferredProvider.simkl,
  _ => null,
};

String _sourceLabel(
  String sourceId, {
  String? url,
  PreferredProvider? prefer,
  String? savedFrom,
}) {
  // Zangetsu Mode's pseudo source: the provider that answers for THIS title,
  // not the raw "zm" id — and keyed on the title's own kind, since the mode
  // you happen to be browsing in may be a different one entirely.
  if (sourceId == ZmodeIds.sourceId) {
    // A title opened from a tracker is READ from that tracker's catalogue, so
    // the name has to follow the same rule — otherwise the page says
    // MyAnimeList over data that came from AniList.
    switch (prefer) {
      case PreferredProvider.anilist:
        return 'AniList';
      case PreferredProvider.mal:
        return 'MyAnimeList';
      case PreferredProvider.tmdb:
        return 'TMDB';
      case PreferredProvider.simkl:
        return 'Simkl';
      case null:
        break;
    }
    // What it was saved from beats the current setting: your list should not
    // relabel itself because you changed provider afterwards.
    if (savedFrom != null && savedFrom.isNotEmpty) return savedFrom;
    final repo = sl<MetadataRepository>();
    final c = url == null ? null : ZmodeIds.parseShow(url);
    return c == null ? repo.displayName(sourceId) : repo.nameForKind(c.kind);
  }
  // Aniyomi sources (ani:<id>) resolve to their extension's display name;
  // otherwise the detail screen would show the raw "ani:4383278740…" id.
  if (sourceId.startsWith('ani:')) {
    final name = sl<SourceRepository>().displayName(sourceId);
    return name == sourceId ? _friendlySourceId(sourceId) : name;
  }
  final js = sl<ProviderRegistry>().entryFor(sourceId);
  if (js != null) {
    final name = js.displayName.isNotEmpty ? js.displayName : js.name;
    final repo = _repoLabelFromUrl(js.originRepoUrl);
    return repo != null ? '$name · $repo' : name;
  }
  final cs = sl<CloudStreamManager>().get(sourceId);
  if (cs is CloudStreamProvider) {
    // A disambiguated source's displayName already carries its repo tag, so
    // don't append the repo twice.
    final repo = cs.disambiguate
        ? null
        : sl<CloudStreamManager>().repoNameForSourceId(sourceId);
    return repo != null ? '${cs.displayName} · $repo' : cs.displayName;
  }
  return cs?.displayName ?? _friendlySourceId(sourceId);
}

/// Short repo label from a manifest URL (GitHub repo name, else owner, else
/// host). Null for bundled/blank URLs. Mirrors the source switcher's logic.
String? _repoLabelFromUrl(String? repoUrl) {
  if (repoUrl == null || repoUrl.isEmpty || repoUrl.startsWith('bundled://')) {
    return null;
  }
  try {
    final u = Uri.parse(repoUrl);
    final segs = u.pathSegments.where((s) => s.isNotEmpty).toList();
    if (u.host.contains('github')) {
      if (segs.length >= 2) return segs[1];
      if (segs.isNotEmpty) return segs.first;
    }
    return u.host.isEmpty ? null : u.host;
  } catch (_) {
    return null;
  }
}

/// Shown instead of the detail body when the title's source needs a
/// Cloudflare challenge solved — the Detail-path counterpart of Home's
/// Cloudflare-blocked state (`_SourceUnavailable` in home_screen.dart), so a
/// title opened from AniList/TMDB (Z Mode) offers the same solve instead of
/// failing silently. Uses the SAME solver Home does and reloads on success.
class _DetailCloudflareBlocked extends StatefulWidget {
  const _DetailCloudflareBlocked({required this.url, this.isMangayomi = false});

  final String url;
  final bool isMangayomi;

  @override
  State<_DetailCloudflareBlocked> createState() =>
      _DetailCloudflareBlockedState();
}

class _DetailCloudflareBlockedState extends State<_DetailCloudflareBlocked> {
  static const Color _cloudflareOrange = Color(0xFFF48120);

  bool _solving = false;

  Future<void> _solve() async {
    setState(() => _solving = true);
    // A Z Mode candidate flagged by CfSolveNeeded is a JS provider: that
    // runs on Dio, not the Mihon/Aniyomi native bridges, so it needs the
    // matching solve (the cookie has to land in THIS host's own cache, not
    // just the system-wide one MihonExtensionService's solve populates).
    final host = Uri.tryParse(widget.url)?.host ?? '';
    if (widget.isMangayomi) {
      await MangayomiCloudflare.solve(widget.url);
    } else if (CfSolveNeeded.hostFlagged(host)) {
      await sl<ProviderManager>().solveCloudflareForHost(host, widget.url);
    } else {
      await MihonExtensionService.solveCloudflare(widget.url);
    }
    if (!mounted) return;
    setState(() => _solving = false);
    context.read<DetailCubit>().load();
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(36, 40, 36, 56),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: _cloudflareOrange.withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.shield_rounded,
                size: 40,
                color: _cloudflareOrange,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              'This source is protected by Cloudflare',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Complete the Cloudflare check once and this title will load '
              'normally from then on.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.textSecondary,
                fontSize: 14,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: _solving ? null : _solve,
              icon: _solving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.shield_rounded, size: 20),
              label: Text(context.l10n.solveCloudflare),
              style: ElevatedButton.styleFrom(
                backgroundColor: _cloudflareOrange,
                foregroundColor: Colors.white,
                elevation: 0,
                padding: const EdgeInsets.symmetric(
                  horizontal: 30,
                  vertical: 13,
                ),
                textStyle: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

SearchScreen detailTitleSearchScreen({
  required String title,
  required String sourceId,
  required TitleSearchChoice choice,
}) => SearchScreen(
  initialQuery: title,
  forceSources: choice == TitleSearchChoice.searchAll,
  fixedSourceId:
      choice == TitleSearchChoice.search && sourceId == stremioSourceId
      ? stremioSourceId
      : null,
);

class DetailScreen extends StatelessWidget {
  const DetailScreen({
    super.key,
    required this.item,
    this.prefer,
    this.initialTab,
    this.commentNumber,
    this.focusCommentId,
  });
  final MediaItem item;

  /// Episode or chapter whose comments to open first (a comment notification).
  final double? commentNumber;

  /// The exact comment to open on its own screen once the Comments tab is up.
  final int? focusCommentId;

  /// Which page opens first: 0 Overview, 1 Episodes (or Chapters), 2 Comments.
  /// Null leaves it to the user's setting ([DetailPrefs.openOnEpisodes]).
  final int? initialTab;

  /// Read this title from a specific metadata catalogue. Set when it was
  /// opened from a tracker that has one, so an AniList library entry shows
  /// AniList's page even when MyAnimeList is the app-wide choice.
  final PreferredProvider? prefer;

  /// Opens with a Cue spring while the lightweight tapped-title preview shows.
  static Route<void> route(
    MediaItem item, {
    PreferredProvider? prefer,
    int? initialTab,
    double? commentNumber,
    int? focusCommentId,
  }) => _CueDetailRoute(
    pageBuilder: (_, _, _) => DetailScreen(
      item: item,
      prefer: prefer,
      initialTab: initialTab,
      commentNumber: commentNumber,
      focusCommentId: focusCommentId,
    ),
  );

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => DetailCubit(
        repo: sl<CatalogueRepository>(),
        url: item.url,
        sourceId: item.sourceId,
        prefs: sl<TitlePrefsStore>(),
        seedMalId: item.malId,
        seedType: item.type,
        // An explicit preference (opened from a tracker) wins; otherwise a
        // saved title is READ from wherever it was saved, so the page and its
        // label agree instead of one naming AniList over MAL's data.
        prefer: prefer ?? _preferFromName(item.savedFrom),
      )..load(),
      child: _DetailView(
        item: item,
        prefer: prefer,
        initialTab: initialTab,
        commentNumber: commentNumber,
        focusCommentId: focusCommentId,
      ),
    );
  }
}

class _CueDetailRoute extends PageRouteBuilder<void>
    with CueModalRouteMixin<void> {
  _CueDetailRoute({required super.pageBuilder})
    : super(
        transitionDuration: const Duration(milliseconds: 350),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        // A fade, not a slide: the page eases in over 350ms on a long soft
        // curve and leaves in 220ms. The curve is applied by the motion below,
        // so the animation value is already shaped when it reaches here.
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      );

  @override
  CueMotion get motion => const CueMotion.curved(
    Duration(milliseconds: 350),
    curve: Cubic(0.5, 0, 0.14, 1),
  );

  @override
  CueMotion? get reverseMotion =>
      const CueMotion.easeIn(Duration(milliseconds: 220));

  @override
  AnimationStatusListener? get onAnimationStatusChanged => null;

  @override
  bool get hideOnPushNext => false;
}

// ─────────────────────────────────────────────────────────────────────────────
// _DetailView — StatefulWidget for the scroll-driven app-bar title fade and the
// four-tab layout (Episodes / Cast / Relations / Details). The scroll position
// and TabController are pure UI state and stay widget-level; everything
// data-related (detail / category / season / desc-expand) lives in DetailCubit
// and is consumed via BlocBuilder below.
// ─────────────────────────────────────────────────────────────────────────────

class _DetailView extends StatefulWidget {
  const _DetailView({
    required this.item,
    this.prefer,
    this.initialTab,
    this.commentNumber,
    this.focusCommentId,
  });
  final MediaItem item;
  final int? initialTab;
  final double? commentNumber;
  final int? focusCommentId;

  /// The catalogue this title was opened from, so the name matches the data.
  final PreferredProvider? prefer;

  @override
  State<_DetailView> createState() => _DetailViewState();
}

class _DetailViewState extends State<_DetailView>
    with TickerProviderStateMixin {
  /// The comment a notification pointed at was opened already (a rebuilt Comments tab must not open it twice).
  bool _focusUsed = false;

  /// Banner height: tall, scaling with the screen width (about 490px on a
  /// typical phone). Set from the screen size each time the page builds.
  double _heroHeight = 320;
  static double _heroFor(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final h = (size.width * 1.25).clamp(380.0, 560.0);
    if (!isTabletLayout(context)) return h;
    // Tablet: the same banner, but never taller than ~60% of the screen so
    // Play and the source row are still on screen without scrolling.
    if (isWideTabletLayout(context)) {
      // Wide: a shorter banner, so the buttons and the tabs start on screen.
      return (size.height * 0.45).clamp(300.0, 560.0);
    }
    return h.clamp(380.0, math.max(380.0, size.height * 0.6));
  }

  /// Tablet only. Below ~840dp wide: the same single column as the phone,
  /// centred at a readable width. Wider: everything shares one left edge (title
  /// on the banner, a left column of buttons, then the tabs and content across
  /// the width). A phone gets [slivers] back as is.
  List<Widget> _tabletSlivers(BuildContext context, List<Widget> slivers) {
    if (!isTabletLayout(context)) return slivers;
    if (isWideTabletLayout(context) && slivers.length >= 3) {
      // Wide: one left-aligned column of buttons under the banner, on the same
      // edge as the title above and the tabs below.
      final inset =
          wideSideInset(context) - 16; // the blocks carry their own 16
      return [
        for (var i = 0; i < slivers.length; i++)
          if (i > 0 &&
              i < slivers.length - 1 &&
              slivers[i] is SliverToBoxAdapter &&
              (slivers[i] as SliverToBoxAdapter).child != null)
            SliverToBoxAdapter(
              child: Align(
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: 520 + inset),
                  child: Padding(
                    padding: EdgeInsets.only(left: inset),
                    child: (slivers[i] as SliverToBoxAdapter).child,
                  ),
                ),
              ),
            )
          else
            slivers[i],
      ];
    }
    return [
      for (final s in slivers)
        if (s is SliverToBoxAdapter && s.child != null)
          SliverToBoxAdapter(child: tabletColumn(context, s.child!))
        else
          s,
    ];
  }

  /// The tab pages as the NestedScrollView body.
  Widget _tabletBody(BuildContext context, Widget pages) {
    if (!isTabletLayout(context)) return pages;
    if (isWideTabletLayout(context)) {
      // The tabs' own 16 + this gives the same left edge as everything above.
      final w = MediaQuery.sizeOf(context).width;
      final side = math.max(0.0, (w - kWideContentWidth) / 2) + 16;
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: side),
        child: pages,
      );
    }
    return tabletColumn(context, pages);
  }

  bool _showAppBarTitle = false;
  bool _hasEntered = false;
  bool _closing = false;
  Animation<double>? _routeAnimation;

  // The episode url we've already kicked a background source-prefetch for, so we
  // don't re-fire it on every rebuild (see _maybePrefetch).
  String? _prefetchedEpUrl;
  bool _stremioSheetOpen = false;
  final Map<(String, String), Future<ReadEntry?>> _cloudReadHistoryLookups = {};
  final Set<(String, String)> _cloudReadHistoryChecked = {};

  /// How long the viewer must stay on the screen before a source resolve is
  /// started for them. Long enough that a back-and-forth browse never starts
  /// one, short enough that a viewer reading the page still gets the warm menu.
  static const Duration _prefetchStayDelay = Duration(milliseconds: 700);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    if (identical(animation, _routeAnimation)) return;
    _routeAnimation?.removeStatusListener(_onRouteStatusChanged);
    _routeAnimation = animation;
    // A committed pop starts the exit fade. A cancelled back gesture or a
    // player covering this page should keep the detail work alive.
    route?.popped.then((_) {
      if (!mounted || _routeAnimation != animation) return;
      _closing = true;
      _prefetchTimer?.cancel();
      _playerWarmupTimer?.cancel();
    });
    if (animation == null || animation.status == AnimationStatus.completed) {
      _hasEntered = true;
    } else {
      animation.addStatusListener(_onRouteStatusChanged);
    }
  }

  void _onRouteStatusChanged(AnimationStatus status) {
    if (status != AnimationStatus.completed || _hasEntered || !mounted) return;
    setState(() => _hasEntered = true);
  }

  Timer? _prefetchTimer;

  // Filler episode numbers (from Tenrai by MAL id), for the "Filler" badge in the
  // episode list. Fetched once per malId; empty for non-anime / unlisted shows.
  Set<int> _fillerEps = const {};
  int? _fillerForMal;
  void _ensureFiller(int? malId) {
    if (malId == _fillerForMal) return;
    _fillerForMal = malId;
    _fillerEps = malId == null
        ? const {}
        : FillerService.instance.peekCache(malId) ?? const {};
    if (malId == null) return;
    FillerService.instance.fillerEpisodes(malId).then((s) {
      if (mounted && _fillerForMal == malId && s.isNotEmpty) {
        setState(() => _fillerEps = s);
      }
    });
  }

  // Outer scroll position (the hero/header viewport). We listen to THIS instead
  // of a NotificationListener: the listener also fires for the inner TabBarView
  // lists (whose pixels start at 0), which flipped the title back OFF as soon as
  // you scrolled deeper into the episode list. NestedScrollView.controller drives
  // the OUTER viewport only, so its offset stays past the threshold once the hero
  // has collapsed — the title stays visible no matter how far the body scrolls.
  /// How far the page has been pulled down past its top, in px (0 at rest).
  /// The banner zooms with it, then eases back when the finger lifts.
  final ValueNotifier<double> _pull = ValueNotifier<double>(0);
  double _pullFrom = 0;
  late final AnimationController _pullBack =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 280),
      )..addListener(() {
        _pull.value =
            _pullFrom * (1 - Curves.easeOutCubic.transform(_pullBack.value));
      });

  static const double _maxPull = 160;

  bool _onScrollNotification(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is OverscrollNotification &&
        n.overscroll < 0 &&
        n.dragDetails != null) {
      // Pulling down while already at the top: the page does not move, the
      // banner grows instead. Halved, so it feels like pulling on rubber.
      _pullBack.stop();
      _pull.value = (_pull.value - n.overscroll * 0.55).clamp(0, _maxPull);
    } else if (n is ScrollEndNotification && _pull.value > 0) {
      _pullFrom = _pull.value;
      _pullBack.forward(from: 0);
    }
    return false;
  }

  final CommentCounts _commentCounts = CommentCounts();
  String? _commentImdbAsked;
  ({int id, bool isTv})? _commentImdbTmdb;
  // Manga/novel with no MAL id: the MangaBaka series for this exact title.
  String? _commentMbAsked;
  MangabakaMatch? _commentMb;

  late final ScrollController _scrollController = ScrollController()
    ..addListener(_onScroll);

  late final TabController _tabController = TabController(
    animationDuration: Duration.zero,
    initialIndex: DetailPrefs.startTab(widget.initialTab).clamp(0, 2),
    length: 3,
    vsync: this,
  );

  // ── My List (status-organised library) ────────────────────────────────────
  final MyListStore _myList = sl<MyListStore>();
  final ListStatusStore _listStatus = sl<ListStatusStore>();
  late WatchStatus? _status = _listStatus.statusOf(widget.item);
  late bool _inMyList = _status != null || _myList.contains(widget.item);

  // ── Trailer (metadata-API lookup) ─────────────────────────────────────────
  // Resolved lazily once per detail load and cached so the hero player doesn't
  // refetch on every rebuild. Yields a YouTube id or null; once it resolves the
  // hero swaps its static cover backdrop for an autoplaying, muted, looping
  // player (Netflix-style).
  Future<String?>? _trailerFuture;

  /// Poster-tinted background colour for the adaptive wash (null → normal
  /// theme background). Extraction runs once per hero-art URL.
  final ValueNotifier<Color?> _tint = ValueNotifier(null);
  String? _tintUrl;

  /// Official TMDB title logo (null → plain text title). Resolved once per
  /// page when the Title artwork toggle is on; the service caches hits in
  /// memory + Hive, so repeat opens don't pop.
  String? _logoUrl;

  /// TMDB backdrop for an AniList anime (keyed by item id), once resolved —
  /// AniList's own `bannerImage` is often missing or low-res. No entry keeps
  /// today's banner.
  final Map<String, String> _tmdbBanners = {};

  /// Resolve once; only the hero listens for the result.
  void _resolveTrailer(MediaDetail detail) {
    _trailerFuture ??= sl<TrailerService>().youtubeId(
      title: detail.title,
      englishTitle: detail.englishTitle,
      type: detail.type,
      year: detail.year,
    );
  }

  @override
  void initState() {
    super.initState();
    _tint.addListener(_onTintChanged);
    ThemeController.revision.addListener(_onThemeRevision);
    // The TV page looks up its own logo and a screen-sized backdrop. Running
    // these too made a TV decode the 4K TMDB original it never shows: about
    // two seconds of stalled frames and 33 MB of memory per title.
    if (!sl<AppMode>().isTv) {
      _loadLogo();
      _loadTmdbBanner();
    }
    _schedulePlayerWarmup();
    // Discord Rich Presence: "Looking at <title>" while this detail is open.
    // Phone remote: tell the paired TV which title the phone is looking at,
    // so it can show an "On your phone" banner. Best effort; errors ignored.
    final remote = RemoteSession.instance;
    if (remote.remoteMode && remote.connected) {
      unawaited(
        remote
            .command('browseStatus', {'title': widget.item.title})
            .catchError((_) => <String, dynamic>{}),
      );
    }
    if (sl.isRegistered<DiscordRpc>()) {
      sl<DiscordRpc>().setBrowsing(
        title: widget.item.title,
        posterUrl: widget.item.cover,
      );
    }
  }

  Timer? _playerWarmupTimer;
  MpvPlayerPool? _playerWarmupPool;

  void _schedulePlayerWarmup() {
    if (!sl.isRegistered<MpvPlayerPool>() ||
        sl<AppMode>().isTv ||
        widget.item.type == ProviderType.manga ||
        widget.item.type == ProviderType.novel) {
      return;
    }
    // Do not construct a native core during the detail-page transition.
    _playerWarmupTimer = Timer(_prefetchStayDelay, () {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route?.isCurrent != true ||
          (route?.animation != null &&
              route!.animation!.status != AnimationStatus.completed)) {
        return;
      }
      final prefs = sl<PlaybackPrefs>();
      if (prefs.externalPlayerPackage.isNotEmpty) return;
      // Android phones play on the native mpv screen; only iOS still uses this Flutter core.
      if (!Platform.isIOS) return;
      _playerWarmupPool = sl<MpvPlayerPool>();
      _playerWarmupPool!.warmUp(libass: prefs.styledSubtitles);
    });
  }

  /// Repaint the pinned app bar in the new tint: it paints the same wash as the
  /// body, so the bar must follow the extracted colour to stay opaque.
  void _onTintChanged() {
    if (mounted && !_closing) setState(() {});
  }

  /// Any theme change rebuilds: picks up the Title artwork toggle being
  /// flipped while this page is open (on → resolve the logo, off → text).
  void _onThemeRevision() {
    if (!mounted) return;
    if (!ThemeController.titleLogo) {
      if (_logoUrl != null) setState(() => _logoUrl = null);
      return;
    }
    if (_logoUrl == null) {
      _loadLogo();
    } else {
      setState(() {});
    }
  }

  /// Stremio title search stays in its addon catalogue.
  Future<void> _onTitleTap(String title) async {
    final req = await showTitleSearchPopup(context, title);
    if (!mounted || req == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => detailTitleSearchScreen(
          title: title,
          sourceId: widget.item.sourceId,
          choice: req,
        ),
      ),
    );
  }

  /// Plain-text titles (the Title artwork toggle only swaps in a logo once
  /// one has actually resolved — and back to text if it fails to load).
  Widget _headerTitleText(String title) => Text(
    title,
    textAlign: TextAlign.center,
    style: AppText.largeTitle.copyWith(fontSize: 28),
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
  );

  Widget _barTitleText(String title) => Text(
    title,
    style: AppText.headline,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );

  /// Best-effort TMDB title-logo lookup (no-op unless the toggle is on).
  /// Stays text until (and unless) a logo resolves; a genuine "no logo"
  /// simply never sets [_logoUrl].
  Future<void> _loadLogo({String? failedUrl}) async {
    if (!ThemeController.titleLogo) return;
    if (!sl.isRegistered<TitleLogoService>()) return;
    if (failedUrl != null && failedUrl != _logoUrl) return;
    final item = widget.item;
    try {
      final service = sl<TitleLogoService>();
      final url = failedUrl == null
          ? await service.logoFor(item)
          : await service.fallbackFor(item, failedUrl);
      if (!mounted ||
          !ThemeController.titleLogo ||
          widget.item.id != item.id ||
          widget.item.sourceId != item.sourceId) {
        return;
      }
      if (_logoUrl != url && (url != null || failedUrl != null)) {
        setState(() => _logoUrl = url);
      }
    } catch (_) {}
  }

  /// Best-effort TMDB backdrop lookup for an AniList anime. No-op for every
  /// other provider — their own banner is already good.
  void _loadTmdbBanner() {
    final item = widget.item;
    loadTmdbBanners(
      [item],
      _tmdbBanners,
      context: context,
      mounted: () =>
          mounted &&
          widget.item.id == item.id &&
          widget.item.sourceId == item.sourceId,
      onResolved: (id, url) => setState(() => _tmdbBanners[id] = url),
    );
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onRouteStatusChanged);
    _commentCounts.dispose();
    _playerWarmupTimer?.cancel();
    final prepared = _playerWarmupPool;
    if (prepared != null) unawaited(prepared.clear());
    // Leaving before the stay-delay elapsed: no viewer is here to warm a menu
    // for, so the pending resolve never starts.
    _prefetchTimer?.cancel();
    // Back to generic "Browsing" when leaving the detail.
    if (sl.isRegistered<DiscordRpc>()) sl<DiscordRpc>().setBrowsing();
    _pullBack.dispose();
    _pull.dispose();
    _scrollController.dispose();
    _tint.removeListener(_onTintChanged);
    ThemeController.revision.removeListener(_onThemeRevision);
    _tint.dispose();
    _tabController.dispose();
    super.dispose();
  }

  /// Background-resolve [epUrl]'s sources once for this title, so the next Play
  /// reuses the work.
  ///
  /// Only start after the viewer has demonstrably stayed on the page. The
  /// prefetch is scoped to the selected source; Z Mode only prefetches when a
  /// source is already matched, so opening a detail page never starts an
  /// Auto Resolve sweep across every installed provider.
  void _maybePrefetch(String epUrl, String sourceId) {
    if (_closing || sourceId == stremioSourceId) return;
    if (_prefetchedEpUrl == epUrl) return;
    final zMode = sourceId == ZmodeIds.sourceId;
    if (zMode && _zModeMatchedSource() == null) return;
    _prefetchedEpUrl = epUrl;
    _prefetchTimer?.cancel();
    _prefetchTimer = Timer(_prefetchStayDelay, () {
      if (!mounted) return;
      if (zMode) {
        final matched = _zModeMatchedSource();
        ProviderManager.inBackground(
          () => sl<CatalogueRepository>().sources(
            epUrl,
            sourceId: matched?.sourceId ?? sourceId,
            fast: true,
          ),
        ).catchError((_) => <VideoSource>[]);
        return;
      }

      sl<SourceRepository>().prefetch(epUrl, sourceId: sourceId);
    });
  }

  /// The source already matched to this title, or null when none is — a local
  /// lookup, no network.
  SourceMatch? _zModeMatchedSource() {
    if (!sl.isRegistered<MatchStore>()) return null;
    final c = ZmodeIds.parseShow(widget.item.url);
    if (c == null) return null;
    return sl<MatchStore>().bestFor(c);
  }

  // ── Scroll-driven app-bar title fade. PRESERVED EFFECT — reads the outer
  // NestedScrollView offset (Sozo Read's pattern). The title fades in as the
  // hero scrolls past and STAYS in while the body scrolls. ──────────────────
  double get _headerScrollProgress {
    if (!_scrollController.hasClients) return 0;
    const fadeDistance = 64.0;
    final collapseOffset = _heroHeight - kToolbarHeight;
    return (1 - (collapseOffset - _scrollController.offset) / fadeDistance)
        .clamp(0.0, 1.0);
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final shouldShow =
        _scrollController.offset > (_heroHeight - kToolbarHeight - 24);
    if (shouldShow != _showAppBarTitle) {
      setState(() => _showAppBarTitle = shouldShow);
    }
  }

  // ── The 5-icon action row wiring ──────────────────────────────────────────

  /// Open the "Add to List" status sheet (Plan / Watching / Completed / Paused
  /// / Dropped / Remove). Works locally for any title; for anime with a MAL id
  /// and AniList connected, the choice is also pushed to AniList.
  Future<void> _openListSheet(MediaDetail detail) async {
    await showListStatusSheet(
      context,
      item: widget.item,
      malId: detail.malId ?? widget.item.malId,
      tmdbId: detail.tmdbId ?? widget.item.tmdbId,
      tmdbIsTv: detail.tmdbIsTv,
      imdbId: detail.imdbId ?? widget.item.imdbId,
      onChanged: () {
        if (!mounted) return;
        setState(() {
          _status = _listStatus.statusOf(widget.item);
          _inMyList = _status != null || _myList.contains(widget.item);
        });
      },
    );
  }

  // Tracker-driven episode grey-out: the connected tracker's watched-episode
  // count, fetched once after the detail loads (null until then / no match).
  int? _trackerProgress;

  /// Whether any connected tracker has this title on a list. Drives the
  /// Tracking action's icon — separate from [_trackerProgress] because a title
  /// can be tracked at episode 0 (Planning), which is still "tracked".
  bool _tracked = false;

  /// Next episode to air, from the tracker entry fetched for progress. Null
  /// for a finished show, a movie, or a title with no tracker match — the row
  /// hides rather than claiming it doesn't know.
  int? _nextAiringEpisode;
  DateTime? _nextAiringAt;
  bool _trackerFetchStarted = false;

  /// Fetch the connected tracker's episode progress once, so episodes already
  /// watched on AniList/MAL/Simkl grey out even if never played in-app.
  /// Best-effort and additive — a null result changes nothing on screen.
  void _maybeFetchTrackerProgress(MediaDetail detail) {
    if (_trackerFetchStarted) return;
    _trackerFetchStarted = true;
    final hub = sl<TrackerHub>();
    if (!hub.anyConnected) return;
    final isAnime = detail.type == ProviderType.anime;
    final reading =
        detail.type == ProviderType.manga || detail.type == ProviderType.novel;
    final pins = sl<TrackerBindingStore>().get(
      TrackerBindingStore.keyOf(widget.item.sourceId, widget.item.url),
    );
    hub
        .fetchEntry(
          malId: detail.malId ?? widget.item.malId,
          title: (isAnime || reading) ? detail.title : null,
          tmdbId: detail.tmdbId ?? widget.item.tmdbId,
          tmdbIsTv: detail.tmdbIsTv,
          imdbId: detail.imdbId ?? widget.item.imdbId,
          pinnedIds: pins.isEmpty ? null : pins,
          kind: reading ? MediaKind.manga : MediaKind.anime,
          novel: detail.type == ProviderType.novel,
        )
        .then((e) {
          if (!mounted) return;
          // Same response the progress comes from — the airing fields were already
          // being fetched and thrown away, so showing them costs no extra request.
          // Both null for a finished show, a movie, or a title we couldn't match.
          final ep = e?.nextAiringEpisode;
          final at = e?.nextAiringAt;
          final p = e?.progress;
          final onList = e?.onList ?? false;
          if (p == null || p <= 0) {
            setState(() {
              _tracked = onList;
              if (ep != null && at != null) {
                _nextAiringEpisode = ep;
                _nextAiringAt = at;
              }
            });
            return;
          }
          setState(() {
            _tracked = onList;
            _trackerProgress = p;
            _nextAiringEpisode = ep;
            _nextAiringAt = at;
          });
        });
  }

  /// Whether the Tracking button should show for [detail]. Only when a tracker
  /// is connected AND it can actually track this title: anime/manga/novel →
  /// always (AniList/MAL resolve by malId or title regardless); movies &
  /// live-action TV → only Simkl, and only with a tmdb/imdb id to key on.
  /// Keeps the button out of the way for everyone else.
  bool _trackingAvailable(MediaDetail detail) {
    final hub = sl<TrackerHub>();
    if (!hub.anyConnected) return false;
    if (detail.type == ProviderType.anime ||
        detail.type == ProviderType.manga ||
        detail.type == ProviderType.novel) {
      return true;
    }
    final simklOn = hub.connected.any((t) => t.displayName == 'Simkl');
    final hasId =
        (detail.tmdbId ?? widget.item.tmdbId) != null ||
        ((detail.imdbId ?? widget.item.imdbId)?.isNotEmpty ?? false);
    return simklOn && hasId;
  }

  /// Open the tracker list — one row per connected tracker, showing what each
  /// one matched, with "Sync all at once" for the original write-to-everything
  /// editor. Anime resolves by MAL id or title; movies/TV via Simkl's
  /// tmdb/imdb id; manga/novel by malId or title (AniList/MAL manga lists).
  /// Returns the applied progress so grey-out can update immediately.
  Future<void> _openTrackingSheet(MediaDetail detail) async {
    final reading =
        detail.type == ProviderType.manga || detail.type == ProviderType.novel;
    final applied = await showTrackerListSheet(
      context,
      title: detail.title,
      isAnime: detail.type == ProviderType.anime,
      reading: reading,
      malId: detail.malId ?? widget.item.malId,
      tmdbId: detail.tmdbId ?? widget.item.tmdbId,
      tmdbIsTv: detail.tmdbIsTv,
      imdbId: detail.imdbId ?? widget.item.imdbId,
      bindingKey: TrackerBindingStore.keyOf(
        widget.item.sourceId,
        widget.item.url,
      ),
    );
    if (applied != null && mounted && applied > (_trackerProgress ?? 0)) {
      setState(() => _trackerProgress = applied);
    }
    // The sheet can add tracking or remove it, so the icon has to be re-read
    // rather than inferred from [applied] (a removal applies nothing).
    if (!mounted) return;
    _trackerFetchStarted = false;
    _maybeFetchTrackerProgress(detail);
  }

  /// Open a related title.
  ///
  /// Used to search the CURRENT source for it, always. That works for a
  /// sequel, and never for a manga's anime adaptation: the manga source it
  /// asked has no anime in it, so the tap answered "not on this source" for
  /// exactly the links people most want to follow. [openRelatedTitle] picks
  /// the source or the metadata page by what the relation actually is.
  Future<void> _openRelation(MediaRelation r) => openRelatedTitle(
    context,
    title: r.title,
    romaji: r.romaji,
    cover: r.cover,
    isReading: r.isReading,
    malId: r.malId,
    anilistId: r.anilistId,
    tmdbId: r.tmdbId,
    tmdbIsTv: r.tmdbIsTv,
    sourceId: widget.item.sourceId,
    fromReadingPage:
        widget.item.type == ProviderType.manga ||
        widget.item.type == ProviderType.novel,
  );

  void _share(MediaDetail detail, String sourceName) {
    // Native OS share sheet with a Zangetsu deep link: on tap it opens the app
    // straight to this title (on its source) if installed, else the Zangetsu
    // site to download. The link carries the item, so sourceName is unused now.
    SharePlus.instance.share(
      ShareParams(text: ShareLink.shareText(widget.item)),
    );
  }

  /// Globe — open the source's web page in the system browser. Falls back to
  /// a snackbar when no usable URL can be derived.
  Future<void> _openSourceSite() async {
    final url = _sourceWebUrl();
    if (url == null) {
      _snack(context.l10n.noWebPageForThisSource);
      return;
    }
    final ok = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    );
    if (!ok && mounted) _snack(context.l10n.couldNotOpenSourceSite);
  }

  /// Best-effort web URL for the title. Absolute item URLs (CloudStream/JS)
  /// pass through; Aniyomi items store a relative path, so join it onto the
  /// source's base site (mirroring the native `baseUrl + anime.url`).
  String? _sourceWebUrl() {
    final u = widget.item.url.trim();
    if (u.isEmpty) return null;
    if (u.startsWith('http://') || u.startsWith('https://')) return u;
    // Z Mode: the item is a metadata title (`zm://anime/mal:123`) and its
    // sourceId is the pseudo id `zm`, so the join below found no base URL and
    // the globe only ever said "no web page for this source". The title does
    // live on a real source — the one Auto Resolve matched — so open that.
    final c = ZmodeIds.parseShow(u);
    if (c != null) return _matchedSourceWebUrl(c);
    final base = sl<SourceRepository>().baseUrlFor(widget.item.sourceId).trim();
    if (base.isEmpty) return null;
    if (base.endsWith('/') && u.startsWith('/')) return base + u.substring(1);
    return base + u;
  }

  /// The matched source's own page for a Z Mode title, or null when nothing
  /// has matched it yet — in which case the existing snackbar is the honest
  /// answer, because there genuinely is no page to open.
  ///
  /// The join is [source_actions.joinChapterUrl] rather than a second copy of
  /// the one above: it is already tested, and it refuses a `showUrl` carrying
  /// javascript:/file:/intent:, which matters because that value comes from a
  /// third-party extension.
  String? _matchedSourceWebUrl(ZCanonical c) {
    if (!sl.isRegistered<MatchStore>()) return null;
    final m = sl<MatchStore>().bestFor(c);
    if (m == null) return null;
    return source_actions.joinChapterUrl(
      sl<SourceRepository>().baseUrlFor(m.sourceId),
      m.showUrl,
    );
  }

  bool get _subscribed =>
      sl<SubscriptionStore>().contains(widget.item.sourceId, widget.item.url);

  /// Toggle new-episode (or new-chapter) alerts for this show. On subscribe we
  /// seed the baseline to the current count so only FUTURE ones alert.
  /// The source's real name, or null when all we have is its id.
  String? _knownSourceName(String sourceId) {
    final name = sl<CatalogueRepository>().displayName(sourceId);
    return name.isEmpty || name == sourceId ? null : name;
  }

  Future<void> _toggleSubscribe(MediaDetail detail) async {
    final store = sl<SubscriptionStore>();
    final item = widget.item;
    final reading =
        detail.type == ProviderType.manga || detail.type == ProviderType.novel;
    // Read before the first await: nothing below needs a fresh BuildContext,
    // and grabbing it up front avoids holding context across the async gaps.
    final l10n = context.l10n;
    if (_subscribed) {
      await store.remove(item.sourceId, item.url);
      _snack(l10n.notificationsOffFor(item.title));
    } else {
      await store.add(
        Subscription(
          sourceId: item.sourceId,
          url: item.url,
          title: item.title.isNotEmpty ? item.title : detail.title,
          cover: item.cover,
          coverHeaders: item.coverHeaders,
          lastCount: detail.episodes.length,
          // Kept so a restored show can name the source it needs.
          sourceName: _knownSourceName(item.sourceId),
          mode: detail.type == ProviderType.novel
              ? ContentMode.novel
              : detail.type == ProviderType.manga
              ? ContentMode.manga
              : ContentMode.anime,
        ),
      );
      await NotificationService.instance.init(); // ask for permission now
      _snack(
        await NotificationService.instance.canShowAlerts
            ? reading
                  ? l10n.youllBeNotifiedOfNewChaptersFor(item.title)
                  : l10n.youllBeNotifiedOfNewEpisodesFor(item.title)
            : l10n.allowNotificationsForAlerts,
      );
    }
    // Mirror CS subs to native so the background worker picks up the change.
    await CsNotify.sync(store.all());
    if (mounted) setState(() {});
  }

  /// Every transient message on this screen. A toast rather than a SnackBar:
  /// the bar docks to the bottom edge under the floating dock, pushes the
  /// layout around, and one is still on screen while the next arrives.
  void _snack(String msg) {
    if (!mounted) return;
    showAppToast(context, msg);
  }

  // ── Cross-source player launch — PRESERVED EXACTLY ────────────────────────

  /// Feeds late mirrors into an open Play-mirror sheet. CloudStream keeps
  /// resolving after the first link; everything else reports done at once, so
  /// this ends on the first poll for them. Capped so it can never spin.
  Future<void> _pollMoreMirrors(
    Episode ep,
    ValueNotifier<List<VideoSource>> live,
    ValueNotifier<bool> loadingMore,
    bool Function() closed,
  ) async {
    final repo = sl<CatalogueRepository>();
    final deadline = DateTime.now().add(const Duration(seconds: 25));
    try {
      while (!closed() && DateTime.now().isBefore(deadline)) {
        final r = await repo.polledSources(
          ep.url,
          sourceId: widget.item.sourceId,
        );
        if (closed()) return;
        final seen = {for (final s in live.value) s.url};
        final fresh = r.sources.where((s) => !seen.contains(s.url)).toList();
        if (fresh.isNotEmpty) live.value = [...live.value, ...fresh];
        if (r.done) return;
        await Future<void>.delayed(const Duration(milliseconds: 900));
      }
    } finally {
      if (!closed()) loadingMore.value = false;
    }
  }

  /// Push a manual watched mark out to whichever trackers are connected.
  ///
  /// Only whole episode numbers: tracker progress is an integer, so a "12.5"
  /// recap or special would either round into a real episode or be rejected.
  /// Same fan-out the player uses when you finish an episode normally.
  Future<void> _scrobbleUpTo(Episode ep, MediaDetail detail) async {
    final n = ep.number;
    if (n == null || n <= 0 || n != n.truncateToDouble()) return;
    // Same kind mapping as the entry fetch above: a manga/novel mark must go
    // out as manga (plus the novel flag), with the title attached. Omitting
    // either made manual manga marks resolve as anime with no title fallback,
    // so AniList missed and MangaBaka refused while Simkl logged a false ok.
    final reading =
        detail.type == ProviderType.manga || detail.type == ProviderType.novel;
    await sl<TrackerHub>().scrobble(
      malId: detail.malId ?? widget.item.malId,
      title: detail.title,
      tmdbId: widget.item.tmdbId,
      tmdbIsTv: widget.item.tmdbIsTv,
      imdbId: widget.item.imdbId,
      episode: n.toInt(),
      season: ep.season,
      seasonEpisode: seasonEpisodeOf(detail.episodes, ep),
      kind: reading ? MediaKind.manga : MediaKind.anime,
      novel: detail.type == ProviderType.novel,
      // Asked for by hand, so it goes out even with auto-tracking off.
      auto: false,
    );
  }

  /// Open the source picker for this title from the empty episode list.
  ///
  /// A source that has gone quiet leaves a catalogue title with no episodes
  /// and a dimmed Play, and the only way out was knowing that the source name
  /// above is tappable. Same picker, same effect — [SourceMatcher.chooseSource]
  /// is what the source row itself calls.
  Future<void> _switchSource() async {
    final c = ZmodeIds.parseShow(widget.item.url);
    if (c == null || !sl.isRegistered<SourceMatcher>()) return;
    final matcher = sl<SourceMatcher>();
    final cubit = context.read<DetailCubit>();
    SourceSwitcher(
      currentId: matcher.sourceForTitle(c) ?? '',
      onChanged: (_) {},
      onInstallSources: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const ZangetsuSourcesScreen(openToRepos: true),
        ),
      ),
    ).showPicker(
      context,
      mode: c.contentMode,
      onPick: (id) async {
        await matcher.chooseSource(c, id);
        // dropCache: false — the source just switched TO was never in it.
        cubit.refresh(dropCache: false);
      },
    );
  }

  /// Long-press an episode or chapter → the actions menu.
  ///
  /// Streaming gets the player rows too (choosing where it plays, this once —
  /// Settings keeps owning the standing default, so trying VLC on one episode
  /// doesn't quietly rewire every later tap). Reading gets only the marking
  /// rows, because a chapter resolves to the reader.
  ///
  /// Dismissing does nothing — a long-press that started playback on its own
  /// would be a trap.
  Future<void> _pickPlayerFor(
    List<Episode> episodes,
    int index,
    MediaDetail detail,
    String category,
  ) async {
    if (index < 0 || index >= episodes.length) return;
    final ep = episodes[index];
    final label = ep.title.trim().isNotEmpty
        ? ep.title.trim()
        : context.l10n.episodeLabel(ep.number?.toInt() ?? index + 1);
    final prefs = sl<PlaybackPrefs>();

    final resume = sl<ResumeStore>();
    final hub = sl<TrackerHub>();
    final isReading =
        detail.type == ProviderType.novel || detail.type == ProviderType.manga;
    final read = sl<ReadStore>();
    // Chapters keep their read state in ReadStore, episodes in ResumeStore —
    // and the two are keyed DIFFERENTLY. Reading keys by item.id (what the
    // chapter list and the reader both use), video by item.url. Writing a
    // chapter under the video key stored it somewhere nothing reads, so the
    // row never dimmed.
    final readShowId = widget.item.id;
    // Same pairing as the chapter list: the real source, not `zm`.
    final readSource = detail.sourceId.isNotEmpty
        ? detail.sourceId
        : widget.item.sourceId;
    bool markedDone(Episode e) => isReading
        ? read.finished(readSource, readShowId, e.id)
        : (resume.get(widget.item.sourceId, widget.item.url, e.id)?.finished ??
              false);
    final action = await showEpisodeActionSheet(
      context,
      reading: isReading,
      canOpenInBrowser:
          isReading &&
          source_actions.canOpenInBrowser(widget.item.sourceId, ep.url),
      episodeLabel: label,
      // Only meaningful for streaming, and the reading sheet has no row to
      // put it on — so don't go asking which external player is configured
      // for something that opens the reader.
      currentPlayerLabel: isReading
          ? ''
          : (prefs.externalPlayerPackage.isEmpty
                ? context.l10n.builtIn
                : (prefs.externalPlayerLabel.isEmpty
                      ? context.l10n.external
                      : prefs.externalPlayerLabel)),
      isWatched: markedDone(ep),
      chapterBookmarked: detail.type == ProviderType.manga
          ? read.isBookmarked(readSource, readShowId, ep.id)
          : null,
      tracksToServices: hub.anyConnected,
      // Metadata titles only, and only when there is something to survey: a
      // source-backed title already IS one source, and a row that opens an
      // empty dialog is worse than no row.
      canSurveySources:
          ZmodeIds.isZ(ep.url) &&
          sl<PlaybackResolver>().candidatesForEpisode(ep.url).isNotEmpty,
    );
    if (action == null || !mounted) return;

    switch (action) {
      case EpisodeAction.toggleBookmark:
        await read.setBookmarked(
          readSource,
          readShowId,
          ep.id,
          bookmarked: !read.isBookmarked(readSource, readShowId, ep.id),
        );
        if (mounted) setState(() {});
      case EpisodeAction.pickPlayer:
        final choice = await showEpisodePlayerSheet(
          context,
          episodeLabel: label,
          defaultPackage: prefs.externalPlayerPackage,
        );
        if (choice == null || !mounted) return;
        await _openPlayer(
          episodes,
          index,
          detail,
          category,
          playerOverride: choice,
        );
      case EpisodeAction.reloadLinks:
        // Drop the prefetch too, or the next fast resolve consumes it before
        // it ever looks at the resolved cache and hands back the same dead
        // links — the reload would look like it did nothing.
        sl<SourceRepository>().invalidateSources(
          ep.url,
          sourceId: widget.item.sourceId,
          includePrefetch: true,
        );
        // Deliberately no playback: you reload because the links died, and the
        // next thing you usually want is a different mirror. Auto-playing
        // takes that choice away and tends to fail again on the same source.
        // Re-primes in the background so the play you do make is still quick.
        // (SourceRepository.prefetch has no metadata-catalogue equivalent and
        // throws for the zm pseudo source, so skip it there.)
        if (widget.item.sourceId != ZmodeIds.sourceId) {
          sl<SourceRepository>().prefetch(
            ep.url,
            sourceId: widget.item.sourceId,
          );
        }
        if (!mounted) return;
        showAppToast(context, context.l10n.linksReloaded);

      case EpisodeAction.playMirror:
        if (usesStremioLinks(widget.item.sourceId)) {
          // Always the sheet here, even when a link is remembered: this is
          // how you choose again.
          final stremioPick = await _pickStremioSource(episodes, index, detail);
          if (!mounted || stremioPick == null) return;
          await _openPlayer(
            episodes,
            index,
            detail,
            category,
            initialSource: stremioPick,
          );
          return;
        }
        final picked = await _pickMirror(ep, label);
        if (picked == null || !mounted) return;
        _rememberPick(picked);
        // The pick applies to this episode and nothing else — no label saved.
        // Remembering it meant re-finding the mirror by label on the next
        // open, and when that list came back without it the language fallback
        // quietly started a different server: pick vidplay, get vidstream.
        // Choosing again per episode is the honest trade.
        await _openPlayer(
          episodes,
          index,
          detail,
          category,
          initialSource: picked,
        );

      case EpisodeAction.whereToWatch:
        // Same sheet the "not on <source>" row opens, reachable for ANY
        // episode: knowing which of your sources carries an episode is useful
        // long before one of them comes up short.
        if (!await _sweepForEpisode(ep)) return;
        if (!mounted) return;
        await _openPlayer(episodes, index, detail, category);

      case EpisodeAction.openInBrowser:
        // Ask the source where this chapter lives; falls back to the plain
        // join when it can't say (see resolveChapterWebUrl).
        await source_actions.openUrlInSourceWebView(
          await source_actions.resolveChapterWebUrl(
                widget.item.sourceId,
                ep.url,
              ) ??
              '',
          title: detail.title,
        );

      case EpisodeAction.toggleWatched:
        final nowWatched = !markedDone(ep);
        if (isReading) {
          // readSource, not item.sourceId: for a metadata title item.sourceId
          // is the `zm` pseudo-source while the chapter list and reader key by
          // the real source — writing under `zm` stored the mark where nothing
          // reads, so the row never dimmed until tracker progress arrived.
          await read.setRead(readSource, readShowId, ep.id, read: nowWatched);
        } else {
          await resume.setWatched(
            widget.item.sourceId,
            widget.item.url,
            ep.id,
            watched: nowWatched,
          );
        }
        // Only forward when marking. Trackers store a high-water mark, not a
        // set, so there's no "unwatch episode 12" to send — dropping progress
        // back would be a guess at what the user wanted their list to say.
        if (!mounted) return;
        // Repaint FIRST from the already-saved mark. The tracker fan-out below
        // can stall on retries/backoff, and awaiting it here is what left the
        // row un-dimmed until the next rebuild.
        setState(() {});
        // Fire-and-forget: _scrobbleUpTo touches no context/setState, and
        // TrackerHub._fan already swallows per-tracker errors.
        if (nowWatched) unawaited(_scrobbleUpTo(ep, detail));
        showAppToast(
          context,
          isReading
              ? (nowWatched
                    ? context.l10n.markedAsRead
                    : context.l10n.markedUnread)
              : (nowWatched
                    ? context.l10n.markedAsWatched
                    : context.l10n.markedUnwatched),
        );

      case EpisodeAction.markAboveWatched:
        // Everything up to and including the one held: you came back
        // mid-season and want the backlog cleared, and excluding the episode
        // you pressed would mean marking it separately every time.
        for (var i = 0; i <= index; i++) {
          if (isReading) {
            // Same key pairing as toggleWatched above: the real source.
            await read.setRead(
              readSource,
              readShowId,
              episodes[i].id,
              read: true,
            );
          } else {
            await resume.setWatched(
              widget.item.sourceId,
              widget.item.url,
              episodes[i].id,
              watched: true,
            );
          }
        }
        // One tracker write for the highest episode, not one per episode —
        // progress is a high-water mark, so the rest are implied and firing
        // twelve updates would just rate-limit the account.
        if (!mounted) return;
        // Same repaint-first reasoning as toggleWatched above: the mark is
        // saved, so paint it now and let the tracker write finish behind.
        setState(() {});
        unawaited(_scrobbleUpTo(ep, detail));
        showAppToast(
          context,
          isReading
              ? context.l10n.markedChaptersAsRead(index + 1)
              : context.l10n.markedEpisodesAsWatched(index + 1),
        );
    }
  }

  /// Pick a link, then check that the episode and addon are still valid.
  Future<VideoSource?> _pickStremioSource(
    List<Episode> episodes,
    int index,
    MediaDetail detail,
  ) async {
    if (_stremioSheetOpen ||
        index < 0 ||
        index >= episodes.length ||
        !StremioRef.isRef(episodes[index].url)) {
      return null;
    }
    final ref = StremioRef.parse(episodes[index].url);
    final manager = sl<StremioManager>();
    final revision = manager.byId(ref.installationId)?.revision;
    if (!manager.canOpen(ref)) {
      _snack('This addon is no longer installed');
      return null;
    }
    _stremioSheetOpen = true;
    try {
      final title = episodes[index].title.isEmpty
          ? detail.title
          : '${detail.title} · ${episodes[index].title}';
      final picked = await showStremioEpisodeLinksSheet(
        context,
        manager: manager,
        ref: ref,
        title: title,
        nuvioHints: nuvioLinksAvailable ? StremioNuvioHints(
          tmdbId: detail.tmdbId, imdbId: detail.imdbId, malId: detail.malId,
          isTv: detail.tmdbIsTv ? true : null,
          season: episodes[index].season,
          episode: seasonEpisodeOf(episodes, episodes[index]) ?? episodes[index].number?.toInt(),
          title: detail.title,
        ) : null,
        bannerUrl: detail.banner ?? detail.cover,
        bannerHeaders: detail.coverHeaders,
      );
      if (!mounted || picked == null) return null;
      if (!manager.canOpen(ref, revision: revision)) {
        _snack('Addon changed — pick the link again');
        return null;
      }
      if (index >= episodes.length ||
          StremioRef.parse(episodes[index].url) != ref) {
        _snack('Episode changed — pick the link again');
        return null;
      }
      return picked;
    } catch (_) {
      if (mounted) _snack('Could not open Stremio links');
      return null;
    } finally {
      _stremioSheetOpen = false;
    }
  }

  /// With "choose link before playing" on, a pick is also this title's
  /// remembered server, so the next play (and auto-next) re-picks it without
  /// asking. Same store the player's Sources sheet writes. Stremio does this
  /// itself in the player.
  void _rememberPick(VideoSource picked) {
    final label = picked.label?.trim();
    if (!sl<PlaybackPrefs>().chooseLinkFirst ||
        label == null ||
        label.isEmpty ||
        IncognitoMode.on) {
      return;
    }
    unawaited(
      sl<TitlePrefsStore>()
          .setSourceLabel(widget.item.sourceId, widget.item.url, label)
          .catchError((_) {}),
    );
  }

  /// Resolves [ep]'s links and lets the viewer pick one. Null when there are
  /// none, or the sheet was dismissed. Shared by Play mirror and the
  /// "choose link before playing" setting.
  Future<VideoSource?> _pickMirror(Episode ep, String label) async {
    // The sheet opens at once and fills in: a fast resolve first (cached or
    // prefetched links are instant), then the rest as they land (see
    // _pollMoreMirrors). Retry restarts the same load without closing it.
    final live = ValueNotifier<List<VideoSource>>(const []);
    final loadingMore = ValueNotifier<bool>(true);
    var closed = false;
    var run = 0;
    Future<void> load() async {
      final mine = ++run;
      bool stale() => closed || mine != run;
      live.value = const [];
      loadingMore.value = true;
      try {
        // Through the router, like every other playback path on this screen
        // (a zm:// url only resolves there).
        final first = await sl<CatalogueRepository>().sources(
          ep.url,
          sourceId: widget.item.sourceId,
          fast: true,
        );
        if (stale()) return;
        live.value = first;
      } catch (_) {
        // A dead source just leaves the list empty; the sheet says so.
      }
      if (stale()) return;
      await _pollMoreMirrors(ep, live, loadingMore, stale);
    }

    unawaited(load());
    final picked = await showMirrorSheet(
      context,
      episodeLabel: label,
      live: live,
      loadingMore: loadingMore,
      lastUsedLabel: sl<TitlePrefsStore>().sourceLabel(
        widget.item.sourceId,
        widget.item.url,
      ),
      onRetry: () => unawaited(load()),
    );
    closed = true;
    live.dispose();
    loadingMore.dispose();
    return mounted ? picked : null;
  }

  /// Whether this play will be sent to the connected TV by [PlayerScreen]'s
  /// 'Play on TV' form, so the phone's link sheets (Stremio links, "choose
  /// link before playing", the external player's pick) must not open: the TV
  /// picks its own link. Evaluates [PlayerScreen.sendsToTv] with the same
  /// inputs the pushed [PlayerScreen] gets, so the two always agree (no TV
  /// connected, or a long-press player or mirror choice, keeps the phone);
  /// downloads return earlier. Otherwise the sheets behave exactly as before.
  bool _sendsToTv({PlayerChoice? playerOverride, VideoSource? initialSource}) =>
      PlayerScreen.sendsToTv(
        sourceId: widget.item.sourceId,
        initialSource: initialSource,
        playerOverride: playerOverride?.package,
      );

  Future<void> _openPlayer(
    List<Episode> episodes,
    int index,
    MediaDetail detail,
    String category, {

    /// Set only by the long-press sheet: play this one episode in this player,
    /// ignoring the Settings default. Null keeps the existing behaviour.
    PlayerChoice? playerOverride,

    /// A mirror picked from the long-press menu, opened instead of the
    /// adaptive default. One-shot — the cubit clears it after this episode.
    VideoSource? initialSource,
  }) async {
    // Live channels always use the Android player: it decrypts DRM channels and
    // has live controls, mpv has neither. iOS has no other player, so it stays
    // on mpv. An explicit long-press choice still wins.
    if (detail.isLive &&
        playerOverride == null &&
        Platform.isAndroid &&
        !sl<AppMode>().isTv) {
      playerOverride = (package: PlaybackPrefs.androidPlayerId, label: '');
    }
    // A finished download of this exact episode plays from disk — no sweep,
    // no links, no waiting. Exact keys first, then the source episode URL,
    // then MAL id + number — so a file saved from a source page is still
    // found from the metadata page and back.
    if (initialSource == null && index >= 0 && index < episodes.length) {
      final ep = episodes[index];
      final dl = await sl<DownloadManager>().finishedForEpisode(
        sourceId: widget.item.sourceId,
        showId: widget.item.id,
        episodeId: ep.id,
        episodeUrl: ep.url,
        malId: detail.malId ?? widget.item.malId,
        episodeNumber: ep.number,
      );
      if (dl != null) {
        if (!mounted) return;
        await launchDownloadedEpisode(
          context,
          dl,
          episodes: episodes,
          startIndex: index,
          fallbackResolveSources: (url) => sl<CatalogueRepository>().sources(
            url,
            sourceId: widget.item.sourceId,
            fast: true,
          ),
          pollSources: (url) => sl<CatalogueRepository>().polledSources(
            url,
            sourceId: widget.item.sourceId,
          ),
          playerOverride: playerOverride?.package,
        );
        return;
      }
    }
    if (!mounted) return;
    // Play on TV: the TV resolves and picks its own link, so skip the sheets.
    final toTv = _sendsToTv(
      playerOverride: playerOverride,
      initialSource: initialSource,
    );
    // A Stremio link played before (this episode, or the show's release group)
    // is re-picked by the player itself, so the sheet only opens when there's
    // nothing remembered. Play mirror (long-press) is how you choose again.
    final stremioRemembered =
        index >= 0 &&
        index < episodes.length &&
        sl<TitlePrefsStore>().hasStremioPreference(
          episodes[index].url,
          widget.item.url,
        );
    if (!toTv &&
        !stremioRemembered &&
        usesStremioLinks(widget.item.sourceId, initialSource: initialSource)) {
      final picked = await _pickStremioSource(episodes, index, detail);
      if (!mounted || picked == null) return;
      await _openPlayer(
        episodes,
        index,
        detail,
        category,
        playerOverride: playerOverride,
        initialSource: picked,
      );
      return;
    }
    // Only another app needs a link choice before launch; both in-app players
    // keep their automatic launch.
    final playerPackage =
        playerOverride?.package ?? sl<PlaybackPrefs>().externalPlayerPackage;
    // "Choose link before playing": same sheet, for the built-in players too.
    // Live channels have no mirrors to choose between.
    // Once a server is remembered for this title the sheet steps aside and the
    // player re-picks it; Play mirror (long-press) is how you choose again.
    // Chapters open in the reader: there are no links to choose between.
    final reads =
        detail.type == ProviderType.novel || detail.type == ProviderType.manga;
    final askFirst =
        sl<PlaybackPrefs>().chooseLinkFirst &&
        !detail.isLive &&
        !reads &&
        sl<TitlePrefsStore>().sourceLabel(
              widget.item.sourceId,
              widget.item.url,
            ) ==
            null;
    // Stremio has its own links sheet (above); a remembered Stremio link falls
    // through here, and must go straight to the player, not this sheet.
    if (!toTv &&
        !reads &&
        widget.item.sourceId != stremioSourceId &&
        initialSource == null &&
        index >= 0 &&
        index < episodes.length &&
        (askFirst ||
            (playerPackage.isNotEmpty &&
                playerPackage != PlaybackPrefs.androidPlayerId))) {
      final ep = episodes[index];
      final picked = await _pickMirror(
        ep,
        ep.title.isEmpty ? detail.title : '${detail.title} · ${ep.title}',
      );
      if (picked == null || !mounted) return;
      _rememberPick(picked);
      await _openPlayer(
        episodes,
        index,
        detail,
        category,
        playerOverride: playerOverride,
        initialSource: picked,
      );
      return;
    }
    // The catalogue lists this episode but the one source we checked stops
    // short of it (see [Episode.unavailable]). Say which source, and let the
    // viewer decide whether to spend the sweep — asking every installed
    // source in turn is what measured 23 seconds of frozen UI, so it is
    // offered rather than imposed. Falling through means they asked for it.
    //
    // Every play path funnels through this method, so this one check covers
    // the row tap, the grid tile, the Play button and resume.
    if (index >= 0 && index < episodes.length && !episodes[index].available) {
      final sweep = await showEpisodeUnavailable(
        context,
        episodes[index],
        reading:
            detail.type == ProviderType.novel ||
            detail.type == ProviderType.manga,
      );
      if (!sweep || !mounted) return;
      // They asked for it, so do it HERE rather than by dropping them into
      // the player and letting it find out. Falling through only happens once
      // something playable is known to exist — and the resolver caches that
      // winner, so the player then opens straight onto it.
      if (!await _sweepForEpisode(episodes[index])) return;
      if (!mounted) return;
    }

    // Opening something other than where they left off? Offer to look at it
    // without moving their place. Asked here, before the reading/video split,
    // so all three kinds behave the same. Dismissing means "never mind" —
    // neither answer is assumed, and nothing opens.
    final reading =
        detail.type == ProviderType.novel ||
        detail.type == ProviderType.manga ||
        widget.item.type == ProviderType.novel ||
        widget.item.type == ProviderType.manga;
    final readingSourceId = _readingSourceId(detail);
    if (reading) {
      await _loadCloudReadHistory(readingSourceId);
      if (!mounted) return;
    }
    final resume = reading
        ? _readResumeIndex(episodes, sourceId: readingSourceId)
        : (index: _resumeIndex(episodes), hasResume: _hasVideoResume(episodes));
    var peek = false;
    if (shouldAskBeforeJump(
      resumeIndex: resume.index,
      targetIndex: index,
      hasResume: resume.hasResume,
      askEnabled: jumpPromptEnabled,
    )) {
      final choice = await showJumpPrompt(context, reading: reading);
      if (choice == null || !mounted) return; // dismissed — open nothing
      peek = choice == JumpChoice.peek;
    }

    // Reading types never touch the player — route to the reader instead.
    // Both tap paths (Play button + episode-row onTap) call this same
    // function, so gating it here covers both in one place. Safety-critical:
    // a manga/novel title must never try to resolve video sources. Checks
    // BOTH the loaded detail's type and the search-result item's type —
    // provider JSON isn't normalized, so a source that disagrees between the
    // two still can't reach the player.
    final t = detail.type;
    final it = widget.item.type;
    if (t == ProviderType.novel ||
        t == ProviderType.manga ||
        it == ProviderType.novel ||
        it == ProviderType.manga) {
      // Same auto-add as the video path below — reading titles route out
      // through this early return, so without this they never got it.
      if (sl<AuthCubit>().state.isLoggedIn &&
          sl<PlaybackPrefs>().autoAddToMyList &&
          !IncognitoMode.on &&
          !_myList.contains(widget.item)) {
        _myList.add(widget.item);
        _listStatus.setStatus(widget.item, WatchStatus.watching);
      }
      _openReader(episodes, index, detail, peek: peek);
      return;
    }

    // Auto-add this title to My List (as Watching) on play, if the user opted
    // in — mirrors the tracker auto-scrobble. Skipped in incognito and when it's
    // already listed; fire-and-forget so it never delays playback.
    if (sl<AuthCubit>().state.isLoggedIn &&
        sl<PlaybackPrefs>().autoAddToMyList &&
        !IncognitoMode.on &&
        !_myList.contains(widget.item)) {
      _myList.add(widget.item);
      _listStatus.setStatus(widget.item, WatchStatus.watching);
    }

    // The player uses these counts to offer its own version switch.
    final available = <String>[
      if ((detail.subCount ?? 0) > 0) 'sub',
      if ((detail.dubCount ?? 0) > 0) 'dub',
    ];
    final availableCategories = available.isEmpty ? [category] : available;

    // Titles with a picker launch the version shown in the episode list.
    final preferred =
        sl<TitlePrefsStore>().category(widget.item.sourceId, widget.item.url) ??
        sl<PlaybackPrefs>().defaultCategory;
    final launchCategory =
        !showSubDubFor(detail) && availableCategories.contains(preferred)
        ? preferred
        : category;

    // Scrobble ids. A movie-typed title from a movie source (e.g. MovieBox) may
    // actually be anime — resolve its MAL id here so AniList/MAL scrobble. We
    // await the detail's in-flight promotion (started on load); if Play beat it,
    // resolve inline. Best-effort — a miss just leaves it a movie.
    var malId = detail.malId ?? widget.item.malId;
    var scrobbleTitle = detail.type == ProviderType.anime ? detail.title : null;
    if (malId == null && detail.type == ProviderType.movie) {
      try {
        final promoted =
            await (context.read<DetailCubit>().animePromotion ??
                sl<MetadataEnrichment>().promoteMovieToAnimeMalId(detail));
        if (promoted != null) {
          malId = promoted;
          scrobbleTitle = detail.title;
        }
      } catch (_) {
        /* leave as a movie */
      }
    }
    if (!mounted) return;

    Navigator.of(context)
        .push(
          episodePlayerRoute(
            nativeHandoff:
                Platform.isAndroid &&
                routedPlayer(
                      stremioPlayerPackage(
                        widget.item.sourceId,
                        initialSource,
                        playerOverride?.package ??
                            sl<PlaybackPrefs>().externalPlayerPackage,
                      ),
                    ) ==
                    PlaybackPrefs.androidPlayerId,
            builder: (_) => PlayerScreen(
              playerOverride: playerOverride?.package,
              initialSource: initialSource,
              sourceId: widget.item.sourceId,
              episodes: episodes,
              startIndex: index,
              resume: sl<ResumeStore>(),
              resolveSources: (u) => sl<CatalogueRepository>().sources(
                u,
                sourceId: widget.item.sourceId,
                fast: true,
              ),
              // The resolve above returns on the first usable link so playback
              // starts fast; the remaining mirrors keep resolving natively. This
              // lets the Sources sheet pick them up once they land.
              pollSources: (u) => sl<CatalogueRepository>().polledSources(
                u,
                sourceId: widget.item.sourceId,
              ),
              history: sl<WatchHistory>(),
              showTitle: detail.title,
              showDescription: detail.description,
              cover: detail.cover ?? widget.item.cover,
              loadingLogo: _logoUrl ?? widget.item.titleLogo,
              loadingBackdrop: detail.banner ?? widget.item.banner,
              coverHeaders: detail.coverHeaders ?? widget.item.coverHeaders,
              showUrl: widget.item.url,
              downloadShowId: widget.item.id,
              category: launchCategory,
              malId: malId,
              scrobbleTitle: scrobbleTitle,
              tmdbId: detail.tmdbId ?? widget.item.tmdbId,
              tmdbIsTv: detail.tmdbIsTv,
              imdbId: detail.imdbId ?? widget.item.imdbId,
              availableCategories: availableCategories,
              peek: peek,
              isMovie: detail.isFilm,
            ),
          ),
          // Same reason as the reader's [_refreshAfterReading]: ResumeStore has no
          // change notification and this push was fire-and-forget, so a finished
          // episode stayed un-greyed until something else rebuilt the screen.
          //
          // Unlike the reader there is no key mismatch here — the player writes
          // under (item.sourceId, item.url) and the list reads the same pair — so
          // this is the whole fix. The list is a SliverList.builder, so the
          // rebuild touches the visible rows, not the full episode count.
        )
        .then(_refreshAfterReading);
  }

  /// Asks every installed source for this episode and shows them answering.
  /// True once the viewer has picked one that can play it.
  ///
  /// A sheet rather than a spinner: the sweep takes seconds on a real library,
  /// and if someone is going to wait they should see who is being asked, which
  /// sources have it, and get to take one — rather than watch a spinner and be
  /// handed whichever source happened to answer first.
  Future<bool> _sweepForEpisode(Episode ep) async {
    final picked = await showEpisodeSourcesSheet(context, episode: ep);
    if (picked == null || !mounted) return false;
    // Hand the resolver the result the sheet already has, so opening the
    // player doesn't repeat the work the viewer just watched happen.
    await sl<PlaybackResolver>().useProbed(ep.url, picked);
    return mounted;
  }

  /// Routes a reading-type title (manga/novel) to its reader instead of the
  /// player. [chapters] mirrors [_openPlayer]'s `episodes` list; [index] is
  /// the tapped/resume chapter. Prefers `detail.type`; falls back to
  /// `widget.item.type` for the disagreeing-provider-JSON case the guard
  /// above also covers, so a mismatch still lands on the right reader
  /// instead of silently doing nothing.
  /// Re-read the chapter list's state after the reader closes.
  ///
  /// [ReadStore] is a plain Hive box with no change notification, and the push
  /// below was fire-and-forget, so a chapter finished in the reader stayed
  /// un-dimmed until something else happened to rebuild this screen — leaving
  /// on the app and coming back showed it correctly, which is what made it
  /// look like the read was not being saved. It always was.
  ///
  /// Deliberately scoped to the READER only. The video player push has the
  /// same shape, but episodes read their state from [ResumeStore] through a
  /// different path; changing that is a separate job and not worth risking
  /// here.
  void _refreshAfterReading(Object? _) {
    if (mounted) setState(() {});
  }

  void _openReader(
    List<Episode> chapters,
    int index,
    MediaDetail detail, {
    bool peek = false,
  }) {
    final readingType =
        (detail.type == ProviderType.novel || detail.type == ProviderType.manga)
        ? detail.type
        : widget.item.type;
    switch (readingType) {
      case ProviderType.novel:
        Navigator.of(context)
            .push(
              MaterialPageRoute(
                builder: (_) => NovelReaderScreen(
                  sourceId: _readingSourceId(detail),
                  // item.id, NOT detail.id: the chapter list and the action
                  // sheet both read this title's marks under item.id, so writing
                  // them under the source's own id put them where nothing looks.
                  // In Z Mode the two differ (canonical `mal:…` vs the matched
                  // source's show id), which is why a chapter dimmed on some
                  // titles and never on others.
                  showId: widget.item.id,
                  showUrl: widget.item.url,
                  showTitle: detail.title,
                  cover: detail.cover ?? widget.item.cover,
                  chapters: chapters,
                  startIndex: index,
                  malId: detail.malId ?? widget.item.malId,
                  peek: peek,
                ),
              ),
            )
            .then(_refreshAfterReading);
        return;
      case ProviderType.manga:
        Navigator.of(context)
            .push(
              MaterialPageRoute(
                builder: (_) => MangaReaderScreen(
                  sourceId: _readingSourceId(detail),
                  // item.id, NOT detail.id: the chapter list and the action
                  // sheet both read this title's marks under item.id, so writing
                  // them under the source's own id put them where nothing looks.
                  // In Z Mode the two differ (canonical `mal:…` vs the matched
                  // source's show id), which is why a chapter dimmed on some
                  // titles and never on others.
                  showId: widget.item.id,
                  showUrl: widget.item.url,
                  showTitle: detail.title,
                  cover: detail.cover ?? widget.item.cover,
                  chapters: chapters,
                  startIndex: index,
                  malId: detail.malId ?? widget.item.malId,
                  peek: peek,
                ),
              ),
            )
            .then(_refreshAfterReading);
        return;
      case ProviderType.anime:
      case ProviderType.movie:
        return; // unreachable — _openPlayer only calls this for reading types
    }
  }

  /// Push the in-app trailer player for a resolved YouTube id.
  void _openTrailer(String videoId) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => TrailerScreen(videoId: videoId)));
  }

  /// Netflix-style download label for the FIRST episode of the current season,
  /// e.g. "Download S1:E1". Falls back to a plain "Download" when there are no
  /// episodes to reference. (No downloads yet — label only; the button snacks.)
  String _downloadLabel(
    AppLocalizations l10n,
    List<Episode> seasonEps,
    bool hasMultipleSeasons,
    int currentSeason,
  ) {
    if (seasonEps.isEmpty) return l10n.download;
    final first = seasonEps.first;
    final epNum = first.number?.toInt() ?? 1;
    if (hasMultipleSeasons) {
      return l10n.downloadSeasonEpisode(currentSeason, epNum);
    }
    return l10n.downloadEpisodeLabel(epNum);
  }

  /// Whether video progress exists at all for this title — the jump prompt has
  /// nothing to protect on a title that's never been opened, and
  /// [_resumeIndex] alone can't say, since it returns 0 both for "start over"
  /// and for "you stopped in episode 1".
  bool _hasVideoResume(List<Episode> eps) {
    final store = sl<ResumeStore>();
    for (final e in eps) {
      if (store.get(widget.item.sourceId, widget.item.url, e.id) != null) {
        return true;
      }
    }
    return false;
  }

  /// A film shows "Movie · 1h 52m" where an episode list would be.
  String? _filmMeta(MediaDetail detail) {
    if (!detail.isFilm) return null;
    final m = detail.durationMins;
    if (m == null || m <= 0) return context.l10n.movie;
    return m >= 60
        ? '${context.l10n.movie} · ${m ~/ 60}h ${m % 60}m'
        : '${context.l10n.movie} · $m min';
  }

  /// Walk episodes and return the best resume target index. PRESERVED.
  int _resumeIndex(List<Episode> eps) {
    final store = sl<ResumeStore>();
    int? highestMarked;
    for (int j = 0; j < eps.length; j++) {
      final mark = store.get(widget.item.sourceId, widget.item.url, eps[j].id);
      if (mark != null) {
        highestMarked = j;
      }
    }
    if (highestMarked == null) return 0;
    final mark = store.get(
      widget.item.sourceId,
      widget.item.url,
      eps[highestMarked].id,
    )!;
    if (!mark.finished) return highestMarked;
    if (highestMarked + 1 < eps.length) return highestMarked + 1;
    return highestMarked;
  }

  /// Which episode Play opens, and whether that reads as "Continue". Local
  /// playback wins when present (unchanged behaviour); with NO local marks it
  /// falls back to the connected tracker's watched count — resume the first
  /// episode beyond it — so a title you've only progressed on AniList/MAL/Simkl
  /// still says "Continue". Single-season only, same limit as the grey-out.
  ({int index, bool hasResume}) _resumeTarget(List<Episode> eps) {
    if (eps.isEmpty) return (index: 0, hasResume: false);
    final store = sl<ResumeStore>();
    final hasLocal = eps.any(
      (e) => store.get(widget.item.sourceId, widget.item.url, e.id) != null,
    );
    if (hasLocal) return (index: _resumeIndex(eps), hasResume: true);
    final p = _trackerProgress;
    if (p != null && p > 0 && seasonsOf(eps).length <= 1) {
      for (var j = 0; j < eps.length; j++) {
        final n = eps[j].number?.toInt();
        if (n != null && n > p) return (index: j, hasResume: true);
      }
    }
    return (index: 0, hasResume: false);
  }

  /// Reading counterpart of [_resumeTarget]: walks the chapters for the
  /// highest one carrying a saved reading position (per-chapter, from
  /// [ReadStore] — the reader's own scroll/page progress), advancing past it
  /// once it's finished — same rule [_resumeIndex] applies to video resume
  /// marks. Keyed the same way [NovelReaderScreen] saves them: showId is
  /// [MediaItem.id], not the show url (see `_openReader`).
  ///
  /// With NO local mark (e.g. this device never opened a chapter, or the
  /// reader's per-chapter position was never saved) it falls back to
  /// [ReadHistory] — the cloud-synced last-read chapter — the same way
  /// [_resumeTarget] falls back to the tracker's watched count for video.
  /// Only when both come up empty does this say "start over" (chapter 0).
  String _readingSourceId(MediaDetail detail) =>
      detail.sourceId.isNotEmpty ? detail.sourceId : widget.item.sourceId;

  ({int index, bool hasResume}) _readResumeIndex(
    List<Episode> chapters, {
    required String sourceId,
  }) {
    if (chapters.isEmpty) return (index: 0, hasResume: false);
    final store = sl<ReadStore>();
    int? highestMarked;
    for (var j = 0; j < chapters.length; j++) {
      if (store.get(sourceId, widget.item.id, chapters[j].id) != null) {
        highestMarked = j;
      }
    }
    if (highestMarked != null) {
      if (!store.finished(
        sourceId,
        widget.item.id,
        chapters[highestMarked].id,
      )) {
        return (index: highestMarked, hasResume: true);
      }
      // Not highestMarked + 1: a multi-group source lists every group's
      // release in one list, so the next ROW is the same chapter again from
      // another group. Stay with the group that was read.
      final next =
          adjacentChapterIndex(chapters, highestMarked, step: 1) ??
          highestMarked;
      return (index: next, hasResume: true);
    }
    final entry = sl<ReadHistory>().get(sourceId, widget.item.id);
    if (entry != null) {
      var idx = chapters.indexWhere((c) => c.id == entry.chapterId);
      if (idx < 0) idx = chapters.indexWhere((c) => c.url == entry.chapterUrl);
      if (idx >= 0) {
        if (entry.finished) {
          idx = adjacentChapterIndex(chapters, idx, step: 1) ?? idx;
        }
        return (index: idx, hasResume: true);
      }
    }
    return (index: 0, hasResume: false);
  }

  Future<ReadEntry?> _loadCloudReadHistory(String sourceId) {
    final history = sl<ReadHistory>();
    final showId = widget.item.id;
    final key = (sourceId, showId);
    final pending = _cloudReadHistoryLookups[key];
    if (pending != null) return pending;
    if (!_cloudReadHistoryChecked.add(key)) {
      return Future.value(history.get(sourceId, showId));
    }

    final future = () async {
      try {
        final entry = await history.refreshFromCloud(sourceId, showId);
        if (entry != null && mounted) setState(() {});
        return entry;
      } catch (_) {
        return null;
      } finally {
        _cloudReadHistoryLookups.remove(key);
      }
    }();
    _cloudReadHistoryLookups[key] = future;
    return future;
  }

  // ── Downloads ─────────────────────────────────────────────────────────────

  /// The main Download button. A single movie/episode goes straight to the
  /// server picker; a multi-episode title opens the batch sheet (season chips +
  /// tappable episode selection + quality).
  Future<void> _openDownloadSheet({
    required MediaDetail detail,
    required String category,
    required Map<int, List<Episode>> episodesBySeason,
    required int initialSeason,
  }) async {
    final total = episodesBySeason.values.fold<int>(0, (a, b) => a + b.length);
    if (total == 0) {
      _snack(context.l10n.noEpisodesToDownload);
      return;
    }
    if (total == 1) {
      await _pickSourceAndDownload(
        episodesBySeason.values.first.first,
        detail,
        category,
      );
      return;
    }
    // Sub/Dub the title actually offers; the sheet only shows the toggle when
    // there's more than one. Defaults to the page's current category (seeded
    // from the per-title remembered choice).
    final availableCategories = <String>[
      if ((detail.subCount ?? 0) > 0) 'sub',
      if ((detail.dubCount ?? 0) > 0) 'dub',
    ];
    final res =
        await showModalBottomSheet<
          ({String quality, String category, List<Episode> episodes})
        >(
          context: context,
          backgroundColor: AppColors.surface,
          isScrollControlled: true,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          builder: (_) => _DownloadSheet(
            // Phone-only Minimal wheel (Settings → Interface). TV stays on the
            // well-tested Classic grid regardless of the pref.
            minimal:
                !sl<AppMode>().isTv &&
                sl<PlaybackPrefs>().batchDownloadStyle == 'minimal',
            title: detail.title,
            episodesBySeason: episodesBySeason,
            initialSeason: initialSeason,
            initialCategory: category,
            availableCategories: availableCategories,
            coverUrl: detail.cover ?? widget.item.cover ?? '',
            coverHeaders: detail.coverHeaders ?? widget.item.coverHeaders,
            resolve: (ep) => sl<CatalogueRepository>().sources(
              ep.url,
              sourceId: widget.item.sourceId,
            ),
            resolveEpisodes: _episodesByCategory,
          ),
        );
    if (res == null || !mounted) return;
    _startDownload(detail, res.category, res.quality, res.episodes);
  }

  /// Re-resolve a title's episodes for a given sub/dub [category] (without
  /// touching the detail page's own toggle), grouped by season.
  Future<Map<int, List<Episode>>> _episodesByCategory(String category) async {
    final d = await sl<CatalogueRepository>().detail(
      widget.item.url,
      category: category,
      sourceId: widget.item.sourceId,
    );
    // Best-effort per-episode descriptions on a category switch. Prefer the
    // cubit's resolved detail (promoted malId for movie-source anime).
    var eps = d.episodes;
    if (mounted) {
      final cd = context.read<DetailCubit>().state.detail ?? d;
      eps = await sl<EpisodeMetadataService>().enrich(
        episodes: eps,
        type: cd.type,
        malId: cd.malId,
        tmdbId: cd.tmdbId,
        tmdbIsTv: cd.tmdbIsTv,
      );
    }
    final byS = <int, List<Episode>>{};
    for (final e in eps) {
      (byS[seasonOf(e) ?? 1] ??= <Episode>[]).add(e);
    }
    if (byS.isEmpty) byS[1] = eps;
    return byS;
  }

  /// Per-episode / movie download → resolve sources, let the user pick a
  /// server/mirror, then download that exact url + headers.
  Future<void> _downloadSingle(
    Episode ep,
    MediaDetail detail,
    String category,
  ) => _pickSourceAndDownload(ep, detail, category);

  /// Manga/novel chapter → straight to the chapter downloader. No source
  /// picker here: a chapter has one url, not a list of mirrors to choose from.
  Future<void> _downloadChapter(Episode ep, MediaDetail detail) =>
      _downloadChapters([ep], detail);

  /// Same thing for a batch — one queue write for the lot rather than one per
  /// chapter, which is what a "download all" on a long series needs.
  Future<void> _downloadChapters(List<Episode> eps, MediaDetail detail) {
    final item = widget.item;
    // The SOURCE that owns these chapters, not the item's id. A metadata
    // title's item is the `zm` pseudo-source, and the queue later asks
    // `pages(chapterUrl, sourceId:)` — with `zm` that reaches the source
    // registry, which has no such source, so every manga download failed.
    // The reader already opens with `detail.sourceId` for the same reason.
    final sourceId = detail.sourceId.isNotEmpty
        ? detail.sourceId
        : item.sourceId;
    return sl<ChapterDownloader>().enqueueMany(
      chapters: eps,
      sourceId: sourceId,
      showId: item.id,
      showTitle: detail.title,
      cover: detail.cover ?? item.cover,
      mode: detail.type == ProviderType.novel
          ? ContentMode.novel
          : ContentMode.manga,
    );
  }

  Future<void> _pickSourceAndDownload(
    Episode ep,
    MediaDetail detail,
    String category,
  ) async {
    final item = widget.item;
    final res = await showModalBottomSheet<_SingleDownloadChoice>(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _SourcePickerSheet(
        title: ep.title.trim().isNotEmpty ? ep.title : detail.title,
        category: category,
        episode: ep,
        availableCategories: [
          if ((detail.subCount ?? 0) > 0) 'sub',
          if ((detail.dubCount ?? 0) > 0) 'dub',
        ],
        resolveEpisodes: _episodesByCategory,
        resolve: (episode) => sl<CatalogueRepository>().sources(
          episode.url,
          sourceId: item.sourceId,
        ),
      ),
    );
    if (res == null || !mounted) return;
    unawaited(
      sl<DownloadManager>().enqueueSource(
        sourceId: item.sourceId,
        showId: item.id,
        showTitle: detail.title,
        cover: detail.cover ?? item.cover,
        coverHeaders: detail.coverHeaders ?? item.coverHeaders,
        showUrl: item.url,
        category: res.category,
        episode: res.episode,
        source: res.chosen,
        qualityLabel: res.chosen.quality ?? 'auto',
        fallbacks: res.all,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        malId: detail.malId ?? item.malId,
      ),
    );
    _snack(context.l10n.addedToDownloads);
  }

  void _startDownload(
    MediaDetail detail,
    String category,
    String quality,
    List<Episode> episodes,
  ) {
    final item = widget.item;
    unawaited(
      sl<DownloadManager>().enqueueEpisodes(
        sourceId: item.sourceId,
        showId: item.id,
        showTitle: detail.title,
        cover: detail.cover ?? item.cover,
        coverHeaders: detail.coverHeaders ?? item.coverHeaders,
        showUrl: item.url,
        category: category,
        quality: quality,
        episodes: episodes,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        malId: detail.malId ?? item.malId,
      ),
    );
    _snack(
      episodes.length == 1
          ? context.l10n.addedToDownloads
          : context.l10n.downloadingNEpisodes(episodes.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (sl<AppMode>().isTv) {
      return DetailScreenTv(
        item: widget.item,
        onPrefetchEpisode: Platform.isAndroid
            ? (episodeUrl) => _maybePrefetch(episodeUrl, widget.item.sourceId)
            : null,
      );
    }
    _heroHeight = _heroFor(context);
    if (!_hasEntered) {
      if (context.read<DetailCubit>().state.status == DetailStatus.loading) {
        return const _DetailLoading();
      }
      return _DetailOpeningPreview(item: widget.item, heroHeight: _heroHeight);
    }
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Stack(
        children: [
          // Adaptive colour: poster-tinted wash behind the scroll view, only
          // while the setting is on. The NestedScrollView's own background is
          // transparent, so the tint shows through the body; the pinned bars
          // paint that same tint themselves so content never shows through.
          if (ThemeController.adaptiveColour)
            PosterTintLayer(
              notifier: _tint,
              duration: detailAdaptiveColourDuration,
            ),
          Material(
            type: MaterialType.transparency,
            child: BlocBuilder<DetailCubit, DetailState>(
              buildWhen: (_, _) => !_closing,
              builder: (context, state) {
                // Loading and loaded are two different screens; crossfade
                // between them so the page never blinks from one to the other.
                // Everything after loading shares one key, so ordinary updates
                // (cast arriving, a source switch) do not replay the fade.
                Widget phase() {
                  if (state.status == DetailStatus.loading) {
                    // Nothing is shown until there is something real to show:
                    // the whole screen is the page colour and one centred loader.
                    return const _DetailLoading();
                  }
                  if (state.cloudflareUrl != null) {
                    return _DetailCloudflareBlocked(
                      url: state.cloudflareUrl!,
                      isMangayomi:
                          widget.item.sourceId.startsWith('mg:') ||
                          (state.detail?.sourceId.startsWith('mg:') ?? false),
                    );
                  }
                  if (state.status == DetailStatus.error ||
                      state.detail == null) {
                    // The row you tapped already carried a title and a cover, so a
                    // failed fetch does not have to blank the page — keep what we
                    // have and say what is missing over it. A rate limit especially:
                    // it passes on its own, and the wait is the useful part.
                    final fallback = _detailFromItem(widget.item);
                    if (fallback != null) {
                      return Stack(
                        children: [
                          _buildBody(
                            context,
                            state,
                            fallback,
                            sourceMetadataReady: false,
                          ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: _LoadFailureBanner(
                              service: _sourceLabel(
                                widget.item.sourceId,
                                url: widget.item.url,
                                savedFrom: widget.item.savedFrom,
                              ),
                              // Same distinction Home draws: a metadata catalogue and
                              // an installed source fail alike but read differently.
                              isMetadataProvider:
                                  widget.item.sourceId == ZmodeIds.sourceId,
                              error: state.error,
                            ),
                          ),
                        ],
                      );
                    }
                    // Offline is not the title failing: saying "failed to load this
                    // title" over a dropped connection sends people hunting a
                    // problem that isn't there.
                    final offline = state.error == 'offline';
                    return EmptyState(
                      icon: offline
                          ? Icons.wifi_off_rounded
                          : Icons.error_outline,
                      message: offline
                          ? '${context.l10n.offlineTitle}\n${context.l10n.offlineBody}'
                          : _limitSeconds(state.error) != null
                          ? context.l10n.providerNeedsBreatherBody(
                              _limitSeconds(state.error)!,
                            )
                          : context.l10n.failedToLoadThisTitle,
                    );
                  }
                  return _buildBody(context, state, state.detail!);
                }

                return AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  layoutBuilder: (current, previous) => Stack(
                    fit: StackFit.expand,
                    children: [...previous, ?current],
                  ),
                  child: KeyedSubtree(
                    key: ValueKey(state.status == DetailStatus.loading),
                    child: phase(),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Seconds left on a rate limit, or null when [error] is anything else.
  static int? _limitSeconds(String? error) =>
      error != null && error.startsWith('rate_limited:')
      ? int.tryParse(error.substring('rate_limited:'.length))
      : null;

  /// A page built from the row that was tapped, so a failed fetch keeps the
  /// cover and title instead of blanking. Null when the item itself is too
  /// thin to render anything worth keeping.
  MediaDetail? _detailFromItem(MediaItem item) {
    if (item.title.isEmpty) return null;
    return MediaDetail(
      id: item.id,
      title: item.title,
      englishTitle: item.englishTitle,
      cover: item.cover,
      coverHeaders: item.coverHeaders,
      banner: item.banner,
      url: item.url,
      type: item.type,
      sourceId: item.sourceId,
      malId: item.malId,
      tmdbId: item.tmdbId,
      tmdbIsTv: item.tmdbIsTv,
    );
  }

  Widget _buildBody(
    BuildContext context,
    DetailState state,
    MediaDetail detail, {
    bool sourceMetadataReady = true,
  }) {
    final item = widget.item;
    final logoUrl = _logoUrl;
    final cubit = context.read<DetailCubit>();
    final category = state.category;
    final selectedSeason = state.selectedSeason;
    final eps = detail.episodes;
    final store = sl<ResumeStore>();
    // Manga/novel: no player, no sub/dub, no video downloads — drives the
    // Play→Read relabel and hides the download affordances below.
    final isReading =
        detail.type == ProviderType.novel || detail.type == ProviderType.manga;
    // Kick the (cached, once-per-malId) filler lookup for the "Filler" badge.
    _ensureFiller(detail.malId ?? item.malId);
    // Kick the (once-per-detail) tracker-progress lookup for grey-out.
    _maybeFetchTrackerProgress(detail);

    // Resume / play button logic. Local playback first; else fall back to the
    // tracker's watched count (see _resumeTarget). Local case is unchanged.
    // Reading titles use their OWN progress store instead — _resumeTarget's
    // ResumeStore never carries a mark for a chapter, so it would always
    // (harmlessly but wrongly) say "start over".
    final resume = _resumeTarget(eps);
    final readingSourceId = _readingSourceId(detail);
    if (isReading) unawaited(_loadCloudReadHistory(readingSourceId));
    final readResume = isReading
        ? _readResumeIndex(eps, sourceId: readingSourceId)
        : null;
    final resumeIdx = isReading ? readResume!.index : resume.index;
    // Warm the episode Play/Continue will start, but only after the viewer has
    // remained on the detail page. Reading providers do not resolve video.
    if (!isReading && eps.isNotEmpty) {
      _maybePrefetch(eps[resumeIdx].url, item.sourceId);
    }
    final hasAnyMark = eps.any(
      (e) => store.get(item.sourceId, item.url, e.id) != null,
    );
    final episodeNum = eps.isNotEmpty
        ? (eps[resumeIdx].number?.toInt() ?? resumeIdx + 1)
        : 1;
    final buttonLabel = isReading
        ? (readResume!.hasResume
              ? context.l10n.continueLabel
              : context.l10n.read)
        : (resume.hasResume
              ? (detail.isFilm
                    ? context.l10n.continueLabel
                    : context.l10n.continueEpisode(episodeNum))
              : context.l10n.play);

    // AniList anime: the TMDB backdrop we've resolved, if any, over AniList's
    // own (often missing/low-res) banner. Every other provider is unchanged.
    final banner = detail.type == ProviderType.anime
        ? (_tmdbBanners[widget.item.id] ?? detail.banner ?? item.banner)
        : (detail.banner ?? item.banner);

    // The plain backdrop first, as on Home: the title is drawn over it, so a
    // picture with the title printed in would show it twice. A poster only when
    // there is no backdrop.
    final heroBackdrop = banner ?? item.landscapePoster;
    final heroIsBackdrop = heroBackdrop?.trim().isNotEmpty == true;
    final coverUrl =
        homeHeroArt(detail.cover ?? item.cover, heroBackdrop) ?? '';
    final coverHeaders = detail.coverHeaders ?? item.coverHeaders;
    final hasCover = coverUrl.isNotEmpty;

    final tintPoster = (detail.cover ?? item.cover)?.trim();
    final tintBackdrop = banner?.trim();
    final tintArt = adaptiveArtUrl(tintPoster, tintBackdrop);
    if (ThemeController.adaptiveColour &&
        tintArt != null &&
        _tintUrl != tintArt) {
      _tintUrl = tintArt;
      final sampleArt = adaptiveSampleUrl(
        tintArt,
        backdrop:
            (tintPoster == null || tintPoster.isEmpty) &&
            tintBackdrop != null &&
            tintBackdrop.isNotEmpty,
      );
      unawaited(
        extractAdaptiveColor(sampleArt, coverHeaders).then((c) {
          if (!mounted || _tintUrl != tintArt) return;
          _tint.value = c == null
              ? null
              : tintFromDominant(c, blend: adaptiveColourBlend);
        }),
      );
    }

    // The hero handles the lookup result without rebuilding the page.
    _resolveTrailer(detail);

    // Season data. PRESERVED.
    final seasonSet = seasonsOf(eps);
    final hasMultipleSeasons = seasonSet.length > 1;
    final currentSeason = hasMultipleSeasons
        ? (seasonSet.contains(selectedSeason)
              ? selectedSeason
              : seasonSet.first)
        : 1;
    final seasonEps = hasMultipleSeasons
        ? episodesInSeason(eps, currentSeason)
        : eps;

    // Episodes grouped by season for the download sheet's season chips.
    final episodesBySeason = <int, List<Episode>>{};
    if (hasMultipleSeasons) {
      for (final e in eps) {
        (episodesBySeason[seasonOf(e) ?? 1] ??= <Episode>[]).add(e);
      }
    } else {
      episodesBySeason[1] = eps;
    }

    // ── Status label (used by the Details tab) ────────────────
    final statusStr = statusLabel(detail.status);

    // ── Download button label: "Download S{season}:E{n}" when we can derive
    // the first episode of the current season, else a plain "Download". ──────
    final downloadLabel = detail.isFilm
        ? context.l10n.download
        : _downloadLabel(
            context.l10n,
            seasonEps,
            hasMultipleSeasons,
            currentSeason,
          );

    // Friendly provider name + its origin repo, so the user can tell which repo
    // a source came from. JS providers live in the registry; CloudStream sources
    // live in the CS manager — without the CS lookup this fell back to the raw
    // sourceId ("cs:Provider@31@tag"), leaking the file-id suffix.
    final sourceName = _sourceLabel(
      item.sourceId,
      url: item.url,
      prefer: widget.prefer ?? _preferFromName(item.savedFrom),
      savedFrom: item.savedFrom,
    );

    // The title (or logo) and up to three genres. Drawn ON the banner, over
    // its fade, so the picture runs under the title.
    final wide = isWideTabletLayout(context);
    final Widget titleBlock = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: wide
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        // Tapping the title opens the search popup (Cue pop-in):
        // pre-filled query, "Search" or "Search all sources".
        GestureDetector(
          onTap: () => _onTitleTap(detail.title),
          // Official title logo when the toggle resolved one —
          // grows in smoothly instead of shoving Play down.
          child: AnimatedSize(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
            alignment: wide ? Alignment.topLeft : Alignment.topCenter,
            child: _logoUrl != null
                // Compact natural-size box (never full-width), centred.
                ? ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxHeight: 72,
                      maxWidth: 260,
                    ),
                    child: CachedNetworkImage(
                      imageUrl: logoUrl!,
                      fit: BoxFit.contain,
                      alignment: wide ? Alignment.centerLeft : Alignment.center,
                      fadeInDuration: const Duration(milliseconds: 250),
                      errorWidget: (_, _, _) => _headerTitleText(detail.title),
                      errorListener: widget.item.sourceId == stremioSourceId
                          ? (_) => _loadLogo(failedUrl: logoUrl)
                          : null,
                    ),
                  )
                : _headerTitleText(detail.title),
          ),
        ),
        // Up to three genres under the title, as one quiet line.
        AnimatedSize(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
          alignment: wide ? Alignment.topLeft : Alignment.topCenter,
          child: detail.genres.isEmpty
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    detail.genres.take(3).join(' \u2022 '),
                    textAlign: wide ? TextAlign.left : TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.body.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
        ),
        // Quality / 18+ tags, when there are any. No year line.
        if ((item.quality ?? '').trim().isNotEmpty || detail.isAdult)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if ((item.quality ?? '').trim().isNotEmpty)
                  _MetaBadge(item.quality!.trim().toUpperCase()),
                if ((item.quality ?? '').trim().isNotEmpty && detail.isAdult)
                  const SizedBox(width: 8),
                if (detail.isAdult) const _MetaBadge('18+'),
              ],
            ),
          ),
      ],
    );

    final ownTmdb = detail.tmdbId ?? item.tmdbId;
    final imdb = detail.imdbId ?? item.imdbId;
    if (ownTmdb == null &&
        (detail.malId ?? item.malId) == null &&
        imdb != null &&
        _commentImdbAsked != imdb) {
      _commentImdbAsked = imdb;
      tmdbForImdb(imdb).then((r) {
        if (mounted && r != null) setState(() => _commentImdbTmdb = r);
      });
    }
    final viaImdb = ownTmdb == null ? _commentImdbTmdb : null;
    final ownMal = detail.malId ?? item.malId;
    final readingKind =
        detail.type == ProviderType.manga || detail.type == ProviderType.novel;
    if (readingKind &&
        ownMal == null &&
        _commentMbAsked != detail.title &&
        sl<AuthCubit>().state.isLoggedIn) {
      final asked = _commentMbAsked = detail.title;
      _commentMb = null;
      mangabakaForTitle(
        asked,
        novel: detail.type == ProviderType.novel,
      ).then((r) {
        if (mounted && r != null && _commentMbAsked == asked) {
          setState(() => _commentMb = r);
        }
      });
    }
    final viaMb = readingKind &&
            ownMal == null &&
            _commentMbAsked == detail.title
        ? _commentMb
        : null;
    final commentTarget = CommentTarget(
      type: detail.type,
      malId: ownMal ?? viaMb?.malId,
      mangabakaId: viaMb?.id,
      tmdbId: ownTmdb ?? viaImdb?.id,
      isFilm: viaImdb != null ? !viaImdb.isTv : detail.isFilm,
    );
    if (commentTarget.showKey != null && sl<AuthCubit>().state.isLoggedIn) {
      _commentCounts.load(sl<CommentsApi>(), commentTarget.showKey!);
    }

    // Built once here; _tabletBody decides how it is wrapped (phone: as is).
    final detailPages = _FadePages(
      controller: _tabController,
      children: [
        // ── Overview: cast, seasons/relations and details as rows ───────────
        _OverviewTab(
          // Cast and relations arrive on their own request, after the page is
          // already up — and before the source resolve has even started.
          loading: state.extrasLoading || state.episodesLoading,
          cast: state.cast.isNotEmpty
              ? state.cast
              : [for (final n in detail.cast) CastMember(name: n)],
          onOpenPerson: (ref) => Navigator.of(
            context,
          ).push(PersonPage.route(ref, sourceId: widget.item.sourceId)),
          relations: state.relations,
          seasons: state.seasons,
          onOpenRelation: _openRelation,
          synopsis: cleanSynopsis(detail.description) ?? '',
          genres: detail.genres,
          year: detail.year,
          runtimeMins: detail.durationMins,
          badges: state.badges,
          onRetryExtras: cubit.retryExtras,
          score: detail.score,
          // Tappable only on a metadata title, same rule the old Details tab used.
          onGenre: detail.sourceId == ZmodeIds.sourceId
              ? (g) => _browseBy(context, MetaFilters(genres: [g]))
              : null,
          castLabel: isReading ? context.l10n.characters : context.l10n.cast,
          details: _DetailsTab(
            sourceName: sourceName,
            statusStr: statusStr,
            reading: isReading,
            genres: detail.genres,
            studios: detail.studios,
            episodeCount: eps.length,
            isMovie: detail.isFilm,
            year: detail.year,
            description: cleanSynopsis(detail.description),
            detail: detail,
            embedded: true,
          ),
        ),
        // ── Episodes ──────────────────────────────────────────────────────
        _EpisodesTab(
          commentCounts: _commentCounts,
          commentKeyOf: commentTarget.showKey == null
              ? null
              : (e) => commentTarget.subject(
                  number: e.number,
                  season: e.season,
                ),
          loading: state.episodesLoading,
          versionPicker: showSubDubFor(detail)
              ? SegmentedButton<String>(
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(
                    backgroundColor: AppColors.surface2,
                    foregroundColor: AppColors.textSecondary,
                    selectedBackgroundColor: AppColors.accentSoft,
                    selectedForegroundColor: AppColors.textPrimary,
                    side: const BorderSide(color: AppColors.hairline),
                    textStyle: AppText.caption.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 7),
                    minimumSize: const Size(36, 28),
                  ),
                  segments: [
                    ButtonSegment(value: 'sub', label: Text(context.l10n.sub)),
                    ButtonSegment(value: 'dub', label: Text(context.l10n.dub)),
                  ],
                  selected: {category},
                  onSelectionChanged: (selection) =>
                      _changeEpisodeVersion(context, selection.single),
                )
              : null,
          eps: eps,
          seasonEps: seasonEps,
          fillerEps: _fillerEps,
          hasMultipleSeasons: hasMultipleSeasons,
          seasonSet: seasonSet,
          currentSeason: currentSeason,
          onSelectSeason: cubit.selectSeason,
          coverUrl: coverUrl,
          coverHeaders: coverHeaders,
          sourceId: item.sourceId,
          // Downloads name the source that has the files; progress above
          // stays on the canonical id.
          downloadSourceId: detail.sourceId.isNotEmpty
              ? detail.sourceId
              : item.sourceId,
          showId: item.id,
          showUrl: item.url,
          resumeIndex: _resumeIndex,
          hasAnyMark: hasAnyMark,
          trackerProgress: _trackerProgress,
          nextAiringEpisode: _nextAiringEpisode,
          nextAiringAt: _nextAiringAt,
          onOpen: (fullIndex) => _openPlayer(eps, fullIndex, detail, category),
          // Reading has no player to pick, but it does have the marking
          // rows — gating the whole menu on the player is what hid them.
          onEpisodeMenu: (fullIndex) =>
              _pickPlayerFor(eps, fullIndex, detail, category),
          onRefresh: cubit.refresh,
          onDownload: (ep) => isReading
              ? _downloadChapter(ep, detail)
              : _downloadSingle(ep, detail, category),
          onDownloadMany: isReading
              ? (eps) => _downloadChapters(eps, detail)
              : null,
          resumeChapter: readResume == null || eps.isEmpty
              ? null
              : eps[readResume.index],
          // Only a catalogue title has another source to fall back on.
          onSwitchSource: ZmodeIds.isZ(item.url) ? _switchSource : null,
          isReading: isReading,
          canBookmarkChapters: detail.type == ProviderType.manga,
          filmMeta: _filmMeta(detail),
          filmTitle: detail.title,
          hasScheduledVideos: detail.hasScheduledVideos,
        ),
        // ── Comments ────────────────────────────────────────────────────────
        CommentsTab(
          key: ValueKey('comments-${commentTarget.showKey}'),
          target: commentTarget,
          episodes: [for (final e in eps) (number: e.number, season: e.season)],
          // open on the episode they're up to, not always the first
          focusCommentId: _focusUsed ? null : widget.focusCommentId,
          onFocusOpened: () => _focusUsed = true,
          initialNumber:
              widget.commentNumber ??
              (eps.isEmpty
                  ? null
                  : eps[(isReading
                                ? (readResume?.index ?? 0)
                                : _resumeIndex(eps))
                            .clamp(0, eps.length - 1)]
                        .number),
          profileId: sl<ViewerProfileStore>().activeProfile.id,
          isKids: sl<ViewerProfileStore>().activeProfile.isKids,
          signedIn: sl<AuthCubit>().state.isLoggedIn,
        ),
      ],
    );

    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      // The banner does the stretching, so the stock overscroll glow stays off.
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
        child: ValueListenableBuilder<double>(
          valueListenable: _pull,
          builder: (context, pull, _) => NestedScrollView(
            controller: _scrollController,
            headerSliverBuilder: (context, _) => _tabletSlivers(context, [
              // ── 1. Hero: backdrop + overlapping poster + status/total ──────────
              SliverAppBar(
                // Pulled down: the banner gets taller and everything under it is
                // pushed down with it, so the whole page stretches.
                expandedHeight: _heroHeight + pull,
                pinned: true,
                leadingWidth: 62,
                leading: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 14),
                  child: AnimatedBuilder(
                    animation: _scrollController,
                    builder: (context, _) {
                      final progress = _headerScrollProgress;
                      return FloatingGlassMotion(
                        scrollProgress: progress,
                        child: _DetailBackButton(scrollProgress: progress),
                      );
                    },
                  ),
                ),
                // Opaque while adaptive colour is on, painted in the same wash as the
                // body, so the pinned bar hides scrolled content instead of letting
                // it show through (a transparent bar read as an unfinished page).
                // Flat theme bg otherwise, exactly as before.
                backgroundColor: ThemeController.adaptiveColour
                    ? (_tint.value ?? AppColors.bg)
                    : AppColors.bg,
                surfaceTintColor: Colors.transparent,
                shadowColor: Colors.transparent,
                centerTitle: true,
                titleSpacing: 0,
                // As wide as the back button, so the title sits in the middle of
                // the whole screen and not just of the space after the button.
                actions: const [SizedBox(width: 62)],
                // PRESERVED EFFECT: title fades in once the hero scrolls past.
                title: AnimatedOpacity(
                  opacity: _showAppBarTitle ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  // Mini title logo in the collapsed bar; plain text until (and
                  // unless) one resolves.
                  child: _logoUrl != null
                      ? Align(
                          alignment: Alignment.center,
                          child: CachedNetworkImage(
                            imageUrl: logoUrl!,
                            height: 24,
                            fit: BoxFit.contain,
                            alignment: Alignment.center,
                            fadeInDuration: const Duration(milliseconds: 250),
                            errorWidget: (_, _, _) =>
                                _barTitleText(detail.title),
                            errorListener:
                                widget.item.sourceId == stremioSourceId
                                ? (_) => _loadLogo(failedUrl: logoUrl)
                                : null,
                          ),
                        )
                      : _barTitleText(detail.title),
                ),
                flexibleSpace: LayoutBuilder(
                  builder: (context, box) {
                    // 1 while the banner is fully open, 0 once it is the thin bar.
                    final topPad = MediaQuery.paddingOf(context).top;
                    final min = kToolbarHeight + topPad;
                    final max = _heroHeight + topPad;
                    final open = ((box.maxHeight - min) / (max - min)).clamp(
                      0.0,
                      1.0,
                    );
                    return Stack(
                      fit: StackFit.expand,
                      clipBehavior: Clip.none,
                      children: [
                        FlexibleSpaceBar(
                          collapseMode: CollapseMode.parallax,
                          background: RepaintBoundary(
                            child: _Hero(
                              coverUrl: coverUrl,
                              // A backdrop is wide and needs more pixels than a tall
                              // poster to fill the hero. Capped at 2000 so a poster
                              // fallback stays small.
                              imageDecodeWidth: heroIsBackdrop
                                  ? math.min(heroDecodeMaxWidth, 2000)
                                  : mobileHeroDecodeWidth(item.sourceId, 800),
                              coverHeaders: coverHeaders,
                              hasCover: hasCover,
                              tint: ThemeController.adaptiveColour
                                  ? _tint
                                  : null,
                              trailer: _trailerFuture,
                              // Pause the trailer once the hero has scrolled past (reuses
                              // the same signal that fades in the app-bar title).
                              collapsed: _showAppBarTitle,
                              onTapFullscreen: _openTrailer,
                              pull: _pull,
                            ),
                          ),
                        ),
                        // Over the CURRENT visible banner, so its bottom edge is
                        // always faded into the page, even while it collapses.
                        Positioned.fill(
                          child: _HeroFade(
                            tint: ThemeController.adaptiveColour ? _tint : null,
                          ),
                        ),
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: AnimatedBuilder(
                            animation: _scrollController,
                            builder: (context, _) => FloatingGlassTopScrim(
                              scrollProgress: _headerScrollProgress,
                              color: ThemeController.adaptiveColour
                                  ? (_tint.value ?? AppColors.bg)
                                  : AppColors.bg,
                            ),
                          ),
                        ),
                        // Title and genres on the banner. They fade away as the
                        // banner closes up into the top bar.
                        Positioned.fill(
                          child: Opacity(
                            opacity: ((open - 0.35) / 0.45).clamp(0.0, 1.0),
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                wide ? wideSideInset(context) : 16,
                                0,
                                16,
                                wide ? 20 : 10,
                              ),
                              child: OverflowBox(
                                alignment: wide
                                    ? Alignment.bottomLeft
                                    : Alignment.bottomCenter,
                                minHeight: 0,
                                maxHeight: 400,
                                child: titleBlock,
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),

              // ── 3. White Play + gray Download buttons (full-width, stacked) ─────
              // (The hero banner autoplays the trailer; tap it for fullscreen.)
              //
              // Each button carries its own 16px side padding (rather than one
              // Padding wrapping the whole Column) so the Z Mode selector below
              // can sit as a plain last child: it already supplies its own 16px
              // side padding (it's normally a top-level sliver child), and a
              // shared wrapper would double that indent.
              SliverToBoxAdapter(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                      child: Row(
                        children: [
                          Expanded(
                            child: _PlayButton(
                              pill: true,
                              loading: state.episodesLoading,
                              label: buttonLabel,
                              icon: isReading
                                  ? Icons.menu_book_rounded
                                  : Icons.play_arrow_rounded,
                              onPressed: eps.isNotEmpty
                                  ? () => _openPlayer(
                                      eps,
                                      resumeIdx,
                                      detail,
                                      category,
                                    )
                                  : null,
                            ),
                          ),
                          // Reading downloads are out of scope for this plan.
                          if (!isReading) ...[
                            const SizedBox(width: 10),
                            _DownloadButton(
                              iconOnly: true,
                              // Gated exactly like Play: with no episodes there is
                              // nothing to download, and leaving it live on a title
                              // no source matched just moves the dead end one tap
                              // later.
                              loading: state.episodesLoading,
                              label: downloadLabel,
                              onPressed: eps.isEmpty
                                  ? null
                                  : () => _openDownloadSheet(
                                      detail: detail,
                                      category: category,
                                      episodesBySeason: episodesBySeason,
                                      initialSeason: currentSeason,
                                    ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    // Z Mode: matched source + "Wrong title?", kept with the
                    // actions it controls instead of under the synopsis.
                    // The first frame may be built from the tapped catalogue card,
                    // which has no synonyms/native title. Don't start a canonical
                    // source search until full metadata arrives: resolve() shares
                    // in-flight work by title id, so an early search would make the
                    // later alias-aware lookup reuse the incomplete one.
                    // Same late-arrival growth as the meta line above.
                    AnimatedSize(
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeOut,
                      alignment: Alignment.topCenter,
                      child:
                          sourceMetadataReady && ZmodeIds.isZ(widget.item.url)
                          ? MatchLine(
                              canonical: ZmodeIds.parseShow(widget.item.url)!,
                              title: detail.title,
                              altTitle: detail.englishTitle,
                              malId: detail.malId,
                              metadataAliases: [
                                if (detail.englishTitle != null)
                                  detail.englishTitle!,
                                if (detail.nativeTitle != null)
                                  detail.nativeTitle!,
                                ...detail.synonyms,
                              ],
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),

              // ── 6. Icon-over-label action row (My List / Trailer / Share / Web) ─
              // "Trailer" is a CloudStream-style result action (recloudstream's
              // result fragment exposes a Trailer button); it opens the fullscreen
              // TrailerScreen and only appears once a trailer id has resolved.
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _IconAction(
                        icon: _inMyList
                            ? Icons.check_rounded
                            : Icons.add_rounded,
                        active: _inMyList,
                        // Reading-aware: a manga on your list is "Reading", not
                        // "Watching". Display only — the stored status is still
                        // WatchStatus.watching, so My List and the trackers are
                        // untouched, and reading:false returns the plain label
                        // unchanged for anime.
                        label: _status == null
                            ? context.l10n.myList
                            : shortLabelFor(_status!, reading: isReading),
                        tooltip: _inMyList
                            ? context.l10n.changeStatus
                            : context.l10n.addToMyList,
                        onTap: () => _openListSheet(detail),
                      ),
                      if (Platform.isAndroid &&
                          (_subscribed ||
                              (!state.episodesLoading && eps.isNotEmpty)))
                        _IconAction(
                          icon: _subscribed
                              ? Icons.notifications_active_rounded
                              : Icons.notifications_none_rounded,
                          active: _subscribed,
                          label: context.l10n.notify,
                          tooltip: _subscribed
                              ? context.l10n.stopAlerts
                              : (isReading
                                    ? context.l10n.notifyOnNewChapters
                                    : context.l10n.notifyOnNewEpisodes),
                          onTap: () => _toggleSubscribe(detail),
                        ),
                      if (_trackingAvailable(detail))
                        _IconAction(
                          icon: _tracked
                              ? Icons.published_with_changes_rounded
                              : Icons.sync_rounded,
                          active: _tracked,
                          label: context.l10n.tracking,
                          tooltip: _tracked
                              ? context.l10n.trackedEditStatusScoreProgress
                              : context.l10n.syncStatusScoreProgress,
                          onTap: () => _openTrackingSheet(detail),
                        ),
                      _IconAction(
                        icon: Icons.ios_share_rounded,
                        label: context.l10n.share,
                        tooltip: context.l10n.share,
                        onTap: () => _share(detail, sourceName),
                      ),
                      _IconAction(
                        icon: Icons.public_rounded,
                        label: context.l10n.web,
                        tooltip: context.l10n.openSourceSite,
                        onTap: _openSourceSite,
                      ),
                      // Novel only — a manga chapter is images, not text, and
                      // there's nothing to put in an EPUB.
                      if (detail.type == ProviderType.novel)
                        _IconAction(
                          icon: Icons.output,
                          label: context.l10n.epub,
                          tooltip: context.l10n.exportAsEpub,
                          onTap: () => showEpubExportSheet(
                            context,
                            sourceId: detail.sourceId.isNotEmpty
                                ? detail.sourceId
                                : item.sourceId,
                            showTitle: detail.title,
                            chapters: eps,
                          ),
                        ),
                    ],
                  ),
                ),
              ),

              // ── 7. Pinned tab bar ───────────────────────────────────────────────
              SliverPersistentHeader(
                pinned: true,
                delegate: _TabBarDelegate(
                  _ChipTabs(
                    controller: _tabController,
                    labels: [
                      context.l10n.overview,
                      isReading
                          ? context.l10n.chapters
                          : (detail.isFilm
                                ? context.l10n.movie
                                : context.l10n.episodes),
                    ],
                    trailingLabel: context.l10n.watchComments,
                    trailingIcon: CupertinoIcons.chat_bubble_2,
                  ),
                  tint: ThemeController.adaptiveColour ? _tint : null,
                ),
              ),
            ]),
            body: _tabletBody(context, detailPages),
          ),
        ),
      ),
    );
  }
}

/// What a detail page shows until it has loaded: the page colour and one
/// circular loader in the middle of the whole screen.
class _DetailLoading extends StatelessWidget {
  const _DetailLoading();

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: AppColors.bg,
    child: const Center(child: _AppSpinner()),
  );
}

/// The bar shown when a detail page only half-loaded.
///
/// Named after the service that actually failed, not the app: "couldn't load"
/// on its own reads as Zangetsu being broken, when the usual causes are
/// AniList rate-limiting or a source being down. It sits over the page rather
/// than replacing it — the row you tapped already had a cover and a title, and
/// throwing those away to show an error helps nobody.
///
/// It tells you and gets out of the way. No retry button: the page has two
/// recoveries already — switching source re-runs the fetch, and reopening it
/// starts clean — and a button that mostly cannot help (a rate limit rejects
/// it before it leaves the device) is worse than no button.
class _LoadFailureBanner extends StatefulWidget {
  const _LoadFailureBanner({
    required this.service,
    required this.isMetadataProvider,
    required this.error,
  });

  /// What failed, in the user's terms — "AniList", "Simkl", "AniKoto".
  final String service;

  /// A metadata catalogue rather than an installed source.
  final bool isMetadataProvider;

  final String? error;

  @override
  State<_LoadFailureBanner> createState() => _LoadFailureBannerState();
}

class _LoadFailureBannerState extends State<_LoadFailureBanner> {
  /// It sits over the scroll view, so it hides the last of the page while it
  /// is up. Long enough to read, short enough not to be in the way.
  static const Duration _visibleFor = Duration(seconds: 4);

  bool _dismissed = false;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    _armAutoHide();
  }

  @override
  void didUpdateWidget(_LoadFailureBanner old) {
    super.didUpdateWidget(old);
    if (old.error != widget.error) _armAutoHide(); // a new failure, shown again
  }

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  void _armAutoHide() {
    _hide?.cancel();
    _dismissed = false;
    _hide = Timer(_visibleFor, () {
      if (mounted) setState(() => _dismissed = true);
    });
  }

  int? get _limitSeconds {
    final e = widget.error;
    return e != null && e.startsWith('rate_limited:')
        ? int.tryParse(e.substring('rate_limited:'.length))
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final secs = _limitSeconds;
    final offline = widget.error == 'offline';
    // Same words Home uses for the same failure — one voice, so the app does
    // not describe an AniList outage two different ways depending on where you
    // happen to be standing.
    final (icon, title, body) = offline
        ? (Icons.wifi_off_rounded, l10n.offlineTitle, l10n.offlineBody)
        : secs != null
        ? (
            Icons.hourglass_bottom_rounded,
            l10n.providerNeedsBreather(widget.service),
            l10n.providerNeedsBreatherBody(secs),
          )
        : (
            Icons.cloud_off_rounded,
            widget.isMetadataProvider
                ? l10n.providerHavingAMoment(widget.service)
                : l10n.sourceNotAnswering(widget.service),
            l10n.showingWhatWeHave,
          );
    return IgnorePointer(
      ignoring: _dismissed,
      child: AnimatedOpacity(
        opacity: _dismissed ? 0 : 1,
        duration: const Duration(milliseconds: 220),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.settingsCard,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: AppColors.hairline),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 16,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
                child: Row(
                  // Centred against the whole text block. Top-aligned, the
                  // icon sat level with the title and looked adrift once the
                  // body wrapped to a second line.
                  children: [
                    Icon(icon, size: 20, color: AppColors.accent),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.body.copyWith(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(body, style: AppText.caption),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.dismiss,
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 32,
                        height: 32,
                      ),
                      icon: const Icon(Icons.close_rounded, size: 18),
                      color: AppColors.textTertiary,
                      onPressed: () {
                        _hide?.cancel();
                        setState(() => _dismissed = true);
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
