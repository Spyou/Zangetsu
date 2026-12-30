// Playback settings: quality, autoplay, speed, subtitles.
part of 'settings_screen.dart';

// ---------------------------------------------------------------------------
// Playback
// ---------------------------------------------------------------------------

/// App-wide playback defaults — default quality / audio, autoplay, speed,
/// skip interval, keep-screen-on and resume. Reads and writes the shared
/// [PlaybackPrefs] singleton; rebuilds after each change so the value
/// subtitles stay current.
class PlaybackSettingsScreen extends StatefulWidget {
  const PlaybackSettingsScreen({
    super.key,
    this.loadCacheInfo = true,
    this.mobilePage,
    this.tvPart,
  });

  final SettingsPageId? mobilePage;

  /// Draws only these rows, for a category of the TV settings screen.
  final TvPlaybackPart? tvPart;

  /// Skipped in widget tests where host `path_provider_linux` resolves `/tmp`.
  final bool loadCacheInfo;

  @override
  State<PlaybackSettingsScreen> createState() => _PlaybackSettingsScreenState();
}

class _PlaybackSettingsScreenState extends State<PlaybackSettingsScreen> {
  PlaybackPrefs get _prefs => sl<PlaybackPrefs>();

  int _cacheBytes = 0;
  bool _shadersReady = ShaderPresets.downloaded;
  bool _shaderDownloading = false;
  double _shaderProgress = 0;

  // The main picker: Off + the three filters. The GPU tier (Mid/High) is a
  // separate row below.

  @override
  void initState() {
    super.initState();
    if (!widget.loadCacheInfo) return;
    _loadCacheSize();
    ShaderPresets.refreshDownloaded().then((v) {
      if (mounted) setState(() => _shadersReady = v);
    });
  }

