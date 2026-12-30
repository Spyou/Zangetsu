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
import '../../core/torrent/torrent_prefs.dart';
import '../../core/tv/tv_settings_panel.dart';
import '../../core/tv/tv_two_panels.dart';
import '../player/subtitle_style.dart';
import '../notify/subscriptions_screen_tv.dart';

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
import '../sources/providers_hub_screen.dart' show TvProviderRows;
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

import 'torbox_settings_screen.dart';

part 'settings_mobile.dart';
part 'settings_playback.dart';
part 'settings_storage.dart';
part 'settings_about.dart';
part 'settings_privacy.dart';
part 'settings_source_proxy.dart';
part 'settings_tv.dart';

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

  /// Nested navigator for TV leaf screens (Playback, Downloads, …) so they
  /// stay in the content pane beside the left rail instead of covering it.
  final List<_TvSettingsLeaf> _tvLeaves = [];

  /// Key of that nested navigator, so Back can pop a screen a leaf pushed
  /// on top of itself (Providers → CloudStream) before removing the leaf.
  final GlobalKey<NavigatorState> _tvNavKey = GlobalKey<NavigatorState>();

  /// The two panels of the TV settings screen.
  final GlobalKey<_TvSettingsHubState> _tvHubKey =
      GlobalKey<_TvSettingsHubState>();

  /// Where the option lists open: in the right panel on TV.
  BuildContext get _pickerContext =>
      _tvHubKey.currentState?.panelContext ?? context;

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

  Rect? _originFor(BuildContext rowContext) => _isTv
      // The row is in the right panel, but the page opens over both.
      ? settingsOriginRect(
          rowContext,
          ancestor: _tvNavKey.currentState?.overlay?.context.findRenderObject(),
        )
      : settingsNavigatorOriginRect(rowContext);

  Future<void> _push(
    Widget screen, {
    Rect? originRect,
    BuildContext? sourceContext,
  }) {
    final hub = _tvHubKey.currentState;
    if (hub != null && _fitsTvPanel(screen)) return hub.openInPanel(screen);
    return _pushBuilder(
      (_) => screen,
      originRect: originRect,
      sourceContext: sourceContext,
    );
  }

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
  /// Navigator.push (it has no page), or lets a page that still has something
  /// to close itself (its right panel) handle Back. Returns whether it did.
  bool _popTvPagelessRoute() {
    final nav = _tvNavKey.currentState;
    if (nav == null) return false;
    Route<dynamic>? top;
    nav.popUntil((route) {
      top = route;
      return true;
    });
    if (top == null) return false;
    if (top!.settings is Page &&
        top!.popDisposition != RoutePopDisposition.doNotPop) {
      return false;
    }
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
    final nestedCanPop =
        _isTv &&
        (_tvLeaves.isNotEmpty || (_tvHubKey.currentState?.inPanel ?? false));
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

    final picked = await showSettingsOptionSheet<TitleLanguage>(
      _pickerContext,
      title: l10n.titleLanguage,
      options: [
        for (final (value, label) in options)
          SettingsSheetOption(value: value, title: label),
      ],
      current: prefs.titleLanguage,
    );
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
    final l10n = context.l10n;
    final picked = await showSettingsOptionSheet<int>(
      _pickerContext,
      title: l10n.dns,
      subtitle: l10n.dnsBlurb,
      options: [
        for (final e in CsDns.labels.entries)
          SettingsSheetOption(value: e.key, title: e.value),
      ],
      current: _dnsChoice,
    );
    if (picked == null || picked == _dnsChoice) return;
    await CsDns.set(picked);
    _dnsChoice = picked;
    _refreshSettings();
  }

  /// Selects the TV keyboard presentation independently of result layout.
  Future<void> _pickTvSearchStyle() async {
    final prefs = sl<SearchPrefs>();
    final selected = await showSettingsOptionSheet<String>(
      _pickerContext,
      title: 'Search style',
      options: const [
        SettingsSheetOption(value: 'classic', title: 'Classic'),
        SettingsSheetOption(value: 'new', title: 'New'),
      ],
      current: prefs.tvSearchStyle,
    );
    if (selected == null) return;
    await prefs.setTvSearchStyle(selected);
    _refreshSettings();
  }

  /// Picks the result layout independently of the TV keyboard style.
  Future<void> _pickSearchLayout() async {
    final prefs = sl<SearchPrefs>();
    final l10n = context.l10n;
    final picked = await showSettingsOptionSheet<SearchLayout>(
      _pickerContext,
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
    if (picked == null) return;
    await prefs.setLayout(picked);
    _refreshSettings();
  }

  Future<void> _pickBatchDownloadStyle() async {
    final prefs = sl<PlaybackPrefs>();
    final l10n = context.l10n;
    final picked = await showSettingsOptionSheet<String>(
      _pickerContext,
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
      _pickerContext,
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

  /// A plain muted value shown at the row's trailing edge (before the chevron).
  /// Used for e.g. "Rows", "Off", "2 linked".
  Widget _value(String text) {
    if (_isTv) return TvSettingsValue(text);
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
          if (!_isTv) ...[
            _value(themeAccentLabel(l10n)),
            const SizedBox(width: 10),
          ],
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
          if (_isTv) ...[
            const SizedBox(width: 10),
            _value(themeAccentLabel(l10n)),
          ],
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
          await pickAppLanguageTv(_pickerContext);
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
        _tvHubKey.currentState?.back();
      },
      // A navigator with one page left tells Android there is nothing to go
      // back to, and Back then closes the app. The shell always handles it.
      child: NotificationListener<NavigationNotification>(
        onNotification: (_) => true,
        child: Navigator(
          key: _tvNavKey,
          pages: [
            MaterialPage<void>(
              key: const ValueKey('settings-hub'),
              child: _TvSettingsHub(
                key: _tvHubKey,
                settings: this,
                entries: entries,
              ),
            ),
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

  Widget toTile({bool mobile = false, String? tvHelp}) {
    if (onTapContext == null) {
      return SettingsTile(
        icon: icon,
        title: title,
        subtitle: subtitle,
        searchId: mobile ? mobileId : null,
        trailing: trailing,
        onTap: onTap,
        subtitleIsValue: tvHelp != null,
        tvHelp: tvHelp,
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
        subtitleIsValue: tvHelp != null,
        tvHelp: tvHelp,
      ),
    );
  }
}
