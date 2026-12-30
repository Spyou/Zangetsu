// The TV settings screen: categories on the left, their settings on the right.
part of 'settings_screen.dart';

enum _TvCategory {
  account,
  sources,
  playback,
  subtitles,
  storage,
  interface,
  notifications,
  advanced,
  about,
}

/// Which of the playback rows a TV category shows.
enum TvPlaybackPart { playback, subtitles, cache }

const _tvPlaybackGroups =
    <TvPlaybackPart, List<({String label, List<String> ids})>>{
      TvPlaybackPart.playback: [
        (
          label: 'Video and audio',
          ids: ['defaultQuality', 'defaultAudioAnimeSubDub', 'defaultSpeed'],
        ),
        (
          label: 'While watching',
          ids: [
            'resumePlayback',
            'askBeforeJumping',
            'autoAddToMyList',
            'autoTrack',
            'settingsContentWarnings',
            'keepScreenOn',
          ],
        ),
        (
          label: 'Next episode',
          ids: [
            'autoplayNextEpisode',
            'showNextEpisodePopup',
            'nextEpisodeCountdown',
            'autoSkipFillerEpisodes',
          ],
        ),
        (
          label: 'Skipping',
          ids: [
            'skipIntroButton',
            'autoSkipOpening',
            'autoSkipRecap',
            'autoSkipEnding',
            'megaskipButton',
            'megaSkipDuration',
          ],
        ),
        (label: 'Trailers', ids: ['autoplayTrailer', 'playTrailersInHD']),
        (
          label: 'Player',
          ids: [
            'defaultPlayer',
            'autoPlayerFallback',
            'serverFailToast',
            'nativeTVPlayer',
            'tvDecoderMode',
            'seekButton',
            'seekButtonDuration',
            'playerInfoOverlay',
            'showQualityLabel',
            'closeConfirmation',
          ],
        ),
      ],
      TvPlaybackPart.subtitles: [
        (label: 'Look', ids: ['subtitleStyle']),
        (
          label: 'Language',
          ids: [
            'subtitleLanguage',
            'autoDownloadSubtitles',
            'autoTranslateSubtitles',
            'translateSubtitlesTo',
          ],
        ),
        (label: 'Online search', ids: ['opensubtitlesAPIKey', 'subdlAPIKey']),
      ],
      TvPlaybackPart.cache: [
        (label: '', ids: ['clearImageVideoCache', 'bufferAndCache']),
      ],
    };

/// The rows of [part], taken from the playback page so they keep its values,
/// conditions and actions. A row no group names still shows up, last on the
/// playback category, so a new setting can't go missing on TV.
List<Widget> _tvPlaybackRows(
  AppLocalizations l10n,
  TvPlaybackPart part,
  List<Widget> all,
) {
  final sections = SettingsPageSections(all);
  final out = <Widget>[];
  for (final group in _tvPlaybackGroups[part]!) {
    final rows = sections.section(group.label, group.ids, first: out.isEmpty);
    // section() starts with the heading; the cache rows have none.
    out.addAll(group.label.isEmpty ? rows.skip(1) : rows);
  }
  if (part == TvPlaybackPart.playback) {
    final placed = {
      for (final groups in _tvPlaybackGroups.values)
        for (final group in groups) ...group.ids,
    };
    final rest = [
      for (final id in sections.ids)
        if (!placed.contains(id)) id,
    ];
    out.addAll(sections.section(l10n.sectionPlayer, rest).skip(1));
  }
  return out;
}

/// Pages made of plain settings rows, which open inside the right panel. The
/// others (lists of sources, history, sign-in codes) need the full width.
bool _fitsTvPanel(Widget page) =>
    page is AppearanceScreen ||
    page is PosterCardSettingsScreen ||
    page is TorboxSettingsScreen ||
    page is BufferCacheScreen ||
    page is DiscordSettingsScreen ||
    page is PrivacySettingsScreen ||
    page is ContributorsScreen ||
    page is DonateScreen ||
    page is SubtitleStyleSettingsScreen;

class _TvSettingsHub extends StatefulWidget {
  const _TvSettingsHub({
    super.key,
    required this.settings,
    required this.entries,
  });

  final _SettingsScreenState settings;
  final List<_SettingsEntry> entries;

  @override
  State<_TvSettingsHub> createState() => _TvSettingsHubState();
}