  // ── Video enhancement (GLSL upscaling shaders, downloaded on demand) ────────
  Future<void> _downloadShaders() async {
    if (_shaderDownloading) return;
    setState(() {
      _shaderDownloading = true;
      _shaderProgress = 0;
    });
    final ok = await ShaderPresets.download(
      onProgress: (p) {
        if (mounted) setState(() => _shaderProgress = p);
      },
    );
    if (!mounted) return;
    setState(() {
      _shaderDownloading = false;
      _shadersReady = ok;
    });
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.shaderDownloadFailedCheckNetwork)),
      );
    } else {
      // Default to Sharpen so the download has an immediate, visible effect.
      if (_prefs.videoShaderStyle == 'off') {
        await _prefs.setVideoShaderStyle('a');
      }
      if (mounted) setState(() {});
    }
  }

  Future<void> _pickShaderStyle() async {
    final l10n = context.l10n;
    final picked = await _pick<String>(
      title: l10n.anime4kEnhancement,
      options: shaderStylePickerOptions(l10n),
      current: _prefs.videoShaderStyle,
    );
    if (picked == null) return;
    await _prefs.setVideoShaderStyle(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickShaderTier() async {
    final l10n = context.l10n;
    final picked = await _pick<String>(
      title: l10n.anime4kGPUTier,
      options: shaderTierPickerOptions(l10n),
      current: _prefs.videoShaderTier,
    );
    if (picked == null) return;
    await _prefs.setVideoShaderTier(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickSharpenMode() async {
    final l10n = context.l10n;
    final picked = await _pick<String>(
      title: l10n.animeSharpenMode,
      options: animeSharpenModeOptions(l10n),
      current: _prefs.animeSharpenMode,
    );
    if (picked == null) return;
    await _prefs.setAnimeSharpenMode(picked);
    if (mounted) setState(() {});
  }

  Future<void> _loadCacheSize() async {
    final n = await MediaCache.sizeBytes();
    if (mounted) setState(() => _cacheBytes = n);
  }

  Future<void> _clearCache() async {
    await MediaCache.clear();
    await _loadCacheSize();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.l10n.cacheCleared)));
  }

  /// Multi-select of which fields the in-player info overlay shows.
  Future<void> _pickPlayerInfo() async {
    final selected = _prefs.playerInfoFields.toSet();
    if (TvSettingsPanel.maybeOf(context) != null) {
      await Navigator.of(context).push<void>(
        TvPanelRoute<void>(
          builder: (_) => StatefulBuilder(
            builder: (ctx, setPage) => TvSettingsPanelPage(
              title: ctx.l10n.playerInfoOverlay,
              body: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 12),
                child: Column(
                  children: [
                    for (final (id, label) in kPlayerInfoFields)
                      TvSettingsRow(
                        title: label,
                        help: ctx.l10n.pickWhatShowsOverVideo,
                        isOn: selected.contains(id),
                        onTap: () => setPage(() {
                          if (!selected.remove(id)) selected.add(id);
                        }),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await _savePlayerInfo(selected);
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: SettingsPresentation.sheetColor(context),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SettingsControls(
        child: StatefulBuilder(
          builder: (ctx, setSheet) {
            final onSurface = Theme.of(ctx).colorScheme.onSurface;
            final accent = SettingsPresentation.accent(
              ctx,
              SettingsPresentation.sheetColor(ctx),
            );
            return SettingsSheetSurface(
              title: ctx.l10n.playerInfoOverlay,
              subtitle: ctx.l10n.pickWhatShowsOverVideo,
              body: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final f in kPlayerInfoFields)
                      CheckboxListTile(
                        value: selected.contains(f.$1),
                        onChanged: (v) => setSheet(() {
                          if (v == true) {
                            selected.add(f.$1);
                          } else {
                            selected.remove(f.$1);
                          }
                        }),
                        title: Text(
                          f.$2,
                          style: AppText.body.copyWith(color: onSurface),
                        ),
                        activeColor: accent,
                        controlAffinity: ListTileControlAffinity.trailing,
                        dense: true,
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    await _savePlayerInfo(selected);
  }

  /// Persists the ticked fields in canonical (display) order.
  Future<void> _savePlayerInfo(Set<String> selected) async {
    final ordered = [
      for (final f in kPlayerInfoFields)
        if (selected.contains(f.$1)) f.$1,
    ];
    await _prefs.setPlayerInfoFields(ordered);
    if (mounted) setState(() {});
  }

  // Ordered (value, label) options for each picker.
  static const List<(String, String)> _qualityOptions = [
    ('auto', 'Auto'),
    ('highest', 'Highest'),
    ('1080p', '1080p'),
    ('720p', '720p'),
    ('480p', '480p'),
  ];

  static List<(TvDecoderMode, String)> _tvDecoderModeOptions(
    AppLocalizations l10n,
  ) => [
    (TvDecoderMode.hardwareOnly, l10n.tvDecoderHardwareOnly),
    (TvDecoderMode.hardwareFirst, l10n.tvDecoderHardwareFirst),
    (TvDecoderMode.softwareFirst, l10n.tvDecoderSoftwareFirst),
  ];

  static String _tvDecoderModeLabel(
    TvDecoderMode mode,
    AppLocalizations l10n,
  ) => switch (mode) {
    TvDecoderMode.hardwareOnly => l10n.tvDecoderHardwareOnly,
    TvDecoderMode.hardwareFirst => l10n.tvDecoderHardwareFirst,
    TvDecoderMode.softwareFirst => l10n.tvDecoderSoftwareFirst,
  };

  Future<void> _pickTvDecoderMode() async {
    final l10n = context.l10n;
    final picked = await _pick<TvDecoderMode>(
      title: l10n.tvDecoderMode,
      options: _tvDecoderModeOptions(l10n),
      current: _prefs.tvDecoderMode,
    );
    if (picked == null) return;
    await _prefs.setTvDecoderMode(picked);
    if (mounted) setState(() {});
  }

  static const List<(String, String)> _audioOptions = [
    ('sub', 'Sub'),
    ('dub', 'Dub'),
  ];

  static const List<(double, String)> _speedOptions = [
    (0.5, '0.5x'),
    (0.75, '0.75x'),
    (1.0, '1x'),
    (1.25, '1.25x'),
    (1.5, '1.5x'),
    (2.0, '2x'),
    (2.5, '2.5x'),
    (3.0, '3x'),
    (4.0, '4x'),
    (5.0, '5x'),
  ];

  static const List<(int, String)> _skipOptions = [
    (5, '5s'),
    (10, '10s'),
    (15, '15s'),
    (30, '30s'),
  ];

  // Same triple as the manga reader's Orientation row.
  static const List<(String, String)> _orientationOptions = [
    ('landscape', 'Landscape'),
    ('portrait', 'Portrait'),
    ('system', 'System'),
  ];

  String _labelFor<T>(List<(T, String)> options, T value, String fallback) {
    for (final (v, label) in options) {
      if (v == value) return label;
    }
    return fallback;
  }

  /// Option picker: a bottom sheet on phone, a list in the right panel on TV.
  Future<T?> _pick<T>({
    required String title,
    required List<(T, String)> options,
    required T current,
  }) {
    return showSettingsOptionSheet<T>(
      context,
      title: title,
      options: [
        for (final (value, label) in options)
          SettingsSheetOption(value: value, title: label),
      ],
      current: current,
    );
  }

  Future<void> _pickQuality() async {
    final picked = await _pick<String>(
      title: context.l10n.defaultQuality,
      options: _qualityOptions,
      current: _prefs.defaultQuality,
    );
    if (picked == null) return;
    await _prefs.setDefaultQuality(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickDecoder() async {
    final l10n = context.l10n;
    final picked = await _pick<String>(
      title: l10n.videoDecoder,
      options: videoDecoderOptions(l10n),
      current: _prefs.videoDecoder,
    );
    if (picked == null) return;
    await _prefs.setVideoDecoder(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickRenderer() async {
    final l10n = context.l10n;
    final picked = await _pick<String>(
      title: l10n.videoRenderer,
      options: videoRendererOptions(l10n),
      current: _prefs.videoOutput,
    );
    if (picked == null) return;
    await _prefs.setVideoOutput(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickAudio() async {
    final picked = await _pick<String>(
      title: context.l10n.defaultAudio,
      options: _audioOptions,
      current: _prefs.defaultCategory,
    );
    if (picked == null) return;
    await _prefs.setDefaultCategory(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickSpeed() async {
    final picked = await _pick<double>(
      title: context.l10n.defaultSpeed,
      options: _speedOptions,
      current: _prefs.defaultSpeed,
    );
    if (picked == null) return;
    await _prefs.setDefaultSpeed(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickSkip() async {
    final picked = await _pick<int>(
      title: context.l10n.doubleTapSkip,
      options: _skipOptions,
      current: _prefs.doubleTapSeconds,
    );
    if (picked == null) return;
    await _prefs.setDoubleTapSeconds(picked);
    if (mounted) setState(() {});
  }

  static const List<(String, String)> _aspectOptions = [
    ('fit', 'Fit'),
    ('zoom', 'Zoom'),
    ('stretch', 'Stretch'),
  ];

  Future<void> _pickAspect() async {
    final picked = await _pick<String>(
      title: 'Default aspect ratio',
      options: _aspectOptions,
      current: _prefs.defaultAspect,
    );
    if (picked == null) return;
    await _prefs.setDefaultAspect(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickOrientation() async {
    final picked = await _pick<String>(
      title: context.l10n.orientationLock,
      options: _orientationOptions,
      current: _prefs.playerOrientation,
    );
    if (picked == null) return;
    await _prefs.setPlayerOrientation(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickCloseConfirmation() async {
    final l10n = context.l10n;
    final picked = await _pick<String>(
      title: l10n.closeConfirmation,
      options: closeConfirmPickerOptions(l10n),
      current: _prefs.closeConfirmation,
    );
    if (picked == null) return;
    await _prefs.setCloseConfirmation(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickSeekSecondsForTV() async {
    final picked = await _pick<int>(
      title: context.l10n.seekButtonDuration,
      options: _skipOptions,
      current: _prefs.tvSeekSeconds,
    );
    if (picked == null) return;
    await _prefs.setTvSeekSeconds(picked);
    if (mounted) setState(() {});
  }

  // TV picker options for MegaSkip duration (the phone uses the inline slider).
  static const List<(int, String)> _megaSkipDurationOptions = [
    (10, '10s'),
    (15, '15s'),
    (30, '30s'),
    (60, '60s'),
    (85, '85s'),
    (90, '90s'),
    (120, '120s'),
    (180, '180s'),
  ];

  Future<void> _pickMegaSkipDuration() async {
    final picked = await _pick<int>(
      title: context.l10n.megaSkipDuration,
      options: _megaSkipDurationOptions,
      current: _prefs.megaSkipSeconds,
    );
    if (picked == null) return;
    await _prefs.setMegaSkipSeconds(picked);
    if (mounted) setState(() {});
  }

  /// Default player picker: Built-in + any installed external players. Streams
  /// then open in the chosen app instead of the in-app player.
  Future<void> _pickPlayer() async {
    final players = await ExternalPlayer().installed();
    if (!mounted) return;
    // Already known-first from the native side. The ones past the known block
    // still play — header-gated streams included, since those route through the
    // local proxy for any player that isn't MX/Just — but we don't know which
    // extras they read, so external subtitles and the resume position may be
    // dropped. Flagged rather than hidden: it's a real caveat, not a blocker.
    final androidPlayerLabel = context.l10n.androidPlayer;
    // Android first (the default), mpv second, then external apps.
    final options = <(String, String)>[
      (PlaybackPrefs.androidPlayerId, androidPlayerLabel),
      ('', context.l10n.mpvPlayer),
      for (final p in players)
        (
          p.package,
          p.known ? p.label : '${p.label}${context.l10n.noSubsResumeSuffix}',
        ),
    ];
    if (players.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.noOtherVideoAppsFound)),
      );
    }
    final picked = await _pick<String>(
      title: context.l10n.defaultPlayer,
      options: options,
      current: _prefs.externalPlayerPackage,
    );
    if (picked == null) return;
    // From `players`, not `options` — the option label carries the "no headers"
    // hint, which belongs in the picker but not in the saved name shown on the
    // settings row afterwards.
    final match = players.where((p) => p.package == picked);
    final label = picked == PlaybackPrefs.androidPlayerId
        ? androidPlayerLabel
        : match.isEmpty
        ? ''
        : match.first.label;
    await _prefs.setExternalPlayer(picked, picked.isEmpty ? '' : label);
    if (mounted) setState(() {});
  }

  /// A boolean row rendered as a [SwitchListTile.adaptive] styled to sit
  /// inside a [SettingsCard] alongside the [SettingsTile] picker rows.
  /// Performance mode forces these to the cheap look, so the control is shown
  /// but can't be changed until the mode is turned off.
  Widget _lockedByPerformance(Widget child) => PerformancePrefs.enabled
      ? Opacity(opacity: 0.45, child: AbsorbPointer(child: child))
      : child;

  Widget _playerAppearancePicker({
    required String title,
    String? help,
    required String value,
    required Map<String, String> options,
    required Future<void> Function(String) save,
  }) => SettingsSearchTarget.reveal(
    context,
    title,
    (_) => ListTile(
      title: Text(title),
      subtitle: help == null ? null : Text(help),
      trailing: DropdownButton<String>(
        value: value,
        items: [
          for (final option in options.entries)
            DropdownMenuItem(value: option.key, child: Text(option.value)),
        ],
        onChanged: (value) async {
          if (value == null) return;
          await save(value);
          if (mounted) setState(() {});
        },
      ),
    ),
  );

  Future<void> _pickNextEpisodeCountdown() async {
    final l10n = context.l10n;
    final picked = await _pick<int>(
      title: l10n.nextEpisodeCountdown,
      options: [
        for (
          var seconds = PlaybackPrefs.nextEpisodeCountdownMin;
          seconds <= PlaybackPrefs.nextEpisodeCountdownMax;
          seconds++
        )
          (seconds, l10n.secondsShort(seconds)),
      ],
      current: _prefs.nextEpisodeCountdownSeconds,
    );
    if (picked == null) return;
    await _prefs.setNextEpisodeCountdownSeconds(picked);
    if (mounted) setState(() {});
  }

  Widget _nextEpisodeCountdownRow() {
    double val = _prefs.nextEpisodeCountdownSeconds.toDouble();
    final slider = StatefulBuilder(
      builder: (context, setLocal) => widget.mobilePage != null
          ? SettingsSlider(
              title: context.l10n.nextEpisodeCountdown,
              value: val,
              min: PlaybackPrefs.nextEpisodeCountdownMin.toDouble(),
              max: PlaybackPrefs.nextEpisodeCountdownMax.toDouble(),
              divisions:
                  PlaybackPrefs.nextEpisodeCountdownMax -
                  PlaybackPrefs.nextEpisodeCountdownMin,
              step: 1,
              format: (value) => context.l10n.secondsShort(value.round()),
              onChanged: (value) => setLocal(() => val = value),
              onChangeEnd: (value) async {
                await _prefs.setNextEpisodeCountdownSeconds(value.round());
                if (mounted) setState(() {});
              },
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.timer_outlined,
                        color: AppColors.textSecondary,
                        size: 22,
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          context.l10n.nextEpisodeCountdown,
                          style: AppText.headline.copyWith(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.w500,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      Text(
                        context.l10n.secondsShort(val.round()),
                        style: AppText.headline.copyWith(
                          color: AppColors.accent,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Text(
                        '${PlaybackPrefs.nextEpisodeCountdownMin}',
                        style: AppText.caption,
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: AppColors.accent,
                            thumbColor: AppColors.accent,
                            inactiveTrackColor: AppColors.textSecondary
                                .withValues(alpha: 0.3),
                            overlayColor: AppColors.accent.withValues(
                              alpha: 0.2,
                            ),
                          ),
                          child: Slider(
                            min: PlaybackPrefs.nextEpisodeCountdownMin
                                .toDouble(),
                            max: PlaybackPrefs.nextEpisodeCountdownMax
                                .toDouble(),
                            divisions:
                                PlaybackPrefs.nextEpisodeCountdownMax -
                                PlaybackPrefs.nextEpisodeCountdownMin,
                            value: val,
                            label: context.l10n.secondsShort(val.round()),
                            onChanged: (v) => setLocal(() => val = v),
                            onChangeEnd: (v) async {
                              await _prefs.setNextEpisodeCountdownSeconds(
                                v.round(),
                              );
                              if (mounted) setState(() {});
                            },
                          ),
                        ),
                      ),
                      Text(
                        '${PlaybackPrefs.nextEpisodeCountdownMax}',
                        style: AppText.caption,
                      ),
                    ],
                  ),
                ],
              ),
            ),
    );
    return SettingsSearchTarget.reveal(
      context,
      context.l10n.nextEpisodeCountdown,
      (_) => slider,
    );
  }

  Widget _toggleRow({
    required IconData icon,
    required String title,
    required bool value,
    required ValueChanged<bool> onChanged,
    String? subtitle,
  }) {
    // A SettingsTile with a trailing Switch — identical geometry (icon inset,
    // size, gap, right padding) to every other row, so icons and labels line up
    // in one clean column. subtitleMaxLines:null lets long descriptions wrap.
    return SettingsTile(
      icon: icon,
      title: title,
      subtitle: subtitle,
      subtitleMaxLines: null,
      onTap: () => onChanged(!value),
      trailing: Switch.adaptive(
        value: value,
        onChanged: onChanged,
        activeThumbColor: widget.mobilePage == null ? AppColors.accent : null,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }

  /// MegaSkip jump-size slider (5–180s), shown under the MegaSkip toggle. Holds
  /// the value locally while dragging (smooth, no per-tick Hive writes) and
  /// persists on release.
  Widget _megaSkipDurationRow() {
    double val = _prefs.megaSkipSeconds.toDouble();
    final slider = StatefulBuilder(
      builder: (context, setLocal) => widget.mobilePage != null
          ? SettingsSlider(
              title: context.l10n.megaSkipDuration,
              value: val,
              min: PlaybackPrefs.megaSkipMin.toDouble(),
              max: PlaybackPrefs.megaSkipMax.toDouble(),
              divisions: PlaybackPrefs.megaSkipMax - PlaybackPrefs.megaSkipMin,
              step: 1,
              format: (value) => context.l10n.secondsShort(value.round()),
              onChanged: (value) => setLocal(() => val = value),
              onChangeEnd: (value) async {
                await _prefs.setMegaSkipSeconds(value.round());
                if (mounted) setState(() {});
              },
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.timer_outlined,
                        color: AppColors.textSecondary,
                        size: 22,
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          context.l10n.megaSkipDuration,
                          style: AppText.headline.copyWith(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.w500,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      Text(
                        context.l10n.secondsShort(val.round()),
                        style: AppText.headline.copyWith(
                          color: AppColors.accent,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Text(
                        '${PlaybackPrefs.megaSkipMin}',
                        style: AppText.caption,
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: AppColors.accent,
                            thumbColor: AppColors.accent,
                            inactiveTrackColor: AppColors.textSecondary
                                .withValues(alpha: 0.3),
                            overlayColor: AppColors.accent.withValues(
                              alpha: 0.2,
                            ),
                          ),
                          child: Slider(
                            min: PlaybackPrefs.megaSkipMin.toDouble(),
                            max: PlaybackPrefs.megaSkipMax.toDouble(),
                            divisions:
                                PlaybackPrefs.megaSkipMax -
                                PlaybackPrefs.megaSkipMin,
                            value: val,
                            label: context.l10n.secondsShort(val.round()),
                            onChanged: (v) => setLocal(() => val = v),
                            onChangeEnd: (v) async {
                              await _prefs.setMegaSkipSeconds(v.round());
                              if (mounted) setState(() {});
                            },
                          ),
                        ),
                      ),
                      Text(
                        '${PlaybackPrefs.megaSkipMax}',
                        style: AppText.caption,
                      ),
                    ],
                  ),
                ],
              ),
            ),
    );
    return SettingsSearchTarget.reveal(
      context,
      context.l10n.megaSkipDuration,
      (_) => slider,
    );
  }

  List<Widget> _mobileSections(
    BuildContext context,
    SettingsPageId page,
    List<Widget> legacyGroups,
  ) {
    final l = context.l10n;
    final sections = SettingsPageSections(legacyGroups);
    return switch (page) {
      SettingsPageId.playback => sections.buildSections([
        (
          label: l.qualityAndAudio,
          ids: const [
            'defaultQuality',
            'defaultAudioAnimeSubDub',
            'defaultSpeed',
          ],
          id: 'qualityAndAudio',
        ),
        (
          label: l.playback,
          ids: const [
            'resumePlayback',
            'askBeforeJumping',
            'autoAddToMyList',
            'autoTrack',
            'closeConfirmation',
            'keepScreenOn',
            'settingsContentWarnings',
          ],
          id: 'playback',
        ),
        (
          label: l.settingsEpisodeTransitions,
          ids: const [
            'autoplayNextEpisode',
            'showNextEpisodePopup',
            'nextEpisodeCountdown',
          ],
          id: 'settingsEpisodeTransitions',
        ),
        (
          label: l.settingsAutoSkip,
          ids: const [
            'autoSkipFillerEpisodes',
            'skipIntroButton',
            'autoSkipOpening',
            'autoSkipRecap',
            'autoSkipEnding',
          ],
          id: 'settingsAutoSkip',
        ),
        (
          label: l.display,
          ids: const [
            'autoplayTrailer',
            'playTrailersInHD',
            'inAppMiniPlayer',
            'autoPictureInPicture',
          ],
          id: 'display',
        ),
      ]),
      SettingsPageId.playerAppearance => sections.buildSections([
        (
          label: l.display,
          ids: const [
            'playerUiStyle',
            'playerGlassBlur',
            'seekbarStyle',
            'playerControls',
            'portraitVideoEdgeToEdge',
            'playerRespectNotch',
            'playerSheetSide',
            'ambientPlayer',
            'ambientLandscape',
            'defaultAspect',
            'orientationLock',
          ],
          id: 'display',
        ),
        (
          label: l.playerInfoOverlay,
          ids: const ['playerInfoOverlay', 'showQualityLabel'],
          id: 'playerInfoOverlay',
        ),
      ]),
      SettingsPageId.playerGestures => sections.buildSections([
        (
          label: l.sectionGestures,
          ids: const [
            'doubleTapSkip',
            'gestureControls',
            'swipeToSeek',
            'holdFor2Speed',
          ],
          id: 'sectionGestures',
        ),
        (
          label: l.sectionPlayer,
          ids: const [
            'megaskipButton',
            'megaSkipDuration',
            'seekButtonDuration',
          ],
          id: 'sectionPlayer',
        ),
      ]),
      SettingsPageId.subtitles => sections.buildSections([
        (
          label: l.subtitleStyle,
          ids: const ['subtitleStyle', 'styledSubtitlesLibass'],
          id: 'subtitleStyle',
        ),
        (
          label: l.languages,
          ids: const [
            'subtitleLanguage',
            'autoTranslateSubtitles',
            'translateSubtitlesTo',
          ],
          id: 'languages',
        ),
        (
          label: l.downloads,
          ids: const [
            'opensubtitlesAPIKey',
            'subdlAPIKey',
            'autoDownloadSubtitles',
          ],
          id: 'downloads',
        ),
      ]),
      SettingsPageId.playerEngine => sections.buildSections([
        (
          label: l.sectionPlayer,
          ids: const [
            'defaultPlayer',
            'autoPlayerFallback',
            'serverFailToast',
            'videoDecoder',
            'videoRenderer',
            'smoothMotion',
          ],
          id: 'sectionPlayer',
        ),
        (
          label: l.anime4kEnhancement,
          ids: const [
            'animeUpscale',
            'animeSharpen',
            'animeSharpenMode',
            'anime4kEnhancement',
            'anime4kGPUTier',
          ],
          id: 'anime4kEnhancement',
        ),
        (
          label: l.sectionCache,
          ids: const ['bufferAndCache', 'clearImageVideoCache'],
          id: 'sectionCache',
        ),
      ]),
      _ => legacyGroups,
    };
  }

  @override
  Widget build(BuildContext context) {
    final legacyGroups = <Widget>[
      // ── Quality & audio ─────────────────────────────────────────────
      SettingsSectionLabel(context.l10n.qualityAndAudio),
      SettingsCard(
        children: [
          SettingsAnchoredRow(
            id: 'defaultQuality',
            child: SettingsTile(
              autofocus: true,
              subtitleIsValue: true,
              tvHelp: 'Picked first when a video has more than one quality',
              icon: Icons.high_quality_outlined,
              title: context.l10n.defaultQuality,
              subtitle: _labelFor(
                _qualityOptions,
                _prefs.defaultQuality,
                _prefs.defaultQuality,
              ),
              onTap: _pickQuality,
            ),
          ),
          SettingsAnchoredRow(
            id: 'defaultAudioAnimeSubDub',
            child: SettingsTile(
              subtitleIsValue: true,
              tvHelp: 'Used for anime that has both',
              icon: Icons.translate_rounded,
              title: context.l10n.defaultAudioAnimeSubDub,
              subtitle: _labelFor(
                _audioOptions,
                _prefs.defaultCategory,
                _prefs.defaultCategory,
              ),
              onTap: _pickAudio,
            ),
          ),
          SettingsAnchoredRow(
            id: 'defaultSpeed',
            child: SettingsTile(
              subtitleIsValue: true,
              tvHelp: 'Every video starts at this speed',
              icon: Icons.speed_outlined,
              title: context.l10n.defaultSpeed,
              subtitle: _labelFor(
                _speedOptions,
                _prefs.defaultSpeed,
                '${_prefs.defaultSpeed}x',
              ),
              onTap: _pickSpeed,
            ),
          ),
          // Video decoder + Anime4K are mpv-renderer-only — the native TV
          // player (ExoPlayer) ignores them, so hide them on TV.
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'videoDecoder',
              child: SettingsTile(
                icon: Icons.memory_outlined,
                title: context.l10n.videoDecoder,
                subtitle: _labelFor(
                  videoDecoderOptions(context.l10n),
                  _prefs.videoDecoder,
                  context.l10n.decoderHardwareRecommended,
                ),
                onTap: _pickDecoder,
              ),
            ),
          // Escape hatch for black video with working audio — see
          // _rendererOptions. Takes effect on the next player open (mpv
          // can't swap its video output on a live player).
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'videoRenderer',
              child: SettingsTile(
                icon: Icons.display_settings_outlined,
                title: context.l10n.videoRenderer,
                subtitle: _labelFor(
                  videoRendererOptions(context.l10n),
                  _prefs.videoOutput,
                  context.l10n.rendererAutoRecommended,
                ),
                onTap: _pickRenderer,
              ),
            ),
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'smoothMotion',
              child: _toggleRow(
                icon: Icons.animation_rounded,
                title: context.l10n.smoothMotion,
                subtitle: context.l10n.smoothMotionSubtitle,
                value: _prefs.smoothMotion,
                onChanged: (value) async {
                  await _prefs.setSmoothMotion(value);
                  if (mounted) setState(() {});
                },
              ),
            ),
          // Anime4K on Android: two switches and a sharpen level.
          if (Platform.isAndroid && !sl<AppMode>().isTv) ...[
            SettingsAnchoredRow(
              id: 'animeUpscale',
              child: _toggleRow(
                icon: Icons.auto_awesome_outlined,
                title: context.l10n.animeUpscale,
                subtitle: context.l10n.animeUpscaleDescription,
                value: _prefs.animeUpscale,
                onChanged: (value) async {
                  await _prefs.setAnimeUpscale(value);
                  if (mounted) setState(() {});
                },
              ),
            ),
            SettingsAnchoredRow(
              id: 'animeSharpen',
              child: _toggleRow(
                icon: Icons.brush_outlined,
                title: context.l10n.animeSharpen,
                subtitle: context.l10n.animeSharpenDescription,
                value: _prefs.animeSharpen,
                onChanged: (value) async {
                  await _prefs.setAnimeSharpen(value);
                  if (mounted) setState(() {});
                },
              ),
            ),
            if (_prefs.animeSharpen)
              SettingsAnchoredRow(
                id: 'animeSharpenMode',
                child: SettingsTile(
                  icon: Icons.speed_outlined,
                  title: context.l10n.animeSharpenMode,
                  subtitle: _labelFor(
                    animeSharpenModeOptions(context.l10n),
                    _prefs.animeSharpenMode,
                    context.l10n.animeSharpenQuality,
                  ),
                  onTap: _pickSharpenMode,
                ),
              ),
          ],
          // Elsewhere: styles downloaded on demand. Anime-tuned; may
          // over-sharpen live action.
          if (!Platform.isAndroid && !sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'anime4kEnhancement',
              child: SettingsTile(
                icon: Icons.auto_awesome_outlined,
                title: context.l10n.anime4kEnhancement,
                subtitle: _shaderDownloading
                    ? context.l10n.downloadingPercent(
                        (_shaderProgress * 100).round(),
                      )
                    : (!_shadersReady
                          ? context.l10n.tapToDownloadShaders
                          : shaderStylePickerLabel(
                              context.l10n,
                              _prefs.videoShaderStyle,
                            )),
                trailing: _shaderDownloading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
                onTap: _shaderDownloading
                    ? null
                    : (!_shadersReady ? _downloadShaders : _pickShaderStyle),
              ),
            ),
          if (!Platform.isAndroid &&
              !sl<AppMode>().isTv &&
              _shadersReady &&
              _prefs.videoShaderStyle != 'off')
            SettingsAnchoredRow(
              id: 'anime4kGPUTier',
              child: SettingsTile(
                icon: Icons.speed_outlined,
                title: context.l10n.anime4kGPUTier,
                subtitle: shaderTierPickerLabel(
                  context.l10n,
                  _prefs.videoShaderTier,
                ),
                onTap: _pickShaderTier,
              ),
            ),
        ],
      ),

      // ── Player (external app handoff — Android) ─────────────────────
      // External-player handoff is phone-only; the TV plays in its own
      // native player, so hide this whole section on TV.
      if (Platform.isAndroid && !sl<AppMode>().isTv) ...[
        SettingsSectionLabel(context.l10n.sectionPlayer),
        SettingsCard(
          children: [
            SettingsAnchoredRow(
              id: 'defaultPlayer',
              child: SettingsTile(
                subtitleIsValue: true,
                tvHelp: 'The app that opens your videos',
                icon: Icons.smart_display_outlined,
                title: context.l10n.defaultPlayer,
                subtitle:
                    _prefs.externalPlayerPackage ==
                        PlaybackPrefs.androidPlayerId
                    ? context.l10n.androidPlayer
                    : _prefs.externalPlayerPackage.isEmpty
                    ? context.l10n.mpvPlayer
                    : (_prefs.externalPlayerLabel.isNotEmpty
                          ? _prefs.externalPlayerLabel
                          : context.l10n.externalApp),
                onTap: _pickPlayer,
              ),
            ),
            SettingsAnchoredRow(
              id: 'autoPlayerFallback',
              child: _toggleRow(
                icon: Icons.swap_horiz_rounded,
                title: context.l10n.autoPlayerFallback,
                subtitle: context.l10n.autoPlayerFallbackDescription,
                value: _prefs.autoPlayerFallback,
                onChanged: (value) async {
                  await _prefs.setAutoPlayerFallback(value);
                  if (mounted) setState(() {});
                },
              ),
            ),
            SettingsAnchoredRow(
              id: 'serverFailToast',
              child: _toggleRow(
                icon: Icons.notifications_active_outlined,
                title: context.l10n.serverFailToast,
                subtitle: context.l10n.serverFailToastDescription,
                value: _prefs.serverFailToast,
                onChanged: (value) async {
                  await _prefs.setServerFailToast(value);
                  if (mounted) setState(() {});
                },
              ),
            ),
            SettingsAnchoredRow(
              id: 'playerControls',
              child: Builder(
                builder: (rowContext) => SettingsTile(
                  icon: Icons.tune_rounded,
                  title: context.l10n.playerControls,
                  subtitle: context.l10n.reorderOrHideTheButtonsOnThePlayerBar,
                  onTap: () async {
                    await pushSettingsRoute<void>(
                      context,
                      SettingsContainerExpandRoute<void>(
                        originRect: settingsNavigatorOriginRect(rowContext),
                        builder: (_) => const PlayerControlsScreen(),
                      ),
                    );
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ),
          ],
        ),
      ],

      // ── Playback behaviour ──────────────────────────────────────────
      SettingsSectionLabel(context.l10n.playback),
      SettingsCard(
        children: [
          SettingsAnchoredRow(
            id: 'resumePlayback',
            child: _toggleRow(
              icon: Icons.history_outlined,
              title: context.l10n.resumePlayback,
              subtitle: context.l10n.continueFromWhereYouLeftOff,
              value: _prefs.autoResume,
              onChanged: (v) async {
                await _prefs.setAutoResume(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'askBeforeJumping',
            child: _toggleRow(
              icon: Icons.visibility_outlined,
              title: context.l10n.askBeforeJumping,
              subtitle: context.l10n.askBeforeJumpingSubtitle,
              value: _prefs.askOnJump,
              onChanged: (v) async {
                await _prefs.setAskOnJump(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'autoAddToMyList',
            child: _toggleRow(
              icon: Icons.playlist_add_check_rounded,
              title: context.l10n.autoAddToMyList,
              subtitle: context.l10n.addATitleToMyListWhenYouStartWatchingIt,
              value: _prefs.autoAddToMyList,
              onChanged: (v) async {
                await _prefs.setAutoAddToMyList(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'autoTrack',
            child: _toggleRow(
              icon: Icons.sync_rounded,
              title: context.l10n.autoTrack,
              subtitle: context.l10n.autoTrackSubtitle,
              value: _prefs.autoTrack,
              onChanged: (v) async {
                await _prefs.setAutoTrack(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'closeConfirmation',
            child: SettingsTile(
              subtitleIsValue: true,
              tvHelp: 'What happens when you press Back in a video',
              icon: Icons.exit_to_app_outlined,
              title: context.l10n.closeConfirmation,
              subtitle: switch (_prefs.closeConfirmation) {
                'confirm' => context.l10n.closeConfirmationAsk,
                'direct' => context.l10n.closeConfirmationDirect,
                _ => context.l10n.closeConfirmationDoubleBack,
              },
              onTap: _pickCloseConfirmation,
            ),
          ),
          SettingsAnchoredRow(
            id: 'autoplayNextEpisode',
            child: _toggleRow(
              icon: Icons.skip_next_outlined,
              title: context.l10n.autoplayNextEpisode,
              value: _prefs.autoplayNext,
              onChanged: (v) async {
                await _prefs.setAutoplayNext(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'showNextEpisodePopup',
            child: _toggleRow(
              icon: Icons.picture_in_picture_alt_rounded,
              title: context.l10n.showNextEpisodePopup,
              subtitle: context.l10n.showNextEpisodePopupDescription,
              value: _prefs.showNextEpisodePopup,
              onChanged: (v) async {
                await _prefs.setShowNextEpisodePopup(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          if (_prefs.showNextEpisodePopup)
            SettingsAnchoredRow(
              id: 'nextEpisodeCountdown',
              child: sl<AppMode>().isTv
                  ? SettingsTile(
                      subtitleIsValue: true,
                      tvHelp: 'How long the popup waits',
                      icon: Icons.timer_outlined,
                      title: context.l10n.nextEpisodeCountdown,
                      subtitle: context.l10n.secondsShort(
                        _prefs.nextEpisodeCountdownSeconds,
                      ),
                      onTap: _pickNextEpisodeCountdown,
                    )
                  : _nextEpisodeCountdownRow(),
            ),
          SettingsAnchoredRow(
            id: 'autoSkipFillerEpisodes',
            child: _toggleRow(
              icon: Icons.fast_forward_outlined,
              title: context.l10n.autoSkipFillerEpisodes,
              subtitle: context.l10n.autoSkipFillerSubtitle,
              value: _prefs.autoSkipFiller,
              onChanged: (v) async {
                await _prefs.setAutoSkipFiller(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'autoplayTrailer',
            child: _toggleRow(
              icon: Icons.movie_outlined,
              title: context.l10n.autoplayTrailer,
              subtitle: context.l10n.playATitleSTrailerOnItsDetailPage,
              value: _prefs.autoplayTrailer,
              onChanged: (v) async {
                await _prefs.setAutoplayTrailer(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'playTrailersInHD',
            child: _toggleRow(
              icon: Icons.high_quality_outlined,
              title: context.l10n.playTrailersInHD,
              subtitle: context.l10n.playTrailersInHDSubtitle,
              value: _prefs.trailerHd,
              onChanged: (v) async {
                await _prefs.setTrailerHd(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'skipIntroButton',
            child: _toggleRow(
              icon: Icons.fast_forward_outlined,
              title: context.l10n.skipIntroButton,
              subtitle: context.l10n.showSkipOpeningEndingOnAnimeWhenDetected,
              value: _prefs.skipIntro,
              onChanged: (v) async {
                await _prefs.setSkipIntro(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'settingsContentWarnings',
            child: _toggleRow(
              icon: Icons.shield_outlined,
              title: widget.mobilePage == null
                  ? 'Content warnings'
                  : context.l10n.settingsContentWarnings,
              subtitle: widget.mobilePage != null
                  ? context.l10n.settingsContentWarningsDescription
                  : 'A short card (violence, profanity…) when a movie or show starts. Asks a free community site, using only the title’s IMDb id',
              value: _prefs.parentalGuide,
              onChanged: (v) async {
                await _prefs.setParentalGuide(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'autoSkipOpening',
            child: _toggleRow(
              icon: Icons.fast_forward_rounded,
              title: context.l10n.autoSkipOpening,
              subtitle: context.l10n.jumpPastTheOPOnItsOwnNoTap,
              value: _prefs.autoSkipOp,
              onChanged: (v) async {
                await _prefs.setAutoSkipOp(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'autoSkipRecap',
            child: _toggleRow(
              icon: Icons.fast_forward_rounded,
              title: context.l10n.autoSkipRecap,
              subtitle: context.l10n.jumpPastThePreviouslyOnRecapNoTap,
              value: _prefs.autoSkipRecap,
              onChanged: (v) async {
                await _prefs.setAutoSkipRecap(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'autoSkipEnding',
            child: _toggleRow(
              icon: Icons.fast_forward_rounded,
              title: context.l10n.autoSkipEnding,
              subtitle: context.l10n.jumpPastTheEDOnItsOwnNoTap,
              value: _prefs.autoSkipEd,
              onChanged: (v) async {
                await _prefs.setAutoSkipEd(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'megaskipButton',
            child: _toggleRow(
              icon: Icons.keyboard_double_arrow_right_rounded,
              title: context.l10n.megaskipButton,
              subtitle: context.l10n.aJumpForwardButtonInThePlayerAnyVideo,
              value: _prefs.megaSkip,
              onChanged: (v) async {
                await _prefs.setMegaSkip(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          // On TV the inline slider traps D-pad focus (↑/↓ change the value
          // instead of moving on), so use a picker row there instead.
          if (_prefs.megaSkip)
            SettingsAnchoredRow(
              id: 'megaSkipDuration',
              child: sl<AppMode>().isTv
                  ? SettingsTile(
                      subtitleIsValue: true,
                      tvHelp: 'How far one press jumps',
                      icon: Icons.timer_outlined,
                      title: context.l10n.megaSkipDuration,
                      subtitle: context.l10n.secondsShort(
                        _prefs.megaSkipSeconds,
                      ),
                      onTap: _pickMegaSkipDuration,
                    )
                  : _megaSkipDurationRow(),
            ),
          if (sl<AppMode>().isTv && !isAppleTv)
            SettingsAnchoredRow(
              id: 'seekButton',
              child: _toggleRow(
                icon: Icons.forward_10,
                title: context.l10n.seekButton,
                subtitle: context.l10n.seekButtonDescription,
                value: _prefs.seekButtons,
                onChanged: (v) async {
                  await _prefs.setSeekButtons(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
          if (_prefs.seekButtons)
            SettingsAnchoredRow(
              id: 'seekButtonDuration',
              child: SettingsTile(
                subtitleIsValue: true,
                tvHelp: 'How far left and right jump',
                icon: Icons.timer_outlined,
                title: context.l10n.seekButtonDuration,
                subtitle: context.l10n.secondsShort(_prefs.tvSeekSeconds),
                onTap: _pickSeekSecondsForTV,
              ),
            ),
          SettingsAnchoredRow(
            id: 'keepScreenOn',
            child: _toggleRow(
              icon: Icons.screen_lock_portrait_outlined,
              title: context.l10n.keepScreenOn,
              value: _prefs.keepScreenOn,
              onChanged: (v) async {
                await _prefs.setKeepScreenOn(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'defaultAspect',
              child: SettingsTile(
                icon: Icons.aspect_ratio_rounded,
                title: 'Default aspect ratio',
                subtitle: _labelFor(
                  _aspectOptions,
                  _prefs.defaultAspect,
                  'Fit',
                ),
                onTap: _pickAspect,
              ),
            ),
          // Orientation also controls the phone player's opening layout.
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'orientationLock',
              child: SettingsTile(
                icon: Icons.screen_rotation,
                title: context.l10n.orientationLock,
                subtitle: _labelFor(
                  _orientationOptions,
                  _prefs.playerOrientation,
                  _prefs.playerOrientation,
                ),
                onTap: _pickOrientation,
              ),
            ),
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'portraitVideoEdgeToEdge',
              child: _toggleRow(
                icon: Icons.width_full_outlined,
                title: context.l10n.portraitVideoEdgeToEdge,
                value: _prefs.portraitVideoEdgeToEdge,
                onChanged: (v) async {
                  await _prefs.setPortraitVideoEdgeToEdge(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'playerRespectNotch',
              child: _toggleRow(
                icon: Icons.stay_current_landscape_outlined,
                title: context.l10n.playerRespectNotch,
                subtitle: context.l10n.playerRespectNotchHelp,
                value: _prefs.playerRespectNotch,
                onChanged: (v) async {
                  await _prefs.setPlayerRespectNotch(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
          // Portrait-only concept — the TV player has no "watch page" for
          // it to sit behind. Both engines (mpv and native) read this.
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'ambientPlayer',
              child: _lockedByPerformance(
                _toggleRow(
                  icon: Icons.gradient_outlined,
                  title: context.l10n.ambientPlayer,
                  subtitle: context.l10n.ambientPlayerDescription,
                  value: _prefs.ambientPlayer,
                  onChanged: (v) async {
                    await _prefs.setAmbientPlayer(v);
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ),
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'ambientLandscape',
              child: _lockedByPerformance(
                _toggleRow(
                  icon: Icons.gradient_outlined,
                  title: 'Ambient in landscape',
                  subtitle: 'Soft glow around the video in fullscreen',
                  value: _prefs.ambientLandscape,
                  onChanged: (v) async {
                    await _prefs.setAmbientLandscape(v);
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ),
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'playerUiStyle',
              child: _lockedByPerformance(
                PlayerUiStylePicker(
                  title: context.l10n.playerUiStyle,
                  currentStyle: _prefs.playerUiStyle,
                  classicLabel: context.l10n.playerUiClassic,
                  glassLabel: context.l10n.playerUiGlassDock,
                  onChanged: (value) async {
                    await _prefs.setPlayerUiStyle(value);
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ),
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'playerGlassBlur',
              child: _lockedByPerformance(
                _playerAppearancePicker(
                  title: context.l10n.playerGlassBlur,
                  help: context.l10n.playerGlassBlurHelp,
                  value: _prefs.playerGlassBlur,
                  options: {
                    PlaybackPrefs.playerGlassOff: context.l10n.off,
                    PlaybackPrefs.playerGlassAuto: context.l10n.auto,
                    PlaybackPrefs.playerGlassLive: context.l10n.playerGlassLive,
                  },
                  save: _prefs.setPlayerGlassBlur,
                ),
              ),
            ),
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'playerSheetSide',
              child: _playerAppearancePicker(
                title: context.l10n.playerSheetSide,
                help: context.l10n.playerSheetSideHelp,
                value: _prefs.playerSheetSide,
                options: {
                  PlaybackPrefs.playerSheetBottom: context.l10n.sheetSideBottom,
                  PlaybackPrefs.playerSheetLeft: context.l10n.sheetSideLeft,
                  PlaybackPrefs.playerSheetRight: context.l10n.sheetSideRight,
                },
                save: _prefs.setPlayerSheetSide,
              ),
            ),
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'seekbarStyle',
              child: _lockedByPerformance(
                SeekbarStylePicker(
                  title: context.l10n.seekbarStyle,
                  currentStyle: _prefs.seekbarStyle,
                  wavyLabel: context.l10n.seekbarStyleWavy,
                  normalLabel: context.l10n.seekbarStyleNormal,
                  onChanged: (value) async {
                    await _prefs.setSeekbarStyle(value);
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ),
          if (sl<AppMode>().isTv && !isAppleTv)
            SettingsAnchoredRow(
              id: 'nativeTVPlayer',
              child: _toggleRow(
                icon: Icons.tv_outlined,
                title: context.l10n.nativeTVPlayer,
                subtitle: context.l10n.nativeTvPlayerSubtitle,
                value: _prefs.nativeTvPlayer,
                onChanged: (v) async {
                  await _prefs.setNativeTvPlayer(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
          if (sl<AppMode>().isTv && !isAppleTv && _prefs.nativeTvPlayer)
            SettingsAnchoredRow(
              id: 'tvDecoderMode',
              child: SettingsTile(
                subtitleIsValue: true,
                tvHelp: 'Change this only if videos fail to play',
                icon: Icons.surround_sound_outlined,
                title: context.l10n.tvDecoderMode,
                subtitle: _tvDecoderModeLabel(
                  _prefs.tvDecoderMode,
                  context.l10n,
                ),
                onTap: _pickTvDecoderMode,
              ),
            ),
          if ((Platform.isAndroid || Platform.isIOS) && !sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'inAppMiniPlayer',
              child: _toggleRow(
                icon: Icons.close_fullscreen_rounded,
                title: context.l10n.inAppMiniPlayer,
                subtitle: context.l10n.inAppMiniPlayerSubtitle,
                value: _prefs.inAppMiniPlayer,
                onChanged: (value) async {
                  await _prefs.setInAppMiniPlayer(value);
                  if (!value) dockedPlayer.value?.onClose();
                  if (mounted) setState(() {});
                },
              ),
            ),
          if (Platform.isAndroid && !sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'autoPictureInPicture',
              child: _toggleRow(
                icon: Icons.picture_in_picture_alt_outlined,
                title: context.l10n.autoPictureInPicture,
                subtitle:
                    context.l10n.shrinkToAFloatingWindowWhenYouLeaveTheApp,
                value: _prefs.autoPip,
                onChanged: (v) async {
                  await _prefs.setAutoPip(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
          SettingsAnchoredRow(
            id: 'playerInfoOverlay',
            child: SettingsTile(
              subtitleIsValue: true,
              tvHelp: 'Pick the details shown over the video',
              icon: Icons.info_outline_rounded,
              title: context.l10n.playerInfoOverlay,
              subtitle: _prefs.playerInfoFields.isEmpty
                  ? context.l10n.playerInfoOff
                  : context.l10n.playerInfoFieldsCount(
                      _prefs.playerInfoFields.length,
                    ),
              onTap: _pickPlayerInfo,
            ),
          ),
          SettingsAnchoredRow(
            id: 'showQualityLabel',
            child: _toggleRow(
              icon: Icons.high_quality_outlined,
              title: context.l10n.showQualityLabel,
              subtitle: context.l10n.plainQualityTextEG1080pOnTheTopBarRight,
              value: _prefs.alwaysShowQuality,
              onChanged: (v) async {
                await _prefs.setAlwaysShowQuality(v);
                if (mounted) setState(() {});
              },
            ),
          ),
        ],
      ),

      // ── Gestures (touch-only — hidden on TV) ────────────────────────
      if (!sl<AppMode>().isTv) ...[
        SettingsSectionLabel(context.l10n.sectionGestures),
        SettingsCard(
          children: [
            SettingsAnchoredRow(
              id: 'doubleTapSkip',
              child: SettingsTile(
                icon: Icons.touch_app_outlined,
                title: context.l10n.doubleTapSkip,
                subtitle: _labelFor(
                  _skipOptions,
                  _prefs.doubleTapSeconds,
                  '${_prefs.doubleTapSeconds}s',
                ),
                onTap: _pickSkip,
              ),
            ),
            SettingsAnchoredRow(
              id: 'gestureControls',
              child: _toggleRow(
                icon: Icons.swipe_outlined,
                title: context.l10n.gestureControls,
                subtitle: context.l10n.swipeLeftForBrightnessRightForVolume,
                value: _prefs.gestureControls,
                onChanged: (v) async {
                  await _prefs.setGestureControls(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
            SettingsAnchoredRow(
              id: 'swipeToSeek',
              child: _toggleRow(
                icon: Icons.swap_horiz_rounded,
                title: context.l10n.swipeToSeek,
                subtitle: context.l10n.dragLeftOrRightAcrossTheVideoToScrub,
                value: _prefs.swipeSeek,
                onChanged: (v) async {
                  await _prefs.setSwipeSeek(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
            SettingsAnchoredRow(
              id: 'holdFor2Speed',
              child: _toggleRow(
                icon: Icons.fast_forward_rounded,
                title: context.l10n.holdFor2Speed,
                subtitle: context.l10n.longPressTheVideoToPlayAt2WhileHeld,
                value: _prefs.holdSpeed,
                onChanged: (v) async {
                  await _prefs.setHoldSpeed(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
          ],
        ),
      ],

      // ── Cache (buffering + clear) ───────────────────────────────────
      SettingsSectionLabel(context.l10n.sectionCache),
      SettingsCard(
        children: [
          SettingsAnchoredRow(
            id: 'bufferAndCache',
            child: Builder(
              builder: (rowContext) => SettingsTile(
                icon: Icons.tune_rounded,
                title: context.l10n.bufferAndCache,
                subtitle: context.l10n.bufferAndCacheSummary,
                onTap: () async {
                  final panel = TvSettingsPanel.maybeOf(context);
                  if (panel != null) {
                    return panel.open(
                      const BufferCacheScreen(showCaches: false),
                    );
                  }
                  await pushSettingsRoute<void>(
                    context,
                    SettingsContainerExpandRoute<void>(
                      originRect: settingsNavigatorOriginRect(rowContext),
                      builder: (_) => BufferCacheScreen(
                        showCaches: Platform.isAndroid && !sl<AppMode>().isTv,
                      ),
                    ),
                  );
                  if (mounted) setState(() {});
                },
              ),
            ),
          ),
          SettingsAnchoredRow(
            id: 'clearImageVideoCache',
            child: SettingsTile(
              subtitleIsValue: true,
              tvHelp:
                  'Removes saved images and temporary files. They load again when needed',
              icon: Icons.delete_outline_rounded,
              title: context.l10n.clearImageVideoCache,
              subtitle: MediaCache.formatBytes(_cacheBytes),
              onTap: _clearCache,
            ),
          ),
        ],
      ),

      // ── Subtitles ───────────────────────────────────────────────────
      SettingsSectionLabel(context.l10n.subtitles),
      SettingsCard(
        children: [
          // libass is the mpv renderer's .ass styling — the native TV
          // player styles subtitles via ExoPlayer instead, so hide on TV.
          if (!sl<AppMode>().isTv)
            SettingsAnchoredRow(
              id: 'styledSubtitlesLibass',
              child: _toggleRow(
                icon: Icons.subtitles_outlined,
                title: context.l10n.styledSubtitlesLibass,
                subtitle: context.l10n.styledSubtitlesLibassSubtitlePlayback,
                value: _prefs.styledSubtitles,
                onChanged: (v) async {
                  await _prefs.setStyledSubtitles(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
          SettingsAnchoredRow(
            id: 'subtitleStyle',
            child: SettingsTile(
              icon: Icons.text_fields_rounded,
              title: context.l10n.subtitleStyle,
              subtitle: context.l10n.subtitleStyleSubtitle,
              onTap: () {
                final panel = TvSettingsPanel.maybeOf(context);
                if (panel != null) {
                  panel.open(const SubtitleStyleSettingsScreen());
                  return;
                }
                openSubtitleStyleSheet(context, null, () {
                  if (mounted) setState(() {});
                });
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'opensubtitlesAPIKey',
            child: SettingsTile(
              icon: Icons.vpn_key_outlined,
              title: context.l10n.opensubtitlesAPIKey,
              subtitle: _prefs.subtitleApiKey.trim().isEmpty
                  ? context.l10n.requiredForOnlineSubtitleSearch
                  : context.l10n.keySavedOnlineSearchEnabled,
              onTap: _editSubtitleApiKey,
            ),
          ),
          SettingsAnchoredRow(
            id: 'subdlAPIKey',
            child: SettingsTile(
              icon: Icons.vpn_key_outlined,
              title: 'SubDL API key',
              subtitle: _prefs.subDlApiKey.trim().isEmpty
                  ? 'Required for SubDL search in the player'
                  : 'Key saved — SubDL search enabled',
              onTap: _editSubDlApiKey,
            ),
          ),
          SettingsAnchoredRow(
            id: 'subtitleLanguage',
            child: SettingsTile(
              subtitleIsValue: true,
              tvHelp: 'Turned on by itself when a video has it',
              icon: Icons.language_outlined,
              title: context.l10n.subtitleLanguage,
              subtitle: () {
                final p = _prefs.subtitlePreference;
                if (p.isEmpty) return context.l10n.auto;
                if (p == 'off') return context.l10n.off;
                return languageByPref(p)?.name ?? p.toUpperCase();
              }(),
              onTap: _pickSubtitleLanguage,
            ),
          ),
          SettingsAnchoredRow(
            id: 'autoDownloadSubtitles',
            child: _toggleRow(
              icon: Icons.download_outlined,
              title: context.l10n.autoDownloadSubtitles,
              subtitle: context.l10n.whenTheSourceHasNoSubtitleInYourLanguage,
              value: _prefs.autoDownloadSubtitles,
              onChanged: (v) async {
                await _prefs.setAutoDownloadSubtitles(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'autoTranslateSubtitles',
            child: _toggleRow(
              icon: Icons.translate_outlined,
              title: context.l10n.autoTranslateSubtitles,
              subtitle: context
                  .l10n
                  .translateToYourLanguageOnPlayWhenTheSourceHasNone,
              value: _prefs.autoTranslateSubtitles,
              onChanged: (v) async {
                await _prefs.setAutoTranslateSubtitles(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          if (_prefs.autoTranslateSubtitles)
            SettingsAnchoredRow(
              id: 'translateSubtitlesTo',
              child: SettingsTile(
                subtitleIsValue: true,
                tvHelp: 'The language subtitles are translated into',
                icon: Icons.g_translate_outlined,
                title: context.l10n.translateSubtitlesTo,
                subtitle: _prefs.translateSubtitleTo.isEmpty
                    ? context.l10n.pickALanguage
                    : (languageByPref(_prefs.translateSubtitleTo)?.name ??
                          _prefs.translateSubtitleTo.toUpperCase()),
                onTap: _pickTranslateLanguage,
              ),
            ),
        ],
      ),
    ];
    final part = widget.tvPart;
    if (part != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _tvPlaybackRows(context.l10n, part, legacyGroups),
      );
    }
    final page = useMobileSettings ? widget.mobilePage : null;
    final body = SettingsSearchList(
      clipBehavior: sl<AppMode>().isTv ? Clip.none : Clip.hardEdge,
      padding: const EdgeInsets.only(top: 4, bottom: 28),
      children: page == null
          ? legacyGroups
          : _mobileSections(context, page, legacyGroups),
    );
    if (page == null) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: floatingGlassPageAppBar(
          settingsAppBar(context.l10n.playback),
          keepBottom: false,
        ),
        body: body,
      );
    }
    return SettingsScaffold(title: page.label(context.l10n), body: body);
  }

  Future<void> _pickTranslateLanguage() async {
    final picked = await _pick<String>(
      title: context.l10n.translateSubtitlesTo,
      options: [for (final l in kSubtitleLanguages) (l.iso1, l.name)],
      current: _prefs.translateSubtitleTo,
    );
    if (picked == null) return;
    await _prefs.setTranslateSubtitleTo(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickSubtitleLanguage() async {
    final panel = TvSettingsPanel.maybeOf(context);
    final picked = panel == null
        ? await showSubtitleLanguagePicker(context, _prefs.subtitlePreference)
        : await _pick<String>(
            title: context.l10n.subtitleLanguage,
            options: [
              ('', context.l10n.auto),
              ('off', context.l10n.off),
              for (final l in kSubtitleLanguages) (l.iso1, l.name),
            ],
            current: _prefs.subtitlePreference,
          );
    if (picked == null) return; // dismissed
    await _prefs.setSubtitlePreference(picked);
    if (mounted) setState(() {});
  }

  /// Prompts for the OpenSubtitles API key and saves it to [PlaybackPrefs].
  /// A free key is created at opensubtitles.com → Consumers.
  Future<void> _editSubtitleApiKey() async {
    final key = await showDialog<String>(
      context: context,
      builder: (_) => _ApiKeyDialog(initial: _prefs.subtitleApiKey),
    );
    if (key == null) return; // dismissed
    await _prefs.setSubtitleApiKey(key.trim());
    if (mounted) setState(() {});
  }

  /// Optional own SubDL key (subdl.com → API). Empty = the app's built-in key.
  Future<void> _editSubDlApiKey() async {
    final key = await showDialog<String>(
      context: context,
      builder: (_) => _ApiKeyDialog(
        initial: _prefs.subDlApiKey,
        title: 'SubDL API key',
        help:
            'A free key from subdl.com (API). Needed to search SubDL in the '
            'player.',
      ),
    );
    if (key == null) return; // dismissed
    await _prefs.setSubDlApiKey(key.trim());
    if (mounted) setState(() {});
  }
}
