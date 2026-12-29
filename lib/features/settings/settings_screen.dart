import '../../core/debrid/torbox_instant_service.dart';
import '../../core/ui/performance_prefs.dart';
import 'buffer_cache_screen.dart';
import 'dart:async';
import '../../core/theme/theme_controller.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_config.dart';
import '../../core/app_mode.dart';
import '../../core/metadata/streaming_providers.dart';
import '../../core/tracker/tracker_hub.dart';
import '../../core/ui/streaming_prefs.dart';
import '../../core/zmode/metadata_provider_prefs.dart';
import '../../core/cache/media_cache.dart';
import '../../core/logging/app_logger.dart';
import '../../core/logging/log_report_service.dart';
import '../player/in_app_mini_player.dart';
import '../player/player_screen.dart'
    show openSubtitleStyleSheet, SubtitleStyleSettingsScreen;
import '../player/shader_presets.dart';
import '../player/tv_exo_spike_screen.dart';
import '../../core/di/injector.dart';
import '../../core/download/download_prefs.dart';
import '../../core/reading/reader_prefs.dart';
import '../../core/discord/discord_rpc.dart';
import 'download_settings_screen.dart';
import '../../core/platform/apple_tv.dart';
import '../../core/platform/flicker_fix.dart';
import '../../core/playback/external_player.dart';
import '../../core/playback/playback_prefs.dart';
import '../home/home_catalogue_prefs.dart';
import '../../core/privacy/incognito_mode.dart';
import '../../core/network/source_proxy.dart';
import '../../core/profiles/viewer_profile.dart';
import '../../core/profiles/viewer_profile_avatar.dart';
import '../../core/playback/search_prefs.dart';
import '../../core/playback/subtitle_language.dart';
import '../../core/aniyomi/aniyomi_provider.dart';
import '../../core/provider/cloudstream_provider.dart';
import '../../core/provider/cs_dns.dart';
import '../../core/provider/provider_manager.dart';
import '../companion/companion_settings_screen.dart';
import '../downloads/downloads_screen.dart';
import '../history/history_screen.dart';
import 'app_face_screen.dart';
import 'appearance_screen.dart';
import 'poster_card_settings_screen.dart';
import 'player_ui_style_picker.dart';
import 'seekbar_style_picker.dart';
import 'home_rows_screen.dart';
import 'nav_tabs_screen.dart';
import 'reader_settings_screen.dart';
import 'torrent_settings_screen.dart';
import '../../core/provider/provider_downloader.dart';
import '../../core/provider/provider_registry.dart';
import '../../core/state/active_source_cubit.dart';
import '../../core/theme/app_colors.dart';
import '../../core/locale/app_language_picker.dart';
import '../../l10n/l10n.dart';
import '../../core/mode/content_mode.dart';
import '../../core/mode/content_mode_cubit.dart';
import '../home/metadata_switch_sheet.dart';
import '../home/cubit/home_cubit.dart';
import '../../l10n/ui_strings.dart';
import '../../core/ui/subtitle_language_picker.dart';
import '../../core/theme/app_text.dart';
import '../../core/update/update_service.dart';
import '../update/update_dialog.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/settings_search_target.dart';
import 'download_location_screen.dart';
import '../../core/tv/tv_list_focusable.dart';

import '../../core/ui/animation_prefs.dart';
import '../../core/ui/nav_prefs.dart';
import '../../core/ui/dock_visibility.dart';
import '../../core/ui/team_section.dart';
import '../auth/account_screen.dart';
import '../backup/backup_screen.dart';
import 'discord_settings_screen.dart';
import '../../core/ui/floating_glass_header.dart';
import 'settings_hierarchy.dart';
import 'settings_page_sections.dart';
import 'settings_scaffold.dart';
import 'settings_controls.dart';
import 'contributors_screen.dart';
import 'donate_screen.dart';
import '../auth/auth_cubit.dart';
import '../comments/comments_cubit.dart';
import '../comments/moderation.dart';
import '../watch_together/ui/watch_party_lobby_screen.dart';
import '../watch_together/watch_together_controller.dart';
import '../profiles/viewer_profiles_screen.dart';
import '../shell/root_shell.dart' show openProfileSwitcher;
import '../stats/stats_screen.dart';
import '../reader/manga_translation_appearance_sheet.dart';
import '../onboarding/how_it_works.dart';
import '../notify/subscriptions_screen.dart';
import '../sources/source_health_screen.dart';
import '../sources/source_settings_screen.dart';
import 'settings_provider_search.dart';
import '../sources/sources_screen.dart';
import 'source_priority_screen.dart';
import 'tap_zones_screen.dart';
import 'player_controls_screen.dart';
import 'connected_services_screen.dart';
import 'settings_route.dart';
import 'settings_search_index.dart';
import 'cubit/settings_cubit.dart';
import '../../core/tv/tv_adapt.dart';
import '../../core/tv/tv_focusable.dart';

import 'torbox_settings_screen.dart';

part 'settings_mobile.dart';
part 'settings_playback.dart';
part 'settings_storage.dart';
part 'settings_about.dart';
part 'settings_privacy.dart';
part 'settings_source_proxy.dart';
part 'settings_tv_pickers.dart';

