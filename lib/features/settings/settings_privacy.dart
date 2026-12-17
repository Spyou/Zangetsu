// Privacy and advanced: DNS, incognito, logs, API keys.
part of 'settings_screen.dart';

// ---------------------------------------------------------------------------
// Privacy
// ---------------------------------------------------------------------------

/// NSFW-source toggle. Enabling pops a confirmation; disabling demotes the
/// active source if it's now hidden.
class PrivacySettingsScreen extends StatefulWidget {
  const PrivacySettingsScreen({super.key});

  @override
  State<PrivacySettingsScreen> createState() => _PrivacySettingsScreenState();
}

class _PrivacySettingsScreenState extends State<PrivacySettingsScreen> {
  bool get _nsfw => sl<PlaybackPrefs>().nsfwSources;
  bool get _nsfwAni => sl<PlaybackPrefs>().showNsfwAniyomi;
  bool get _adultMeta => sl<PlaybackPrefs>().adultMetadata;

  /// The catalogue's own 18+ switch, separate from the source ones above: this
  /// governs what AniList, MAL and TMDB may return, not which sources appear.
  Future<void> _onAdultMetaChanged(bool value) async {
    final prefs = sl<PlaybackPrefs>();
    if (value) {
      final ok = await AppDialog.confirm(
        context,
        title: context.l10n.enableAdultCatalogue,
        message: context.l10n.enableAdultCatalogueBody,
        confirmLabel: context.l10n.enable,
      );
      if (ok != true) return;
    }
    await prefs.setAdultMetadata(value);
    if (sl.isRegistered<HomeCubit>()) {
      unawaited(sl<HomeCubit>().reloadAfterAdultMetadataChange());
    }
    if (mounted) setState(() {});
  }

  Future<void> _onNsfwChanged(bool value) async {
    final prefs = sl<PlaybackPrefs>();
    if (value) {
      final ok = await AppDialog.confirm(
        context,
        title: context.l10n.enableNSFWSources,
        message: context.l10n.enableNsfwSourcesBody,
        confirmLabel: context.l10n.enable,
      );
      if (ok != true) return;
      await prefs.setNsfwSources(true);
    } else {
      await prefs.setNsfwSources(false);
      _demoteNsfwActiveSource();
    }
    if (mounted) setState(() {});
  }

  Future<void> _onNsfwAniChanged(bool value) async {
    final prefs = sl<PlaybackPrefs>();
    if (value) {
      final ok = await AppDialog.confirm(
        context,
        title: context.l10n.showNSFWAniyomiSources,
        message: context.l10n.showNsfwAniyomiSourcesBody,
        confirmLabel: context.l10n.enable,
      );
      if (ok != true) return;
      await prefs.setShowNsfwAniyomi(true);
    } else {
      await prefs.setShowNsfwAniyomi(false);
      _demoteNsfwAniActiveSource();
    }
    if (mounted) setState(() {});
  }

  /// When NSFW is turned off and the active source is now hidden, switch to the
  /// first non-NSFW enabled source so Home stops showing it.
  void _demoteNsfwActiveSource() {
    final registry = sl<ProviderRegistry>();
    final active = sl<ActiveSourceCubit>();
    final blocked = registry.nsfwSourceIds();
    if (!blocked.contains(active.state)) return;
    for (final e in registry.getAll()) {
      if (e.enabled && !blocked.contains(e.name)) {
        active.setSource(e.name);
        return;
      }
    }
  }

