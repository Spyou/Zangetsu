import 'core/notify/notify_sync.dart';
import 'core/notify/episode_alert_log.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, Platform;
import 'dart:ui' show PlatformDispatcher;

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, SystemChrome, SystemUiMode;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

import 'core/analytics/analytics.dart';
import 'core/app_config.dart';
import 'core/app_mode.dart';
import 'core/boot_network.dart';
import 'core/di/injector.dart';
import 'core/ui/glass_prefs.dart';
import 'core/ui/performance_prefs.dart';
import 'core/ui/splash_style.dart';
import 'core/hive/safe_box.dart';
import 'core/discord/discord_rpc.dart';
import 'core/download/download_manager.dart';
import 'core/download/download_service.dart';
import 'features/downloads/downloads_screen.dart';
import 'core/environment.dart';
import 'core/supabase/auth_route.dart';
import 'features/auth/auth_connection_screen.dart';
import 'core/stremio/stremio_sync.dart';
import 'core/logging/app_logger.dart';
import 'core/logging/crash_reports.dart';
import 'core/notify/home_in_app_messaging.dart';
import 'core/platform/apple_tv.dart';
import 'core/platform/android_mpv.dart';
import 'core/platform/flicker_fix.dart';
import 'core/platform/trusted_certificates.dart';
import 'core/notify/cs_notify.dart';
import 'core/notify/notification_service.dart';
import 'core/notify/push_service.dart';
import 'core/ui/home_rows_prefs.dart';
import 'core/ui/route_observer.dart';
import 'core/ui/poster_card.dart';
import 'core/notify/subscription_checker.dart';
import 'core/notify/subscription_store.dart';
import 'core/playback/category_store.dart';
import 'core/playback/series_groups.dart';
import 'core/playback/my_list.dart';
import 'core/playback/history_merge.dart';
import 'core/playback/resume_store.dart';
import 'core/playback/watch_history.dart';
import 'core/provider/provider_registry.dart';
import 'core/profiles/viewer_profile.dart';
import 'core/reading/read_history.dart';
import 'core/repository/source_repository.dart';
import 'core/state/active_source_cubit.dart';
import 'core/locale/locale_controller.dart';
import 'core/zmode/match_store.dart';
import 'core/zmode/metadata_provider_prefs.dart';
import 'core/zmode/zmode_prefs.dart';
import 'core/theme/app_colors.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/app_font_prefs.dart';
import 'core/theme/theme_controller.dart';
import 'core/tv/tv_keyboard_bridge.dart';
import 'core/tv/tv_route_pop_guard.dart';
import 'core/tv/tv_viewport.dart';
import 'features/player/in_app_mini_player.dart';
import 'features/player/native_player_freeze.dart';
import 'l10n/app_localizations.dart';
import 'core/network/network_banner.dart';
import 'core/network/network_status.dart';
import 'core/ui/global_messenger.dart';
import 'core/theme/theme_repaint_observer.dart';
import 'features/auth/auth_cubit.dart';
import 'features/home/cubit/home_cubit.dart';
import 'features/onboarding/boot_error_screen.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/profiles/profile_launch_gate.dart';
import 'features/shell/root_shell.dart';
import 'features/watch_together/ui/party_bar.dart';
import 'features/companion/companion_catalogue.dart';
import 'features/companion/remote_session.dart';
import 'features/watch_together/watch_together_controller.dart';
import 'core/widget/continue_widget_service.dart';

final _authConnectionPhase = ValueNotifier(AuthConnectionPhase.idle);
bool _authConnectionVerified = false;
bool _hadStoredAuthSession = false;
String? _expectedAuthUserId;

