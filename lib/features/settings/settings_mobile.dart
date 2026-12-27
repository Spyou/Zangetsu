part of 'settings_screen.dart';

const _mobileSections = <SettingsPageId, List<(String, List<String>)>>{
  SettingsPageId.sources: [
    (
      'sources',
      ['providers', 'torboxInstant', 'sourcePriority', 'sourceHealth'],
    ),
    ('settingsNetwork', ['streamingRegion']),
    ('sourceUpdates', ['sourceUpdates', 'autoUpdateExtensions']),
  ],
  SettingsPageId.downloads: [
    (
      'downloads',
      ['downloadManager', 'downloadLocation', 'downloadPreferences'],
    ),
    ('storage', ['torrents']),
  ],
  SettingsPageId.interface: [
    (
      'display',
      [
        'homeRows',
        'navigation',
        'appFace',
        'searchLayout',
        'batchDownloadStyle',
      ],
    ),
    ('languages', ['titleLanguage', 'metadata', 'appLanguage']),
  ],
  SettingsPageId.privacy: [
    ('settingsPerformance', ['performanceMode']),
    ('privacy', ['privacy']),
    ('settingsNetwork', ['dns', 'sourceProxy', 'chooseLinkFirst']),
    ('backupAndRestore', ['backup']),
    ('settingsDiagnostics', ['shareLogs', 'storage']),
  ],
};

String _mobileSectionLabel(AppLocalizations l, String id) => switch (id) {
  'sources' => l.sources,
  'settingsNetwork' => l.settingsNetwork,
  'settingsPerformance' => l.settingsPerformance,
  'sourceUpdates' => l.sourceUpdates,
  'downloads' => l.downloads,
  'storage' => l.storage,
  'display' => l.display,
  'languages' => l.languages,
  'animationStyle' => l.animationStyle,
  'listRemovalAnimation' => l.listRemovalAnimation,
  'privacy' => l.privacy,
  'backupAndRestore' => l.backupAndRestore,
  'settingsDiagnostics' => l.settingsDiagnostics,
  _ => l.settingsTitle,
};

extension _MobileSettings on _SettingsScreenState {
  List<_SettingsEntry> _mobileEntries(BuildContext context) =>
      _buildSettingsEntries(
        context: context,
        l10n: context.l10n,
        enabledCount: _registry
            .getAll()
            .where((source) => source.enabled)
            .length,
        connectedCount: ConnectedServicesScreen.connectedTrackerCount,
      );

