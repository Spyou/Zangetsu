// Adapted from PR #232 by Goutam Bohra (frmewtwo).

import 'package:watch_app/core/notify/notify_sync.dart';
import 'package:watch_app/core/notify/cs_notify.dart';
import 'package:watch_app/core/backup/notifications_backup.dart';
import 'package:watch_app/core/notify/episode_alert_log.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:watch_app/core/profiles/profile_sources.dart';
import 'package:watch_app/core/hive/safe_box.dart';
import 'package:watch_app/core/hive/source_icon_store.dart';
import 'package:watch_app/core/hive/source_origin_store.dart';
import 'package:watch_app/core/lnreader/novel_cloudflare.dart';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:flutter/services.dart' show MethodChannel, rootBundle;
import 'package:get_it/get_it.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestClient;
import 'package:zangetsu_source_bridge/zangetsu_source_bridge.dart';

import '../debrid/torbox_instant_service.dart';
import '../debrid/torbox_prefs.dart';
import '../announce/announcement.dart';
import '../backup/backup_cloud.dart';
import '../logging/log_report_service.dart';
import '../mangayomi/mangayomi_manager.dart';
import '../nuvio/nuvio_bootstrap.dart';
import '../nuvio/nuvio_manager.dart';
import '../nuvio/nuvio_runtime.dart';
import '../announce/announcement_service.dart';
import '../cache/app_image_cache.dart';
import '../platform/apple_tv.dart';
import '../platform/app_paths.dart';
import '../playback/category_store.dart';
import '../playback/series_groups.dart';
import '../playback/list_status_store.dart';
import '../playback/my_list.dart';
import '../playback/playback_prefs.dart';
import '../poster_source/custom_poster_prefs.dart';
import '../playback/pinned_sources.dart';
import '../playback/search_history.dart';
import '../playback/search_prefs.dart';
import '../ui/home_rows_prefs.dart';
import '../tracker/tracker_switch_prefs.dart';
import '../ui/streaming_prefs.dart';
import '../ui/nav_prefs.dart';
import '../playback/search_source_prefs.dart';
import '../playback/source_health_store.dart';
import '../../features/player/mpv_player_pool.dart';
import '../schedule/airing_service.dart';
import '../schedule/coming_soon_service.dart';
import '../privacy/incognito_mode.dart';
import '../profiles/viewer_profile.dart';
import '../profiles/profile_lock_store.dart';
import '../profiles/profile_lock_remote.dart';
import '../profiles/synced_profile_lock_store.dart';
import '../profiles/profile_avatar_uploader.dart';
import '../search/title_suggestion_service.dart';
import '../ui/animation_prefs.dart';
import '../ui/glass_prefs.dart';
import '../profiles/profile_local_data.dart';
import '../ui/performance_prefs.dart';
import '../ui/detail_prefs.dart';
import '../playback/parental_guide_service.dart';
import '../playback/skip_service.dart';
import '../playback/resume_store.dart';
import '../anilist/anilist_api.dart';
import '../stats/activity_log.dart';
import '../stats/genre_cache.dart';
import '../reading/read_history.dart';
import '../reading/read_store.dart';
import '../reading/reader_overrides.dart';
import '../reading/reader_prefs.dart';
import '../playback/title_prefs.dart';
import '../playback/watch_history.dart';
import '../provider/cf_clearance_store.dart';
import '../provider/cloudstream_provider.dart';
import '../provider/provider_downloader.dart';
import '../provider/js_engine.dart' show jsPoolSize;
import '../network/source_proxy.dart';
import '../provider/provider_manager.dart';
import '../share/open_link_service.dart';
import '../provider/provider_registry.dart';
import '../provider/provider_repo_registry.dart';
import '../repository/catalogue_repository.dart';
import '../repository/provider_settings_repository.dart';
import '../repository/source_domain_overrides.dart';
import '../stremio/stremio_manager.dart';
import '../stremio/stremio_home_cache.dart';
import '../stremio/stremio_backup.dart';
import '../stremio/stremio_remote.dart';
import '../stremio/stremio_sync.dart';
import '../stremio/stremio_provider.dart';
import '../repository/source_repository.dart';
import '../state/active_source_cubit.dart';
import '../locale/locale_controller.dart';
import '../zmode/genre_catalog.dart';
import '../zmode/metadata_repository.dart';
import '../zmode/source_score_store.dart';
import '../zmode/zmode_module.dart';
import '../zmode/zmode_ids.dart';
import '../zmode/zmode_prefs.dart';
import '../theme/app_font_prefs.dart';
import '../theme/theme_controller.dart';
import '../metadata/episode_metadata_service.dart';
import '../metadata/metadata_enrichment.dart';
import '../metadata/people_service.dart';
import '../app_config.dart';
import '../environment.dart';
import '../metadata/tmdb.dart';
import 'package:watch_app/core/metadata/tmdb_fallback.dart';
import '../metadata/title_logo_service.dart';
import '../mode/content_mode_cubit.dart';
import '../trailer/trailer_service.dart';
import '../anilist/anilist_graphql.dart';
import '../anilist/anilist_network_policy.dart';
import '../anilist/anilist_service.dart';
import '../anilist/anilist_store.dart';
import '../tracker/mal_service.dart';
import '../tracker/mangabaka_service.dart';
import '../tracker/simkl_service.dart';
import '../tracker/tracker_binding_store.dart';
import '../tracker/tracker_hub.dart';
import '../tracker/relay/tracker_relay.dart';
import '../app_mode.dart';
import '../backup/backup_service.dart';
import '../backup/sources_backup.dart';
import '../backup/library_backup.dart';
import '../backup/settings_backup.dart';
import '../download/chapter_download_store.dart';
import '../download/chapter_downloader.dart';
import '../download/download_folder_importer.dart';
import '../download/local_books.dart';
import '../download/local_files_ios.dart';
import '../download/local_videos.dart';
import '../download/download_info_writer.dart';
import '../download/download_manager.dart';
import '../download/download_prefs.dart';
import '../download/download_service.dart';
import '../torrent/torrent_download_service.dart';
import '../torrent/torrent_prefs.dart';
import '../torrent/torrent_service.dart';
import '../notify/subscription_store.dart';
import '../notify/subscription_checker.dart';
import '../discord/discord_rpc.dart';
import '../aniyomi/aniyomi_extension_service.dart';
import '../aniyomi/aniyomi_provider.dart';
import '../lnreader/lnreader_extension_service.dart';
import '../lnreader/lnreader_manager.dart';
import '../lnreader/novel_lang_prefs.dart';
import '../prefs/source_lang_prefs.dart';
import '../lnreader/lnreader_runtime.dart' show LnReaderHttpResponse;
import '../mihon/mihon_extension_service.dart';
import '../mihon/mihon_manager.dart';
import '../mihon/mihon_provider.dart';
import '../mihon/mihon_repo.dart';
import '../../features/auth/auth_cubit.dart';
import '../../features/auth/tv_pairing_service.dart';
import '../../features/home/cubit/home_cache.dart';
import '../../features/home/cubit/home_cubit.dart';
import '../../features/watch_together/watch_room_service.dart';
import '../../features/watch_together/watch_together_controller.dart';
import '../cast/cast_controller.dart';
import '../cast/cast_proxy.dart';
import '../supabase/supabase_service.dart';
import '../../features/comments/comments_api.dart';
import '../../features/comments/comment_notifications.dart';
import '../../features/comments/comments_cubit.dart';
import '../../features/comments/admin_panel.dart';
import '../../features/comments/moderation.dart';

final GetIt sl = GetIt.instance;

/// Local sync ownership follows the visible account even while its session
/// needs reconnecting. An unfinished auth restore may still use the session.
String? localSyncUserId(AuthState state, String? sessionUserId) {
  if (state.status == AuthStatus.unknown) return sessionUserId;
  return state.isLoggedIn ? state.user!.id : null;
}

/// TV-only deferred boot work. Must not run during [initDependencies] on
/// Apple TV (splash wedge). Android TV skips [loadAll] entirely — metadata
/// Home does not need JS providers, and evaluating hanging sources blocked
/// D-pad for seconds.
Future<void> Function()? _deferredAppleTvBoot;