class _TvSettingsHubState extends State<_TvSettingsHub> {
  final _panelsKey = GlobalKey<TvTwoPanelsState>();
  final _help = ValueNotifier<String?>(null);
  final _nodes = {
    for (final c in _TvCategory.values)
      c: FocusNode(debugLabel: 'tv-settings-${c.name}'),
  };

  _TvCategory _category = _TvCategory.account;

  bool get inPanel => _panelsKey.currentState?.inPanel ?? false;
  BuildContext? get panelContext => _panelsKey.currentState?.panelContext;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      final focus = FocusManager.instance.primaryFocus;
      // Don't take focus from a real control, such as Home at start-up.
      if (focus == null || focus is FocusScopeNode || focus.context == null) {
        _nodes[_category]!.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    _help.dispose();
    super.dispose();
  }

  // ── Moving between the panels ─────────────────────────────────────────────

  void _onCategoryFocus(_TvCategory category) {
    _panelsKey.currentState?.onLeftFocused();
    if (_category != category) setState(() => _category = category);
    _help.value = _summary(category);
  }

  /// One Back press: closes a page in the panel, then leaves the panel.
  void back() => _panelsKey.currentState?.back();

  // ── Opening things ────────────────────────────────────────────────────────

  Future<void> openInPanel(Widget page) async {
    await _panelsKey.currentState?.push(page);
    widget.settings._refreshSettings();
  }

  Future<void> _open(Widget page) async {
    await widget.settings._push(page);
    widget.settings._refreshSettings();
  }

  // ── The categories ────────────────────────────────────────────────────────

  Widget? _entry(String id) {
    final l10n = context.l10n;
    final entry = widget.entries.where((e) => e.mobileId == id).firstOrNull;
    if (entry == null) return null;
    if (id == 'streamingRegion') {
      return SettingsTile(
        icon: entry.icon,
        title: entry.title,
        subtitle: StreamingPrefs.region,
        subtitleIsValue: true,
        tvHelp: l10n.streamingRegionSubtitle,
        onTap: entry.onTap,
      );
    }
    return entry.toTile(
      tvHelp: switch (id) {
        'torboxInstant' => 'Play torrents through your TorBox account',
        _ => null,
      },
    );
  }

  List<Widget> _rows(List<String> ids, {String? heading, bool first = false}) {
    final rows = [for (final id in ids) ?_entry(id)];
    if (rows.isEmpty) return const [];
    return [
      if (heading != null) TvSettingsHeading(heading, first: first),
      ...rows,
    ];
  }

  /// Settings of [section] that no category lists by name yet.
  List<Widget> _unlisted(String section, Set<String> listed) => _rows([
    for (final e in widget.entries)
      if (e.section == section && !listed.contains(e.mobileId)) e.mobileId!,
  ]);

  Widget _accountRows() => BlocBuilder<AuthCubit, AuthState>(
    builder: (context, auth) => ValueListenableBuilder<ViewerProfile?>(
      valueListenable: sl<ViewerProfileStore>().active,
      builder: (context, active, _) {
        final settings = widget.settings;
        final profile = active ?? sl<ViewerProfileStore>().activeProfile;
        return Column(
          children: [
            SettingsTile(
              icon: Icons.people_outline_rounded,
              title: 'Profiles',
              subtitle: profile.name,
              subtitleIsValue: true,
              tvHelp: 'Switch who is watching on this TV',
              onTap: () => _open(
                ViewerProfilesScreen(
                  onSwitchProfile: settings._openProfilePicker,
                ),
              ),
            ),
            SettingsTile(
              icon: Icons.manage_accounts_outlined,
              title: AccountScreen.title,
              subtitle: auth.isLoggedIn
                  ? AccountScreen.statusLabel(context, auth)
                  : context.l10n.signIn,
              subtitleIsValue: true,
              tvHelp: 'Keeps your list and progress in sync',
              onTap: () => _open(const AccountScreen()),
            ),
            ..._rows(const ['history']),
            SettingsTile(
              icon: Icons.bolt_rounded,
              title: 'Stats',
              subtitle: 'What you watched and read',
              onTap: () => _open(const StatsScreen()),
            ),
            ..._rows(const ['remote', 'watchParty']),
            ..._unlisted(SettingsSection.account, const {
              'remote',
              'services', // shown below, row by row
            }),
            const ConnectedServicesScreen(isTv: true),
          ],
        );
      },
    ),
  );