/// Top-level Settings screen — a grouped list of cards mirroring the
/// iOS Settings look in our dark/coral language.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.showBackButton = false});

  final bool showBackButton;

  static Route<void> route({
    bool showBackButton = false,
    Rect? originRect,
    bool fromIcon = false,
  }) => SettingsContainerExpandRoute<void>(
    originRect: originRect,
    fromIcon: fromIcon,
    builder: (_) => SettingsScreen(showBackButton: showBackButton),
  );

  /// Test hook: forces the Android/iOS-only "TV remote" entry on or off.
  /// [Platform] cannot be faked in widget tests. Null uses the real platform.
  @visibleForTesting
  static bool? debugShowTvRemoteEntry;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // Opt-in in-app DNS-over-HTTPS for CloudStream sources (Android-only). Loaded
  // from native on open; CsDns.off (default) until then.
  int _dnsChoice = CsDns.off;
  bool _flickerFix = false;
  bool _wallpaperSupported = false;

  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _mobileSearchFocus = FocusNode();
  bool _mobileSearching = false;
  bool _searchExiting = false;
  final ValueNotifier<int> _mobileRevision = ValueNotifier<int>(0);
  final ValueNotifier<int> _mobileSearchLayout = ValueNotifier<int>(0);
  late final Listenable _mobileUpdates = Listenable.merge([
    _mobileRevision,
    ThemeController.revision,
    AnimationPrefs.revision,
    SettingsProviderSearch.targets,
  ]);
  // Search text + which section's sub-page is open. Held in a Cubit so the
  // drill-down/search state is testable; the async prefs mirror below
  // (_dnsChoice) and subtitle refreshes stay local setState.
  late final SettingsCubit _settingsCubit = SettingsCubit();
  final GlobalKey _switcherKey = GlobalKey();
  Rect? _sectionOriginRect;

  /// Nested navigator for TV leaf screens (Playback, Downloads, …) so they
  /// stay in the content pane beside the left rail instead of covering it.
  final List<_TvSettingsLeaf> _tvLeaves = [];

  /// Key of that nested navigator, so Back can pop a screen a leaf pushed
  /// on top of itself (Providers → CloudStream) before removing the leaf.
  final GlobalKey<NavigatorState> _tvNavKey = GlobalKey<NavigatorState>();

  bool get _isTv => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

  /// The metadata rows show the CURRENT provider, and it can now be changed
  /// from outside this screen (the Home wordmark shortcut). Without this the
  /// rows kept whatever they read when the screen was built and only caught
  /// up when their own picker ran.
  void _refreshSettings() {
    if (!mounted) return;
    setState(() {});
    if (!_isTv) _mobileRevision.value++;
  }

  void _onProviderChanged() => _refreshSettings();

  void _mobileFocusChanged() {
    _mobileSearchLayout.value++;
    _syncShellBackIntercept();
  }

  @override
  void initState() {
    super.initState();
    MetadataProviderPrefs.revision.addListener(_onProviderChanged);
    _mobileSearchFocus.addListener(_mobileFocusChanged);
    if (sl.isRegistered<CommentsAccountCubit>() &&
        sl<AuthCubit>().state.isLoggedIn) {
      sl<CommentsAccountCubit>().refresh();
    }
    if (!_isTv && Platform.isAndroid) {
      ThemeController.supported().then((supported) {
        if (!mounted) return;
        _wallpaperSupported = supported;
        _refreshSettings();
      });
    }
    if (_isTv && Platform.isAndroid) {
      FlickerFix.read().then((fix) {
        if (!mounted) return;
        _flickerFix = fix.enabled;
        _refreshSettings();
      });
    }
    if (Platform.isAndroid) {
      CsDns.get().then((c) {
        if (!mounted) return;
        _dnsChoice = c;
        _refreshSettings();
      });
    }
  }

  @override
  void dispose() {
    MetadataProviderPrefs.revision.removeListener(_onProviderChanged);
    _mobileSearchFocus.removeListener(_mobileFocusChanged);
    _mobileSearchFocus.dispose();
    _mobileRevision.dispose();
    _mobileSearchLayout.dispose();
    _searchCtrl.dispose();
    _settingsCubit.close();
    for (final leaf in _tvLeaves) {
      if (!leaf.done.isCompleted) leaf.done.complete();
    }
    _tvLeaves.clear();
    dockHiddenBySection.value = false; // never leave the dock stuck hidden
    shellBackIntercepted.value = false;
    super.dispose();
  }

  ProviderRegistry get _registry => sl<ProviderRegistry>();

  Rect? _originFor(BuildContext rowContext, {bool inSwitcher = false}) =>
      inSwitcher
      ? settingsOriginRect(
          rowContext,
          ancestor: _switcherKey.currentContext?.findRenderObject(),
        )
      : settingsNavigatorOriginRect(rowContext);

  Future<void> _push(
    Widget screen, {
    Rect? originRect,
    BuildContext? sourceContext,
  }) => _pushBuilder(
    (_) => screen,
    originRect: originRect,
    sourceContext: sourceContext,
  );

  /// Pushes onto the TV nested navigator (or the root navigator on phone).
  /// [builder] is re-invoked when Settings rebuilds so section pages stay fresh.
  Future<void> _pushBuilder(
    Widget Function(BuildContext context) builder, {
    Rect? originRect,
    BuildContext? sourceContext,
  }) {
    if (_isTv) {
      final nav = _tvNavKey.currentState;
      if (nav != null) {
        Route<dynamic>? top;
        nav.popUntil((route) {
          top = route;
          return true;
        });
        // Ignore rapid OK double-taps while the current TV leaf is opening.
        final currentTop = top;
        if (currentTop is TransitionRoute &&
            currentTop.animation?.status == AnimationStatus.forward) {
          return Future<void>.value();
        }
      }
      final done = Completer<void>();
      final key = UniqueKey();
      setState(() {
        _tvLeaves.add(
          _TvSettingsLeaf(
            key: key,
            builder: builder,
            done: done,
            originRect: originRect,
          ),
        );
      });
      _syncShellBackIntercept();
      return done.future;
    }
    final from = sourceContext ?? context;
    if (!settingsAnimationsEnabled(from)) {
      return pushSettingsRoute<void>(
        from,
        PageRouteBuilder<void>(
          pageBuilder: (context, _, _) => builder(context),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        ),
      );
    }
    return pushSettingsRoute<void>(
      from,
      SettingsContainerExpandRoute<void>(
        originRect: originRect,
        builder: builder,
      ),
    );
  }

  /// Pops the nested navigator's top route when a leaf pushed it with
  /// Navigator.push (it has no page). Returns whether it did.
  bool _popTvPagelessRoute() {
    final nav = _tvNavKey.currentState;
    if (nav == null) return false;
    Route<dynamic>? top;
    nav.popUntil((route) {
      top = route;
      return true;
    });
    if (top == null || top!.settings is Page) return false;
    nav.maybePop();
    return true;
  }

  void _removeTvLeaf(Page<dynamic> page) {
    final i = _tvLeaves.indexWhere((l) => l.key == page.key);
    if (i < 0) return;
    final leaf = _tvLeaves.removeAt(i);
    if (!leaf.done.isCompleted) leaf.done.complete();
  }

  /// Tell the TV/phone shell when Settings owns Back (section, search, or a
  /// nested leaf route on TV).
  void _syncShellBackIntercept({SettingsState? state}) {
    final s = state ?? _settingsCubit.state;
    final nestedCanPop = _isTv && _tvLeaves.isNotEmpty;
    shellBackIntercepted.value =
        s.openSection != null ||
        s.query.isNotEmpty ||
        nestedCanPop ||
        (!_isTv && (_mobileSearching || _mobileSearchFocus.hasFocus));
    if (!_isTv) {
      dockHiddenBySection.value =
          s.openSection != null ||
          _mobileSearching ||
          // Bring the dock back after the pill has finished shrinking, not
          // during it — together they make the slide-out stutter.
          _searchExiting ||
          _mobileSearchFocus.hasFocus;
    }
  }

  /// TV multi-item section list — same Material page push/pop as Playback.
  Widget _tvSectionPage(BuildContext context, String section) {
    final enabledCount = _registry.getAll().where((e) => e.enabled).length;
    final connectedCount = ConnectedServicesScreen.connectedTrackerCount;
    final items = _buildSettingsEntries(
      context: context,
      l10n: context.l10n,
      enabledCount: enabledCount,
      connectedCount: connectedCount,
    ).where((e) => e.section == section).toList();

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: settingsAppBar(settingsSectionTitle(context.l10n, section)),
      body: ListView(
        clipBehavior: Clip.none,
        padding: const EdgeInsets.only(top: 8, bottom: 24),
        children: [
          SettingsCard(
            children: [
              for (var i = 0; i < items.length; i++)
                items[i].toTile(iconAccent: i == 0, autofocus: i == 0),
            ],
          ),
        ],
      ),
    );
  }

  /// The metadata provider store is registered by `registerZangetsuMode`,
  /// which runs late in boot — and this screen is built eagerly as the dock's
  /// Profile tab. Guarded so it reads as the default rather than throwing if
  /// it is built first. Same guard `SourceRepository._domainOverride` uses.
  static MetadataProviderPrefs? get _providerPrefs =>
      sl.isRegistered<MetadataProviderPrefs>()
      ? sl<MetadataProviderPrefs>()
      : null;

  static String _animeProviderLabel() =>
      _providerPrefs?.anime == AnimeProvider.mal ? 'MyAnimeList' : 'AniList';

  static String _videoProviderLabel() =>
      _providerPrefs?.video == VideoProvider.simkl ? 'Simkl' : 'TMDB';

  /// MAL browsing works signed out (public reads), but the *list* does not.
  /// The switch-time toast only fires once, so someone who picked MAL months
  /// ago, or signed out since, gets no explanation for the missing list. Say
  /// it on the row instead, where it stays true.
  static bool get _malNeedsLogin =>
      _providerPrefs?.anime == AnimeProvider.mal &&
      !(sl.isRegistered<TrackerHub>() &&
          sl<TrackerHub>().connected.any(
            (t) => t.displayName.toLowerCase().contains('myanimelist'),
          ));

  /// Label for the title-language row. Romaji and Native are proper nouns for
  /// what they are, so only the third needs translating.
  String _titleLanguageLabel(AppLocalizations l10n) =>
      switch (_providerPrefs?.titleLanguage ?? TitleLanguage.english) {
        TitleLanguage.romaji => 'Romaji',
        TitleLanguage.english => 'English',
        TitleLanguage.native => l10n.titleLanguageNative,
      };

  /// Which of AniList's three titles to show. Seeded from the account on
  /// sign-in, so most people never open this.
  Future<void> _pickTitleLanguage() async {
    final prefs = _providerPrefs;
    if (prefs == null) return;
    final l10n = context.l10n;
    final options = TitleLanguage.values
        .map(
          (t) => (
            t,
            switch (t) {
              TitleLanguage.romaji => 'Romaji',
              TitleLanguage.english => 'English',
              TitleLanguage.native => l10n.titleLanguageNative,
            },
          ),
        )
        .toList();

    final TitleLanguage? picked;
    if (_isTv) {
      picked = await showDialog<TitleLanguage>(
        context: context,
        barrierColor: Colors.black54,
        builder: (ctx) => _TvOptionPicker<TitleLanguage>(
          title: l10n.titleLanguage,
          options: options,
          current: prefs.titleLanguage,
        ),
      );
    } else {
      picked = await showSettingsOptionSheet<TitleLanguage>(
        context,
        title: l10n.titleLanguage,
        options: [
          for (final (value, label) in options)
            SettingsSheetOption(value: value, title: label),
        ],
        current: prefs.titleLanguage,
      );
    }
    if (picked == null) return;
    await prefs.setTitleLanguage(picked);
  }

  /// Send the diagnostic log straight to us, falling back to the share sheet.
  ///
  /// Sharing put the work on the reporter — find the file, pick an app, send it
  /// somewhere — so reports arrived as screen recordings with no log attached.
  /// This sends it in one tap and hands back a short code to quote.
  ///
  /// The fallback matters: the upload needs the Worker deployed AND a network,
  /// and where it can't reach (blocked networks, offline) the old behaviour is
  /// still there rather than a dead button.
  Future<void> _sendLogReport() async {
    final reporter = sl<LogReportService>();
    if (!reporter.configured) return _shareLogs();

    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(context.l10n.sendingReport)));

    final ref = await reporter.send();
    if (!mounted) return;
    messenger.clearSnackBars();
    if (ref == null) return _shareLogs();

    await AppDialog.show<void>(
      context,
      title: context.l10n.reportSent,
      body: Text(context.l10n.reportSentBody(ref)),
      actions: [
        TvAlertAction(
          label: context.l10n.copy,
          onTap: () {
            Clipboard.setData(ClipboardData(text: ref));
            Navigator.of(context, rootNavigator: true).pop();
          },
        ),
        TvAlertAction(
          label: context.l10n.ok,
          primary: true,
          autofocus: true,
          onTap: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
      ],
    );
  }

  Future<void> _shareLogs() async {
    final file = await AppLogger.instance.exportFile();
    if (!mounted) return;
    if (file == null) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.couldNotExportLogs)),
        );
      return;
    }
    await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path)], subject: 'Zangetsu logs'),
    );
  }

  Future<void> _pickDns() async {
    final int? picked;
    if (_isTv) {
      picked = await showDialog<int>(
        context: context,
        barrierColor: Colors.black54,
        builder: (ctx) => _TvOptionPicker<int>(
          title: ctx.l10n.dns,
          options: CsDns.labels.entries.map((e) => (e.key, e.value)).toList(),
          current: _dnsChoice,
        ),
      );
    } else {
      final l10n = context.l10n;
      picked = await showSettingsOptionSheet<int>(
        context,
        title: l10n.dns,
        subtitle: l10n.dnsBlurb,
        options: [
          for (final e in CsDns.labels.entries)
            SettingsSheetOption(value: e.key, title: e.value),
        ],
        current: _dnsChoice,
      );
    }
    if (picked == null || picked == _dnsChoice) return;
    await CsDns.set(picked);
    _dnsChoice = picked;
    _refreshSettings();
  }

  /// Selects the TV keyboard presentation independently of result layout.
  Future<void> _pickTvSearchStyle() async {
    final prefs = sl<SearchPrefs>();
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => _TvOptionPicker<String>(
        title: 'Search style',
        options: const [('classic', 'Classic'), ('new', 'New')],
        current: prefs.tvSearchStyle,
      ),
    );
    if (selected == null) return;
    await prefs.setTvSearchStyle(selected);
    _refreshSettings();
  }

  /// Picks the result layout independently of the TV keyboard style.
  Future<void> _pickSearchLayout() async {
    final prefs = sl<SearchPrefs>();
    final SearchLayout? picked;
    if (_isTv) {
      picked = await showDialog<SearchLayout>(
        context: context,
        barrierColor: Colors.black54,
        builder: (ctx) => _TvOptionPicker<SearchLayout>(
          title: ctx.l10n.searchLayout,
          options: SearchLayout.values
              .map((l) => (l, l.localizedLabel(ctx)))
              .toList(),
          current: prefs.layout,
        ),
      );
    } else {
      final l10n = context.l10n;
      picked = await showSettingsOptionSheet<SearchLayout>(
        context,
        title: l10n.searchLayout,
        subtitle: l10n.searchLayoutBlurb,
        options: [
          for (final layout in SearchLayout.values)
            SettingsSheetOption(
              value: layout,
              title: layout.localizedLabel(context),
            ),
        ],
        current: prefs.layout,
      );
    }
    if (picked == null) return;
    await prefs.setLayout(picked);
    _refreshSettings();
  }

  Future<void> _pickBatchDownloadStyle() async {
    final prefs = sl<PlaybackPrefs>();
    final l10n = context.l10n;
    final options = <(String, String)>[
      ('classic', l10n.batchDownloadClassic),
      ('minimal', l10n.batchDownloadMinimal),
    ];
    final String? picked;
    if (_isTv) {
      picked = await showDialog<String>(
        context: context,
        barrierColor: Colors.black54,
        builder: (ctx) => _TvOptionPicker<String>(
          title: ctx.l10n.batchDownloadStyle,
          options: options,
          current: prefs.batchDownloadStyle,
        ),
      );
    } else {
      picked = await showSettingsOptionSheet<String>(
        context,
        title: l10n.batchDownloadStyle,
        subtitle: l10n.batchDownloadStyleBlurb,
        options: [
          SettingsSheetOption(
            value: 'classic',
            title: l10n.batchDownloadClassic,
            subtitle: l10n.batchDownloadClassicBlurb,
          ),
          SettingsSheetOption(
            value: 'minimal',
            title: l10n.batchDownloadMinimal,
            subtitle: l10n.batchDownloadMinimalBlurb,
          ),
        ],
        current: prefs.batchDownloadStyle,
      );
    }
    if (picked == null) return;
    await prefs.setBatchDownloadStyle(picked);
    _refreshSettings();
  }

  /// Which country's streaming catalogue to browse.
  ///
  /// A service's shelf differs per country, so the wrong region silently shows
  /// titles the user cannot get — which is why this is a visible setting and
  /// not only a locale guess.
  Future<void> _pickStreamingRegion() async {
    final current = StreamingPrefs.region;
    final picked = await showSettingsOptionSheet<String>(
      context,
      title: context.l10n.streamingRegion,
      subtitle: context.l10n.streamingRegionSubtitle,
      options: [
        for (final code in kStreamingRegions)
          SettingsSheetOption(value: code, title: code),
      ],
      current: current,
    );
    if (picked == null || picked == current) return;
    await StreamingPrefs.setRegion(picked);
    // The cached provider list is per region; leaving it would show the old
    // country's services under the new country's name.
    if (sl.isRegistered<StreamingProvidersService>()) {
      sl<StreamingProvidersService>().clearCache();
    }
    _refreshSettings();
  }

  /// Viewer, account, and external services each have their own destination.
  Widget _accountCard(BuildContext context, List<_SettingsEntry> entries) {
    final services = entries
        .where((entry) => entry.section == SettingsSection.account)
        .toList();
    final profiles = sl<ViewerProfileStore>();
    return BlocBuilder<AuthCubit, AuthState>(
      builder: (context, auth) => ValueListenableBuilder<ViewerProfile?>(
        valueListenable: profiles.active,
        builder: (context, active, _) {
          final profile = active ?? profiles.activeProfile;
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: SettingsCard(
              radius: 26,
              children: [
                Builder(
                  builder: (rowContext) => SettingsTile(
                    onTap: () => _push(
                      ViewerProfilesScreen(onSwitchProfile: _openProfilePicker),
                      originRect: _originFor(rowContext),
                      sourceContext: rowContext,
                    ),
                    autofocus: _isTv,
                    icon: Icons.people_outline_rounded,
                    leading: CircleAvatar(
                      radius: 17,
                      backgroundColor: viewerProfileAvatarColor(profile.avatar),
                      child: ProfileAvatarFace(
                        profile: profile,
                        photoUrl: profilePhotoForFace(
                          profile: profile,
                          accountPhotoUrl: auth.avatarUrl,
                        ),
                        iconSize: 19,
                        photoDiameter: 34,
                      ),
                    ),
                    title: 'Profiles',
                    subtitle: 'Watching as ${profile.name}',
                  ),
                ),
                _accountTile(auth),
                // Build every account entry; .single would throw if the
                // section ever holds more than one.
                for (final entry in services) entry.toTile(),
                Builder(
                  builder: (rowContext) => SettingsTile(
                    icon: Icons.bolt_rounded,
                    title: 'Stats',
                    subtitle: 'What you watched and read',
                    onTap: () => _push(
                      const StatsScreen(),
                      originRect: _originFor(rowContext),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openProfilePicker([BuildContext? pageContext]) {
    const picker = ViewerProfilesScreen(selectionOnly: true);
    if (_isTv) {
      _push(picker);
      return;
    }
    final from = pageContext ?? context;
    pushSettingsRoute<void>(
      from,
      ProfilePickerRoute(
        reduceMotion: !settingsAnimationsEnabled(from),
        builder: (_) => picker,
      ),
    );
  }

  Widget _accountTile(AuthState auth) => Builder(
    builder: (rowContext) => SettingsTile(
      icon: Icons.manage_accounts_outlined,
      title: AccountScreen.title,
      subtitle: auth.isLoggedIn
          ? AccountScreen.statusLabel(context, auth)
          : 'Sign in to sync',
      onTap: () =>
          _push(const AccountScreen(), originRect: _originFor(rowContext)),
    ),
  );

  /// A plain muted value shown at the row's trailing edge (before the chevron).
  /// Used for e.g. "Rows", "Off", "2 linked".
  Widget _value(String text) {
    if (_isTv) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            style: AppText.caption.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(width: 6),
          const Icon(
            Icons.chevron_right_rounded,
            color: AppColors.textTertiary,
            size: 20,
          ),
        ],
      );
    }
    return Builder(
      builder: (context) {
        final chevron = SettingsPresentation.chevronColor(context);
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              style: AppText.body.copyWith(
                color: SettingsPresentation.subtitleColor(context),
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Directionality.of(context) == TextDirection.rtl
                  ? Icons.chevron_left_rounded
                  : Icons.chevron_right_rounded,
              color: chevron,
              size: 20,
            ),
          ],
        );
      },
    );
  }

  /// Live "Search settings" field — filters every setting as you type
  /// (title, description and keyword synonyms), Samsung-style. A clear (×)
  /// button appears once there's a query.
  Widget _searchField(String query) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
    child: Container(
      decoration: BoxDecoration(
        color: AppColors.settingsCard,
        borderRadius: BorderRadius.circular(24),
      ),
      padding: const EdgeInsetsDirectional.only(start: 14, end: 4),
      child: Row(
        children: [
          const Icon(
            Icons.search_rounded,
            color: AppColors.textTertiary,
            size: 20,
          ),
          const SizedBox(width: 11),
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => _settingsCubit.setQuery(v.trim()),
              style: AppText.body.copyWith(color: AppColors.textPrimary),
              cursorColor: AppColors.accent,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isCollapsed: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 13),
                border: InputBorder.none,
                hintText: context.l10n.settingsSearchHint,
                hintStyle: AppText.body.copyWith(color: AppColors.textTertiary),
              ),
            ),
          ),
          if (query.isNotEmpty)
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () {
                _searchCtrl.clear();
                _settingsCubit.setQuery('');
                FocusScope.of(context).unfocus();
              },
              child: const Padding(
                padding: EdgeInsets.all(8),
                child: Icon(
                  Icons.close_rounded,
                  color: AppColors.textSecondary,
                  size: 18,
                ),
              ),
            ),
        ],
      ),
    ),
  );

  /// Shared entry list for phone and TV. Visibility gates use [_isTv],
  /// [Platform.isAndroid], and [isAppleTv] so one catalog drives both hubs.
  List<_SettingsEntry> _buildSettingsEntries({
    required BuildContext context,
    required AppLocalizations l10n,
    required int enabledCount,
    required int connectedCount,
  }) => [
    // Phone remote pairing: on TVs it lets a phone control this TV, on
    // phones it connects to a TV. Only Android and iOS have the native side.
    if (SettingsScreen.debugShowTvRemoteEntry ??
        (Platform.isAndroid || Platform.isIOS))
      _SettingsEntry(
        mobileId: 'remote',
        section: SettingsSection.account,
        icon: Icons.connected_tv_rounded,
        title: _isTv ? 'TV remote' : l10n.settingsTvRemote,
        subtitle: _isTv
            ? 'Control this TV with your phone'
            : 'Connect to your TV',
        keywords: 'remote companion pairing bluetooth wifi tv',
        onTapContext: (rowContext) => _push(
          const CompanionSettingsScreen(),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        ),
      ),
    _SettingsEntry(
      mobileId: 'services',
      section: SettingsSection.account,
      icon: Icons.link_rounded,
      title: _isTv
          ? settingsSectionTitle(l10n, SettingsSection.account)
          : l10n.settingsConnectedServices,
      subtitle: connectedCount == 0
          ? 'Link a service'
          : connectedCount == 1
          ? '1 tracker connected'
          : '$connectedCount trackers connected',
      keywords:
          'anilist myanimelist mal simkl mangabaka discord tracker rich presence',
      onTapContext: (rowContext) async {
        await _push(
          ConnectedServicesScreen(isTv: _isTv),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        );
        _refreshSettings();
      },
    ),
    if (WatchTogetherController.isEnabled)
      _SettingsEntry(
        mobileId: 'watchParty',
        section: SettingsSection.watchParty,
        icon: Icons.groups_2_outlined,
        title: l10n.watchParty,
        subtitle: l10n.watchPartySubtitle,
        keywords: 'watch party together',
        onTapContext: (rowContext) {
          if (sl<AuthCubit>().state.user == null) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(l10n.signInToWatchTogether)));
            return;
          }
          _push(
            const WatchPartyLobbyScreen(),
            originRect: _originFor(rowContext),
            sourceContext: rowContext,
          );
        },
      ),
    // Sources
    _SettingsEntry(
      mobileId: 'providers',
      section: SettingsSection.sources,
      icon: Icons.dns_rounded,
      title: l10n.providers,
      subtitle: l10n.providersEnabledCount(enabledCount),
      keywords:
          'providers sources extensions plugins cloudstream aniyomi repository',
      onTapContext: (rowContext) async {
        await _push(
          const SourcesScreen(),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        );
        _refreshSettings();
      },
    ),
    _SettingsEntry(
      id: LeafParent.torboxInstant,
      mobileId: 'torboxInstant',
      section: SettingsSection.sources,
      icon: Icons.bolt_rounded,
      title: l10n.torboxInstant,
      subtitle: switch (sl.isRegistered<TorboxInstantService>()
          ? sl<TorboxInstantService>()
          : null) {
        TorboxInstantService(isReady: true) => l10n.torboxConnectedInstant,
        TorboxInstantService(isConnected: true) => l10n.connected,
        _ => l10n.notConnected,
      },
      keywords: 'torbox debrid instant cached p2p api key',
      onTapContext: (rowContext) async {
        await _push(
          const TorboxSettingsScreen(),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        );
        _refreshSettings();
      },
    ),
    _SettingsEntry(
      mobileId: 'sourcePriority',
      section: SettingsSection.sources,
      icon: Icons.low_priority_rounded,
      title: _isTv ? 'Source Priority' : l10n.settingsSourcePriority,
      subtitle: 'Order Auto Resolve tries sources in',
      keywords: 'source priority order auto resolve sweep anime movies tv',
      onTapContext: (rowContext) => _push(
        const SourcePriorityScreen(),
        originRect: _originFor(rowContext),
        sourceContext: rowContext,
      ),
    ),
    _SettingsEntry(
      mobileId: 'streamingRegion',
      section: SettingsSection.sources,
      icon: Icons.public_rounded,
      title: l10n.streamingRegion,
      subtitle: '${l10n.streamingRegionSubtitle} · ${StreamingPrefs.region}',
      keywords: 'streaming region country provider watch service catalogue',
      onTap: _pickStreamingRegion,
    ),
    _SettingsEntry(
      mobileId: 'sourceHealth',
      section: SettingsSection.sources,
      icon: Icons.health_and_safety_outlined,
      title: l10n.sourceHealth,
      subtitle: l10n.sourceHealthSubtitle,
      keywords: 'source health test working dead status check',
      onTapContext: (rowContext) => _push(
        const SourceHealthScreen(),
        originRect: _originFor(rowContext),
        sourceContext: rowContext,
      ),
    ),
    if (Platform.isAndroid) ...[
      _SettingsEntry(
        mobileId: 'sourceUpdates',
        section: SettingsSection.sources,
        icon: Icons.update_rounded,
        title: l10n.sourceUpdates,
        subtitle: l10n.sourceUpdatesSubtitle,
        keywords: 'source updates notify extensions upgrade',
        trailing: Switch.adaptive(
          value: sl<CloudStreamManager>().notifyUpdates,
          activeThumbColor: useMobileSettings ? null : AppColors.accent,
          onChanged: (v) async {
            await sl<CloudStreamManager>().setNotifyUpdates(v);
            _refreshSettings();
          },
        ),
      ),
      _SettingsEntry(
        mobileId: 'autoUpdateExtensions',
        section: SettingsSection.sources,
        icon: Icons.autorenew_rounded,
        title: l10n.autoUpdateExtensions,
        subtitle: l10n.autoUpdateExtensionsSubtitle,
        keywords:
            'auto update extensions sources plugins automatic upgrade cloudstream aniyomi',
        trailing: Switch.adaptive(
          value: sl<PlaybackPrefs>().autoUpdateExtensions,
          activeThumbColor: useMobileSettings ? null : AppColors.accent,
          onChanged: (v) async {
            await sl<PlaybackPrefs>().setAutoUpdateExtensions(v);
            _refreshSettings();
          },
        ),
      ),
    ],
    // Playback & downloads
    _SettingsEntry(
      mobileId: 'playback',
      section: SettingsSection.playback,
      id: LeafParent.playback,
      icon: Icons.play_circle_outline,
      title: l10n.playback,
      subtitle: l10n.playbackSubtitle,
      keywords:
          'playback quality autoplay speed player decoder audio subtitle resume gesture',
      onTapContext: (rowContext) => _push(
        const PlaybackSettingsScreen(),
        originRect: _originFor(rowContext),
        sourceContext: rowContext,
      ),
    ),
    // Manga/novel reader — phone only. TV has no reading surface.
    if (!_isTv)
      _SettingsEntry(
        mobileId: 'reader',
        section: SettingsSection.reading,
        id: LeafParent.reader,
        icon: Icons.menu_book_outlined,
        title: l10n.reader,
        subtitle: l10n.readerSubtitle,
        keywords:
            'reader manga novel reading defaults fit direction fontsize theme orientation preload',
        onTapContext: (rowContext) => _push(
          const ReaderSettingsScreen(),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        ),
      ),
    _SettingsEntry(
      mobileId: 'history',
      section: SettingsSection.history,
      icon: Icons.history_rounded,
      title: l10n.history,
      subtitle: l10n.historySubtitle,
      keywords: 'history watch watched continue recent resume',
      onTapContext: (rowContext) async {
        await _push(
          const HistoryScreen(),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        );
        _refreshSettings();
      },
    ),
    _SettingsEntry(
      mobileId: 'downloadManager',
      section: SettingsSection.downloads,
      id: LeafParent.downloads,
      icon: Icons.download_outlined,
      title: l10n.downloads,
      subtitle: _isTv ? l10n.downloadsSubtitleTv : l10n.downloadsSubtitle,
      keywords: 'downloads offline episodes save manage',
      onTapContext: (rowContext) => _push(
        const DownloadsScreen(),
        originRect: _originFor(rowContext),
        sourceContext: rowContext,
      ),
    ),
    _SettingsEntry(
      mobileId: 'storage',
      section: SettingsSection.downloads,
      id: LeafParent.storage,
      icon: Icons.sd_storage_outlined,
      title: l10n.storage,
      subtitle: l10n.storageSubtitle,
      keywords: 'storage space cache clear disk usage',
      onTapContext: (rowContext) => _push(
        const StorageSettingsScreen(),
        originRect: _originFor(rowContext),
        sourceContext: rowContext,
      ),
    ),
    _SettingsEntry(
      mobileId: 'torrents',
      section: SettingsSection.downloads,
      icon: Icons.downloading_outlined,
      title: l10n.torrents,
      subtitle: l10n.torrentsSubtitle,
      keywords: 'torrent magnet streaming seed data wifi',
      onTapContext: (rowContext) => _push(
        const TorrentSettingsScreen(),
        originRect: _originFor(rowContext),
        sourceContext: rowContext,
      ),
    ),
    // Interface & notifications
    _SettingsEntry(
      mobileId: 'appearance',
      section: SettingsSection.interface,
      id: LeafParent.appearance,
      group: 'Look',
      icon: Icons.palette_outlined,
      title: _isTv ? 'Theme & colour' : l10n.settingsAppearance,
      subtitle: 'Accent colour, dark mode and font',
      keywords:
          'appearance accent colour color theme highlight personalise '
          'dark amoled black font type animation motion',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _value(themeAccentLabel(l10n)),
          const SizedBox(width: 10),
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              color: AppColors.accent,
              shape: BoxShape.circle,
              border: Border.all(
                color: _isTv
                    ? AppColors.hairline
                    : Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.14),
              ),
            ),
          ),
        ],
      ),
      onTapContext: (rowContext) => _push(
        const AppearanceScreen(),
        originRect: _originFor(rowContext),
        sourceContext: rowContext,
      ),
    ),
    if (!_isTv)
      _SettingsEntry(
        mobileId: 'appFace',
        section: SettingsSection.interface,
        group: 'Look',
        icon: Icons.auto_awesome_outlined,
        title: l10n.settingsAppFace,
        subtitle: 'How the app looks before you open it',
        keywords:
            'app icon launcher splash startup animation bankai wordmark '
            'home banner card panels face',
        onTapContext: (rowContext) => _push(
          const AppFaceScreen(),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        ),
      ),
    _SettingsEntry(
      mobileId: 'posters',
      section: SettingsSection.interface,
      group: 'Look',
      icon: Icons.view_carousel_outlined,
      title: _isTv ? 'Poster cards' : l10n.settingsPosterAppearance,
      subtitle: 'Shape and labels for title cards',
      keywords:
          'poster landscape portrait wide badges quality sub dub '
          'score genre age 18 progress customize cards',
      onTapContext: (rowContext) => _push(
        const PosterCardSettingsScreen(),
        originRect: _originFor(rowContext),
        sourceContext: rowContext,
      ),
    ),
    if (!_isTv)
      _SettingsEntry(
        mobileId: 'homeRows',
        section: SettingsSection.interface,
        group: 'Layout',
        icon: Icons.view_agenda_outlined,
        title: l10n.homeRows,
        subtitle: 'Which rows show on Home, and their order',
        keywords: 'home rows order hide show continue watching trending',
        onTapContext: (rowContext) => _push(
          const HomeRowsScreen(),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        ),
      ),
    if (!_isTv)
      _SettingsEntry(
        mobileId: 'navigation',
        section: SettingsSection.interface,
        group: 'Layout',
        icon: Icons.dashboard_customize_outlined,
        title: l10n.navigationBar,
        subtitle: l10n.navigationBarSubtitle,
        keywords:
            'navigation bar tabs dock bottom reorder hide downloads '
            'history customise customize interface',
        onTapContext: (rowContext) => _push(
          const NavTabsScreen(),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        ),
      ),
    if (_isTv)
      _SettingsEntry(
        mobileId: 'tvSearchStyle',
        section: SettingsSection.interface,
        group: 'Layout',
        icon: Icons.keyboard_alt_outlined,
        title: 'Search style',
        subtitle: 'Choose Classic or New for search',
        keywords: 'tv search style keyboard classic new alphabet letters input',
        trailing: _value(
          sl<SearchPrefs>().tvSearchStyle == 'new' ? 'New' : 'Classic',
        ),
        onTap: _pickTvSearchStyle,
      ),
    _SettingsEntry(
      mobileId: 'searchLayout',
      section: SettingsSection.interface,
      group: 'Layout',
      icon: Icons.grid_view_rounded,
      title: l10n.searchLayout,
      subtitle: 'How results from different sources line up',
      keywords: 'search layout grid list results view interface',
      trailing: _value(sl<SearchPrefs>().layout.localizedLabel(context)),
      onTap: _pickSearchLayout,
    ),
    _SettingsEntry(
      mobileId: 'batchDownloadStyle',
      section: SettingsSection.interface,
      group: 'Layout',
      icon: Icons.download_rounded,
      title: l10n.batchDownloadStyle,
      subtitle: 'How the sheet looks when you grab a batch of episodes',
      keywords:
          'batch download style sheet minimal classic wheel episodes multi',
      trailing: _value(
        sl<PlaybackPrefs>().batchDownloadStyle == 'minimal'
            ? l10n.batchDownloadMinimal
            : l10n.batchDownloadClassic,
      ),
      onTap: _pickBatchDownloadStyle,
    ),
    _SettingsEntry(
      mobileId: 'titleLanguage',
      section: SettingsSection.interface,
      group: 'Language',
      icon: Icons.translate_rounded,
      title: l10n.titleLanguage,
      subtitle: l10n.titleLanguageSubtitle,
      keywords: 'title language romaji english native japanese anilist name',
      trailing: _value(_titleLanguageLabel(l10n)),
      onTap: () async {
        await _pickTitleLanguage();
        _refreshSettings();
      },
    ),
    // One row, both settings. Two rows opening the same sheet would lie about
    // what each opens, and the sheet is the Home wordmark's too — sharing it
    // is what keeps the two entry points from drifting apart.
    _SettingsEntry(
      mobileId: 'metadata',
      section: SettingsSection.interface,
      group: 'Language',
      icon: Icons.hub_outlined,
      title: l10n.metadata,
      subtitle: _malNeedsLogin ? l10n.malLoginForLists : l10n.metadataSubtitle,
      // Every keyword both rows carried, so searching any one provider still
      // finds this.
      keywords:
          'anime manga novel metadata provider anilist mal myanimelist '
          'movie tv series tmdb simkl fallback catalogue',
      trailing: _value(
        HomeCataloguePrefs.stremioSelected
            ? 'Stremio'
            : HomeCataloguePrefs.sourceSelected
            ? 'Source Catalogue'
            : '${_animeProviderLabel()} · ${_videoProviderLabel()}',
      ),
      onTap: () async {
        final selection = await showMetadataSwitchSheet(
          context,
          sourceCatalogueSelected: HomeCataloguePrefs.sourceSelected,
          stremioCatalogueSelected: HomeCataloguePrefs.stremioSelected,
        );
        if (!mounted || selection == null) return;
        final kind = switch (selection) {
          HomeCatalogueSelection.metadata => HomeCatalogueKind.metadata,
          HomeCatalogueSelection.source => HomeCatalogueKind.source,
          HomeCatalogueSelection.stremio => HomeCatalogueKind.stremio,
        };
        await HomeCataloguePrefs.setCatalogue(
          sl<ContentModeCubit>().state,
          kind,
        );
        _refreshSettings();
      },
    ),
    _SettingsEntry(
      mobileId: 'appLanguage',
      section: SettingsSection.interface,
      group: 'Language',
      icon: Icons.language_rounded,
      title: l10n.appLanguage,
      subtitle: l10n.appLanguageSubtitle,
      keywords: l10n.appLanguageKeywords,
      trailing: _value(appLanguageValueLabel(context)),
      onTap: () async {
        if (_isTv) {
          await pickAppLanguageTv(context);
        } else {
          await pickAppLanguagePhone(context);
        }
        _refreshSettings();
      },
    ),
    if (Platform.isAndroid)
      _SettingsEntry(
        mobileId: 'notifications',
        section: SettingsSection.notifications,
        icon: Icons.notifications_none_rounded,
        title: l10n.notifications,
        subtitle: l10n.notificationsSubtitle,
        keywords: 'notifications alerts new episode subscribe airing',
        onTapContext: (rowContext) => _push(
          const SubscriptionsScreen(),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        ),
      ),
    // Advanced
    if (!_isTv && sl.isRegistered<SourceProxy>())
      _SettingsEntry(
        mobileId: 'sourceProxy',
        section: SettingsSection.advanced,
        icon: Icons.alt_route_rounded,
        title: 'Source proxy',
        subtitle: sl<SourceProxy>().config?.endpoint ?? l10n.off,
        keywords: 'network http socks5 proxy',
        onTap: _editSourceProxy,
      ),
    if (Platform.isAndroid)
      _SettingsEntry(
        mobileId: 'dns',
        section: SettingsSection.advanced,
        icon: Icons.vpn_lock_outlined,
        title: l10n.dns,
        subtitle: _isTv
            ? (_dnsChoice == CsDns.off
                  ? l10n.dnsOffTvSubtitle
                  : CsDns.labelFor(_dnsChoice))
            : l10n.dnsSubtitle,
        keywords:
            'dns cloudflare google adguard quad9 isp block bypass private',
        trailing: _value(
          _dnsChoice == CsDns.off ? l10n.off : CsDns.labelFor(_dnsChoice),
        ),
        onTap: _pickDns,
      ),
    if (_isTv && Platform.isAndroid)
      _SettingsEntry(
        mobileId: 'flickerFix',
        section: SettingsSection.advanced,
        icon: Icons.tv_rounded,
        title: l10n.flickerFix,
        subtitle: l10n.flickerFixSubtitle,
        keywords: 'flicker glitch broken screen tearing skia impeller',
        trailing: Switch.adaptive(
          value: _flickerFix,
          activeThumbColor: AppColors.accent,
          onChanged: (v) async {
            final ok = await AppDialog.confirm(
              context,
              title: l10n.flickerFix,
              message: l10n.flickerFixRestart,
              confirmLabel: l10n.flickerFixRestartNow,
            );
            if (ok) await FlickerFix.setAndRestart(v);
          },
        ),
      ),
    // Links are for playing video; manga and novels open in the reader.
    if (!sl.isRegistered<ContentModeCubit>() ||
        sl<ContentModeCubit>().state == ContentMode.anime)
      _SettingsEntry(
        mobileId: 'chooseLinkFirst',
        section: SettingsSection.advanced,
        icon: Icons.list_alt_rounded,
        title: l10n.chooseLinkFirst,
        subtitle: l10n.chooseLinkFirstSubtitle,
        keywords:
            'link mirror server choose pick sheet before play source list',
        trailing: Switch.adaptive(
          value: sl<PlaybackPrefs>().chooseLinkFirst,
          activeThumbColor: useMobileSettings ? null : AppColors.accent,
          onChanged: (v) async {
            await sl<PlaybackPrefs>().setChooseLinkFirst(v);
            _refreshSettings();
          },
        ),
      ),
    _SettingsEntry(
      mobileId: 'performanceMode',
      section: SettingsSection.advanced,
      icon: Icons.speed_rounded,
      title: l10n.performanceMode,
      subtitle: l10n.performanceModeSubtitle,
      keywords: 'performance fast speed lag low end glass blur animation',
      trailing: Switch.adaptive(
        value: PerformancePrefs.enabled,
        activeThumbColor: useMobileSettings ? null : AppColors.accent,
        onChanged: (v) async {
          // Turning it on changes a lot at once, so say what happens first.
          if (v) {
            final ok = await AppDialog.confirm(
              context,
              title: l10n.performanceModeDialogTitle,
              message: l10n.performanceModeDialogBody,
              confirmLabel: l10n.performanceModeTurnOn,
            );
            if (!ok) {
              _refreshSettings();
              return;
            }
          }
          await PerformancePrefs.setEnabled(v);
          _refreshSettings();
        },
      ),
    ),
    _SettingsEntry(
      mobileId: 'privacy',
      section: SettingsSection.advanced,
      id: LeafParent.privacy,
      icon: Icons.shield_outlined,
      title: l10n.privacy,
      subtitle: l10n.privacySubtitle,
      keywords: 'privacy nsfw adult content hide 18',
      onTapContext: (rowContext) async {
        await _push(
          const PrivacySettingsScreen(),
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        );
        _refreshSettings();
      },
    ),
    _SettingsEntry(
      mobileId: 'shareLogs',
      section: SettingsSection.advanced,
      icon: Icons.bug_report_outlined,
      title: l10n.shareLogs,
      subtitle: l10n.shareLogsSubtitle,
      keywords: 'logs share diagnostic debug bug report crash',
      onTap: _sendLogReport,
    ),
    // About — a single destination holding the app info, contributors,
    // social links, updates, beta toggle and support (so the section opens
    // straight to it — no nested "About" sub-page).
    _SettingsEntry(
      mobileId: 'about',
      section: SettingsSection.about,
      icon: Icons.info_outline_rounded,
      title: l10n.about,
      subtitle: 'v$kAppVersion',
      keywords:
          'about version app info license developers credits team '
          'contributors social discord telegram how it works guide '
          'check updates upgrade latest beta prerelease support donate coffee',
      onTapContext: (rowContext) => _push(
        const AboutSettingsScreen(),
        originRect: _originFor(rowContext),
        sourceContext: rowContext,
      ),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    if (!_isTv) return _buildMobileHub();
    final enabledCount = _registry.getAll().where((e) => e.enabled).length;
    final l10n = context.l10n;
    final connectedCount = ConnectedServicesScreen.connectedTrackerCount;

    // Single source of truth for both the grouped list and the search filter.
    final entries = _buildSettingsEntries(
      context: context,
      l10n: l10n,
      enabledCount: enabledCount,
      connectedCount: connectedCount,
    );

    final hub = _buildHub(entries);

    // Nested navigator keeps leaf settings beside the left rail. An outer
    // PopScope owns system/TV Back (NavigatorPopHandler alone was unreliable
    // once the shell stood down on [shellBackIntercepted]).
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // A screen a leaf pushed itself has no page of its own; removing the
        // leaf would take it and the leaf away together (two screens back).
        if (_popTvPagelessRoute()) return;
        if (_tvLeaves.isNotEmpty) {
          setState(() {
            final leaf = _tvLeaves.removeLast();
            if (!leaf.done.isCompleted) leaf.done.complete();
          });
          _syncShellBackIntercept();
          return;
        }
        // Phone-style in-hub section/search (TV sections are nested pages).
        final s = _settingsCubit.state;
        if (s.openSection != null) {
          _settingsCubit.back();
          return;
        }
        if (s.query.isNotEmpty) {
          _searchCtrl.clear();
          _settingsCubit.setQuery('');
        }
      },
      child: Navigator(
        key: _tvNavKey,
        pages: [
          MaterialPage<void>(key: const ValueKey('settings-hub'), child: hub),
          for (final leaf in _tvLeaves)
            SettingsContainerExpandPage<void>(
              key: leaf.key,
              name: leaf.key.toString(),
              originRect: leaf.originRect,
              child: Builder(builder: leaf.builder),
            ),
        ],
        onDidRemovePage: (page) {
          setState(() => _removeTvLeaf(page));
          _syncShellBackIntercept();
        },
      ),
    );
  }

  Widget _buildHub(List<_SettingsEntry> entries) {
    return BlocConsumer<SettingsCubit, SettingsState>(
      bloc: _settingsCubit,
      // Hide the shell's floating dock while a section sub-page is open, so
      // it reads as a full page. The shell also gates on the active tab.
      listener: (context, s) {
        _syncShellBackIntercept(state: s);
      },
      builder: (context, s) {
        final section = s.openSection;
        final query = s.query;
        final children = <Widget>[];
        if (section != null) {
          // Drill-down: a back header, then just this section's rows
          // (lead row accent-tinted). Pushed Settings puts the header in
          // its persistent AppBar above the scroll view so height stays fixed.
          final items = entries.where((e) => e.section == section).toList();
          if (!widget.showBackButton) children.add(_sectionHeader(section));
          children.addAll(_groupedRows(items));
        } else {
          if (!widget.showBackButton) {
            children.add(
              Padding(
                padding: EdgeInsets.fromLTRB(
                  _isTv ? 56 : 20,
                  _isTv ? 24 : 12,
                  _isTv ? 48 : 20,
                  _isTv ? 16 : 14,
                ),
                child: _settingsWordmark(size: _isTv ? 34 : 30),
              ),
            );
          }
          if (!_isTv) children.add(_searchField(query));
          if (query.isEmpty) {
            // Browse view: identity rows followed by the settings categories.
            children
              ..add(_accountCard(context, entries))
              ..addAll(_categoryRows(entries));
          } else {
            // Search includes the account and matches across all categories.
            children.addAll(_buildSettingsList(entries, query));
          }
        }
        final scrollView = CustomScrollView(
          key: widget.showBackButton ? null : ValueKey(section ?? '_root'),
          slivers: [
            SliverPadding(
              // Bottom: clear the floating dock (its height arrives as
              // MediaQuery bottom padding thanks to extendBody).
              padding: EdgeInsets.only(
                bottom: 24 + MediaQuery.paddingOf(context).bottom,
              ),
              sliver: SliverList.list(children: children),
            ),
          ],
        );
        final Widget switcherChild = widget.showBackButton
            ? _buildPushedPage(
                context,
                key: ValueKey(section ?? '_root'),
                title: section != null
                    ? settingsSectionTitle(context.l10n, section)
                    : context.l10n.settingsTitle,
                onBack: section != null ? _settingsCubit.back : null,
                scrollView: scrollView,
              )
            : scrollView;
        return Scaffold(
          backgroundColor: AppColors.bg,
          body: SafeArea(
            top: !widget.showBackButton,
            bottom: false,
            child: PopScope(
              // Phone: top level with no search → back leaves Settings.
              // TV: the outer PopScope around the nested Navigator owns Back
              // (leaves + sections); this one must not also fire cubit.back().
              canPop: !_isTv && section == null && query.isEmpty,
              onPopInvokedWithResult: (didPop, _) {
                if (didPop || _isTv || shellTookBack) return;
                if (section != null) {
                  _settingsCubit.back();
                } else if (query.isNotEmpty) {
                  _searchCtrl.clear();
                  _settingsCubit.setQuery('');
                  FocusScope.of(context).unfocus();
                }
              },
              // Origin-anchored container expand/collapse matching pushed
              // Settings sub-pages. Keyed by which "page" is showing so the
              // switcher animates category↔section but NOT search-as-you-type.
              child: SettingsContainerExpandSwitcher(
                key: _switcherKey,
                isRoot: section == null,
                pageKey: ValueKey(section ?? '_root'),
                originRect: _sectionOriginRect,
                child: switcherChild,
              ),
            ),
          ),
        );
      },
    );
  }

  /// Wraps a pushed Settings page (`showBackButton: true`) with its own fixed
  /// [settingsAppBar] inside the animated switcher child so drilling between
  /// root and section never removes an outer AppBar or jumps the list by 56px.
  Widget _buildPushedPage(
    BuildContext context, {
    required Key key,
    required String title,
    required VoidCallback? onBack,
    required Widget scrollView,
  }) {
    final bar = settingsAppBar(title, onBack: onBack);
    final barHeight =
        bar.preferredSize.height + MediaQuery.paddingOf(context).top;
    return Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: barHeight,
          child: MediaQuery.removePadding(
            context: context,
            removeBottom: true,
            child: bar,
          ),
        ),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: scrollView,
          ),
        ),
      ],
    );
  }

  static const _sectionOrder = SettingsSection.order;

  /// Renders [entries] grouped by section. When there's a query, only matching
  /// entries survive; sections that end up empty are dropped, and an empty
  /// result shows a "no matches" line.
  List<Widget> _buildSettingsList(List<_SettingsEntry> entries, String query) {
    final q = query.toLowerCase();
    final out = <Widget>[];
    var first = true;
    // Settings that live inside a sub-page aren't in [entries], so a search
    // could only ever return the category row. Each leaf names its category by
    // id; that row supplies the icon and the tap, so a hit opens the page
    // holding the setting. Leaf titles come from l10n, so they match and read
    // in the same language as the rest of the results.
    final l10n = context.l10n;
    final byId = {
      for (final e in entries)
        if (e.id != null) e.id!: e,
    };
    final leaves = q.isEmpty
        ? const <SettingsLeaf>[]
        : settingsLeaves
              .where((l) => l.matches(q, l10n) && byId.containsKey(l.parentId))
              .toList();
    for (final section in _sectionOrder) {
      final items = entries
          .where((e) => e.section == section && (q.isEmpty || e.matches(q)))
          .toList();
      final hits = leaves
          .where((l) => byId[l.parentId]!.section == section)
          .toList();
      if (items.isEmpty && hits.isEmpty) continue;
      if (section != SettingsSection.account) {
        out.add(
          SettingsSectionLabel(
            settingsSectionTitle(context.l10n, section),
            first: first,
          ),
        );
        first = false;
      }
      out.add(
        SettingsCard(
          children: [
            for (var i = 0; i < items.length; i++)
              items[i].toTile(iconAccent: i == 0),
            for (var i = 0; i < hits.length; i++)
              _leafTile(
                hits[i],
                byId[hits[i].parentId]!,
                l10n,
                iconAccent: items.isEmpty && i == 0,
              ),
          ],
        ),
      );
    }
    if ([
      AccountScreen.title,
      l10n.syncLibraryToCloud,
      l10n.backupAndRestore,
      l10n.pairATV,
      l10n.signIn,
      l10n.logOut,
      'cloud sync library upload backup restore account',
    ].any((label) => label.toLowerCase().contains(q))) {
      out.insert(
        0,
        BlocBuilder<AuthCubit, AuthState>(
          builder: (context, auth) =>
              SettingsCard(children: [_accountTile(auth)]),
        ),
      );
    }
    if (out.isEmpty) {
      out.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 40, 22, 40),
          child: Center(
            child: Text(
              context.l10n.settingsNoMatch(_searchCtrl.text),
              style: AppText.body.copyWith(color: AppColors.textTertiary),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }
    return out;
  }

  Widget _leafTile(
    SettingsLeaf leaf,
    _SettingsEntry parent,
    AppLocalizations l10n, {
    bool iconAccent = false,
  }) => Builder(
    builder: (rowContext) => SettingsTile(
      icon: parent.icon,
      title: leaf.title(l10n),
      subtitle: parent.title,
      onTap: () => _openLeaf(leaf, parent, l10n, rowContext: rowContext),
      iconAccent: iconAccent,
    ),
  );

  Future<void> _openLeaf(
    SettingsLeaf leaf,
    _SettingsEntry parent,
    AppLocalizations l10n, {
    required BuildContext rowContext,
  }) async {
    final title = leaf.title(l10n);
    final Widget? page = switch (leaf.parentId) {
      LeafParent.playback => const PlaybackSettingsScreen(),
      LeafParent.reader => const ReaderSettingsScreen(),
      LeafParent.appearance => const AppearanceScreen(),
      LeafParent.privacy => const PrivacySettingsScreen(),
      LeafParent.storage => const StorageSettingsScreen(),
      LeafParent.downloads when !_isTv => const DownloadLocationScreen(),
      _ => null,
    };
    if (page == null) {
      if (parent.onTapContext != null) {
        parent.onTapContext!(rowContext);
      } else {
        parent.onTap?.call();
      }
      return;
    }
    final origin = _originFor(rowContext);
    FocusScope.of(context).unfocus();
    await _push(
      SettingsSearchTarget(title: title, child: page),
      originRect: origin,
    );
    _refreshSettings();
  }

  /// One tappable row per section (browse view). Each drills into the section's
  /// sub-page. Built from the same [entries], so counts/conditionals stay in
  /// sync — an empty section (e.g. all-Android entries on iOS) is skipped.
  List<Widget> _categoryRows(List<_SettingsEntry> entries) {
    final tiles = <Widget>[];
    for (final section in _sectionOrder) {
      if (section == SettingsSection.account) continue;
      final items = entries.where((e) => e.section == section).toList();
      if (items.isEmpty) continue;
      tiles.add(_categoryTile(section, items, iconAccent: tiles.isEmpty));
    }
    return [SettingsCard(radius: 26, children: tiles)];
  }

  Widget _categoryTile(
    String section,
    List<_SettingsEntry> items, {
    bool iconAccent = false,
  }) {
    final l10n = context.l10n;
    final summary = settingsSectionSummary(l10n, section);
    return Builder(
      builder: (rowContext) => SettingsTile(
        icon: settingsSectionIcon(section),
        title: settingsSectionTitle(l10n, section),
        subtitle: summary,
        iconAccent: iconAccent,
        // Single-destination sections open directly. Multi-item sections use
        // the in-hub drill-down on phone and the nested navigator on TV.
        onTap: items.length == 1
            ? () {
                final first = items.first;
                if (first.onTapContext != null) {
                  first.onTapContext!(rowContext);
                } else {
                  first.onTap?.call();
                }
              }
            : () {
                if (_isTv) {
                  _pushBuilder(
                    (ctx) => _tvSectionPage(ctx, section),
                    originRect: _originFor(rowContext),
                    sourceContext: rowContext,
                  );
                } else {
                  _sectionOriginRect = _originFor(rowContext, inSwitcher: true);
                  _settingsCubit.open(section);
                }
              },
      ),
    );
  }

  /// A section's rows, split into cards under their [_SettingsEntry.group]
  /// headings. A section whose rows carry no group renders as one card, which
  /// is what every section did before groups existed.
  List<Widget> _groupedRows(List<_SettingsEntry> items) {
    if (items.every((e) => e.group == null)) {
      return [
        SettingsCard(
          children: [
            for (var i = 0; i < items.length; i++)
              items[i].toTile(iconAccent: i == 0, autofocus: _isTv && i == 0),
          ],
        ),
      ];
    }
    final out = <Widget>[];
    String? current;
    var block = <_SettingsEntry>[];
    var first = true;

    void flush() {
      if (block.isEmpty) return;
      if (current != null) {
        out.add(SettingsSectionLabel(current, first: first));
      }
      out.add(
        SettingsCard(
          children: [
            for (var i = 0; i < block.length; i++)
              block[i].toTile(
                iconAccent: first && i == 0,
                autofocus: _isTv && first && i == 0,
              ),
          ],
        ),
      );
      first = false;
      block = <_SettingsEntry>[];
    }

    for (final e in items) {
      if (e.group != current) {
        flush();
        current = e.group;
      }
      block.add(e);
    }
    flush();
    return out;
  }

  /// Compact app-bar-style header for a section sub-page: a small back chevron
  /// + an 18px title with a hairline underneath (replaces the oversized title).
  /// On TV, a D-pad Back control pops the section via [SettingsCubit.back].
  Widget _sectionHeader(String section) => Padding(
    padding: EdgeInsets.fromLTRB(_isTv ? 16 : 6, _isTv ? 8 : 4, 16, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (_isTv)
              // Pop the section via cubit — don't Navigator.pop (that used to
              // bubble to the TV shell and leave the Settings tab entirely).
              TvFocusable(
                semanticLabel: 'Back',
                onTap: _settingsCubit.back,
                child: ExcludeSemantics(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.arrow_back_rounded,
                          color: AppColors.textPrimary,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Back',
                          style: AppText.body.copyWith(
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.arrow_back_ios_new_rounded,
                  color: AppColors.textPrimary,
                  size: 18,
                ),
                onPressed: _settingsCubit.back,
              ),
            SizedBox(width: _isTv ? 12 : 2),
            Expanded(
              child: Text(
                settingsSectionTitle(context.l10n, section),
                style: AppText.headline.copyWith(
                  fontSize: _isTv ? 22 : 18,
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        const Divider(height: 1, thickness: 1, color: AppColors.hairline),
        const SizedBox(height: 14),
      ],
    ),
  );

  Widget _settingsWordmark({required double size}) {
    return Text.rich(
      TextSpan(
        style: TextStyle(
          color: AppColors.textPrimary,
          fontWeight: FontWeight.w700,
          fontSize: size,
          letterSpacing: -0.5,
        ),
        children: [
          TextSpan(text: context.l10n.settingsTitle),
          TextSpan(
            text: '.',
            style: TextStyle(color: AppColors.accent),
          ),
        ],
      ),
    );
  }
}

/// A TV leaf route stacked on the nested Settings navigator, with a [done]
/// future completed when the page is popped (so `await _push(...)` still works).
class _TvSettingsLeaf {
  _TvSettingsLeaf({
    required this.key,
    required this.builder,
    required this.done,
    this.originRect,
  });

  final LocalKey key;
  final Widget Function(BuildContext context) builder;
  final Completer<void> done;
  final Rect? originRect;
}

/// One searchable settings row — the single source of truth for both the
/// grouped list and the "Search settings" filter.
class _SettingsEntry {
  const _SettingsEntry({
    required this.section,
    required this.icon,
    required this.title,
    this.id,
    this.mobileId,
    this.subtitle,
    this.keywords = '',
    this.trailing,
    this.onTap,
    this.onTapContext,
    this.group,
  });

  final String section;

  /// Optional heading this row sits under inside its section's page. Purely
  /// presentational: rows with no group render exactly as they always have,
  /// in one card, and nothing about what a row DOES depends on this.
  final String? group;

  /// Stable [LeafParent] id, set only on rows whose sub-page holds settings
  /// listed in [settingsLeaves]. Titles are translated, so search results can't
  /// find their category row by name.
  final String? id;
  final String? mobileId;
  final IconData icon;
  final String title;
  final String? subtitle;

  /// Extra search terms (synonyms) that never render but widen matches.
  final String keywords;
  final Widget? trailing;
  final VoidCallback? onTap;
  final void Function(BuildContext rowContext)? onTapContext;

  /// [q] is already lower-cased by the caller.
  bool matches(String q) =>
      '$title ${subtitle ?? ''} $keywords $section'.toLowerCase().contains(q);

  Widget toTile({
    bool iconAccent = false,
    bool autofocus = false,
    bool mobile = false,
  }) {
    if (onTapContext == null) {
      return SettingsTile(
        icon: icon,
        title: title,
        subtitle: subtitle,
        searchId: mobile ? mobileId : null,
        trailing: trailing,
        onTap: onTap,
        iconAccent: iconAccent,
        autofocus: autofocus,
      );
    }
    return Builder(
      builder: (rowContext) => SettingsTile(
        icon: icon,
        title: title,
        subtitle: subtitle,
        searchId: mobile ? mobileId : null,
        trailing: trailing,
        onTap: () => onTapContext!(rowContext),
        iconAccent: iconAccent,
        autofocus: autofocus,
      ),
    );
  }
}