Future<AuthRouteDecision> _selectLaunchAuthRoute() async {
  // Explicit build overrides are for staging and remain authoritative.
  if (const bool.hasEnvironment('SUPABASE_URL')) {
    return const AuthRouteDecision(AuthRoute.cloud, changed: false);
  }
  while (true) {
    final client = http.Client();
    try {
      return await AuthRouteResolver(
        preferences: await SharedPreferences.getInstance(),
        client: client,
      ).resolve();
    } catch (_) {
      // An unreadable routing cache must never silently select the old authority.
      final retry = Completer<void>();
      runApp(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Connection settings unavailable'),
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Connect to the internet and try again.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                  FilledButton(
                    onPressed: () {
                      if (!retry.isCompleted) retry.complete();
                    },
                    child: const Text('Try again'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await retry.future;
    } finally {
      client.close();
    }
  }
}

Future<bool> _verifyLaunchAuthConnection() async {
  try {
    final client = Supabase.instance.client;
    if (_hadStoredAuthSession || client.auth.currentSession != null) {
      if (client.auth.currentSession == null) return false;
      final result = await client.auth.getUser().timeout(
        const Duration(seconds: 5),
      );
      return result.user != null &&
          (!_hadStoredAuthSession || result.user!.id == _expectedAuthUserId);
    }
    final httpClient = http.Client();
    try {
      final response = await httpClient
          .send(
            http.Request(
                'GET',
                Uri.parse('${AuthRoute.active.url}/auth/v1/health'),
              )
              ..followRedirects = false
              ..headers['apikey'] = AuthRoute.active.anonKey,
          )
          .timeout(const Duration(seconds: 5));
      return response.statusCode == 200;
    } finally {
      httpClient.close();
    }
  } catch (_) {
    return false;
  }
}

/// Image cache budget in MB: about 2% of the phone's RAM, kept between 80 and
/// 200. Android only (reads /proc/meminfo); anywhere else it is the old 80.
int _imageCacheBudgetMb() {
  if (!Platform.isAndroid) return 80;
  try {
    final line = File(
      '/proc/meminfo',
    ).readAsLinesSync().firstWhere((l) => l.startsWith('MemTotal:'));
    final kb = int.parse(RegExp(r'\d+').firstMatch(line)!.group(0)!);
    return (kb / 1024 * 0.02).round().clamp(80, 200);
  } catch (_) {
    return 80;
  }
}

Future<void> main() async {
  // Run inside a guarded zone so uncaught async errors land in the shareable
  // in-app log (binding + runApp must share this zone — hence both inside).
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      unawaited(LiquidGlassWidgets.initialize(enablePerformanceMonitor: false));
      await AppLogger.instance.init();
      // Mirror debugPrint into the log (still prints to the console too).
      final origDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) AppLogger.instance.log(message);
        origDebugPrint(message, wrapWidth: wrapWidth);
      };
      // Flutter framework errors → log + crash report + normal presentation.
      final origOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        AppLogger.instance.logError(details.exception, details.stack);
        CrashReports.record(details.exception, details.stack);
        origOnError?.call(details);
      };
      // Errors from the engine that never reach a Dart zone — a failed
      // platform-channel reply, for one. Without this they are invisible.
      PlatformDispatcher.instance.onError = (error, stack) {
        AppLogger.instance.logError(error, stack);
        CrashReports.record(error, stack, fatal: true);
        return true;
      };
      // Install public roots before Firebase, Supabase, images, or providers
      // create HTTPS clients. A broken asset falls back to platform validation.
      if (Platform.isAndroid) {
        try {
          await installSupplementalTrustRoots();
          AppLogger.instance.log('[tls] Supplemental public CA roots loaded');
        } catch (e, st) {
          AppLogger.instance.logError(e, st);
        }
      }
      final authRouteFuture = _selectLaunchAuthRoute();
      // Cap the in-memory image cache so a heavy source's posters + heroes can't
      // pile up and OOM-crash (default is 100 MB; libmpv adds a big native
      // baseline). On-screen images stay full quality; far-off-screen ones reload
      // from the disk cache.
      // Scaled to the phone: a flat 80 MB let the Detail page's big images push
      // Home's posters out, so they reloaded on the way back. Small-RAM phones
      // keep the 80 MB floor.
      final imageCacheMb = _imageCacheBudgetMb();
      PaintingBinding.instance.imageCache.maximumSizeBytes = imageCacheMb << 20;
      // Cap the count too — the byte ceiling alone lets lots of small images
      // (cast photos, credits) pile up.
      PaintingBinding.instance.imageCache.maximumSize = imageCacheMb >= 120
          ? 600
          : 300;
      // Fire the list-reveal animations promptly as items scroll in — the
      // detector defaults to a 500ms batch interval, which would blank-flash each
      // card before it reveals.
      VisibilityDetectorController.instance.updateInterval = const Duration(
        milliseconds: 80,
      );
      // Firebase Analytics. Guarded so a build without google-services.json (or a
      // device without Play Services) still boots — analytics just stays off.
      try {
        await Firebase.initializeApp().timeout(const Duration(seconds: 8));
        await HomeInAppMessaging.suppressAtStartup();
        Analytics.enabled = true;
        // After initializeApp, and only if it worked — a build with no
        // google-services.json has no Firebase to report to.
        await CrashReports.enable();
      } catch (e, st) {
        AppLogger.instance.logError(e, st);
      }
      // Resolve Apple TV before Supabase / media_kit — Dart reports tvOS as iOS,
      // and the version string often has no "tvos" token, so we ask the native
      // runner. Must run before Supabase: its default auth deep-link observer uses
      // app_links, which has no tvOS plugin (MissingPluginException).
      final appleTv = await resolveAppleTv();
      // Bounded + guarded like Firebase/MediaKit: on a dead/slow network the
      // session-restore inside initialize can HANG (a hang never throws, so a
      // try/catch alone wouldn't save us), and this runs BEFORE runApp — an
      // unbounded hang here traps the app on the splash forever. Time it out so
      // boot always proceeds; cloud features degrade to local-only until the next
      // launch on a live network (SupabaseService.currentUserId tolerates an
      // uninitialized client).
      // Probe once: on a blackholed network (Wi-Fi with no internet) every
      // cloud stage below hangs until its multi-second timeout instead of
      // failing fast, stacking ~40s of serial waiting before the shell shows.
      // When the probe says offline, boot stays local-only; the retry loop,
      // resume sync, and lock-status cache cover the reconnect.
      final bootOffline = await probeBootOffline(
        host: Uri.tryParse(Environment.vpsSyncUrl)?.host ?? '',
      );
      final authDecision = await authRouteFuture;
      AuthRoute.active = authDecision.route;
      if (authDecision.changed) {
        final storedSession = (await SharedPreferences.getInstance()).getString(
          Environment.supabaseSessionStorageKey,
        );
        _hadStoredAuthSession = storedSession?.isNotEmpty ?? false;
        if (_hadStoredAuthSession) {
          try {
            final stored = jsonDecode(storedSession!);
            _expectedAuthUserId = stored['user']['id'] as String?;
          } catch (_) {
            /* A malformed saved session must not produce a success message. */
          }
        }
        _authConnectionPhase.value = AuthConnectionPhase.preparing;
        runApp(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const AuthConnectionScreen(
              phase: AuthConnectionPhase.preparing,
            ),
          ),
        );
      }
      var supabaseOk = false;
      try {
        // initialize() sets the singleton's client synchronously and only
        // then awaits session restore — a timeout still leaves a usable
        // client behind (registrations below dereference it), so even a
        // probed-offline boot runs it with a short fuse instead of skipping.
        await Supabase.initialize(
          url: AuthRoute.active.url,
          anonKey: AuthRoute.active.anonKey,
          // TV auth uses QR pairing, not OAuth redirect deep links.
          // Keep the same saved session across auth hosts and startup retries.
          authOptions: FlutterAuthClientOptions(
            detectSessionInUri: !appleTv,
            localStorage: SharedPreferencesLocalStorage(
              persistSessionKey: Environment.supabaseSessionStorageKey,
            ),
          ),
        ).timeout(Duration(seconds: bootOffline ? 2 : 8));
        supabaseOk = true;
      } catch (e, st) {
        AppLogger.instance.logError(e, st);
      }
      if (authDecision.changed) {
        _authConnectionVerified =
            supabaseOk && await _verifyLaunchAuthConnection();
      }
      // Boot init failed (dead/slow network) → keep retrying in the background so
      // login + cloud sync self-heal when the network returns, no restart needed.
      if (!supabaseOk) unawaited(_retrySupabaseInit());
      // The splash is drawn while initDependencies() is still opening boxes,
      // so the one box it reads (which animation to play) has to be open
      // before that. Tiny local file; bounded and swallowed like everything
      // else out here, because a splash preference is never worth delaying or
      // failing boot over — SplashStyle falls back to the default if this
      // didn't land. initDependencies re-opens it, which Hive serves from
      // cache.
      try {
        await initHiveForApp();
        await openBoxSafely(
          SplashStyle.boxName,
        ).timeout(const Duration(seconds: 2));
      } catch (e, st) {
        AppLogger.instance.logError(e, st);
      }
      // Dependency init happens inside the boot gate so the splash shows
      // immediately instead of a blank screen.
      // The players leave the app drawing behind the navigation bar. Start that
      // way too: switching later resizes the window and stretches a frame or two.
      if (Platform.isAndroid) {
        unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      }
      runApp(WatchApp(bootOffline: bootOffline));
    },
    (error, stack) {
      AppLogger.instance.logError(error, stack);
      CrashReports.record(error, stack, fatal: true);
    },
  );
}