  /// When the Aniyomi NSFW toggle is turned off and the active source is an
  /// NSFW Aniyomi provider, switch to the first non-NSFW enabled source.
  void _demoteNsfwAniActiveSource() {
    final active = sl<ActiveSourceCubit>();
    if (!active.state.startsWith('ani:')) return;
    final aniManager = sl<AniyomiManager>();
    final currentProvider = aniManager.get(active.state);
    if (currentProvider is! AniyomiProvider || !currentProvider.info.nsfw) {
      return;
    }
    // Try another non-NSFW Aniyomi source first.
    for (final p in aniManager.all) {
      if (p is AniyomiProvider && !p.info.nsfw) {
        active.setSource(p.sourceId);
        return;
      }
    }
    // Fall back to first enabled JS source.
    final registry = sl<ProviderRegistry>();
    for (final e in registry.getAll()) {
      if (e.enabled) {
        active.setSource(e.name);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: context.l10n.privacy,
      body: SettingsSearchList(
        padding: const EdgeInsets.only(top: 8, bottom: 24),
        children: [
          if (useMobileSettings)
            SettingsSectionLabel(context.l10n.privacy, first: true),
          SettingsCard(
            children: [
              SettingsTile(
                autofocus: true,
                icon: Icons.visibility_off_outlined,
                searchId: 'incognitoMode',
                title: context.l10n.incognitoMode,
                subtitle: context.l10n.pauseHistoryTrackingDiscordPresence,
                onTap: () => IncognitoMode.set(!IncognitoMode.on),
                trailing: ValueListenableBuilder<bool>(
                  valueListenable: IncognitoMode.notifier,
                  builder: (_, on, _) => Switch.adaptive(
                    value: on,
                    activeThumbColor: useMobileSettings
                        ? null
                        : AppColors.accent,
                    onChanged: (v) => IncognitoMode.set(v),
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
            child: Text(
              context.l10n.incognitoModeBlurb,
              style: AppText.caption.copyWith(
                color: useMobileSettings
                    ? SettingsPresentation.subtitleColor(context)
                    : AppColors.textTertiary,
              ),
            ),
          ),
          const _ModerationEntry(),
          SettingsCard(
            children: [
              SettingsTile(
                icon: Icons.shield_outlined,
                searchId: 'enableNSFWSources2',
                title: context.l10n.enableNSFWSources2,
                subtitle: context.l10n.showSourcesMarked18,
                onTap: () => _onNsfwChanged(!_nsfw),
                trailing: Switch.adaptive(
                  value: _nsfw,
                  activeThumbColor: useMobileSettings ? null : AppColors.accent,
                  onChanged: _onNsfwChanged,
                ),
              ),
              SettingsTile(
                icon: Icons.no_adult_content_outlined,
                searchId: 'adultCatalogue',
                title: context.l10n.adultCatalogue,
                subtitle: context.l10n.adultCatalogueSubtitle,
                onTap: () => _onAdultMetaChanged(!_adultMeta),
                // A checkbox, not a switch: this one gates a capability the
                // search screen then exposes as its own toggle, so it reads as
                // "allowed" rather than "on".
                trailing: Checkbox(
                  value: _adultMeta,
                  activeColor: AppColors.accent,
                  onChanged: (v) => _onAdultMetaChanged(v ?? false),
                ),
              ),
              SettingsTile(
                icon: Icons.extension_outlined,
                searchId: 'showNSFWSources',
                title: context.l10n.showNSFWSources,
                subtitle: context.l10n.adultAniyomiExtensions,
                onTap: () => _onNsfwAniChanged(!_nsfwAni),
                trailing: Switch.adaptive(
                  value: _nsfwAni,
                  activeThumbColor: useMobileSettings ? null : AppColors.accent,
                  onChanged: _onNsfwAniChanged,
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
            child: Text(
              context.l10n.sourcesMarked18Hidden,
              style: AppText.caption.copyWith(
                color: useMobileSettings
                    ? SettingsPresentation.subtitleColor(context)
                    : AppColors.textTertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Text-entry dialog for the OpenSubtitles API key. Returns the entered string
/// on save (empty clears the key) or null when dismissed. Owns its own
/// [TextEditingController] and disposes it on unmount (after the route's exit
/// animation) — avoids the "used after dispose" crash a caller-owned controller
/// disposed right after `await showDialog` would hit.
class _ApiKeyDialog extends StatefulWidget {
  const _ApiKeyDialog({required this.initial});
  final String initial;

  @override
  State<_ApiKeyDialog> createState() => _ApiKeyDialogState();
}

class _ApiKeyDialogState extends State<_ApiKeyDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mobile = useMobileSettings;
    final scheme = Theme.of(context).colorScheme;
    final sheetBg = mobile
        ? SettingsPresentation.sheetColor(context)
        : AppColors.surface;
    final accent = mobile
        ? SettingsPresentation.accent(context, sheetBg)
        : AppColors.accent;
    final primary = mobile ? scheme.onSurface : AppColors.textPrimary;
    final secondary = mobile
        ? SettingsPresentation.subtitleColor(context)
        : AppColors.textSecondary;
    return AlertDialog(
      backgroundColor: sheetBg,
      title: Text(
        context.l10n.opensubtitlesAPIKey,
        style: AppText.headline.copyWith(color: primary),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            cursorColor: accent,
            style: AppText.body.copyWith(color: primary),
            decoration: InputDecoration(
              labelText: context.l10n.apiKeyLabel,
              hintText: context.l10n.pasteYourKey,
            ),
            onSubmitted: (v) => Navigator.pop(context, v.trim()),
          ),
          const SizedBox(height: 10),
          Text(
            context.l10n.createAFreeKeyAtOpensubtitlesComConsumers,
            style: AppText.caption.copyWith(color: secondary),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            context.l10n.cancel,
            style: AppText.body.copyWith(color: secondary),
          ),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: accent.computeLuminance() > 0.179
                ? Colors.black
                : Colors.white,
          ),
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: Text(context.l10n.save),
        ),
      ],
    );
  }
}


/// "Moderation" row: only for a mod or admin, and only on the main profile.
class _ModerationEntry extends StatefulWidget {
  const _ModerationEntry();

  @override
  State<_ModerationEntry> createState() => _ModerationEntryState();
}

class _ModerationEntryState extends State<_ModerationEntry> {
  @override
  void initState() {
    super.initState();
    if (sl<AuthCubit>().state.isLoggedIn) sl<CommentsAccountCubit>().refresh();
  }

  @override
  Widget build(BuildContext context) {
    if (!sl<AuthCubit>().state.isLoggedIn ||
        !sl<ViewerProfileStore>().activeProfile.isDefault) {
      return const SizedBox.shrink();
    }
    return BlocBuilder<CommentsAccountCubit, CommentsAccountState>(
      bloc: sl<CommentsAccountCubit>(),
      builder: (context, a) {
        if (a.me?.isStaff != true) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: SettingsCard(
            children: [
              SettingsTile(
                icon: Icons.gavel_rounded,
                title: 'Moderation',
                subtitle: 'Reports, hidden comments and bans',
                onTap: () =>
                    Navigator.of(context).push(ModerationScreen.route()),
              ),
            ],
          ),
        );
      },
    );
  }
}