  Widget _storageRows() => Column(
    children: [
      const PlaybackSettingsScreen(tvPart: TvPlaybackPart.cache),
      const StorageSettingsScreen(),
      // Its page held this one switch.
      Builder(
        builder: (context) {
          final prefs = sl<TorrentPrefs>();
          return SettingsTile(
            icon: Icons.signal_cellular_alt_rounded,
            title: context.l10n.useMobileDataForTorrents,
            subtitle: context.l10n.torrentsOffWifiBlurb,
            trailing: Switch(
              value: prefs.allowMobileData,
              onChanged: (v) async {
                await prefs.setAllowMobileData(v);
                if (mounted) setState(() {});
              },
            ),
          );
        },
      ),
    ],
  );

  List<Widget> _children(_TvCategory category) => switch (category) {
    _TvCategory.account => [_accountRows()],
    _TvCategory.sources => [
      TvSettingsHeading(context.l10n.providers, first: true),
      TvProviderRows(open: _open),
      ..._rows(const [
        'sourcePriority',
        'sourceHealth',
        'torboxInstant',
        'streamingRegion',
      ], heading: 'Playing and finding sources'),
      ..._unlisted(SettingsSection.sources, const {
        'providers', // shown above, one row per type
        'sourcePriority',
        'sourceHealth',
        'torboxInstant',
        'streamingRegion',
        'sourceUpdates',
        'autoUpdateExtensions',
      }),
      ..._rows(const [
        'sourceUpdates',
        'autoUpdateExtensions',
      ], heading: context.l10n.srcUpdates),
    ],
    _TvCategory.playback => const [
      PlaybackSettingsScreen(
        loadCacheInfo: false,
        tvPart: TvPlaybackPart.playback,
      ),
    ],
    _TvCategory.subtitles => const [
      PlaybackSettingsScreen(
        loadCacheInfo: false,
        tvPart: TvPlaybackPart.subtitles,
      ),
    ],
    _TvCategory.storage => [_storageRows()],
    _TvCategory.interface => [
      ..._rows(const ['appearance', 'posters'], heading: 'Look', first: true),
      ..._rows(const [
        'appLanguage',
        'titleLanguage',
        'tvSearchStyle',
        'searchLayout',
      ], heading: 'Language and search'),
      ..._rows(const ['metadata', 'batchDownloadStyle'], heading: 'Browsing'),
      ..._unlisted(SettingsSection.interface, const {
        'appearance',
        'posters',
        'appLanguage',
        'titleLanguage',
        'tvSearchStyle',
        'searchLayout',
        'metadata',
        'batchDownloadStyle',
      }),
    ],
    _TvCategory.notifications => const [],
    _TvCategory.advanced => _unlisted(SettingsSection.advanced, const {}),
    _TvCategory.about => const [AboutSettingsScreen()],
  };

  String _title(_TvCategory c) {
    final l10n = context.l10n;
    return switch (c) {
      _TvCategory.account => l10n.torboxAccount,
      _TvCategory.sources => l10n.settingsSectionSources,
      _TvCategory.playback => l10n.settingsSectionPlayback,
      _TvCategory.subtitles => l10n.subtitles,
      _TvCategory.storage => l10n.storage,
      _TvCategory.interface => l10n.settingsSectionInterface,
      _TvCategory.notifications => l10n.settingsSectionNotifications,
      _TvCategory.advanced => l10n.settingsSectionAdvanced,
      _TvCategory.about => l10n.settingsSectionAbout,
    };
  }

  String _summary(_TvCategory c) {
    final l10n = context.l10n;
    return switch (c) {
      _TvCategory.account => 'Profiles, sign in and linked services',
      _TvCategory.sources => l10n.settingsSectionSourcesSummary,
      _TvCategory.playback => l10n.settingsSectionPlaybackSummary,
      _TvCategory.subtitles => 'Size, colour and language',
      _TvCategory.storage => 'Free up space and choose when to use data',
      _TvCategory.interface => l10n.settingsSectionInterfaceSummary,
      _TvCategory.notifications => l10n.settingsSectionNotificationsSummary,
      _TvCategory.advanced => l10n.settingsSectionAdvancedSummary,
      _TvCategory.about => '$kAppName v$kAppVersion',
    };
  }