/// True once Supabase.initialize has set up its singleton. Accessing
/// Supabase.instance asserts when init never ran, so probe it via try/catch.
bool _supabaseReady() {
  try {
    Supabase.instance;
    return true;
  } catch (_) {
    return false;
  }
}

/// After a boot-time Supabase init failure (dead/slow network), keep retrying in
/// the background. Once it comes up, re-run the auth restore so a logged-in
/// user's login + cloud sync reappear WITHOUT an app restart (AuthCubit only
/// restores once, at boot). Fire-and-forget and bounded — gives up quietly if
/// the network stays down (next launch will try again).
Future<void> _retrySupabaseInit() async {
  for (var attempt = 0; attempt < 15; attempt++) {
    await Future.delayed(const Duration(seconds: 15));
    if (_supabaseReady()) break; // a prior attempt already set the client
    try {
      await Supabase.initialize(
        url: AuthRoute.active.url,
        anonKey: AuthRoute.active.anonKey,
        // Same pinned persisted-session key as the boot init above.
        authOptions: FlutterAuthClientOptions(
          detectSessionInUri: !isAppleTv,
          localStorage: SharedPreferencesLocalStorage(
            persistSessionKey: Environment.supabaseSessionStorageKey,
          ),
        ),
      ).timeout(const Duration(seconds: 8));
      break; // initialized
    } catch (_) {
      // still down — try again next loop
    }
  }
  // Client is up now → refresh auth so the UI reflects the restored session.
  // A boot that probed offline also skipped the profile cloud merge — run it
  // now that the network is back.
  if (_supabaseReady() && sl.isRegistered<AuthCubit>()) {
    try {
      await sl<AuthCubit>().restore();
    } catch (_) {}
    try {
      if (sl.isRegistered<ViewerProfileStore>()) {
        await sl<ViewerProfileStore>().loadForUser(
          displayName: sl<AuthCubit>().state.displayName,
        );
      }
    } catch (_) {}
  }
}

/// Boots the app: runs [initDependencies] behind a splash, then builds the
/// real app with the global cubits provided ABOVE the [MaterialApp]'s Navigator
/// so pushed routes (login, profile, …) can read them. Providing them below the
/// Navigator would scope them out of any `Navigator.push`ed route.
class WatchApp extends StatefulWidget {
  const WatchApp({super.key, this.bootOffline = false});

  /// True when the pre-runApp probe found no connectivity: boot stays
  /// local-only instead of burning serial network timeouts on the splash.
  final bool bootOffline;

  @override
  State<WatchApp> createState() => _WatchAppState();
}

class _WatchAppState extends State<WatchApp> with WidgetsBindingObserver {
  /// Startup, with a watchdog. NOT `late final` — Try again reassigns it.
  late Future<void> _boot = _startBoot();
  bool _bootReady = false;

  /// True once [initDependencies] finishes — cubits exist for the shell route.
  bool _depsReady = false;

  /// True once [Navigator.pushReplacement] has swapped splash → shell (non-tvOS).
  bool _shellRoutePushed = false;

  /// Drives the already-mounted tvOS initial route directly. Rebuilding
  /// MaterialApp does not update that route on physical Apple TV.
  /// Rebuilds live routes when the theme's mutable colours change.
  final ThemeRepaintObserver _themeRepaint = ThemeRepaintObserver();

  final ValueNotifier<bool> _tvShellGate = ValueNotifier<bool>(false);
  bool _bootFailed = false;
  Object? _bootError;
  StackTrace? _bootStack;

  Future<void> _startBoot() => _run().timeout(const Duration(seconds: 45));