  Widget _buildMobileHub() => ListenableBuilder(
    listenable: _mobileUpdates,
    builder: (context, _) {
      final entries = _mobileEntries(context);
      final browse = _mobileBrowse(context, entries);
      return BlocConsumer<SettingsCubit, SettingsState>(
        bloc: _settingsCubit,
        listener: (_, state) => _syncShellBackIntercept(state: state),
        buildWhen: (previous, current) => previous.query != current.query,
        builder: (context, state) => ListenableBuilder(
          listenable: Listenable.merge([_mobileSearchLayout, _searchCtrl]),
          builder: (context, _) {
            final query = state.query;
            final editing = _mobileSearchFocus.hasFocus;
            final searchActive =
                _mobileSearching || query.isNotEmpty || editing;
            final l = context.l10n;
            final accent = SettingsPresentation.accent(
              context,
              Theme.of(context).colorScheme.surface,
            );
            return PopScope(
              canPop: !searchActive,
              onPopInvokedWithResult: (didPop, _) {
                if (didPop || shellTookBack) return;
                if (_mobileSearchFocus.hasFocus) {
                  _mobileSearchFocus.unfocus();
                } else {
                  _clearMobileSearch();
                }
              },
              child: SettingsScaffold(
                title: l.settingsTitle,
                showBack: widget.showBackButton,
                onBack: widget.showBackButton && searchActive
                    ? (editing
                          ? _mobileSearchFocus.unfocus
                          : _clearMobileSearch)
                    : null,
                floatingActions: searchActive
                    ? null
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ValueListenableBuilder<bool>(
                            valueListenable: IncognitoMode.notifier,
                            builder: (_, enabled, _) => FloatingGlassCircleButton(
                              key: const ValueKey('settings-incognito-button'),
                              tooltip:
                                  '${l.incognitoMode} · ${enabled ? l.on : l.off}',
                              onPressed: () =>
                                  IncognitoMode.set(!IncognitoMode.on),
                              icon: enabled
                                  ? Icons.visibility_off_rounded
                                  : Icons.visibility_off_outlined,
                              iconColor: enabled ? accent : null,
                            ),
                          ),
                          const SizedBox(width: 8),
                          FloatingGlassCircleButton(
                            key: const ValueKey('settings-search-button'),
                            icon: Icons.search_rounded,
                            iconSize: 21,
                            tooltip: l.settingsSearchHint,
                            iconColor: accent,
                            onPressed: _openMobileSearch,
                          ),
                        ],
                      ),
                topOverlay: searchActive || _searchExiting
                    ? _buildMobileSearchTopBar(
                        context,
                        l,
                        accent,
                        open: searchActive,
                      )
                    : null,
                overlayExiting: _searchExiting && !searchActive,
                body: SettingsSearchList(
                  key: PageStorageKey(
                    query.isEmpty ? 'settings-browse' : 'settings-results',
                  ),
                  padding: EdgeInsets.only(
                    bottom:
                        (widget.showBackButton ? 28.0 : kDockClearance) +
                        MediaQuery.paddingOf(context).bottom,
                  ),
                  children: query.isEmpty
                      ? browse
                      : _mobileResults(context, entries, query),
                ),
              ),
            );
          },
        ),
      );
    },
  );

  void _openMobileSearch() {
    if (_mobileSearching) {
      _mobileSearchFocus.requestFocus();
      return;
    }
    _mobileSearching = true;
    _searchExiting = false;
    _syncShellBackIntercept();
    _mobileSearchLayout.value++;
    // Raise the keyboard once the pill has finished opening: doing both at
    // once makes the first frames heavy enough to swallow the animation.
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      if (mounted && _mobileSearching) _mobileSearchFocus.requestFocus();
    });
  }

  void _clearMobileSearch() {
    _searchCtrl.clear();
    _settingsCubit.setQuery('');
    _mobileSearchFocus.unfocus();
    if (_mobileSearching) {
      _mobileSearching = false;
      // Keep the pill mounted while it slides back into the search button.
      _searchExiting = true;
      _syncShellBackIntercept();
      _mobileSearchLayout.value++;
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        if (!mounted || !_searchExiting) return;
        _searchExiting = false;
        _syncShellBackIntercept();
        _mobileSearchLayout.value++;
      });
    }
  }

  Widget _buildMobileSearchTopBar(
    BuildContext context,
    AppLocalizations l,
    Color accent, {
    required bool open,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          // Grows leftwards out of the search button's spot. The header height
          // is fixed, so only this one glass pill changes size per frame; its
          // contents are laid out at full width and clipped, never squashed.
          child: LayoutBuilder(
            builder: (context, box) => TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: open ? 1 : 0),
              duration: !MediaQuery.disableAnimationsOf(context)
                  ? Duration(milliseconds: open ? 260 : 180)
                  : Duration.zero,
              curve: Curves.easeOutCubic,
              // Opening grows out of the button; closing just fades in place,
              // so nothing is resized or re-blurred while the keyboard hides.
              builder: (context, t, content) => Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Opacity(
                  opacity: open ? 1 : t,
                  child: FloatingGlassPill(
                    width: open ? 44 + (box.maxWidth - 44) * t : box.maxWidth,
                    height: 44,
                    borderRadius: 22,
                    scrollProgress: 1,
                    child: content!,
                  ),
                ),
              ),
              child: ClipRect(
                child: OverflowBox(
                  alignment: AlignmentDirectional.centerStart,
                  minWidth: 0,
                  maxWidth: box.maxWidth,
                  child: SizedBox(
                    width: box.maxWidth,
                    child: Row(
                      children: [
                        const SizedBox(width: 14),
                        Icon(Icons.search_rounded, size: 20, color: accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            key: const ValueKey('settings-search-field'),
                            controller: _searchCtrl,
                            focusNode: _mobileSearchFocus,
                            onChanged: (value) =>
                                _settingsCubit.setQuery(value.trim()),
                            onSubmitted: (_) => _mobileSearchFocus.unfocus(),
                            textInputAction: TextInputAction.search,
                            cursorColor: accent,
                            style: AppText.body.copyWith(
                              fontSize: 15,
                              color: scheme.onSurface,
                            ),
                            decoration: InputDecoration(
                              hintText: l.settingsSearchHint,
                              hintStyle: AppText.body.copyWith(
                                fontSize: 15,
                                color: scheme.onSurface.withValues(alpha: 0.68),
                              ),
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 10,
                              ),
                              border: InputBorder.none,
                            ),
                          ),
                        ),
                        if (_searchCtrl.text.isNotEmpty)
                          IconButton(
                            tooltip: l.clear,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(
                              width: 36,
                              height: 36,
                            ),
                            onPressed: () {
                              _searchCtrl.clear();
                              _settingsCubit.setQuery('');
                              _mobileSearchFocus.requestFocus();
                              _mobileSearchLayout.value++;
                            },
                            icon: Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: scheme.onSurface.withValues(alpha: 0.72),
                            ),
                          ),
                        const SizedBox(width: 4),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        FloatingGlassCircleButton(
          buttonKey: const ValueKey('settings-search-close'),
          icon: Icons.close_rounded,
          iconSize: 20,
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          scrollProgress: 1,
          onPressed: _clearMobileSearch,
        ),
      ],
    );
  }

  _SettingsEntry? _findMobileEntry(List<_SettingsEntry> entries, String id) =>
      entries.where((entry) => entry.mobileId == id).firstOrNull;

  bool _mobilePageAvailable(
    SettingsPageId page,
    List<_SettingsEntry> entries,
  ) => switch (page) {
    SettingsPageId.watchParty =>
      _findMobileEntry(entries, 'watchParty') != null,
    SettingsPageId.notifications =>
      _findMobileEntry(entries, 'notifications') != null,
    _ => true,
  };

  List<Widget> _mobileBrowse(
    BuildContext context,
    List<_SettingsEntry> entries,
  ) => [
    _profileCard(entries),
    for (final group in SettingsGroup.values) ...[
      SettingsSectionLabel(group.label(context.l10n)),
      if (group == SettingsGroup.general)
        _generalCard(group, entries)
      else
        SettingsCard(
          children: [
            for (final page in group.pages) ...[
              // The card on top.
              if (page != SettingsPageId.profiles &&
                  _mobilePageAvailable(page, entries))
                _mobilePageRow(page, entries),
              if (page == SettingsPageId.services) _statsRow(),
            ],
          ],
        ),
    ],
  ];

  /// Who is watching. Opens the profiles page; Switch goes straight to the
  /// picker.
  Widget _profileCard(List<_SettingsEntry> entries) {
    final store = sl<ViewerProfileStore>();
    return Padding(
      key: const ValueKey('settings-page-profiles'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Builder(
        builder: (context) => Material(
          color: SettingsPresentation.cardColor(context),
          borderRadius: BorderRadius.circular(28),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () =>
                _openMobilePage(context, SettingsPageId.profiles, entries),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: ListenableBuilder(
                listenable: Listenable.merge([store.active, store.revision]),
                builder: (context, _) => BlocBuilder<AuthCubit, AuthState>(
                  builder: (context, auth) =>
                      _profileCardRow(context, store, auth),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _profileCardRow(
    BuildContext context,
    ViewerProfileStore store,
    AuthState auth,
  ) {
    const size = 72.0;
    final l = context.l10n;
    final profile = store.activeProfile;
    final accent = SettingsPresentation.accent(
      context,
      SettingsPresentation.cardColor(context),
    );
    return Row(
      children: [
        CircleAvatar(
          radius: size / 2,
          backgroundColor: viewerProfileAvatarColor(profile.avatar),
          child: ProfileAvatarFace(
            profile: profile,
            photoUrl: profilePhotoForFace(
              profile: profile,
              accountPhotoUrl: auth.avatarUrl,
            ),
            iconSize: size * 0.55,
            photoDiameter: size,
          ),
        ),
        const SizedBox(width: 15),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                profile.name,
                style: AppText.title.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  height: 1.2,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 3),
              Text(
                auth.isLoggedIn ? l.signedIn : l.settingsSignInToSync,
                style: AppText.body.copyWith(
                  fontSize: 13.5,
                  color: SettingsPresentation.subtitleColor(context),
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        // Nobody to switch to with a single profile.
        if (store.profiles.length > 1)
          FilledButton(
            onPressed: () => unawaited(openProfileSwitcher(context)),
            style:
                FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor:
                      ThemeData.estimateBrightnessForColor(accent) ==
                          Brightness.dark
                      ? Colors.white
                      : Colors.black,
                  minimumSize: const Size(0, 38),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  textStyle: AppText.button.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ).copyWith(
                  // Pressing squares it off a little.
                  shape: WidgetStateProperty.resolveWith(
                    (states) => RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        states.contains(WidgetState.pressed) ? 11 : 19,
                      ),
                    ),
                  ),
                ),
            child: const Text('Switch'),
          )
        else
          Icon(
            Icons.chevron_right_rounded,
            size: 20,
            color: SettingsPresentation.chevronColor(context),
          ),
      ],
    );
  }

  Widget _statsRow() => Builder(
    builder: (rowContext) => SettingsTile(
      icon: Icons.bolt_rounded,
      title: 'Stats',
      subtitle: 'What you watched and read',
      onTap: () =>
          _push(const StatsScreen(), originRect: _originFor(rowContext)),
    ),
  );

  /// General, with Moderation on top for a mod or admin on the main profile.
  Widget _generalCard(SettingsGroup group, List<_SettingsEntry> entries) {
    if (!sl.isRegistered<CommentsAccountCubit>()) {
      return SettingsCard(
        children: [
          for (final page in group.pages)
            if (_mobilePageAvailable(page, entries))
              _mobilePageRow(page, entries),
        ],
      );
    }
    return BlocBuilder<CommentsAccountCubit, CommentsAccountState>(
      bloc: sl<CommentsAccountCubit>(),
      builder: (context, a) {
        final staff =
            sl<AuthCubit>().state.isLoggedIn &&
            sl<ViewerProfileStore>().activeProfile.isDefault &&
            a.me?.isStaff == true;
        return SettingsCard(
          children: [
            if (staff)
              SettingsTile(
                icon: Icons.gavel_rounded,
                title: 'Moderation',
                subtitle: 'Reports, hidden comments and bans',
                onTap: () =>
                    Navigator.of(context).push(ModerationScreen.route()),
              ),
            for (final page in group.pages)
              if (_mobilePageAvailable(page, entries))
                _mobilePageRow(page, entries),
          ],
        );
      },
    );
  }

  Widget _mobilePageRow(SettingsPageId page, List<_SettingsEntry> entries) {
    return Builder(
      builder: (context) {
        final l = context.l10n;
        final prefs = sl<PlaybackPrefs>();
        final value = switch (page) {
          SettingsPageId.appearance => themeAccentLabel(l),
          SettingsPageId.interface => appLanguageValueLabel(context),
          SettingsPageId.playback => '${prefs.defaultSpeed}×',
          SettingsPageId.subtitles => switch (prefs.subtitlePreference) {
            '' => l.auto,
            'off' => l.off,
            final language => languageByPref(language)?.name ?? language,
          },
          SettingsPageId.playerEngine => switch (prefs.externalPlayerPackage) {
            PlaybackPrefs.androidPlayerId => l.androidPlayer,
            '' => l.mpvPlayer,
            _ =>
              prefs.externalPlayerLabel.isEmpty
                  ? l.externalApp
                  : prefs.externalPlayerLabel,
          },
          SettingsPageId.playerGestures => l.secondsShort(
            prefs.doubleTapSeconds,
          ),
          SettingsPageId.playerAppearance =>
            PlaybackPrefs.normalizePlayerUiStyle(prefs.playerUiStyle) ==
                    PlaybackPrefs.playerUiGlassDock
                ? l.playerUiGlassDock
                : l.playerUiClassic,
          SettingsPageId.sources => l.providersEnabledCount(
            _registry.getAll().where((source) => source.enabled).length,
          ),
          SettingsPageId.downloads => _mobileDownloadLocation(context),
          SettingsPageId.services => _connectedServicesValue(context),
          SettingsPageId.about => 'v$kAppVersion',
          _ => null,
        };

        Widget tile({String? status}) => SettingsTile(
          key: ValueKey('settings-page-${page.name}'),
          icon: _mobileIcon(page),
          title: page.label(l),
          subtitle: status ?? value,
          subtitleMaxLines: 2,
          onTap: () => _openMobilePage(context, page, entries),
        );

        if (page == SettingsPageId.account) {
          return BlocBuilder<AuthCubit, AuthState>(
            builder: (_, auth) => tile(
              status: auth.isLoggedIn
                  ? auth.displayName
                  : l.settingsSignInToSync,
            ),
          );
        }
        return tile();
      },
    );
  }

  String? _connectedServicesValue(BuildContext context) {
    final discord = sl.isRegistered<DiscordRpc>() ? sl<DiscordRpc>() : null;
    final count =
        ConnectedServicesScreen.connectedTrackerCount +
        (discord?.loggedIn == true ? 1 : 0);
    if (count == 0) return context.l10n.notConnected;
    return '$count · ${context.l10n.connected}';
  }

  String? _mobileDownloadLocation(BuildContext context) {
    if (!sl.isRegistered<DownloadPrefs>()) return null;
    final prefs = sl<DownloadPrefs>();
    return downloadDestinationLabel(
      keepPrivate: prefs.keepPrivate,
      locationLabel: prefs.locationLabel,
      publicFallback: defaultDownloadFolder(context.l10n),
    );
  }

  IconData _mobileIcon(SettingsPageId page) => switch (page) {
    SettingsPageId.profiles => Icons.person_rounded,
    SettingsPageId.account => Icons.manage_accounts_rounded,
    SettingsPageId.services => Icons.link_rounded,
    SettingsPageId.watchParty => Icons.groups_2_rounded,
    SettingsPageId.sources => Icons.dns_rounded,
    SettingsPageId.history => Icons.history_rounded,
    SettingsPageId.downloads => Icons.download_rounded,
    SettingsPageId.playback => Icons.play_arrow_rounded,
    SettingsPageId.playerAppearance => Icons.video_settings_rounded,
    SettingsPageId.playerGestures => Icons.touch_app_rounded,
    SettingsPageId.subtitles => Icons.subtitles_rounded,
    SettingsPageId.playerEngine => Icons.memory_rounded,
    SettingsPageId.manga => Icons.menu_book_rounded,
    SettingsPageId.novel => Icons.auto_stories_rounded,
    SettingsPageId.appearance => Icons.palette_rounded,
    SettingsPageId.interface => Icons.dashboard_customize_rounded,
    SettingsPageId.posters => Icons.view_carousel_rounded,
    SettingsPageId.notifications => Icons.notifications_rounded,
    SettingsPageId.privacy => Icons.shield_rounded,
    SettingsPageId.about => Icons.info_rounded,
  };

  Future<void> _openMobilePage(
    BuildContext rowContext,
    SettingsPageId page,
    List<_SettingsEntry> entries, {
    String? anchor,
    String? label,
    SettingsChildPage? child,
    SettingsProviderTarget? provider,
  }) async {
    final origin = _originFor(rowContext);
    final l = rowContext.l10n;
    _mobileSearchFocus.unfocus();
    if (page == SettingsPageId.watchParty ||
        page == SettingsPageId.history ||
        page == SettingsPageId.notifications) {
      _findMobileEntry(entries, page.name)?.onTapContext?.call(rowContext);
      return;
    }
    final root = switch (page) {
      SettingsPageId.profiles => Builder(
        builder: (profileContext) => ViewerProfilesScreen(
          onSwitchProfile: () => _openProfilePicker(profileContext),
        ),
      ),
      SettingsPageId.account => const AccountScreen(),
      SettingsPageId.services => ConnectedServicesScreen(
        isTv: false,
        showRemote: _findMobileEntry(entries, 'remote') != null,
      ),
      SettingsPageId.playback ||
      SettingsPageId.playerAppearance ||
      SettingsPageId.playerGestures ||
      SettingsPageId.subtitles ||
      SettingsPageId.playerEngine => PlaybackSettingsScreen(
        mobilePage: page,
        loadCacheInfo: page == SettingsPageId.playerEngine,
      ),
      SettingsPageId.manga ||
      SettingsPageId.novel => ReaderSettingsScreen(mobilePage: page),
      SettingsPageId.appearance => const AppearanceScreen(),
      SettingsPageId.posters => const PosterCardSettingsScreen(),
      SettingsPageId.about => const AboutSettingsScreen(),
      _ => _MobileSettingsLanding(
        title: page.label(l),
        refresh: _mobileUpdates,
        sections: (context) => _mobileLandingContents(context, page),
      ),
    };
    final target = provider != null
        ? SourceSettingsScreen(
            sourceId: provider.sourceId,
            repoUrl: provider.repoUrl,
            displayName: provider.title,
          )
        : switch (child) {
            SettingsChildPage.buffer => BufferCacheScreen(
              showCaches: Platform.isAndroid,
            ),
            SettingsChildPage.playerControls => const PlayerControlsScreen(),
            SettingsChildPage.downloadLocation =>
              const DownloadLocationScreen(),
            SettingsChildPage.torrents => const TorrentSettingsScreen(),
            SettingsChildPage.storage => const StorageSettingsScreen(),
            SettingsChildPage.privacy => const PrivacySettingsScreen(),
            SettingsChildPage.backup => const BackupScreen(),
            SettingsChildPage.sourcePriority => const SourcePriorityScreen(),
            SettingsChildPage.homeRows => const HomeRowsScreen(),
            SettingsChildPage.navigation => const NavTabsScreen(),
            SettingsChildPage.appFace => const AppFaceScreen(),
            SettingsChildPage.tapZones => const TapZonesScreen(),
            SettingsChildPage.discord => const DiscordSettingsScreen(),
            SettingsChildPage.remote => const CompanionSettingsScreen(),
            SettingsChildPage.contributors => const ContributorsScreen(),
            SettingsChildPage.donate => const DonateScreen(),
            SettingsChildPage.downloadPreferences =>
              const DownloadSettingsScreen(),
            SettingsChildPage.subtitleStyle =>
              const SubtitleStyleSettingsScreen(),
            SettingsChildPage.mangaTranslation => ReaderSettingsScreen(
              mobilePage: SettingsPageId.manga,
              translationAnchor: anchor,
            ),
            SettingsChildPage.mangaTranslationStyle => SettingsScaffold(
              title: l.mangaTranslationAppearance,
              body: MangaTranslationAppearanceSheet(prefs: sl<ReaderPrefs>()),
            ),
            null => root,
          };
    final destination = anchor == null
        ? target
        : SettingsSearchTarget(id: anchor, title: label ?? '', child: target);
    await _push(destination, originRect: origin, sourceContext: rowContext);
    _refreshSettings();
  }

  List<Widget> _mobileLandingContents(
    BuildContext context,
    SettingsPageId page,
  ) {
    final l = context.l10n;
    final entries = _mobileEntries(context);
    final rows = <String, Widget>{
      for (final entry in entries)
        if (entry.mobileId != null) entry.mobileId!: entry.toTile(mobile: true),
      if (page == SettingsPageId.sources)
        'providers': _mobileLandingLink(
          context,
          id: 'providers',
          title: l.settingsManageSources,
          subtitle: l.providersEnabledCount(
            _registry.getAll().where((s) => s.enabled).length,
          ),
          icon: Icons.dns_rounded,
          screen: const SourcesScreen(),
        ),
      if (page == SettingsPageId.downloads) ...{
        'downloadManager': _mobileLandingLink(
          context,
          id: 'downloadManager',
          title: l.settingsManageDownloads,
          icon: Icons.download_rounded,
          screen: const DownloadsScreen(showBack: true),
        ),
        'downloadLocation': _mobileLandingLink(
          context,
          id: 'downloadLocation',
          title: l.downloadLocation,
          subtitle: _mobileDownloadLocation(context),
          icon: Icons.folder_open_outlined,
          screen: const DownloadLocationScreen(),
        ),
        'downloadPreferences': _mobileLandingLink(
          context,
          id: 'downloadPreferences',
          title: l.downloadSettings,
          icon: Icons.tune_rounded,
          screen: const DownloadSettingsScreen(),
        ),
      },
      if (page == SettingsPageId.privacy)
        'backup': _mobileLandingLink(
          context,
          id: 'backup',
          title: l.backupAndRestore,
          icon: Icons.cloud_sync_outlined,
          screen: const BackupScreen(),
        ),
    };
    final out = <Widget>[];
    var isFirst = true;
    for (final (id, keys)
        in _mobileSections[page] ?? const <(String, List<String>)>[]) {
      if (!keys.any(rows.containsKey)) continue;
      out.add(
        SettingsSectionLabel(
          _mobileSectionLabel(l, id),
          first: isFirst,
          searchId: 'section-$id',
        ),
      );
      out.add(SettingsCard(children: [for (final key in keys) ?rows[key]]));
      isFirst = false;
    }
    if (page == SettingsPageId.interface) {
      out.add(const AppearanceScreen(interfaceOptions: true));
    }
    return out;
  }

  Widget _mobileLandingLink(
    BuildContext context, {
    required String id,
    required String title,
    required IconData icon,
    required Widget screen,
    String? subtitle,
  }) => Builder(
    builder: (rowContext) => SettingsTile(
      searchId: id,
      icon: icon,
      title: title,
      subtitle: subtitle,
      onTap: () async {
        await _push(
          screen,
          originRect: _originFor(rowContext),
          sourceContext: rowContext,
        );
        _refreshSettings();
      },
    ),
  );

  List<Widget> _mobileResults(
    BuildContext context,
    List<_SettingsEntry> entries,
    String query,
  ) {
    final l = context.l10n;
    final installed = _registry.getAll();
    final downloadPrefs = sl.isRegistered<DownloadPrefs>()
        ? sl<DownloadPrefs>()
        : null;
    final discord = sl.isRegistered<DiscordRpc>() ? sl<DiscordRpc>() : null;
    final providers = <SettingsProviderTarget>[
      for (final source in installed)
        if (!source.name.startsWith('cs:'))
          SettingsProviderSearch.targets.value
                  .where(
                    (target) =>
                        target.sourceId == source.name &&
                        target.repoUrl == source.originRepoUrl,
                  )
                  .firstOrNull ??
              (
                sourceId: source.name,
                repoUrl: source.originRepoUrl,
                title: source.displayName.isEmpty
                    ? source.name
                    : source.displayName,
                fields: const [],
              ),
    ];
    final sourcesPath = '${l.settingsContentMedia} › ${l.sources}';
    final results =
        <MobileSettingsResult>[
            for (final provider in providers) ...[
              MobileSettingsResult(
                page: SettingsPageId.sources,
                title: provider.title,
                breadcrumb: '$sourcesPath › ${l.providerSettings}',
                provider: provider,
              ),
              for (final field in provider.fields)
                MobileSettingsResult(
                  page: SettingsPageId.sources,
                  title: field.title,
                  breadcrumb: '$sourcesPath › ${provider.title}',
                  anchor: SettingsProviderSearch.anchor(field.id),
                  provider: provider,
                ),
            ],
            for (final group in SettingsGroup.values) ...[
              MobileSettingsResult(
                page: group.pages.first,
                group: group,
                title: group.label(l),
                breadcrumb: l.settingsTitle,
                keywords: l.settingsSearchKeywords,
              ),
              for (final page in group.pages)
                if (_mobilePageAvailable(page, entries))
                  MobileSettingsResult(
                    page: page,
                    title: page.label(l),
                    breadcrumb: group.label(l),
                  ),
            ],
            for (final MapEntry(key: page, value: sections)
                in _mobileSections.entries)
              ..._mobileLandingResults(context, page, sections, entries),
            ...mobileSettingsLeaves(
              l,
              sl<PlaybackPrefs>(),
              android: Platform.isAndroid,
              handheld: Platform.isAndroid || Platform.isIOS,
              wallpaper: _wallpaperSupported,
              shadersReady: ShaderPresets.downloaded,
              novelPaginated:
                  sl.isRegistered<ReaderPrefs>() &&
                  sl<ReaderPrefs>().novelPaginated,
              listAnimations: AnimationPrefs.listAnimations,
              signedIn: context.read<AuthCubit>().state.isLoggedIn,
              discord: discord != null,
              discordConnected: discord?.loggedIn ?? false,
              glassNavigation:
                  sl.isRegistered<NavPrefs>() &&
                  sl<NavPrefs>().style == NavBarStyle.liquid,
              privateDownloads: downloadPrefs?.keepPrivate ?? false,
              customDownloadLocation: downloadPrefs?.locationUri != null,
              remote: _findMobileEntry(entries, 'remote') != null,
            ),
          ].where((result) => result.matches(query)).toList()
          ..sort((a, b) => a.compare(query, b));

    if (results.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.all(26),
          child: Text(
            l.settingsNoMatch(query),
            textAlign: TextAlign.center,
            style: AppText.body.copyWith(
              color: SettingsPresentation.subtitleColor(context),
            ),
          ),
        ),
      ];
    }
    return [
      SettingsCard(
        children: [
          for (final result in results)
            Builder(
              builder: (rowContext) => SettingsTile(
                icon: _mobileIcon(result.page),
                title: result.title,
                subtitle: result.breadcrumb,
                subtitleMaxLines: 3,
                onTap: () {
                  if (result.group case final group?) {
                    _mobileSearchFocus.unfocus();
                    _push(
                      _MobileSettingsLanding(
                        title: group.label(l),
                        refresh: _mobileUpdates,
                        sections: (_) => [
                          SettingsCard(
                            children: [
                              for (final page in group.pages)
                                if (_mobilePageAvailable(page, entries))
                                  _mobilePageRow(page, entries),
                            ],
                          ),
                        ],
                      ),
                      originRect: _originFor(rowContext),
                      sourceContext: rowContext,
                    );
                    return;
                  }
                  _openMobilePage(
                    rowContext,
                    result.page,
                    entries,
                    anchor: result.anchor,
                    label: result.title,
                    child: result.child,
                    provider: result.provider,
                  );
                },
              ),
            ),
        ],
      ),
    ];
  }

  Iterable<MobileSettingsResult> _mobileLandingResults(
    BuildContext context,
    SettingsPageId page,
    List<(String, List<String>)> sections,
    List<_SettingsEntry> entries,
  ) sync* {
    final l = context.l10n;
    final pagePath =
        '${SettingsGroup.forPage(page).label(l)} › ${page.label(l)}';
    for (final (section, ids) in sections) {
      final label = _mobileSectionLabel(l, section);
      yield MobileSettingsResult(
        page: page,
        title: label,
        breadcrumb: pagePath,
        anchor: 'section-$section',
      );
      for (final id in ids) {
        final entry = _findMobileEntry(entries, id);
        final title = switch (id) {
          'providers' => l.settingsManageSources,
          'downloadManager' => l.settingsManageDownloads,
          'downloadLocation' => l.downloadLocation,
          'downloadPreferences' => l.downloadSettings,
          'backup' => l.backupAndRestore,
          'appFont' => l.settingsAppFont,
          'titleArtwork' => l.settingsTitleArtwork,
          'reverseEpisodes' => l.settingsReverseEpisodes,
          'listAnimations' => l.animateLists,
          'listRemovalAnimation' => l.listRemovalAnimation,
          'animationStyle' when AnimationPrefs.listAnimations =>
            l.animationStyle,
          _ => entry?.title,
        };
        if (title != null) {
          yield MobileSettingsResult(
            page: page,
            title: title,
            breadcrumb: '$pagePath › $label',
            anchor: id,
            keywords: entry?.keywords ?? '',
          );
        }
      }
    }
  }
}

class _MobileSettingsLanding extends StatelessWidget {
  const _MobileSettingsLanding({
    required this.title,
    required this.refresh,
    required this.sections,
  });

  final String title;
  final Listenable refresh;
  final List<Widget> Function(BuildContext) sections;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: refresh,
    builder: (context, _) => SettingsScaffold(
      title: title,
      body: SettingsSearchList(
        padding: const EdgeInsets.only(top: 4, bottom: 28),
        children: sections(context),
      ),
    ),
  );
}