  static IconData _icon(_TvCategory c) => switch (c) {
    _TvCategory.account => Icons.account_circle_rounded,
    _TvCategory.sources => Icons.dns_rounded,
    _TvCategory.playback => Icons.play_circle_rounded,
    _TvCategory.subtitles => Icons.subtitles_rounded,
    _TvCategory.storage => Icons.sd_storage_rounded,
    _TvCategory.interface => Icons.palette_rounded,
    _TvCategory.notifications => Icons.notifications_rounded,
    _TvCategory.advanced => Icons.build_rounded,
    _TvCategory.about => Icons.info_rounded,
  };

  // ── Layout ────────────────────────────────────────────────────────────────

  Widget _subtitlePreview() {
    final prefs = sl<PlaybackPrefs>();
    return Container(
      height: 104,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      alignment: Alignment.center,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF5B6B86), Color(0xFF2B3243), Color(0xFF1D212D)],
          stops: [0, 0.62, 1],
        ),
      ),
      child: Text(
        context.l10n.theQuickBrownFox,
        maxLines: 1,
        textAlign: TextAlign.center,
        style: buildSubtitleTextStyle(
          prefs,
          fontSize: 22.0 * prefs.subtitleScale,
        ),
      ),
    );
  }

  Widget _categoryPage() => TvSettingsPanelPage(
    // A new list per category, so each one opens at its top.
    key: ValueKey(_category),
    root: true,
    title: _title(_category),
    top: _category == _TvCategory.subtitles ? _subtitlePreview() : null,
    body: _category == _TvCategory.notifications
        // Opening the real page marks things as read, so passing over the
        // category only shows the list.
        ? (inPanel
              ? const SubscriptionsScreen()
              : const SubscriptionsScreenTv())
        : SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _children(_category),
            ),
          ),
  );

  @override
  Widget build(BuildContext context) {
    final categories = [
      for (final c in _TvCategory.values)
        if (c != _TvCategory.notifications ||
            widget.entries.any((e) => e.mobileId == 'notifications'))
          c,
    ];
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: TvTwoPanels(
          key: _panelsKey,
          leftFocus: () => _nodes[_category]!,
          page: _categoryPage(),
          help: _help,
          open: _open,
          host: () => widget.settings._tvNavKey.currentState,
          onInPanelChanged: () {
            setState(() {});
            widget.settings._syncShellBackIntercept();
          },
          left: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: Column(
              children: [
                const _TvSettingsProfile(),
                for (final (i, c) in categories.indexed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 1),
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onFocusChange: (focused) {
                        if (focused) _onCategoryFocus(c);
                      },
                      child: TvSettingsRow(
                        title: _title(c),
                        icon: _icon(c),
                        height: 44,
                        fontSize: 16.5,
                        autofocus: i == 0,
                        focusNode: _nodes[c],
                        selected: c == _category,
                        onTap: () {
                          // A touch opens a category without having
                          // focused it first.
                          if (_category != c) _onCategoryFocus(c);
                          _panelsKey.currentState?.enter();
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Who is watching, and the time.
class _TvSettingsProfile extends StatefulWidget {
  const _TvSettingsProfile();

  @override
  State<_TvSettingsProfile> createState() => _TvSettingsProfileState();
}

class _TvSettingsProfileState extends State<_TvSettingsProfile> {
  late final Timer _clock = Timer.periodic(const Duration(seconds: 15), (_) {
    if (mounted) setState(() {});
  });

  @override
  void initState() {
    super.initState();
    _clock;
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 76,
    child: BlocBuilder<AuthCubit, AuthState>(
      builder: (context, auth) => ValueListenableBuilder<ViewerProfile?>(
        valueListenable: sl<ViewerProfileStore>().active,
        builder: (context, active, _) {
          final profile = active ?? sl<ViewerProfileStore>().activeProfile;
          return Row(
            children: [
              const SizedBox(width: 10),
              CircleAvatar(
                radius: 22,
                backgroundColor: viewerProfileAvatarColor(profile.avatar),
                child: ProfileAvatarFace(
                  profile: profile,
                  photoUrl: profilePhotoForFace(
                    profile: profile,
                    accountPhotoUrl: auth.avatarUrl,
                  ),
                  iconSize: 24,
                  photoDiameter: 44,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profile.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.headline.copyWith(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      TimeOfDay.now().format(context),
                      style: AppText.caption.copyWith(
                        fontSize: 13.5,
                        color: const Color(0xFFB2B2BE),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