  void _watchBoot(Future<void> boot) {
    boot
        .then((_) {
          if (!mounted) return;
          setState(() => _bootReady = true);
          if (_authConnectionPhase.value == AuthConnectionPhase.preparing) {
            _authConnectionPhase.value = _authConnectionVerified
                ? AuthConnectionPhase.ready
                : AuthConnectionPhase.failed;
          }
          if (isAppleTv) {
            // Never mount RootShell during pushReplacement on tvOS — building the
            // full shell synchronously wedged the isolate for seconds while the
            // splash frame stayed composited. Load provider JS first, then reveal
            // the already-mounted [_TvBootGate].
            WidgetsBinding.instance.addPostFrameCallback((_) {
              unawaited(_finishTvProviderBoot());
            });
          } else {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _pushShellRouteIfNeeded();
              if (sl.isRegistered<AppMode>() && sl<AppMode>().isTv) {
                unawaited(_finishTvProviderBoot());
              }
            });
          }
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_syncBootCloud());
          });
          if (!_handledLaunchTaps) {
            _handledLaunchTaps = true;
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => NotificationService.instance.handleLaunch(),
            );
          }
        })
        .catchError((Object e, StackTrace st) {
          if (!mounted) return;
          if (_authConnectionPhase.value == AuthConnectionPhase.preparing) {
            _authConnectionPhase.value = AuthConnectionPhase.failed;
          }
          setState(() {
            _bootFailed = true;
            _bootError = e;
            _bootStack = st;
          });
        });
  }

  /// tvOS-only second boot phase: provider eval, then reveal the shell.
  Future<void> _finishTvProviderBoot() async {
    await runDeferredAppleTvBootTasks();
    if (!mounted || !_bootReady || _bootFailed || !_depsReady) {
      debugPrint(
        '[boot] TV provider boot skipped · mounted=$mounted '
        'boot=$_bootReady deps=$_depsReady failed=$_bootFailed',
      );
      return;
    }
    if (isAppleTv) {
      _tvShellGate.value = true;
      setState(() {});
    }
  }

  /// Re-runs startup after a failure. GetIt must be cleared first — every
  /// registerSingleton in initDependencies throws if the type is already
  /// registered, so a bare retry over a partly-built container would fail for
  /// a second, misleading reason.
  Future<void> _retryBoot() async {
    try {
      await sl.reset();
    } catch (_) {
      /* nothing registered yet — fine */
    }
    if (!mounted) return;
    if (!isAppleTv) {
      rootNavigatorKey.currentState?.pushReplacement(
        MaterialPageRoute<void>(builder: (_) => const SplashScreen()),
      );
    }
    setState(() {
      _bootReady = false;
      _depsReady = false;
      _shellRoutePushed = false;
      _bootFailed = false;
      _bootError = null;
      _bootStack = null;
      _handledLaunchTaps = false;
      _boot = _startBoot();
    });
    _tvShellGate.value = false;
    _watchBoot(_boot);
  }

  bool? _onboardedOverride; // set true once onboarding finishes this session
  bool _handledLaunchTaps = false; // route a notification-tap launch once
  DateTime? _lastSubscriptionCheck;

  /// Maximum age of the local cloud snapshot before a launch/resume pull.
  /// This balances cross-device freshness against repeated database reads.
  static const Duration _syncFreshness = Duration(minutes: 10);
  Timer? _resumeWork;
  static const Duration _subscriptionCheckCooldown = Duration(minutes: 15);

  Future<void> _collectNativeAlerts() async {
    if (!sl.isRegistered<EpisodeAlertLog>() ||
        !sl.isRegistered<SubscriptionStore>()) {
      return;
    }
    try {
      await sl<EpisodeAlertLog>().recordPendingFromNative(
        sl<SubscriptionStore>(),
      );
    } catch (e) {
      AppLogger.instance.log('[notify] collecting alerts failed · $e');
    }
  }

  Future<void> _checkSubscriptions({bool syncCloudStream = false}) async {
    if (!Platform.isAndroid ||
        !sl.isRegistered<SubscriptionChecker>() ||
        !sl.isRegistered<SubscriptionStore>()) {
      return;
    }
    // Collect what the background CloudStream worker found while the app was
    // closed. Before the cooldown: resuming should always show them.
    await _collectNativeAlerts();
    final now = DateTime.now();
    if (_lastSubscriptionCheck != null &&
        now.difference(_lastSubscriptionCheck!) < _subscriptionCheckCooldown) {
      return;
    }
    _lastSubscriptionCheck = now;
    try {
      if (syncCloudStream) {
        await CsNotify.sync(sl<SubscriptionStore>().all());
      }
      await sl<SubscriptionChecker>().checkAll();
      await CsNotify.checkNow();
      // That run finishes in the background a few seconds later.
      unawaited(
        Future<void>.delayed(const Duration(seconds: 25), _collectNativeAlerts),
      );
    } catch (e) {
      AppLogger.instance.log('[notify] foreground check failed · $e');
    }
  }

  void _onThemeChanged() {
    if (mounted) {
      setState(() {}); // accent changed → rebuild so the app recolours
    }
  }

  void _onLocaleChanged() {
    if (mounted)
      setState(() {}); // language changed → rebuild MaterialApp.locale
  }

  /// The streaming kind changed: swap Home rows without blanking the screen.
  /// Cached rows for the target kind appear immediately; a fresh fetch runs in
  /// the background.
  void _onStreamKindChanged() {
    // TV shell + HomeCubit listen to [ZModePrefs.revision] / bloc state — a
    // full [MaterialApp] rebuild here (phone path) stalls the isolate on TV.
    final tv = sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
    if (!tv && mounted) setState(() {});
    if (!sl.isRegistered<HomeCubit>()) return;
    final cubit = sl<HomeCubit>();
    final cached = cubit.sectionsFor(ZModePrefs.streamKind);
    // TV keeps both catalogues mounted — skip cubit work when rows are cached.
    if (tv && cached != null) return;
    sl<HomeCubit>().loadForStreamKindChange();
  }

  bool? _wasOnline;

  /// When the connection really returns, retry Home if it was stuck on the
  /// offline screen. The banner for the flip itself is [NetworkBanner].
  void _onNetworkChanged() {
    final now = NetworkStatus.online.value;
    final was = _wasOnline;
    _wasOnline = now;
    if (was == null || now == null || was == now) return;
    if (now && sl.isRegistered<HomeCubit>() && sl<HomeCubit>().state.offline) {
      unawaited(sl<HomeCubit>().load());
    }
  }

  /// Metadata provider changed: rows differ between AniList/MAL/TMDB/Simkl, so
  /// drop any cached streaming-kind rows and hard-reset Home.
  void _onMetadataProviderChanged() {
    if (sl.isRegistered<HomeCubit>()) {
      sl<HomeCubit>().clearStreamKindCache();
      sl<HomeCubit>().load(reset: true);
    }
    if (mounted) setState(() {});
  }

  /// A home-rows arrangement was saved or reset: re-merge the layout Home
  /// already fetched (no refetch, no scroll reset — provider data is
  /// unchanged, only its arrangement is).
  void _onHomeRowsChanged() {
    if (sl.isRegistered<HomeCubit>()) sl<HomeCubit>().relayout();
    if (mounted) setState(() {});
  }

  StreamSubscription<Map<String, dynamic>?>? _downloadNavigation;

  Future<void> _openDownloadsFromNotification() async {
    if (!mounted || !Platform.isAndroid) return;
    final nav = rootNavigatorKey.currentState;
    if (nav == null) return;
    try {
      if (await DownloadService.consumeOpenDownloads() &&
          mounted &&
          nav.mounted) {
        await nav.push(
          MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()),
        );
      }
    } on MissingPluginException {
      // The native notification bridge is optional on unsupported hosts.
    }
  }

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      _downloadNavigation = DownloadService.instance
          .on('openDownloads')
          .listen((_) => unawaited(_openDownloadsFromNotification()));
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_openDownloadsFromNotification()),
      );
    }
    WidgetsBinding.instance.addObserver(this);
    ThemeController.revision.addListener(_onThemeChanged);
    // The UI font is baked into every AppText getter and into ThemeData, so a
    // change has to rebuild MaterialApp — same as an accent change.
    AppFontPrefs.revision.addListener(_onThemeChanged);
    PerformancePrefs.revision.addListener(_onThemeChanged);
    GlassPrefs.revision.addListener(_onThemeChanged);
    LocaleController.revision.addListener(_onLocaleChanged);
    ZModePrefs.revision.addListener(_onStreamKindChanged);
    MetadataProviderPrefs.revision.addListener(_onMetadataProviderChanged);
    HomeRowsPrefs.revision.addListener(_onHomeRowsChanged);
    NetworkStatus.online.addListener(_onNetworkChanged);
    unawaited(NetworkStatus.refresh());
    _watchBoot(_boot);
  }

  @override
  void dispose() {
    unawaited(_downloadNavigation?.cancel());
    ThemeController.revision.removeListener(_onThemeChanged);
    AppFontPrefs.revision.removeListener(_onThemeChanged);
    PerformancePrefs.revision.removeListener(_onThemeChanged);
    GlassPrefs.revision.removeListener(_onThemeChanged);
    LocaleController.revision.removeListener(_onLocaleChanged);
    ZModePrefs.revision.removeListener(_onStreamKindChanged);
    MetadataProviderPrefs.revision.removeListener(_onMetadataProviderChanged);
    HomeRowsPrefs.revision.removeListener(_onHomeRowsChanged);
    _resumeWork?.cancel();
    NetworkStatus.online.removeListener(_onNetworkChanged);
    WidgetsBinding.instance.removeObserver(this);
    _tvShellGate.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final discord = sl.isRegistered<DiscordRpc>() ? sl<DiscordRpc>() : null;
    if (state == AppLifecycleState.resumed) {
      discord?.onForeground();
      unawaited(_openDownloadsFromNotification());
      // A blink of no network makes the startup session check fail, which
      // raises the "Reconnect to sync" banner — and nothing re-tested it,
      // because restore() only runs at launch. No-op unless that banner is up.
      if (sl.isRegistered<AuthCubit>()) {
        unawaited(sl<AuthCubit>().revalidateIfFlagged());
      }
      // Let the first frames after resume draw before the cloud pulls, Hive
      // writes and subscription checks start — they share the UI isolate, and
      // after idle they all fire at once. Re-armed on each resume so a quick
      // app-switch never stacks them.
      _resumeWork?.cancel();
      _resumeWork = Timer(const Duration(milliseconds: 1500), () {
        _syncOnResume();
        unawaited(_checkSubscriptions());
        unawaited(NetworkStatus.refresh());
        if (!isAppleTv && sl.isRegistered<DownloadManager>()) {
          unawaited(sl<DownloadManager>().reconcileBackgroundResults());
        }
      });
      // The wallpaper may have changed while we were away. No-op unless
      // Material You is on, and only rebuilds if the colours actually moved.
      ThemeController.refresh();
    } else if (state == AppLifecycleState.paused) {
      // Opening the in-app player (native surface / immersive) fires paused
      // even though the user is still watching. Do not drop Rich Presence.
      discord?.onPaused();
    } else if (state == AppLifecycleState.detached) {
      discord?.onDetached();
    }
  }

  /// Cross-device freshness: when the app returns to the foreground, re-pull the
  /// library if it's older than [_syncFreshness] (debounced inside
  /// [MyListStore.pullFromCloudIfStale], so rapid app-switching doesn't hammer
  /// the DB). Also retries locally queued cloud writes.
  void _syncOnResume() => _syncLibrary(maxAge: _syncFreshness);

  void _syncLibrary({required Duration maxAge}) {
    if (sl.isRegistered<StremioSync>()) {
      unawaited(sl<StremioSync>().refresh(maxAge: maxAge));
    }
    if (!sl.isRegistered<AuthCubit>() || !sl<AuthCubit>().state.isLoggedIn) {
      return;
    }
    unawaited(() async {
      await Future.wait([
        sl<MyListStore>().pullFromCloudIfStale(maxAge: maxAge),
        sl<WatchHistory>().pullFromCloudIfStale(maxAge: maxAge),
        sl<ReadHistory>().pullFromCloudIfStale(maxAge: maxAge),
        // My List categories ride the same trigger — two small SELECTs, and
        // they have to arrive with the list they label.
        sl<CategoryStore>().pullFromCloudIfStale(maxAge: maxAge),
        sl<SeriesGroupStore>().pullFromCloudIfStale(maxAge: maxAge),
      ]);
      await Future.wait([
        sl<MyListStore>().retryPending(),
        sl<WatchHistory>().retryPending(),
        sl<ReadHistory>().retryPending(),
      ]);
      // Subscribed shows and notifications; their own, longer freshness.
      if (sl.isRegistered<NotifySync>()) {
        await sl<NotifySync>().reconcileIfStale();
      }
    }());
  }

  /// Init deps, then (for returning users) kick off the Home fetch so its rows
  /// stream in WHILE the splash plays — Home appears already populated. Holds
  /// the splash for a minimum so the intro animation reads even on fast boots.
  Future<void> _run() async {
    final start = DateTime.now();
    // Boot-gate offline hint expires after a couple of minutes: the launch
    // lock check happens seconds after boot, while later checks (profile
    // switches) are user-initiated and should see remote lock changes.
    final offlineUntil = start.add(const Duration(minutes: 2));
    await initDependencies(
      isOffline: () =>
          widget.bootOffline && DateTime.now().isBefore(offlineUntil),
    );
    // Phone remote wiring. The TV side answers phone requests and brings back
    // its saved Wi-Fi/Bluetooth receiver; the phone side starts its session
    // poller so the remote reconnects to the last TV on its own.
    CompanionCatalogue.bind();
    if (Platform.isAndroid || Platform.isIOS) {
      if (sl<AppMode>().isTv) {
        unawaited(
          CompanionCatalogue.channel.invokeMethod<void>('restoreReceiver'),
        );
        // Serves the phone keyboard for TV text boxes (TV builds only).
        TvKeyboardBridge.instance.start();
        // Flutter hides focus marks until a physical key arrives, and keys sent
        // by a phone remote don't count. On TV they must always show.
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
      } else {
        unawaited(RemoteSession.instance.start());
      }
    }
    if (mounted) {
      setState(() => _depsReady = true);
      if (_bootReady) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _pushShellRouteIfNeeded();
        });
      }
    }
    // Show the real build version in Settings/About instead of a stale literal.
    try {
      final info = await PackageInfo.fromPlatform();
      kAppVersion = info.version;
      kAppBuild = info.buildNumber;
      AppLogger.instance.log(
        '===== session started · v${info.version} (build ${info.buildNumber}) =====',
      );
      if (Platform.isAndroid && sl<AppMode>().isTv) {
        final fix = await FlickerFix.read();
        AppLogger.instance.log(
          '[render] flicker fix enabled=${fix.enabled} active=${fix.active}',
        );
      }
    } catch (_) {}
    // Restore cached identity and profiles before mounting the profile/PIN gate.
    // Remote profile and library requests run after the splash is dismissed.
    try {
      await sl<AuthCubit>().restore().timeout(const Duration(seconds: 5));
    } catch (_) {}
    await sl<ViewerProfileStore>().loadForUser(
      displayName: sl<AuthCubit>().state.displayName,
      attemptRemote: false,
    );
    // Rows saved under a source before the browse screen started resolving
    // titles to the catalogue: move them onto the show they belong to.
    // Online startup does this after cloud sync so imported rows are covered.
    if ((widget.bootOffline || !sl<AuthCubit>().state.isLoggedIn) &&
        sl.isRegistered<MatchStore>()) {
      unawaited(
        HistoryCanonicalMerge.runOnce(
          history: sl<WatchHistory>(),
          resume: sl<ResumeStore>(),
          matches: sl<MatchStore>(),
        ),
      );
    }
    if (isOnboarded()) {
      // tvOS: Home fetch waits until provider JS is loaded (deferred boot task).
      if (!isAppleTv) sl<HomeCubit>().load();
      // CloudStream-style "new episode" check: once the app is up, re-fetch
      // each subscribed show's episodes (JS or CS) and notify on any increase.
      // Fire-and-forget + delayed so it doesn't compete with the splash/home.
      Future.delayed(const Duration(seconds: 6), () async {
        try {
          await NotificationService.instance.init();
          // Mirror CS subs to native + (re)schedule the background worker, then
          // run the launch/resume sweep: JS sources here, CS via native worker.
          await _checkSubscriptions(syncCloudStream: true);
        } catch (_) {}
      });
    }
    // FCM broadcasts: subscribe every device to the `all` topic so we can push
    // a custom notification to all users from the Firebase Console. Independent
    // of onboarding + fire-and-forget so it never delays launch.
    unawaited(PushService.instance.init());
    unawaited(ContinueWidgetService.instance.init());
    final elapsed = DateTime.now().difference(start);
    // The intro animation is 1600ms, so anything past that is just dead
    // waiting. Give it a hair over (1700) so the logo lands, then go — used
    // to be 2000ms, which sat there doing nothing for ~400ms.
    const minSplash = Duration(milliseconds: 1700);
    if (elapsed < minSplash) await Future.delayed(minSplash - elapsed);
  }

  /// Refresh cloud data after local startup has released the splash.
  Future<void> _syncBootCloud() async {
    if (widget.bootOffline || !mounted) return;
    final auth = sl<AuthCubit>();
    final userId = auth.state.user?.id;
    if (!auth.state.isLoggedIn || userId == null) return;
    bool isCurrentUser() => mounted && auth.state.user?.id == userId;
    try {
      await sl<ViewerProfileStore>()
          .loadForUser(displayName: auth.state.displayName)
          .timeout(const Duration(seconds: 15));
      if (!isCurrentUser()) return;
      final profileId = sl<ViewerProfileStore>().activeId;
      // Before anything is pulled: if this phone last belonged to a different
      // account, its lists are wiped first so they can't be uploaded into this
      // one (see NotifySync.adoptUser).
      if (sl.isRegistered<NotifySync>()) {
        await sl<NotifySync>().adoptUser(userId);
        unawaited(sl<NotifySync>().reconcileIfStale());
      }
      await Future.wait([
        sl<MyListStore>().seedCloudIfNeeded(),
        sl<WatchHistory>().seedCloudIfNeeded(),
        sl<ReadHistory>().seedCloudIfNeeded(),
      ]).timeout(const Duration(seconds: 8));
      if (!isCurrentUser() || sl<ViewerProfileStore>().activeId != profileId) {
        return;
      }
      await Future.wait([
        sl<MyListStore>().pullFromCloudIfStale(maxAge: _syncFreshness),
        sl<WatchHistory>().pullFromCloudIfStale(maxAge: _syncFreshness),
        sl<ReadHistory>().pullFromCloudIfStale(maxAge: _syncFreshness),
        sl<CategoryStore>().pullFromCloudIfStale(maxAge: _syncFreshness),
        sl<SeriesGroupStore>().pullFromCloudIfStale(maxAge: _syncFreshness),
      ]).timeout(const Duration(seconds: 6));
      if (!isCurrentUser() || sl<ViewerProfileStore>().activeId != profileId) {
        return;
      }
      await Future.wait([
        sl<MyListStore>().retryPending(),
        sl<WatchHistory>().retryPending(),
        sl<ReadHistory>().retryPending(),
      ]);
    } catch (error, stack) {
      AppLogger.instance.logError(error, stack);
    } finally {
      if (isCurrentUser() && sl.isRegistered<MatchStore>()) {
        unawaited(
          HistoryCanonicalMerge.runOnce(
            history: sl<WatchHistory>(),
            resume: sl<ResumeStore>(),
            matches: sl<MatchStore>(),
          ),
        );
      }
    }
  }

  /// Cloud-sync the library on in-session auth changes: pull on login, wipe the
  /// local cache on logout. Boot-time restore uses [_run] and [_syncBootCloud].
  Future<void> _onAuthChange(BuildContext context, AuthState state) async {
    if (state.status == AuthStatus.authenticated) {
      await sl<ViewerProfileStore>().loadForUser(
        displayName: state.displayName,
      );
      Future<void> sync() async {
        await sl<MyListStore>().seedCloudIfNeeded();
        await sl<WatchHistory>().seedCloudIfNeeded();
        await sl<ReadHistory>().seedCloudIfNeeded();
        await sl<MyListStore>().pullFromCloud();
        await sl<WatchHistory>().pullFromCloud();
        await sl<ReadHistory>().pullFromCloud();
        await sl<CategoryStore>().pullFromCloud();
        await sl<SeriesGroupStore>().pullFromCloud();
        unawaited(
          Future.wait([
            sl<MyListStore>().retryPending(),
            sl<WatchHistory>().retryPending(),
            sl<ReadHistory>().retryPending(),
          ]),
        );
        if (!sl.isRegistered<AppMode>() ||
            !sl<AppMode>().isTv ||
            tvosProvidersReady) {
          sl<HomeCubit>().load();
        }
      }

      // Subscribed shows and notifications follow the account: adopt it (which
      // wipes another account's leftovers first), then merge both ways.
      final uid = state.user?.id;
      if (uid != null && sl.isRegistered<NotifySync>()) {
        await sl<NotifySync>().adoptUser(uid);
        unawaited(sl<NotifySync>().reconcile());
      }
      if (isAppleTv) {
        unawaited(
          sync().timeout(const Duration(seconds: 20)).catchError((_) {}),
        );
      } else {
        await sync();
      }
    } else if (state.status == AuthStatus.unauthenticated) {
      if (sl.isRegistered<NotifySync>()) await sl<NotifySync>().forgetUser();
      await sl<ViewerProfileStore>().loadForUser();
      await sl<MyListStore>().clearLocal();
      await sl<WatchHistory>().clearLocal();
      await sl<ReadHistory>().clearLocal();
      await sl<SeriesGroupStore>().forgetUser();
    }
  }

  Widget _buildShellHome() {
    final onboarded = _onboardedOverride ?? isOnboarded();
    return onboarded
        ? ProfileLaunchGate(child: RootShell())
        : OnboardingScreen(
            onDone: () {
              setState(() => _onboardedOverride = true);
              if (isAppleTv) {
                // The Navigator retains its initial _TvBootGate route. Its
                // boolean is already true, so parent setState alone cannot
                // replace the Onboarding child; notify the mounted gate again.
                _tvShellGate
                  ..value = false
                  ..value = true;
              } else {
                rootNavigatorKey.currentState?.pushReplacement(
                  MaterialPageRoute<void>(
                    builder: (_) => ProfileLaunchGate(child: RootShell()),
                  ),
                );
              }
            },
          );
  }

  /// Swaps the splash route for the real shell (phone / Android TV only).
  void _pushShellRouteIfNeeded() {
    if (isAppleTv) return;
    if (_shellRoutePushed || !_bootReady || _bootFailed || !_depsReady) return;
    final nav = rootNavigatorKey.currentState;
    if (nav == null) return;
    nav.pushReplacement(
      PageRouteBuilder<void>(
        pageBuilder: (_, _, _) => _buildShellHome(),
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      ),
    );
    _shellRoutePushed = true;
    if (sl.isRegistered<AppMode>() && !sl<AppMode>().isTv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !sl.isRegistered<ProviderRegistry>()) return;
        final registry = sl<ProviderRegistry>();
        final selected = sl<ActiveSourceCubit>().state;
        final repo = sl<SourceRepository>();
        final readyAtStart = repo.hasSource(selected);
        unawaited(() async {
          try {
            await registry.loadAll(
              preferredSourceId: selected,
              perEntryTimeout: const Duration(seconds: 6),
            );
          } catch (error, stack) {
            AppLogger.instance.logError(error, stack);
          }
          // Screens opened during the warm-up saw a short source list; give
          // them the full one. Home only reloads if its source wasn't ready.
          if (!mounted) return;
          sl<ActiveSourceCubit>().reapplySaved(repo.hasSource);
          if (!readyAtStart && repo.hasSource(sl<ActiveSourceCubit>().state)) {
            sl<HomeCubit>().load();
          }
        }());
      });
    }
    // The shell is up, so a link held since boot can finally navigate without
    // the pushReplacement above throwing its route away.
    markAppShellReady();
    if (mounted) setState(() {});
  }

  Widget _buildHome() {
    if (_bootFailed) {
      AppLogger.instance.logError(_bootError ?? 'startup failed', _bootStack);
      return BootErrorScreen(
        details: '$_bootError\n\n${_bootStack ?? ''}'.trim(),
        onRetry: _retryBoot,
      );
    }
    if (isAppleTv) {
      // Keep ONE widget as [MaterialApp.home] for the app lifetime — changing
      // `home` from SplashScreen to RootShell does not replace the Navigator's
      // initial route on tvOS (logs show "shell visible" while splash stays up).
      return _TvBootGate(
        showShell: _tvShellGate,
        shellBuilder: _buildShellHome,
      );
    }
    return const SplashScreen();
  }

  Widget _buildMaterialApp({required bool shellFeatures}) {
    return LiquidGlassWidgets.wrap(
      child: MaterialApp(
        title: kAppName,
        theme: buildAppTheme(),
        debugShowCheckedModeBanner: false,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: LocaleController.locale,
        localeResolutionCallback: (locale, supported) =>
            resolveAppLocale(locale, supported),
        scaffoldMessengerKey: shellFeatures ? rootMessengerKey : null,
        navigatorKey: rootNavigatorKey,
        navigatorObservers: [
          _themeRepaint,
          if (shellFeatures) ...[
            Analytics.observer,
            appRouteObserver,
            TvRoutePopGuardObserver(),
          ],
        ],
        home: _buildHome(),
        builder: (context, child) {
          final content = shellFeatures
              ? Stack(
                  children: [
                    ?child,
                    const Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: NetworkBanner(),
                    ),
                    // TV only: "On your phone · <title>" banner while a paired
                    // phone is browsing a title. Never takes taps or focus.
                    if (sl.isRegistered<AppMode>() && sl<AppMode>().isTv)
                      Positioned(
                        bottom: 24,
                        left: 48,
                        right: 48,
                        child: IgnorePointer(
                          child: ValueListenableBuilder<String>(
                            valueListenable: CompanionCatalogue.browsing,
                            builder: (context, title, _) => title.isEmpty
                                ? const SizedBox.shrink()
                                : Center(
                                    child: Material(
                                      color: AppColors.surface,
                                      borderRadius: BorderRadius.circular(18),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 20,
                                          vertical: 12,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(
                                              Icons.phonelink_rounded,
                                              size: 20,
                                            ),
                                            const SizedBox(width: 12),
                                            Flexible(
                                              child: Text(
                                                'On your phone · $title',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    if (WatchTogetherController.isEnabled)
                      const Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: SafeArea(
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: PartyBar(),
                          ),
                        ),
                      ),
                  ],
                )
              : (child ?? const SizedBox.shrink());
          final isTv = sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
          return MediaQuery(
            // Performance mode: anything that honours reduce-motion stops.
            data: MediaQuery.of(context).copyWith(
              disableAnimations:
                  PerformancePrefs.enabled ||
                  MediaQuery.disableAnimationsOf(context),
            ),
            child: PosterCardScope(
              child: AuthConnectionOverlay(
                phase: _authConnectionPhase,
                child: isTv
                    ? TvViewport(child: content)
                    : (Platform.isAndroid || Platform.isIOS) && shellFeatures
                    ? InAppMiniPlayerHost(
                        dockedPlayer: dockedPlayer,
                        child: NativePlayerFreeze(child: content),
                      )
                    : content,
              ),
            ),
          );
        },
      ),
      brightnessResolver: Theme.maybeBrightnessOf,
    );
  }

  @override
  Widget build(BuildContext context) {
    final shellFeatures = isAppleTv
        ? (_tvShellGate.value && _depsReady && !_bootFailed)
        : (_shellRoutePushed && !_bootFailed);
    final app = _buildMaterialApp(shellFeatures: shellFeatures);

    if (!_depsReady) return app;

    return MultiBlocProvider(
      providers: [
        BlocProvider<ActiveSourceCubit>.value(value: sl<ActiveSourceCubit>()),
        BlocProvider<AuthCubit>.value(value: sl<AuthCubit>()),
      ],
      child: BlocListener<AuthCubit, AuthState>(
        listenWhen: (p, c) => isLoginOrLogout(p.status, c.status),
        listener: _onAuthChange,
        child: app,
      ),
    );
  }
}

/// tvOS boot gate: always the [MaterialApp.home] route so toggling [showShell]
/// swaps children in-place instead of changing `home` (which does not replace
/// the Navigator's initial route after first paint on physical Apple TV).
class _TvBootGate extends StatelessWidget {
  const _TvBootGate({required this.showShell, required this.shellBuilder});

  final ValueListenable<bool> showShell;
  final Widget Function() shellBuilder;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: showShell,
      builder: (_, visible, _) {
        if (visible) return RepaintBoundary(child: shellBuilder());
        return const SplashScreen();
      },
    );
  }
}