/// Runs work queued by [initDependencies] on TV. Call only after the splash
/// gate ([WatchApp._boot]) has completed.
Future<void> runDeferredAppleTvBootTasks() async {
  final task = _deferredAppleTvBoot;
  _deferredAppleTvBoot = null;
  if (task == null) {
    tvosProvidersReady = true;
    return;
  }
  try {
    await task().timeout(const Duration(seconds: 30));
  } catch (e, st) {
    debugPrint('[boot] tvOS deferred provider load failed: $e\n$st');
  } finally {
    tvosProvidersReady = true;
  }
}

/// True once [runDeferredAppleTvBootTasks] has finished (success or failure).
/// Home must not call into provider JS before this on TV.
bool tvosProvidersReady = false;

/// Browser-like default headers for LNReader plugin requests — a straight
/// mirror of LNReader's own `makeInit` (src/plugins/helpers/fetch.ts). Some
/// novel hosts (e.g. webnovel.com) sit behind Cloudflare bot-fight that 403s
/// a bare request which doesn't look like a browser; it's a fingerprint check,
/// not a challenge to solve, so real LNReader passes these headers and works
/// with no CF solver. Merged UNDER each plugin's own headers so a plugin that
/// sets its own User-Agent (WebNovel ships a desktop-Chrome UA) still wins.
/// Pure headers → identical behaviour on Android and iOS, no WebView.
///
/// Accept-Encoding is intentionally left out: dart:io already sends `gzip` and
/// auto-decompresses it, whereas declaring `deflate` here would hand back a
/// body dart:io won't decode.
const Map<String, String> _lnreaderBrowserHeaders = {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
  'Accept': '*/*',
  'Accept-Language': 'en-US,en;q=0.9',
  'Sec-Fetch-Mode': 'cors',
  'Connection': 'keep-alive',
  'Cache-Control': 'max-age=0',
};

/// Headers alone don't clear webnovel.com's Cloudflare bot-fight — confirmed
/// on-device, still 403 with the full browser header block above. That gate
/// is on the TLS/JA3 fingerprint, and dart:io/Dio's doesn't pass it. Android's
/// native OkHttp (Conscrypt/BoringSSL) has a Chrome-like fingerprint that
/// does — it's how the real LNReader app (RN → OkHttp) gets through — so on
/// Android the LNReader fetch tries this channel (see NovelHttp.kt) before
/// falling back to Dio. iOS/other platforms never touch this and keep using
/// Dio as before.
const MethodChannel _novelHttp = MethodChannel('zangetsu/novel_http');

/// One-time app bootstrap: Hive boxes, Dio, the shared provider runtime,
/// the provider registry (built-in providers seeded from assets + any
/// repo-installed providers), and the bundled extractors.
const _deviceChannel = MethodChannel('com.spyou.watch_app/device');

/// Simkl requires these on every request — the API and the static data files
/// alike. Without them our traffic doesn't appear in their debug log at all,
/// so when something breaks on their side they have nothing to look at. The
/// `simkl-api-key` header is separate and stays at the call sites.
/// See https://api.simkl.org/conventions/headers.
void applySimklConventions(RequestOptions options) {
  final host = options.uri.host;
  if (host != Environment.simklApiHost && host != Environment.simklDataHost) {
    return;
  }
  options.queryParameters = {
    ...options.queryParameters,
    'client_id': Environment.simklClientId,
    'app-name': Environment.simklAppName,
    'app-version': kAppVersion,
  };
  options.headers['User-Agent'] = '$kAppName/$kAppVersion';
}

/// iOS gives access to a picked folder back only when asked, once per run.
/// Returns its new path if the user has moved or renamed it.
Future<String?> _openDownloadFolderIos(DownloadPrefs prefs) async {
  final folder = prefs.locationUri;
  if (folder == null) return null;
  if (!folder.startsWith('/')) {
    // Picked in an older version, which could never save there.
    await prefs.setLocation(null, null);
    return null;
  }
  final now = await openFolderIos(folder);
  if (now == null || now == folder) return null;
  await prefs.setLocation(now, now.split('/').last);
  return now;
}

Future<void> initDependencies({bool Function()? isOffline}) async {
  // Detect device class first so every subsequent registration can gate on it.
  // Wrapped in try/catch: no native handler (tests, iOS, web) → phone behavior.
  // tvOS has no Android `isTv` channel; [isAppleTv] covers Apple TV.
  bool isTv = false;
  try {
    isTv = (await _deviceChannel.invokeMethod<bool>('isTv')) ?? false;
  } catch (_) {
    isTv = false;
  }
  if (!isTv && isAppleTv) isTv = true;
  isTv = resolveIsTvMode(
    deviceIsTv: isTv,
    forceTvPreview: const bool.fromEnvironment('ZANGETSU_TV_PREVIEW'),
    debugBuild: kDebugMode,
  );
  if (isTv) tvosProvidersReady = false;
  sl.registerSingleton<AppMode>(AppMode(isTv: isTv));

  await initHiveForApp();
  if (isAppleTv) await AppImageCache.init();
  // Cache of the signed-in user so the logged-in UI appears INSTANTLY on boot
  // (AuthCubit reads it before the network session check). See AuthCubit.restore.
  await openBoxSafely(AuthCubit.cacheBoxName);
  await ProviderDownloader.init();

  // Supabase is already Supabase.initialize()d in main.dart; this is just the
  // thin client wrapper the stores/services depend on.
  sl.registerSingleton<SupabaseService>(SupabaseService());
  sl.registerLazySingleton<TvPairingService>(
    () => TvPairingService(sl<SupabaseService>()),
  );
  // Resolved lazily so cached signed-in accounts can keep local offline writes.
  String? currentUserId() => sl.isRegistered<AuthCubit>()
      ? localSyncUserId(
          sl<AuthCubit>().state,
          sl<SupabaseService>().currentUserId(),
        )
      : sl<SupabaseService>().currentUserId();

  // Supabase issues auth tokens; cloud data requests use the VPS client.
  final endpoint = Uri.tryParse(Environment.vpsSyncUrl);
  if (endpoint == null ||
      endpoint.scheme != 'https' ||
      endpoint.host.isEmpty ||
      endpoint.userInfo.isNotEmpty ||
      endpoint.hasQuery ||
      endpoint.hasFragment) {
    throw StateError('VPS_SYNC_URL must be a valid HTTPS sync endpoint');
  }
  final vpsClient = PostgrestClient(
    endpoint.toString().replaceFirst(RegExp(r'/$'), ''),
  );
  String? cloudAccessToken() =>
      sl<SupabaseService>().client.auth.currentSession?.accessToken;
  const backendNamespace = 'vps';

  await ViewerProfileStore.init();
  sl.registerSingleton<ViewerProfileStore>(
    ViewerProfileStore(
      remote: ViewerProfileRemote(
        sl<SupabaseService>(),
        vpsClient: vpsClient,
        accessToken: cloudAccessToken,
      ),
      currentUserId: currentUserId,
      onProfileDataDeleted: (owner, id) async {
        await sl<ProfileLockStore>().forgetDeletedProfile(owner, id);
        // A deleted profile must stop counting as a source owner.
        if (sl.isRegistered<ProfileSources>()) {
          await sl<ProfileSources>().forgetProfile(id);
        }
      },
      deleteAvatar: (url) async {
        final token =
            sl<SupabaseService>().client.auth.currentSession?.accessToken;
        if (token == null) return false;
        return ProfileAvatarUploader(sl<Dio>()).delete(url: url, token: token);
      },
    ),
  );
  sl.registerLazySingleton<CommentsApi>(
    () => PostgrestCommentsApi(
      vpsClient,
      cloudAccessToken,
      refreshToken: _refreshCloudToken,
    ),
  );
  sl.registerLazySingleton<CommentNotificationsApi>(
    () => PostgrestCommentNotificationsApi(
      vpsClient,
      cloudAccessToken,
      refreshToken: _refreshCloudToken,
    ),
  );
  sl.registerLazySingleton<ModerationApi>(
    () => PostgrestModerationApi(
      vpsClient,
      cloudAccessToken,
      refreshToken: _refreshCloudToken,
    ),
  );
  sl.registerLazySingleton<AdminApi>(
    () => PostgrestAdminApi(
      vpsClient,
      cloudAccessToken,
      refreshToken: _refreshCloudToken,
    ),
  );
  sl.registerLazySingleton<CommentsAccountCubit>(
    () => CommentsAccountCubit(sl<CommentsApi>()),
  );
  sl.registerSingleton<ProfileLockStore>(
    SyncedProfileLockStore(
      remote: PostgrestProfileLockRemote(vpsClient, cloudAccessToken),
      currentUserId: currentUserId,
      isOffline: isOffline,
      onGrantsChanged: (grants) {
        if (grants.isEmpty) {
          vpsClient.headers.remove('x-profile-grants');
        } else {
          vpsClient.headers['x-profile-grants'] = jsonEncode(grants);
        }
      },
      isolateGuestData: () => sl<ViewerProfileStore>().isolateGuestData(),
      hasLocalData: profileHasLocalData,
    ),
  );
  String currentProfileId() => sl<ViewerProfileStore>().dataProfileId;

  // Which profile has which source on. The files stay shared; this is only
  // the per-profile list (see ProfileSources).
  await ProfileSources.init();
  final profileSources = ProfileSources(activeProfileId: currentProfileId);
  sl.registerSingleton<ProfileSources>(profileSources);
  // Switching profile changes which sources are on, so caches must rebuild.
  sl<ViewerProfileStore>().contextRevision.addListener(
    profileSources.profileChanged,
  );

  await StatsActivityLog.init();
  await StatsGenreCache.init();
  sl.registerSingleton<StatsActivityLog>(
    StatsActivityLog(currentProfileId: currentProfileId),
  );
  await ResumeStore.init();
  sl.registerSingleton<ResumeStore>(
    ResumeStore(
      currentProfileId: currentProfileId,
      onEpisodeFinished: (d) =>
          sl<StatsActivityLog>().record(episode: true, ms: d.inMilliseconds),
    ),
  );
  await ReadStore.init();
  sl.registerSingleton<ReadStore>(
    ReadStore(
      currentProfileId: currentProfileId,
      onChapterFinished: () => sl<StatsActivityLog>().record(episode: false),
    ),
  );
  await WatchHistory.init();
  sl.registerSingleton<WatchHistory>(
    WatchHistory(
      sl<SupabaseService>(),
      currentUserId,
      remote: HistoryRemote(
        sl<SupabaseService>(),
        vpsClient: vpsClient,
        accessToken: cloudAccessToken,
      ),
      currentProfileId: currentProfileId,
      backendNamespace: backendNamespace,
    ),
  );
  await ReadHistory.init();
  sl.registerSingleton<ReadHistory>(
    ReadHistory(
      sl<SupabaseService>(),
      currentUserId,
      remote: ReadingHistoryRemote(
        sl<SupabaseService>(),
        vpsClient: vpsClient,
        accessToken: cloudAccessToken,
      ),
      currentProfileId: currentProfileId,
      backendNamespace: backendNamespace,
    ),
  );
  sl.registerSingleton<WatchRoomService>(
    WatchRoomService(sl<SupabaseService>()),
  );
  sl.registerSingleton<WatchTogetherController>(
    WatchTogetherController(sl<WatchRoomService>()),
  );
  // ListStatusStore is registered BEFORE MyListStore so the latter can wire the
  // status read/hydrate seams straight to it (keeps My List's cloud row + the
  // deliberately-local status store in sync without either importing the other).
  await ListStatusStore.init();
  sl.registerSingleton<ListStatusStore>(
    ListStatusStore(currentProfileId: currentProfileId),
  );
  // User-made categories for My List. Its own box, beside the status store and
  // for the same reason: a cloud pull clears the list box, and a category must
  // not go with it.
  await CategoryStore.init();
  sl.registerSingleton<CategoryStore>(
    CategoryStore(
      remote: CategoryRemote(
        sl<SupabaseService>(),
        vpsClient: vpsClient,
        accessToken: cloudAccessToken,
      ),
      currentUserId: currentUserId,
      currentProfileId: currentProfileId,
      backendNamespace: backendNamespace,
    ),
  );
  // Series groups: manual card-merge for My List. Its own box, beside the
  // category store and for the same reason: a cloud pull clears the list
  // box, and a series group must not go with it.
  await SeriesGroupStore.init();
  sl.registerSingleton<SeriesGroupStore>(
    SeriesGroupStore(
      remote: SeriesGroupRemote(
        sl<SupabaseService>(),
        vpsClient: vpsClient,
        accessToken: cloudAccessToken,
      ),
      currentUserId: currentUserId,
    ),
  );
  await MyListStore.init();
  sl.registerSingleton<MyListStore>(
    MyListStore(
      sl<SupabaseService>(),
      currentUserId,
      remote: MyListRemote(
        sl<SupabaseService>(),
        vpsClient: vpsClient,
        accessToken: cloudAccessToken,
      ),
      currentProfileId: currentProfileId,
      backendNamespace: backendNamespace,
      statusOf: (m) => sl<ListStatusStore>().statusOf(m)?.name,
      onStatusPulled: (key, name) =>
          sl<ListStatusStore>().setStatusRaw(key, name),
    ),
  );
  sl.registerSingleton<BackupCloud>(
    BackupCloud(
      sl<SupabaseService>(),
      remote: BackupRemote(
        sl<SupabaseService>(),
        vpsClient: vpsClient,
        accessToken: cloudAccessToken,
      ),
    ),
  );
  await TitlePrefsStore.init();
  sl.registerSingleton<TitlePrefsStore>(TitlePrefsStore());
  await HomeCache.init();
  await PlaybackPrefs.init();
  await CustomPosterPrefs.init();
  // One-time: Android phones default to the native ExoPlayer player. Absent
  // choices (fresh installs) AND the old Built-in default (empty string —
  // that was the default, not a stance) both move; real external apps stay.
  // v2: the first pass stamped the flag before empty-string boxes were
  // covered, so bump the key to run the wider rule once. TV never reads
  // externalPlayerPackage so no TV gate is needed beyond isTv.
  final playbackBox = Hive.box<dynamic>(PlaybackPrefs.boxName);
  const migrationKey = 'playerEngineMigratedV2';
  final defaultEngine = resolveDefaultPlayerPackage(
    isAndroidPhone: Platform.isAndroid && !isTv,
    storedPackage: playbackBox.get('externalPlayerPackage') as String?,
    alreadyMigrated: playbackBox.containsKey(migrationKey),
  );
  await playbackBox.put(migrationKey, true);
  if (defaultEngine != null) {
    await playbackBox.put('externalPlayerPackage', defaultEngine);
    await playbackBox.put('externalPlayerLabel', 'Android Player');
  }
  sl.registerSingleton<PlaybackPrefs>(PlaybackPrefs());
  sl.registerLazySingleton<MpvPlayerPool>(
    MpvPlayerPool.new,
    dispose: (pool) => pool.clear(),
  );
  await ReaderPrefs.init();
  sl.registerSingleton<ReaderPrefs>(ReaderPrefs());
  await ReaderOverrideStore.init();
  sl.registerSingleton<ReaderOverrideStore>(ReaderOverrideStore());
  // Apply the saved accent colour before the first frame (default = coral).
  await ThemeController.init();
  // Before the first frame: applying it later would paint one font and swap.
  await AppFontPrefs.init();
  await LocaleController.init();
  await ZModePrefs.init();
  await GenreCatalog.init();
  await HomeRowsPrefs.init();
  await TrackerSwitchPrefs.init();
  await StreamingPrefs.init();
  await DownloadPrefs.init();
  sl.registerSingleton<DownloadPrefs>(DownloadPrefs());
  await TorrentPrefs.init();
  sl.registerSingleton<TorrentPrefs>(TorrentPrefs());
  sl.registerSingleton<TorrentService>(TorrentService());
  sl.registerSingleton<TorrentDownloadService>(TorrentDownloadService());
  await SearchHistory.init();
  sl.registerSingleton<SearchHistory>(SearchHistory());
  await AnimationPrefs.init(); // list/grid reveal toggle (phone/iOS only)
  await PerformancePrefs.init(); // one-switch low-end mode (default off)
  await GlassPrefs.init(); // top bar look: liquid glass (default off) + bar mode
  await DetailPrefs.init(); // episode lists open reversed when enabled
  await IncognitoMode.init(); // privacy: pause history/tracking/RPC when on
  await PinnedSources.init(); // favourite sources pinned atop the source picker
  await SearchSourcePrefs.init();
  sl.registerSingleton<SearchSourcePrefs>(SearchSourcePrefs());
  await NovelLangPrefs.init(); // which languages show in the LNReader catalog
  sl.registerSingleton<NovelLangPrefs>(NovelLangPrefs());
  // Same idea for the Mihon/Aniyomi catalogs (ISO-code langs, separate boxes).
  final mangaLangPrefs = MangaLangPrefs();
  await mangaLangPrefs.init();
  sl.registerSingleton<MangaLangPrefs>(mangaLangPrefs);
  final animeLangPrefs = AnimeLangPrefs();
  await animeLangPrefs.init();
  sl.registerSingleton<AnimeLangPrefs>(animeLangPrefs);
  final mangayomiLangPrefs = MangayomiLangPrefs();
  await mangayomiLangPrefs.init();
  sl.registerSingleton<MangayomiLangPrefs>(mangayomiLangPrefs);
  final cloudStreamLangPrefs = CloudStreamLangPrefs();
  await cloudStreamLangPrefs.init();
  sl.registerSingleton<CloudStreamLangPrefs>(cloudStreamLangPrefs);
  await SearchPrefs.init();
  sl.registerSingleton<SearchPrefs>(SearchPrefs());
  await NavPrefs.init();
  sl.registerSingleton<NavPrefs>(NavPrefs());
  // Per-source reliability: orders search healthy-first, recoverably skips dead
  // sources, and backs the "Source health" test screen.
  await SourceHealthStore.init();
  sl.registerSingleton<SourceHealthStore>(SourceHealthStore());
  final sourceScores = await SourceScoreStore.open();
  sl.registerSingleton<SourceScoreStore>(sourceScores);

  // Read by SourceRepository.baseUrlFor / cfSolveTargetFor, so it has to be
  // registered before that repository is used, not just before it is built.
  sl.registerSingleton<SourceDomainOverrides>(
    await SourceDomainOverrides.open(),
  );
  // Persisted Cloudflare clearances: JS sources reuse a solved cf_clearance
  // across restarts instead of re-popping the "Verifying…" solver each session.
  await CfClearanceStore.init();

  final dio = Dio(
    BaseOptions(
      // 8s bounds every provider/extractor fetch (incl. embed hosts that hang,
      // e.g. streamlare's anti-bot endpoint) so source resolution can't stall ~20s.
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
      headers: {'User-Agent': 'Mozilla/5.0 (WATCH_APP) Chrome/120.0'},
    ),
  );
  // TMDB v3 auth: attach our api_key to every TMDB request (the old keyless
  // proxy died with a 1027). Per-IP limits, so one key scales to all users.
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        if (options.uri.host == AniListGraphql.host) {
          options.headers.addAll(AniListGraphql.headers);
        }
        if (options.uri.host == Tmdb.host ||
            options.uri.host == Tmdb.fallbackHost) {
          options.queryParameters = {
            ...options.queryParameters,
            'api_key': Tmdb.apiKey,
          };
        }
        applySimklConventions(options);
        handler.next(options);
      },
    ),
  );
  // One retry on TMDB's other host when a network blocks the usual one.
  dio.interceptors.add(TmdbFallbackInterceptor(dio));
  // AniList gets a longer read than the 8s above and honours 429 — see
  // AniListNetworkPolicy. Registered so the UI can ask how long the wait is.
  final aniListPolicy = AniListNetworkPolicy();
  dio.interceptors.add(aniListPolicy);
  sl.registerSingleton<AniListNetworkPolicy>(aniListPolicy);
  sl.registerSingleton<Dio>(dio);
  // Sends the diagnostic log when someone taps Settings → Share logs. Falls
  // back to the share sheet when no intake URL is configured, so it is safe to
  // register in every build.
  sl.registerSingleton<LogReportService>(LogReportService(sl<Dio>()));
  sl.registerSingleton<AiringService>(AiringService(sl<Dio>()));
  sl.registerSingleton<ComingSoonService>(ComingSoonService(sl<Dio>()));

  // Lightweight title autocomplete for the search field (one fast AniList call
  // per debounced keystroke — NOT the heavy multi-source provider search).
  sl.registerSingleton<TitleSuggestionService>(TitleSuggestionService(dio));

  // Discord Rich Presence (opt-in; off until the user connects + enables it).
  await DiscordRpc.init();
  sl.registerSingleton<DiscordRpc>(DiscordRpc(dio));
  // Restore the saved token + reconnect now (before the UI), so presence resumes
  // promptly after a restart instead of looking disconnected.
  await sl<DiscordRpc>().start();

  // Metadata-API trailer lookups (AniList for anime, TMDB for movie/TV).
  sl.registerSingleton<TrailerService>(TrailerService(dio));

  // Detail-screen Cast + Relations enrichment (AniList for anime, TMDB for
  // movie/TV). Keys off the malId/tmdbId the providers already expose.
  // Pass the AniList token (lazily — AniListService is registered below) so the
  // enrichment's searches authenticate; AniList now 403s anonymous API calls.
  sl.registerSingleton<StatsGenreCache>(
    StatsGenreCache(
      AniListApi(dio, () => sl<AniListService>().store.token),
      dio,
    ),
  );
  sl.registerSingleton<MetadataEnrichment>(
    MetadataEnrichment(dio, () => sl<AniListService>().store.token),
  );

  // Per-episode descriptions for the episode list (AniZip for anime, TMDB
  // season for movie-source TV series). Best-effort; shares the TMDB-keyed dio.
  sl.registerSingleton<EpisodeMetadataService>(EpisodeMetadataService(dio));

  // Person pages (characters + voice actors/staff from AniList, movie/TV people
  // from TMDB), opened from the Detail screen's Cast tab.
  sl.registerSingleton<PeopleService>(PeopleService(dio));

  // TMDB title-logo lookup for the home hero (stylized title art; falls back to
  // text when absent). Cached per title (in-memory + a persisted Hive box, so
  // the logo doesn't re-resolve / pop-in on later launches).
  await TitleLogoService.init();
  sl.registerSingleton<TitleLogoService>(
    TitleLogoService(
      dio,
      addonLogoFor: (item) => sl.isRegistered<StremioProvider>()
          ? sl<StremioProvider>().titleLogoFor(item)
          : Future.value(null),
    ),
  );

  // Accurate OP/ED skip times for anime (AniList → MAL id → AniSkip).
  sl.registerSingleton<SkipService>(SkipService(dio));
  // Content-warnings card shown when playback starts (IMDb parents guide).
  sl.registerSingleton<ParentalGuideService>(ParentalGuideService(dio));

  // AniList account sync (auto-scrobble watched episodes + list import). The
  // box holds the OAuth token; the service listens for the OAuth redirect.
  await AniListStore.init();
  sl.registerSingleton<AniListService>(AniListService(dio));
  // Retry any scrobbles that queued while offline/disconnected last session.
  sl<AniListService>().flushPending();

  // Additional trackers (MyAnimeList, Simkl) + the fan-out hub. Each writes to
  // its own service; the hub pushes every list/progress change to all connected.
  await MalService.init();
  sl.registerSingleton<MalService>(MalService(dio));
  await SimklService.init();
  sl.registerSingleton<SimklService>(SimklService(dio));
  await MangaBakaService.init();
  sl.registerSingleton<MangaBakaService>(MangaBakaService(dio));
  sl.registerSingleton<TrackerHub>(
    TrackerHub([
      sl<AniListService>(),
      sl<MalService>(),
      sl<SimklService>(),
      // Reading-only: MangaBaka has no anime library, so TrackerHub.forMode
      // keeps it out of anime contexts the way it already keeps Simkl out of
      // reading ones.
      sl<MangaBakaService>(),
    ]),
  );
  // Manual match corrections (the sync sheet's "Change match"): show → chosen
  // tracker entry id, persisted so a fixed match sticks.
  await TrackerBindingStore.init();
  sl.registerSingleton<TrackerBindingStore>(TrackerBindingStore());
  // TV relay: packs/unpacks tracker sessions to move a login from phone to TV.
  sl.registerLazySingleton<TrackerRelay>(
    () => TrackerRelay({
      'anilist': sl<AniListService>(),
      'mal': sl<MalService>(),
      'simkl': sl<SimklService>(),
      'mangabaka': sl<MangaBakaService>(),
    }),
  );

  // Share deep links (zangetsu://open?…): opens a shared title's Detail, or
  // reports an uninstalled source. Eager so its AppLinks listener is live from
  // boot; navigation is deferred until the root Navigator exists.
  sl.registerSingleton<OpenLinkService>(OpenLinkService());

  // AuthCubit is global so widgets can gate on login.
  sl.registerSingleton<AuthCubit>(AuthCubit(sl<SupabaseService>()));

  final sourceProxy = SourceProxy();
  await sourceProxy.load();
  sl.registerSingleton<SourceProxy>(sourceProxy);
  final sourceNetwork = dio.clone(
    httpClientAdapter: sourceProxy.createAdapter(),
  );
  // Keep source retries on the same client as the original fetch.
  final fallbackIndex = sourceNetwork.interceptors.indexWhere(
    (interceptor) => interceptor is TmdbFallbackInterceptor,
  );
  sourceNetwork.interceptors[fallbackIndex] = TmdbFallbackInterceptor(
    sourceNetwork,
  );
  final manager = ProviderManager(
    dio: sourceNetwork,
    jsPoolSize: jsPoolSize(isTv: isTv),
  );
  sl.registerSingleton<ProviderManager>(manager);
  final downloader = ProviderDownloader(dio: dio);
  sl.registerSingleton<ProviderDownloader>(downloader);

  // CloudStream sources route through a native MethodChannel (Android-only).
  // The repo box (persisted owner/repo grouping) MUST be opened before the
  // manager touches it. Loading the installed .cs3 plugins (DexClassLoad +
  // instantiate) is deferred to a microtask AFTER boot (see the guarded step
  // near the end of this function) so the splash is instant regardless of how
  // many extensions are installed — and a slow/misbehaving plugin can't stall
  // startup. Sources register a moment after launch; a saved `cs:` active
  // source is restored via reapplySaved + a Home reload.
  await CloudStreamManager.init();
  final csManager = CloudStreamManager(profiles: profileSources);
  sl.registerSingleton<CloudStreamManager>(csManager);

  // Aniyomi extension registry — empty on first launch; populated by the
  // guarded boot step below once the box and the channel are ready.
  final aniyomiManager = AniyomiManager(profiles: profileSources);
  sl.registerSingleton<AniyomiManager>(aniyomiManager);

  // Mihon manga-extension registry — the manga twin of AniyomiManager above,
  // populated by the guarded boot step further down.
  //
  // The singleton itself is registered on EVERY platform: it's an in-memory
  // map that touches no channel, so registering it unconditionally means
  // `sl<MihonManager>()` can never throw and no caller needs an isRegistered
  // dance. The Android gate lives on the boot step instead (see below) — the
  // only place BOOT constructs a MihonProvider. One check there covers
  // everything downstream: nothing loads, so nothing registers, so the source
  // picker lists nothing, and every `mihon:` data call fails to resolve.
  // (MihonExtensionService.installFromRepo also constructs providers and is
  // deliberately NOT gated — like the anime path, its native call throws first
  // off-Android and its own try/catch degrades that to `[]`.)
  final mihonManager = MihonManager(profiles: profileSources);
  sl.registerSingleton<MihonManager>(mihonManager);

  // LNReader novel-extension registry — the novel twin of MihonManager above.
  // Unlike Mihon, LNReader plugins are plain JS (no native APK/DEX), so there's
  // no Platform.isAndroid gate here — same reasoning as the JS provider path.
  // `lnrManager.init()` only opens the `lnreader_plugins` Hive box; it deliberately
  // never builds the ~450KB QuickJS runtime (see LnReaderManager's doc comment)
  // — that only happens lazily the first time a `lnr:` source's data method runs.
  // httpGet/fetch reuse the app's shared `dio` (8s timeout + browser UA already
  // set above) rather than standing up a second HTTP client.
  final lnrService = LnReaderExtensionService(
    httpGet: (url) async {
      final res = await dio.get<String>(
        url,
        options: Options(responseType: ResponseType.plain),
      );
      return res.data ?? '';
    },
  );
  final lnrManager = LnReaderManager(
    profiles: profileSources,
    service: lnrService,
    fetch: (url, init) async {
      // Send LNReader's own browser-like header block UNDER the plugin's
      // headers. Some novel hosts (webnovel.com) sit behind Cloudflare's
      // bot-fight, which 403s a bare request that doesn't look like a browser
      // — it's not a real challenge to solve, just a fingerprint check. The
      // real LNReader app passes these same headers and works with no CF
      // solver at all. Plugin headers win the merge (WebNovel sets its own
      // desktop-Chrome UA).
      final pluginHeaders = init['headers'] is Map
          ? Map<String, dynamic>.from(init['headers'] as Map)
          : const <String, dynamic>{};
      final mergedHeaders = {..._lnreaderBrowserHeaders, ...pluginHeaders};
      final method = (init['method'] as String?)?.toUpperCase() ?? 'GET';

      // Native HTTP first on mobile: headers alone don't get past
      // webnovel.com's Cloudflare check (confirmed on-device — still 403 with
      // the block above), because that gate is on the TLS fingerprint, not the
      // request shape. The native stacks present a browser-like fingerprint
      // that gets through — OkHttp/Conscrypt on Android, URLSession on iOS.
      // Any failure here (missing channel, thrown exception, desktop/web/tests)
      // just falls through to the same Dio request that ran before this existed.
      if (Platform.isAndroid || Platform.isIOS) {
        try {
          final res = await _novelHttp.invokeMapMethod<String, dynamic>(
            'request',
            {
              'url': url,
              'method': method,
              // Android fills in the device UA itself when none is sent and
              // leaves a plugin's own UA alone (WebNovel serves an unparseable
              // layout to a mobile UA). So drop OUR default UA unless the
              // plugin set one.
              'headers': ({
                ...mergedHeaders,
              }..removeWhere(
                  (k, _) =>
                      Platform.isAndroid &&
                      k == 'User-Agent' &&
                      !pluginHeaders.keys.any(
                        (p) => p.toLowerCase() == 'user-agent',
                      ),
                ))
                  .map((k, v) => MapEntry(k, v.toString())),
              'body': init['body'] is String
                  ? init['body'] as String
                  : init['body']?.toString(),
            },
          );
          if (res != null) {
            // Cloudflare wants a human to pass a challenge. Latched rather than
            // thrown: the plugin is JS and swallows its own fetch failures, so
            // an exception never leaves the runtime. HomeCubit reads the latch
            // when a load comes back empty and offers the solver.
            if (res['cloudflare'] == true) {
              NovelCloudflare.needsSolve(res['url'] as String? ?? url);
            }
            return LnReaderHttpResponse(
              status: (res['status'] as num?)?.toInt() ?? 0,
              body: res['body'] as String? ?? '',
              url: res['url'] as String? ?? url,
              headers: res['headers'] is Map
                  ? (res['headers'] as Map).map(
                      (k, v) => MapEntry(k.toString(), v.toString()),
                    )
                  : const {},
            );
          }
        } catch (_) {
          // Fall through to Dio below.
        }
      }

      final res = await dio.request<String>(
        url,
        data: init['body'],
        options: Options(
          method: method,
          headers: mergedHeaders,
          responseType: ResponseType.plain,
          // fetch() never throws on a non-2xx status — it resolves with the
          // response so the plugin can inspect it. Without this Dio would
          // throw on e.g. a 404, which the plugin never gets a chance to see.
          validateStatus: (_) => true,
        ),
      );
      return LnReaderHttpResponse(
        status: res.statusCode ?? 0,
        body: res.data ?? '',
        url: res.realUri.toString(),
        // Dio hands back a list per header (a name may repeat); join them the
        // way HTTP does rather than keeping only the first.
        headers: res.headers.map.map((k, v) => MapEntry(k, v.join(', '))),
      );
    },
  );
  sl.registerSingleton<LnReaderExtensionService>(lnrService);
  sl.registerSingleton<LnReaderManager>(lnrManager);
  await lnrManager.init();
  // Repo-URL box too, so Backup's sync build() can read it any time — the
  // novel twin of the mihon_repos/aniyomi_repos opens below. Unlike those
  // (opened inside a guarded, Android-only microtask), LNReader has no
  // platform gate, so this can just run inline here.
  if (!Hive.isBoxOpen('lnreader_repos')) {
    await openBoxSafely<String>('lnreader_repos');
  }

  // Mangayomi is a separate, on-device runtime. Boot only reads its local
  // repository/install metadata; extension code and both runtimes stay lazy
  // until the user opens or calls an installed source.
  final mangayomiManager = MangayomiManager(
    MangayomiExtensionService(await writableAppSubdir('mangayomi')),
    profiles: profileSources,
  );
  await mangayomiManager.init();
  sl.registerSingleton<MangayomiManager>(mangayomiManager);

  // --- Provider registry data layer ---------------------------------
  await ProviderReposRegistry.init();
  await ProviderRegistry.init();
  await ProviderSettingsRepository.init();
  final repos = ProviderReposRegistry(dio: dio, profiles: profileSources);
  final settings = ProviderSettingsRepository();
  final registry = ProviderRegistry(
    downloader: downloader,
    manager: manager,
    repos: repos,
    profiles: profileSources,
  );
  sl.registerSingleton<ProviderReposRegistry>(repos);
  sl.registerSingleton<ProviderSettingsRepository>(settings);
  sl.registerSingleton<ProviderRegistry>(registry);
  final nuvioNetwork = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 8),
    sendTimeout: const Duration(seconds: 8),
  ))..httpClientAdapter = sourceProxy.createAdapter();
  final nuvioManager = NuvioManager(
    dio: nuvioNetwork,
    profiles: profileSources,
    platform: isAppleTv ? 'tvos' : Platform.operatingSystem,
  );
  sl.registerSingleton<BackupService>(
    BackupService(
      SourcesBackup(
        sl<ProviderReposRegistry>(),
        sl<ProviderRegistry>(),
        sl.isRegistered<CloudStreamManager>() ? sl<CloudStreamManager>() : null,
        aniyomi: AniyomiExtensionService(),
        mihon: MihonExtensionService(),
        lnreader: lnrService,
        mangayomi: mangayomiManager,
        nuvio: nuvioManager,
      ),
      LibraryBackup(),
      SettingsBackup(currentUserId: currentUserId),
      notifications: NotificationsBackup(
        subscriptions: () => sl<SubscriptionStore>(),
        announcements: () => sl<AnnouncementStore>(),
        // CloudStream alerts run in a native background job, which has to learn
        // about restored subscriptions.
        onSubscriptionsChanged: CsNotify.sync,
      ),
      stremio: () => sl<StremioBackup>(),
      nuvio: nuvioManager,
      nuvioSettingsLayout: (script, uid, settings) =>
          sl<NuvioRuntime>().settingsLayout(
            code: script,
            scraperUid: uid,
            settings: settings,
          ),
      authorize: () => (sl<ProfileLockStore>() as SyncedProfileLockStore)
          .requireBackupAccess(),
    ),
  );

  // Load bundled extractor BEFORE the providers so getVideoSources can resolve.
  // Extractors are NOT providers — they stay loaded directly on the manager.
  final extractorJs = await rootBundle.loadString(
    'extractors/example_embed.js',
  );
  await manager.loadExtractor(
    extractorId: 'example_embed',
    jsSource: extractorJs,
  );

  // Real embed-host extractors. Order doesn't matter; each registers its
  // own hosts in __extractors and is reached via extractVideo().
  for (final ex in ['okru', 'mp4upload', 'streamlare', 'doodstream']) {
    final js = await rootBundle.loadString('extractors/$ex.js');
    await manager.loadExtractor(extractorId: ex, jsSource: js);
  }

  // The app ships with NO built-in providers — every source comes from a repo
  // (the Zangetsu repo is installed on first launch via onboarding). Drop any
  // legacy `bundled://` entries left by older installs, then load the
  // repo-installed providers persisted from previous launches.
  await registry.purgeBundled();
  // Push every saved per-provider settings row into the runtime so the
  // first provider call sees the user's choices. Strip the repoUrl prefix
  // off the composite key → sourceId.
  for (final entry in settings.getAll().entries) {
    final sourceId = ProviderRegistry.sourceIdOf(entry.key);
    manager.setSettings(sourceId, entry.value);
  }

  // Guarded Aniyomi boot step — reload any previously installed extensions.
  // This runs on a microtask so it never blocks or slows app startup. Any
  // failure is caught and logged; it must never propagate to the caller.
  Future.microtask(() async {
    try {
      if (!Hive.isBoxOpen(AniyomiExtensionService.installedBoxName)) {
        await openBoxSafely<dynamic>(AniyomiExtensionService.installedBoxName);
      }
      // Repo-URL box too, so Backup's sync build() can read it any time.
      if (!Hive.isBoxOpen('aniyomi_repos')) {
        await openBoxSafely<String>('aniyomi_repos');
      }
      // Icon URLs picked up from repo indexes, read synchronously by the
      // source picker. Shared with Mihon.
      if (!Hive.isBoxOpen(SourceIconStore.boxName)) {
        await openBoxSafely<String>(SourceIconStore.boxName);
      }
      if (!Hive.isBoxOpen(SourceOriginStore.boxName)) {
        await openBoxSafely<String>(SourceOriginStore.boxName);
      }
      final box = Hive.box<dynamic>(AniyomiExtensionService.installedBoxName);
      if (box.isEmpty) {
        return; // nothing installed yet
      }
      final support = await getWritableAppDirectory();
      final aniyomiDir = Directory('${support.path}/aniyomi');
      final service = AniyomiExtensionService();
      await service.loadInstalled(aniyomiDir.path);
      final sources = await service.listSources();
      final providers = sources.map((s) => AniyomiProvider(info: s)).toList();
      aniyomiManager.registerAll(providers);
      // Honor the user's saved active source when it's an Aniyomi source that
      // wasn't loaded yet at boot (ActiveSourceCubit fell back to a JS source).
      // A saved NSFW Aniyomi source is treated as absent when the pref is off
      // so it falls back gracefully rather than staying as the active source.
      if (sl.isRegistered<ActiveSourceCubit>()) {
        final showNsfw = sl.isRegistered<PlaybackPrefs>()
            ? sl<PlaybackPrefs>().showNsfwAniyomi
            : false;
        final changed = sl<ActiveSourceCubit>().reapplySaved((id) {
          final p = aniyomiManager.get(id);
          if (p == null) return false;
          if (p is AniyomiProvider && p.info.nsfw && !showNsfw) return false;
          return true;
        });
        if (changed && sl.isRegistered<HomeCubit>()) {
          sl<HomeCubit>().load(); // reload Home for the restored source
        }
      }
    } catch (e, st) {
      debugPrint('[aniyomi] boot step failed (non-fatal): $e\n$st');
    }
  });

  // Guarded Mihon boot step — the manga twin of the Aniyomi step above.
  // Same shape: its own microtask so it never blocks startup, and a try/catch
  // so any failure is logged and never propagates.
  //
  // Two things this step is load-bearing for beyond reloading extensions:
  //
  //  1. It OPENS the `mihon_installed` box. MihonExtensionService.installFromRepo
  //     only persists `pkg -> apkPath` when that box is open, so without this
  //     an install would "succeed" and then silently vanish on the next launch
  //     — no error anywhere. The box is opened BEFORE the isEmpty early-return
  //     so a first-ever install still has somewhere to write.
  //  2. It is the single Platform.isAndroid gate for the whole Mihon stack.
  //     MihonProvider deliberately carries no in-provider guards (the anime
  //     twin's are dead code — a missing channel already degrades to empty),
  //     so the check lives here, where it covers boot-reload, the source
  //     picker's listing, and every data call in one place: on iOS nothing is
  //     ever loaded, so no MihonProvider is ever constructed.
  Future.microtask(() async {
    if (!Platform.isAndroid) return; // Mihon extensions are Android-only (DEX)
    try {
      if (!Hive.isBoxOpen(MihonExtensionService.installedBoxName)) {
        await openBoxSafely<dynamic>(MihonExtensionService.installedBoxName);
      }
      // Repo-URL box too, so Backup's sync build() can read it any time.
      if (!Hive.isBoxOpen('mihon_repos')) {
        await openBoxSafely<String>('mihon_repos');
      }
      if (!Hive.isBoxOpen(SourceIconStore.boxName)) {
        await openBoxSafely<String>(SourceIconStore.boxName);
      }
      if (!Hive.isBoxOpen(SourceOriginStore.boxName)) {
        await openBoxSafely<String>(SourceOriginStore.boxName);
      }
      final box = Hive.box<dynamic>(MihonExtensionService.installedBoxName);
      if (box.isEmpty) {
        return; // nothing installed yet
      }
      final support = await getWritableAppDirectory();
      final mihonDir = Directory('${support.path}/mihon');
      final service = MihonExtensionService();
      await service.loadInstalled(mihonDir.path);
      final sources = await service.listSources();
      final providers = sources.map((s) => MihonProvider(info: s)).toList();
      mihonManager.registerAll(providers);
      // Nothing else reads a Mihon repo index at launch — Aniyomi gets its
      // icons for free off the update check, Mihon would show letters until
      // the user next opened its Sources screen. So read each index once, and
      // only while we have no icon at all for what's installed.
      if (providers.isNotEmpty &&
          providers.every((p) => SourceIconStore.urlFor(p.pkg) == null)) {
        final repoUrls = Hive.isBoxOpen('mihon_repos')
            ? Hive.box<String>('mihon_repos').values.toList()
            : const <String>[];
        unawaited(() async {
          for (final url in repoUrls) {
            // fetchIndex records the icons on its way past; the entries
            // themselves are of no use here.
            try {
              await MihonRepo.fetchIndex(url);
            } catch (_) {
              /* an icon is never worth a boot failure */
            }
          }
        }());
      }
      // Honor a saved `mihon:` active source (the user quit while in manga
      // mode) that wasn't loaded yet at boot. reapplySaved only swaps when the
      // saved id is now valid and never resets an already-restored source, so
      // this composes cleanly with the Aniyomi and CloudStream steps.
      if (sl.isRegistered<ActiveSourceCubit>()) {
        final showNsfw = sl.isRegistered<PlaybackPrefs>()
            ? sl<PlaybackPrefs>().nsfwSources
            : false;
        final changed = sl<ActiveSourceCubit>().reapplySaved((id) {
          final p = mihonManager.get(id);
          if (p == null) return false;
          if (p.info.nsfw && !showNsfw) return false;
          return true;
        });
        if (changed && sl.isRegistered<HomeCubit>()) {
          sl<HomeCubit>().load(); // reload Home for the restored source
        }
      }
    } catch (e, st) {
      debugPrint('[mihon] boot step failed (non-fatal): $e\n$st');
    }
  });

  // Global cubit so any widget can read/write the active source id and
  // descendants can react via BlocBuilder/BlocListener. Persists the pick to a
  // Hive box and restores it on launch. On phones, installed JS sources
  // can be selected before their runtime has loaded.
  await ActiveSourceCubit.init();
  // Not onboarded yet means a new install. Read here because this is the box
  // the flag lives in.
  if (Hive.box(ActiveSourceCubit.boxName).get('onboarded') != true) {
    await sl<NavPrefs>().startAsNewUser();
  }
  sl.registerSingleton<ActiveSourceCubit>(
    ActiveSourceCubit(
      box: Hive.box(ActiveSourceCubit.boxName),
      // CloudStream, Aniyomi and Mihon can restore the saved pick later via
      // reapplySaved as their extensions register.
      valid: {
        if (!isTv)
          for (final entry in registry.getAllInstalled())
            if (entry.enabled) entry.name,
        ...csManager.all.map((p) => p.sourceId),
        ...lnrManager.installedSources.map((s) => s.id),
        ...mangayomiManager.all.map((p) => p.sourceId),
      },
    ),
  );

  sl<ActiveSourceCubit>().onRestored = () {
    if (sl.isRegistered<HomeCubit>()) sl<HomeCubit>().load();
  };

  // App-wide content mode (anime/manga/novel), persisted, with a separate
  // remembered active source per mode so switching modes never disturbs the
  // anime source pick. Registered right after ActiveSourceCubit since it
  // wraps it.
  sl.registerSingleton<ContentModeCubit>(
    await ContentModeCubit.create(sl<ActiveSourceCubit>()),
  );

  final torboxPrefs = TorboxPrefs(
    await openBoxSafely<dynamic>(TorboxPrefs.boxName),
  );
  await torboxPrefs.load();
  sl.registerLazySingleton<TorboxInstantService>(
    () => TorboxInstantService(torboxPrefs),
  );

  // Configured addon URLs stay in secure storage on this device.
  // Plain-http addons (home server, LAN) are allowed, same as http streams.
  final stremioManager = StremioManager(
    client: StremioClient(
      httpClient: sourceProxy.createHttpClient(),
      allowHttp: true,
    ),
    profiles: sl.isRegistered<ProfileSources>() ? sl<ProfileSources>() : null,
    allowHttp: true,
  );
  await stremioManager.init();
  await stremioManager.ensureDefaultMetadata();
  sl.registerSingleton<StremioManager>(stremioManager);
  final stremioRemote = StremioRemote(
    endpoint: endpoint,
    accessToken: cloudAccessToken,
    currentUserId: currentUserId,
  );
  sl.registerSingleton<StremioRemote>(
    stremioRemote,
    dispose: (remote) => remote.dispose(),
  );
  sl.registerSingleton<StremioBackup>(
    StremioBackup(
      manager: stremioManager,
      remote: stremioRemote,
      currentUserId: currentUserId,
    ),
  );
  final stremioSync = StremioSync(
    manager: stremioManager,
    remote: stremioRemote,
  );
  sl.registerSingleton<StremioSync>(
    stremioSync,
    dispose: (sync) => sync.dispose(),
  );
  stremioSync.start(
    currentUserId(),
    sl<AuthCubit>().stream
        .where((state) => state.status != AuthStatus.unknown)
        .map((state) => state.isLoggedIn ? state.user?.id : null),
  );
  sl.registerSingleton<StremioHomeCache>(StremioHomeCache());
  sl.registerSingleton<StremioProvider>(
    StremioProvider(stremioManager, torbox: () => sl<TorboxInstantService>()),
  );

  sl.registerSingleton<SourceRepository>(
    SourceRepository(
      manager: manager,
      csManager: csManager,
      aniManager: aniyomiManager,
      mihonManager: mihonManager,
      lnrManager: lnrManager,
      mangayomiManager: mangayomiManager,
      activeSource: sl<ActiveSourceCubit>(),
      prefs: sl<PlaybackPrefs>(),
      // The language sets the sources screens already filter their lists by.
      // Without these the repo hands search every language a multi-language
      // extension installs, so choosing English still returned Hebrew.
      mangaLangs: mangaLangPrefs,
      animeLangs: animeLangPrefs,
    ),
  );

  await registerNuvioDependencies(
    sl, manager: nuvioManager, network: nuvioNetwork, catalogue: dio,
  );

  // Z Mode: the catalogue router and its metadata side. Off by default;
  // registering it costs nothing but makes the toggle instant.
  await registerZangetsuMode(sl);

  // TV loads JS providers on demand. Reapply any source already available
  // when its shell opens.
  if (isTv) {
    _deferredAppleTvBoot = () async {
      sl<ActiveSourceCubit>().reapplySaved(
        (id) => manager.installedIds.contains(id),
      );
    };
    tvosProvidersReady = true;
  }

  // Now that SourceRepository can enumerate loaded sources, make sure the
  // restored content mode points at a source that belongs to it (e.g. a
  // novel-mode launch shouldn't show an anime source). No-op for anime mode
  // and for any already-correct pick. Mihon (manga) loads async and is handled
  // by its own reapply step below; lnr (novel) is already loaded here.
  sl<ContentModeCubit>().ensureSourceForMode();

  // "New episode" subscriptions (CloudStream-style): the store + the checker
  // that re-fetches subscribed episodes through the catalogue router (so Z
  // Mode titles resolve too) and notifies on an increase. Triggered on app
  // launch/resume.
  await SubscriptionStore.init();
  sl.registerSingleton<SubscriptionStore>(SubscriptionStore());
  // The alert log writes into the Notifications list. The store is only a
  // wrapper over its Hive box, which is opened a few lines below, before any
  // check can run.
  sl.registerSingleton<EpisodeAlertLog>(EpisodeAlertLog(AnnouncementStore()));
  sl.registerSingleton<SubscriptionChecker>(
    SubscriptionChecker(
      sl<CatalogueRepository>(),
      sl<SubscriptionStore>(),
      sl<EpisodeAlertLog>(),
    ),
  );

  // Developer announcements: read a public JSON feed on launch and surface new
  // messages as a bottom sheet + a Notifications-screen history entry.
  await AnnouncementStore.init();
  sl.registerSingleton<AnnouncementStore>(AnnouncementStore());
  // Subscribed shows and the Notifications list follow the account, so they come
  // back after a reinstall. Needs both stores above.
  sl.registerSingleton<NotifySync>(
    NotifySync(
      remote: CloudNotifyRemote(
        sl<SupabaseService>(),
        vpsClient: vpsClient,
        accessToken: cloudAccessToken,
      ),
      subscriptions: sl<SubscriptionStore>(),
      announcements: sl<AnnouncementStore>(),
      currentUserId: currentUserId,
      // CloudStream's background job (native) has to learn about shows that
      // arrived from the account.
      onSubscriptionsChanged: CsNotify.sync,
      sourceName: (id) {
        final name = sl<CatalogueRepository>().displayName(id);
        return name.isEmpty || name == id ? null : name;
      },
    )..start(),
  );
  sl.registerSingleton<AnnouncementService>(
    AnnouncementService(sl<Dio>(), sl<AnnouncementStore>()),
  );

  // Offline downloads (background_downloader). setup() restores persisted
  // records and starts listening for task progress/status updates.
  await DownloadManager.init();
  await DownloadService.initialize(); // configure the foreground-service host
  String? movedFolder;
  if (Platform.isIOS && !sl<AppMode>().isTv) {
    movedFolder = await _openDownloadFolderIos(sl<DownloadPrefs>());
  }
  // Before the manager: setup() can already finish a download.
  if ((Platform.isAndroid || Platform.isIOS) && !sl<AppMode>().isTv) {
    sl.registerSingleton<DownloadInfoWriter>(
      DownloadInfoWriter.device(sl<DownloadPrefs>()),
    );
  }
  sl.registerSingleton<DownloadManager>(
    DownloadManager(sl<CatalogueRepository>(), sl<DownloadPrefs>())..setup(),
  );

  // Offline manga/novel chapters. Foreground-only, so no service to start —
  // just the index plus the fetch queue. Anything a kill interrupted last run
  // is picked back up here; it's unawaited so a slow disk can't hold up boot.
  await ChapterDownloadStore.init();
  sl.registerSingleton<ChapterDownloadStore>(ChapterDownloadStore());
  sl.registerSingleton<ChapterDownloader>(
    ChapterDownloader(sl<SourceRepository>(), sl<ChapterDownloadStore>()),
  );
  unawaited(sl<ChapterDownloader>().resumeInterrupted());
  if (sl.isRegistered<DownloadInfoWriter>()) {
    sl.registerSingleton<DownloadFolderImporter>(
      DownloadFolderImporter(
        videos: sl<DownloadManager>(),
        chapters: sl<ChapterDownloadStore>(),
        markWritten: (id) => sl<DownloadPrefs>().setInfoWritten(id, true),
      ),
    );
  }
  if (movedFolder != null) {
    // Point the downloads in it at their new place.
    unawaited(
      sl<DownloadFolderImporter>()
          .importFrom(movedFolder)
          .then<void>((_) {}, onError: (_) {}),
    );
  }
  // Phones only: a TV has no Local tab.
  if (!sl<AppMode>().isTv && (Platform.isAndroid || Platform.isIOS)) {
    Iterable<String> downloaded() =>
        sl<DownloadManager>().all.map((r) => r.filePath).nonNulls;
    sl.registerSingleton<LocalVideoLibrary>(
      Platform.isIOS
          ? IosVideoLibrary(downloaded: downloaded, prefs: sl<DownloadPrefs>())
          : LocalVideoLibrary(downloaded: downloaded),
    );
    sl.registerSingleton<LocalBookLibrary>(
      LocalBookLibrary(
        prefs: sl<DownloadPrefs>(),
        pick: Platform.isIOS ? pickFolderIos : null,
        downloaded: () => [
          for (final c in sl<ChapterDownloadStore>().all()) ...[
            ?c.archivePath,
            ...c.pagePaths,
          ],
        ],
      ),
    );
  }
  if (sl.isRegistered<DownloadInfoWriter>()) {
    unawaited(
      sl<DownloadInfoWriter>().backfill(
        sl<DownloadManager>().all,
        sl<ChapterDownloadStore>().all(),
      ),
    );
  }

  // Chromecast session controller. Wraps the native zangetsu/cast channel.
  // init() is guarded: if the native side is absent (non-Android, test) the
  // controller stays in CastState.unavailable and never throws.
  sl.registerSingleton<CastController>(CastController());
  // The TV plays in its own native player, which has no cast button, so it
  // skips starting Google Cast: that start ran on the main thread and cost
  // about half a second of every TV launch.
  if (!sl<AppMode>().isTv) {
    try {
      await sl<CastController>().init();
    } catch (_) {
      // Native side missing or init failed — state already defaults to unavailable.
    }
  }

  // On-device HTTP proxy that lets the Chromecast play header-locked streams
  // (it injects the request headers the Cast receiver can't send). Lazily
  // started only when a cast hand-off actually happens.
  sl.registerLazySingleton<CastProxyServer>(() => CastProxyServer());

  // Home data cubit as a singleton so the splash can warm it (preload the
  // rows for the active source) while the intro animation plays — Home then
  // appears already populated instead of flashing skeletons.
  sl.registerLazySingleton<HomeCubit>(
    () => HomeCubit(sl<CatalogueRepository>()),
  );

  sl<MetadataRepository>().onStreamHomeCached = (kind, rows) {
    if (!sl.isRegistered<HomeCubit>()) return;
    final streamKind = kind == ZKind.movie
        ? StreamKind.movie
        : StreamKind.anime;
    sl<HomeCubit>().rememberStreamKindRows(streamKind, rows);
  };

  // Guarded CloudStream boot step — load the installed .cs3 plugins OFF the
  // splash path (see the note where csManager is registered) so startup is
  // instant and a heavy/misbehaving plugin can't stall it. Scheduled here,
  // after ActiveSourceCubit + HomeCubit exist, so the restore below is safe.
  // Any failure is caught and logged; it must never propagate to the caller.
  Future.microtask(() async {
    try {
      await csManager.loadInstalled();
      // Honor a saved `cs:` active source that wasn't loaded yet at boot
      // (ActiveSourceCubit fell back to a JS source). reapplySaved only swaps
      // when the saved id is now valid — it never resets an already-restored
      // source — so this composes cleanly with the Aniyomi step above.
      if (sl.isRegistered<ActiveSourceCubit>()) {
        final changed = sl<ActiveSourceCubit>().reapplySaved(
          (id) => csManager.get(id) != null,
        );
        if (changed && sl.isRegistered<HomeCubit>()) {
          sl<HomeCubit>().load(); // reload Home for the restored source
        }
      }
    } catch (e, st) {
      debugPrint('[cloudstream] deferred load failed (non-fatal): $e\n$st');
    }
  });
  refreshNuvioAfterBoot(nuvioManager);
}

/// A fresh access token for the signed-in account (null if the session is gone).
Future<String?> _refreshCloudToken() async {
  final res = await sl<SupabaseService>().client.auth.refreshSession();
  return res.session?.accessToken;
}
