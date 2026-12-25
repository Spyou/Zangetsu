// Audio & subtitles, online subtitle search, subtitle styling and colour sheets.
part of 'player_screen.dart';

String _subtitleOutlineLabel(AppLocalizations l10n, String id) => switch (id) {
  'none' => l10n.subtitleOutlineNone,
  'soft' => l10n.subtitleOutlineSoft,
  'outline' => l10n.subtitleOutlineOutline,
  'bold' => l10n.subtitleOutlineBold,
  'shadow' => l10n.subtitleOutlineShadow,
  'glow' => l10n.subtitleOutlineGlow,
  _ => id,
};

String _subtitleColourLabel(AppLocalizations l10n, String hex) => switch (hex) {
  '#FFFFFFFF' => l10n.colourWhite,
  '#FFFF00FF' => l10n.colourYellow,
  '#00E5FFFF' => l10n.accentCyan,
  '#7CFC00FF' => l10n.colourGreen,
  '#FF6B6BFF' => l10n.colourRed,
  '#000000FF' => l10n.colourBlack,
  _ => hex,
};

/// Which half of the combined Audio|Subtitles sheet a portrait chip opens.
/// Fullscreen passes nothing and keeps both columns side by side.
enum AudioSubsFocus { audio, subtitles }

/// Columns the sheet shows for [focus]: null keeps the fullscreen pair.
({bool audio, bool subtitles}) audioSubsColumns(AudioSubsFocus? focus) => (
  audio: focus != AudioSubsFocus.subtitles,
  subtitles: focus != AudioSubsFocus.audio,
);

class _AudioSubsSheet extends StatefulWidget {
  const _AudioSubsSheet({
    required this.controller,
    required this.onInteract,
    required this.onLoadFile,
    required this.onSearchOnline,
    required this.onTranslate,
    this.castMode = false,
    this.focus,
    this.onAfterChange,
    this.onSoftSubPicked,
    this.onSubtitlesOff,
  });
  final PlayerCubit controller;
  final VoidCallback onInteract;
  final VoidCallback onLoadFile;
  final VoidCallback onSearchOnline;
  final VoidCallback onTranslate;

  /// Chromecast can't switch muxed in-stream tracks or apply local files.
  final bool castMode;

  /// Portrait entry point: show only the chosen column full-width instead of
  /// the side-by-side pair. Null (every existing caller) keeps both columns.
  final AudioSubsFocus? focus;
  final VoidCallback? onAfterChange;
  final ValueChanged<Subtitle>? onSoftSubPicked;
  final VoidCallback? onSubtitlesOff;

  @override
  State<_AudioSubsSheet> createState() => _AudioSubsSheetState();
}

class _AudioSubsSheetState extends State<_AudioSubsSheet> {
  late String _category = widget.controller.activeCategory;
  String? _pendingAudio;
  String? _pendingSubtitle;

  Future<void> _selectTrack({
    required String id,
    required bool audio,
    required Future<void> Function() apply,
  }) async {
    if ((audio ? _pendingAudio : _pendingSubtitle) != null) return;
    setState(() {
      if (audio) {
        _pendingAudio = id;
      } else {
        _pendingSubtitle = id;
      }
    });
    try {
      await apply();
    } catch (_) {
      if (mounted) {
        showAppToast(
          context,
          audio
              ? 'Could not switch audio. Try again.'
              : 'Could not switch subtitles. Try again.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          if (audio) {
            _pendingAudio = null;
          } else {
            _pendingSubtitle = null;
          }
        });
      }
    }
    if (mounted) widget.onInteract();
  }

  @override
  void initState() {
    super.initState();
    unawaited(widget.controller.loadAddonSubtitles());
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final h = MediaQuery.of(context).size.height;
    final show = audioSubsColumns(widget.focus);
    return StreamBuilder<Track>(
      stream: c.player.stream.track,
      builder: (context, snap) {
        final track = snap.data ?? c.player.state.track;
        final audioId = track.audio.id;
        final subId = track.subtitle.id;
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 10),
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.surface2,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: h * 0.5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (show.audio) Expanded(child: _audioColumn(c, audioId)),
                      if (show.audio && show.subtitles)
                        Container(
                          width: 0.5,
                          margin: const EdgeInsets.symmetric(vertical: 8),
                          color: AppColors.hairline,
                        ),
                      if (show.subtitles) Expanded(child: _subColumn(c, subId)),
                    ],
                  ),
                ),
                if (!widget.castMode) ...[
                  const Divider(color: AppColors.hairline, height: 18),
                  _DelayAdjuster(
                    label: context.l10n.subtitleDelay,
                    initial: c.subtitleDelay,
                    onChanged: (d) => c.setSubtitleDelay(d),
                    // Aniyomi-style two-tap auto-sync (subtitle only). Captures
                    // live on the controller so they survive closing the sheet.
                    sync: (
                      capture: c.captureSubSync,
                      clear: c.clearSubSync,
                      currentMs: () => c.subtitleDelay.inMilliseconds,
                      voiceOn: () => c.subSyncVoiceMs != null,
                      textOn: () => c.subSyncTextMs != null,
                    ),
                  ),
                  _DelayAdjuster(
                    label: context.l10n.audioDelay,
                    initial: c.audioDelay,
                    onChanged: (d) => c.setAudioDelay(d),
                  ),
                  _SheetRow(
                    label: context.l10n.audioNormalization,
                    subtitle: context.l10n.audioNormalizationSubtitle,
                    active: sl<PlaybackPrefs>().audioNormalize,
                    onTap: () async {
                      await c.toggleAudioNormalize();
                      if (mounted) setState(() {});
                      widget.onInteract();
                    },
                  ),
                  _SheetRow(
                    label: context.l10n.subtitleStyle,
                    icon: Icons.text_fields_rounded,
                    active: false,
                    onTap: () {
                      widget.onInteract();
                      openSubtitleStyleSheet(context, c, widget.onInteract);
                    },
                  ),
                  _SheetRow(
                    label: context.l10n.styledSubtitlesLibass,
                    subtitle: context.l10n.styledSubtitlesLibassSubtitle,
                    toggleValue: c.styledSubtitlesOn,
                    active: false,
                    onTap: () {
                      c.toggleStyledSubtitles();
                      if (mounted) setState(() {});
                      widget.onInteract();
                    },
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _audioColumn(PlayerCubit c, String audioId) {
    final cats = c.categories;
    final tracks = c.mediaAudioTracks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _SheetSectionHeader(context.l10n.audio),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: [
              if (cats.length > 1)
                for (final cat in cats)
                  _SheetRow(
                    label: cat.toUpperCase(),
                    active: _category == cat,
                    onTap: () async {
                      await c.switchCategory(cat);
                      if (!mounted) return;
                      setState(() => _category = cat);
                      widget.onInteract();
                      widget.onAfterChange?.call();
                    },
                  ),
              if (!widget.castMode)
                for (final (i, t) in tracks.indexed)
                  _SheetRow(
                    label: _trackLabel(
                      t.title,
                      t.language,
                      '${context.l10n.audio} ${i + 1}',
                      titleSaysSomething: _titlesSaySomething(
                        tracks.map((t) => t.title),
                      ),
                    ),
                    subtitle: c.audioDetail(t),
                    active: audioId == t.id,
                    loading: _pendingAudio == t.id,
                    onTap: () => _selectTrack(
                      id: t.id,
                      audio: true,
                      apply: () => c.setAudioTrack(t),
                    ),
                  ),
              if (cats.length <= 1 && (widget.castMode || tracks.length <= 1))
                _SheetRow(
                  label: context.l10n.defaultLabel,
                  active: true,
                  onTap: () {},
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _subColumn(PlayerCubit c, String subId) =>
      BlocBuilder<PlayerCubit, PlayerState>(
        bloc: c,
        builder: (context, state) => _subtitleChoices(c, subId),
      );

  Widget _subtitleChoices(PlayerCubit c, String subId) {
    final embedded = c.mediaSubtitleTracks;
    final soft = c.softSubs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _SheetSectionHeader(context.l10n.subtitles),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: [
              _SheetRow(
                label: () {
                  final p = sl<PlaybackPrefs>().subtitlePreference;
                  final name = p.isEmpty
                      ? context.l10n.auto
                      : (p == 'off'
                            ? context.l10n.off
                            : (languageByPref(p)?.name ?? p.toUpperCase()));
                  return context.l10n.preferredLanguageColon(name);
                }(),
                icon: Icons.language_rounded,
                active: false,
                onTap: () async {
                  final picked = await showPlayerSubtitleLanguagePicker(
                    context,
                    sl<PlaybackPrefs>().subtitlePreference,
                  );
                  if (picked == null) return;
                  await sl<PlaybackPrefs>().setSubtitlePreference(picked);
                  c.reapplyPreferredSubtitle();
                  widget.onInteract();
                },
              ),
              _SheetRow(
                label: context.l10n.off,
                active: subId == 'no',
                loading: _pendingSubtitle == 'no',
                onTap: () => _selectTrack(
                  id: 'no',
                  audio: false,
                  apply: () async {
                    widget.onSubtitlesOff?.call();
                    await c.subtitlesOff();
                    widget.onAfterChange?.call();
                  },
                ),
              ),
              if (c.sourceId == stremioSourceId) ...[
                if (c.state.loadingAddonSubtitles)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        SizedBox(width: 8),
                        Expanded(child: Text('Loading addon subtitles…')),
                      ],
                    ),
                  )
                else
                  _SheetRow(
                    label: c.state.addonSubtitlesChecked && soft.isEmpty
                        ? 'No addon subtitles found · Retry'
                        : 'Reload addon subtitles',
                    icon: Icons.refresh_rounded,
                    active: false,
                    onTap: () => unawaited(c.loadAddonSubtitles(retry: true)),
                  ),
              ],
              if (!widget.castMode)
                for (final t in embedded)
                  _SheetRow(
                    label: _trackLabel(
                      t.title,
                      t.language,
                      t.id,
                      titleSaysSomething: _titlesSaySomething(
                        embedded.map((t) => t.title),
                      ),
                    ),
                    subtitle: c.sourceId == stremioSourceId
                        ? context.l10n.builtIn
                        : null,
                    active: subId == t.id,
                    loading: _pendingSubtitle == t.id,
                    onTap: () => _selectTrack(
                      id: t.id,
                      audio: false,
                      apply: () => c.setSubtitle(t),
                    ),
                  ),
              for (final s in soft)
                _SheetRow(
                  label: s.label ?? s.lang,
                  subtitle: s.providerName,
                  active: c.isSoftSubtitleSelected(s, subId),
                  loading: _pendingSubtitle == s.url,
                  onTap: () => _selectTrack(
                    id: s.url,
                    audio: false,
                    apply: () async {
                      widget.onSoftSubPicked?.call(s);
                      await c.setSoftSub(s);
                      widget.onAfterChange?.call();
                    },
                  ),
                ),
              if (!widget.castMode) ...[
                _SheetRow(
                  label: context.l10n.searchSubtitlesOnline,
                  icon: Icons.search_rounded,
                  active: false,
                  onTap: widget.onSearchOnline,
                ),
                _SheetRow(
                  label: context.l10n.loadFromFile,
                  icon: Icons.upload_file,
                  active: false,
                  onTap: widget.onLoadFile,
                ),
                if (c.softSubs.isNotEmpty || c.canTranslateSub)
                  _SheetRow(
                    label: context.l10n.translateSubtitles,
                    icon: Icons.translate_rounded,
                    active: false,
                    onTap: widget.onTranslate,
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Online subtitle search (OpenSubtitles). A query field (prefilled with the
/// show title) + a results list; tapping a result downloads it and calls
/// [onApply] with the local file path. Surfaces a loading state and readable
/// errors (including the "add an API key" hint when no key is set).
class _OnlineSubtitleSheet extends StatefulWidget {
  const _OnlineSubtitleSheet({
    required this.initialQuery,
    required this.onApply,
    this.initialLanguage = '',
    this.imdbId,
    this.tmdbId,
    this.isTv = false,
    this.season,
    this.episode,
  });
  final String initialQuery;
  final Future<void> Function(String localPath) onApply;

  /// A series episode: the search then asks for this season/episode only.
  final bool isTv;
  final int? season;
  final int? episode;

  /// ISO-639-1 code pre-selected in the language picker ('' = any language).
  final String initialLanguage;

  /// When non-null, passed to [SubtitleSearchService.search] for higher
  /// accuracy (OpenSubtitles can search by IMDb/TMDB id in addition to title).
  final String? imdbId;
  final int? tmdbId;

  @override
  State<_OnlineSubtitleSheet> createState() => _OnlineSubtitleSheetState();
}

class _OnlineSubtitleSheetState extends State<_OnlineSubtitleSheet> {
  final _service = SubtitleSearchService();
  late final TextEditingController _query = TextEditingController(
    text: widget.initialQuery,
  );

  /// ISO-639-1 code for the selected search language, or '' = any language.
  late String _selectedLang = widget.initialLanguage;

  /// Each source is its own tab with its own search. OpenSubtitles first when
  /// the user has a key for it; SubDL works out of the box.
  late SubtitleSource _tab =
      sl<PlaybackPrefs>().subtitleApiKey.trim().isNotEmpty
      ? SubtitleSource.openSubtitles
      : SubtitleSource.subDl;

  /// Results and errors per tab for the current title + language, so flipping
  /// between tabs doesn't search again.
  final _results = <SubtitleSource, List<SubtitleSearchResult>>{};
  final _errors = <SubtitleSource, String>{};
  final _loading = <SubtitleSource>{};
  bool _downloading = false;

  /// Bumped when the title or language changes, so an older search is ignored.
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _search());
    }
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// Title/language changed: forget everything and search the open tab.
  void _newSearch() {
    _gen++;
    _results.clear();
    _errors.clear();
    _loading.clear();
    _search();
  }

  /// Searches the open tab (once per title + language).
  Future<void> _search() async {
    final q = _query.text.trim();
    if (q.isEmpty) return;
    FocusScope.of(context).unfocus();
    final tab = _tab;
    if (_results.containsKey(tab) || _loading.contains(tab)) {
      setState(() {});
      return;
    }
    final gen = _gen;
    // The title is as it came with the episode: its ids and season/episode are
    // exact. Once the user types a different title they no longer apply.
    final asOpened = q == widget.initialQuery.trim();
    setState(() {
      _loading.add(tab);
      _errors.remove(tab);
    });
    try {
      final found = await _service.search(
        q,
        language: _selectedLang,
        imdbId: asOpened ? widget.imdbId : null,
        tmdbId: asOpened ? widget.tmdbId : null,
        isTv: asOpened && widget.isTv,
        season: asOpened ? widget.season : null,
        episode: asOpened ? widget.episode : null,
        sources: {tab},
      );
      if (!mounted || gen != _gen) return;
      setState(() {
        _loading.remove(tab);
        _results[tab] = found;
        if (found.isEmpty) _errors[tab] = context.l10n.noSubtitlesFoundFor(q);
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _loading.remove(tab);
        _errors[tab] = e is SubtitleSearchException
            ? e.message
            : context.l10n.searchFailedWithError('$e');
      });
    }
  }

  Future<void> _pick(SubtitleSearchResult r) async {
    if (_downloading) return;
    setState(() => _downloading = true);
    try {
      final path = await _service.download(r);
      if (!mounted) return;
      await widget.onApply(path);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _errors[_tab] = e is SubtitleSearchException
            ? e.message
            : context.l10n.downloadFailedWithError('$e');
      });
    }
  }

  String get _langName {
    if (_selectedLang.isEmpty) return context.l10n.any;
    for (final l in kSubtitleLanguages) {
      if (l.iso1 == _selectedLang) return l.name;
    }
    return _selectedLang.toUpperCase();
  }

  /// "Season 2 · Episode 5" for an episode search that is still as opened.
  String? get _context {
    final asOpened = _query.text.trim() == widget.initialQuery.trim();
    if (!asOpened || !widget.isTv) return null;
    final parts = <String>[
      if (widget.season != null) 'Season ${widget.season}',
      if (widget.episode != null) 'Episode ${widget.episode}',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final ctx = _context;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 14, 4, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(context.l10n.searchSubtitlesOnline, style: _sheetHeading),
                if (ctx != null) ...[
                  const SizedBox(width: 10),
                  Text(
                    ctx,
                    style: AppText.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          // One tab per source, underlined.
          Container(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: AppColors.textSecondary.withValues(alpha: 0.25),
                ),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _tabButton(
                    'OpenSubtitles',
                    SubtitleSource.openSubtitles,
                  ),
                ),
                Expanded(child: _tabButton('SubDL', SubtitleSource.subDl)),
              ],
            ),
          ),
          const SizedBox(height: 12),
          // The title box: filled, one line, search on submit or the arrow.
          Container(
            decoration: BoxDecoration(
              color: AppColors.surface2.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(999),
            ),
            padding: const EdgeInsets.only(left: 18, right: 5),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  size: 20,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _query,
                    autofocus: widget.initialQuery.trim().isEmpty,
                    textInputAction: TextInputAction.search,
                    cursorColor: AppColors.accent,
                    style: AppText.body.copyWith(color: AppColors.textPrimary),
                    decoration: InputDecoration(
                      hintText: context.l10n.movieOrShowTitle,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _newSearch(),
                  ),
                ),
                GestureDetector(
                  onTap: _newSearch,
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: AppColors.accent,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.arrow_forward_rounded,
                      size: 20,
                      color: Color(0xFF1D1C17),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              IntrinsicWidth(
                child: SizedBox(height: 34, child: _languageChip()),
              ),
              const Spacer(),
              if (_results[_tab] != null && !_loading.contains(_tab))
                Text(
                  '${_results[_tab]!.length} results',
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: h * 0.46),
            child: _body(),
          ),
        ],
      ),
    );
  }

  Widget _tabButton(String label, SubtitleSource source) {
    final selected = _tab == source;
    return InkWell(
      onTap: () {
        if (_tab == source) return;
        setState(() => _tab = source);
        _search(); // cached per tab, so this only searches the first time
      },
      child: Container(
        height: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              width: 2,
              color: selected ? AppColors.accent : Colors.transparent,
            ),
          ),
        ),
        child: Text(
          label,
          style: AppText.body.copyWith(
            color: selected ? AppColors.textPrimary : AppColors.textSecondary,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _chip({required Widget child, required VoidCallback onTap}) {
    return Material(
      color: AppColors.surface2.withValues(alpha: 0.7),
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Center(child: child),
        ),
      ),
    );
  }

  Widget _languageChip() {
    return PopupMenuButton<String>(
      color: AppColors.surface2,
      tooltip: context.l10n.language,
      onSelected: (v) {
        if (v == _selectedLang) return;
        setState(() => _selectedLang = v);
        _newSearch(); // a new language is a new search
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          value: '',
          child: Text(
            context.l10n.any,
            style: AppText.body.copyWith(color: AppColors.textPrimary),
          ),
        ),
        for (final lang in kSubtitleLanguages)
          PopupMenuItem(
            value: lang.iso1,
            child: Text(
              lang.name,
              style: AppText.body.copyWith(color: AppColors.textPrimary),
            ),
          ),
      ],
      child: IgnorePointer(
        child: _chip(
          onTap: () {},
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.translate_rounded,
                size: 16,
                color: AppColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                _langName,
                style: AppText.caption.copyWith(color: AppColors.textPrimary),
              ),
              Icon(
                Icons.arrow_drop_down_rounded,
                size: 20,
                color: AppColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// "⬇ 48,210 · English · HI" under a result's name.
  static String _resultInfo(SubtitleSearchResult r) {
    String? lang;
    for (final l in kSubtitleLanguages) {
      if (l.iso1 == r.language.toLowerCase()) lang = l.name;
    }
    final parts = <String>[
      if ((r.downloads ?? 0) > 0) '⬇ ${_withCommas(r.downloads!)}',
      ?lang ?? (r.language.isNotEmpty ? r.language.toUpperCase() : null),
      if (r.hearingImpaired) 'HI',
      if (r.aiTranslated) 'machine translated',
    ];
    return parts.join(' · ');
  }

  static String _withCommas(int n) => n.toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );

  Widget _body() {
    final results = _results[_tab] ?? const <SubtitleSearchResult>[];
    if (_loading.contains(_tab)) {
      return const SizedBox(
        height: 96,
        child: Center(
          child: SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
        ),
      );
    }
    final error = _errors[_tab];
    if (error != null && results.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 22, 16, 22),
        child: Text(
          error,
          textAlign: TextAlign.center,
          style: AppText.body.copyWith(color: AppColors.textSecondary),
        ),
      );
    }
    return Stack(
      children: [
        ListView(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          children: [
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
                child: Text(
                  error,
                  style: AppText.caption.copyWith(color: AppColors.accent),
                ),
              ),
            for (final r in results)
              _SheetRow(
                label: r.name,
                subtitle: _resultInfo(r).isEmpty ? null : _resultInfo(r),
                active: false,
                onTap: () => _pick(r),
              ),
          ],
        ),
        if (_downloading)
          const Positioned.fill(
            child: ColoredBox(
              color: Color(0x66000000),
              child: Center(
                child: SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// "Translate subtitles to…": the language list as a bottom sheet. Returns the
/// ISO-639-1 code picked, or null when dismissed. Shared by both players.
Future<String?> showTranslateLanguageSheet(
  BuildContext context, {
  required String current,
  ValueChanged<ModalRoute<dynamic>?>? onRoute,
}) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: double.infinity),
    builder: (sheetContext) {
      onRoute?.call(ModalRoute.of(sheetContext));
      return _SheetSurface(
        child: SafeArea(
          top: false,
          child: _SheetColumn(
            header: sheetContext.l10n.translateSubtitlesTo,
            children: [
              for (final lang in kSubtitleLanguages)
                _SheetRow(
                  label: lang.name,
                  active: lang.iso1 == current,
                  onTap: () => Navigator.pop(sheetContext, lang.iso1),
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Opens the online subtitle search (OpenSubtitles) as a bottom sheet. Shared
/// by the MPV player and the native Android player; [onApply] gets the path of
/// the downloaded subtitle file.
Future<void> showOnlineSubtitleSheet(
  BuildContext context, {
  required String initialQuery,
  required Future<void> Function(String localPath) onApply,
  String? imdbId,
  int? tmdbId,
  bool isTv = false,
  int? season,
  int? episode,
  ValueChanged<ModalRoute<dynamic>?>? onRoute,
}) {
  // Default the manual search to the preferred language, falling back to
  // English when none is set.
  final preferred = sl<PlaybackPrefs>().preferredSubtitleLanguage;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: double.infinity),
    builder: (sheetContext) {
      onRoute?.call(ModalRoute.of(sheetContext));
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.pop(sheetContext),
        child: _SheetSurface(
          child: GestureDetector(
            onTap: () {}, // taps on the sheet itself must not close it
            child: SafeArea(
              top: false,
              child: _OnlineSubtitleSheet(
                initialQuery: initialQuery,
                initialLanguage: preferred.isEmpty ? 'en' : preferred,
                imdbId: imdbId,
                tmdbId: tmdbId,
                isTv: isTv,
                season: season,
                episode: episode,
                onApply: onApply,
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Opens the Subtitle-style sheet (font / colour / background / position /
/// size). Lives over whatever opened it; changes apply live via the controller.
/// Opens the shared Subtitle-style sheet (live preview + all controls). Pass a
/// [controller] from the player so changes apply to the video live; pass null
/// from Settings, where there's no active player and it just persists prefs.
Future<void> openSubtitleStyleSheet(
  BuildContext context,
  PlayerCubit? controller,
  VoidCallback onInteract, {
  Future<void> Function()? onStyleChanged,
  ValueChanged<ModalRoute<dynamic>?>? onRoute,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: double.infinity),
    builder: (sheetContext) {
      onRoute?.call(ModalRoute.of(sheetContext));
      return _SheetSurface(
        child: SafeArea(
          top: false,
          child: _SubtitleStyleSheet(
            controller: controller,
            onInteract: onInteract,
            onStyleChanged: onStyleChanged,
          ),
        ),
      );
    },
  );
}

/// Subtitle-language picker in the player sheet look (Settings and TV keep the shared one).
/// Returns '' (Auto), 'off', a language iso1, or null when dismissed.
Future<String?> showPlayerSubtitleLanguagePicker(
  BuildContext context,
  String current, {
  ValueChanged<ModalRoute<dynamic>?>? onRoute,
}) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: double.infinity),
    builder: (sheetContext) {
      onRoute?.call(ModalRoute.of(sheetContext));
      _SheetRow row(String label, String value) => _SheetRow(
        label: label,
        active: current == value,
        onTap: () => Navigator.pop(sheetContext, value),
      );
      return _SheetSurface(
        child: _SheetColumn(
          header: sheetContext.l10n.subtitleLanguage,
          children: [
            row(sheetContext.l10n.auto, ''),
            row(sheetContext.l10n.off, 'off'),
            for (final lang in kSubtitleLanguages) row(lang.name, lang.iso1),
          ],
        ),
      );
    },
  );
}

/// The Settings entry point hosts the same editor with an anchored page header.
class SubtitleStyleSettingsScreen extends StatelessWidget {
  const SubtitleStyleSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) => _SubtitleStyleSheet(
    controller: null,
    onInteract: () {},
    settingsPage: true,
  );
}

/// Live subtitle styling: bundled-font picker, text colour swatches, a
/// background-opacity slider, a vertical-position slider, and size. Each change
/// persists to [PlaybackPrefs] and re-applies via [PlayerCubit.applySubtitleStyle].
class _SubtitleStyleSheet extends StatefulWidget {
  const _SubtitleStyleSheet({
    required this.controller,
    required this.onInteract,
    this.onStyleChanged,
    this.settingsPage = false,
  });
  final bool settingsPage;
  final PlayerCubit? controller;
  final VoidCallback onInteract;
  final Future<void> Function()? onStyleChanged;

  @override
  State<_SubtitleStyleSheet> createState() => _SubtitleStyleSheetState();
}

class _SubtitleStyleSheetState extends State<_SubtitleStyleSheet> {
  PlaybackPrefs get _prefs => sl<PlaybackPrefs>();

  /// Which fonts are usable now (Default/bundled/downloaded). A font that isn't
  /// downloaded yet is fetched on tap. Populated in [initState].
  final Map<String, bool> _fontAvailable = {};

  /// Fonts currently downloading — their row shows a spinner.
  final Set<String> _downloading = {};

  @override
  void initState() {
    super.initState();
    () async {
      // Only the player registers cached fonts on start, so opening this from
      // Settings would preview every already-cached font in the default one.
      await SubtitleFontService.instance.registerCached();
      for (final f in kBundledSubtitleFonts) {
        if (f.isEmpty) continue;
        _fontAvailable[f] = await SubtitleFontService.instance.isAvailable(f);
      }
      if (mounted) setState(() {});
    }();
  }

  /// Fonts the user added themselves, family → filename. Read fresh each build
  /// so adding or removing one updates the list without extra bookkeeping.
  Map<String, String> get _customFonts => _prefs.customSubtitleFonts;

  /// Pick a .ttf/.otf and add it. The family is read out of the file, so the
  /// name shown here is the one libass will match on.
  Future<void> _addCustomFont() async {
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['ttf', 'otf'],
      );
      final path = picked?.path;
      if (path == null) return;
      final family = await SubtitleFontService.instance.addCustomFont(path);
      if (!mounted) return;
      if (family == null) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(context.l10n.couldntAddFont)));
        return;
      }
      // Select it straight away — picking a font you just added and having
      // nothing change would read as a failure.
      await _apply(() => _prefs.setSubtitleFont(family));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(context.l10n.couldntAddFont)));
      }
    }
  }

  /// Remove a custom font. [SubtitleFontService.removeCustomFont] also resets
  /// the selection when the removed font was the active one, so the sheet just
  /// has to re-read and re-apply.
  Future<void> _removeCustomFont(String family) async {
    await SubtitleFontService.instance.removeCustomFont(family);
    if (!mounted) return;
    await _apply(() async {});
  }

  /// Apply a font — downloading it first (with a spinner on its row) if it
  /// isn't cached yet.
  Future<void> _pickFont(String f) async {
    if (f.isNotEmpty && !(_fontAvailable[f] ?? true)) {
      if (_downloading.contains(f)) return; // already fetching
      setState(() => _downloading.add(f));
      final ok = await SubtitleFontService.instance.ensure(f);
      if (!mounted) return;
      setState(() {
        _downloading.remove(f);
        _fontAvailable[f] = ok;
      });
      if (!ok) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(context.l10n.couldntDownloadFile(f))),
        );
        return;
      }
    }
    await _apply(() => _prefs.setSubtitleFont(f));
  }

  // Text-colour swatches, stored as #RRGGBBAA (opaque).
  static const List<String> _colorHexes = [
    '#FFFFFFFF',
    '#FFFF00FF',
    '#00E5FFFF',
    '#7CFC00FF',
    '#FF6B6BFF',
    '#000000FF',
  ];
  Future<void> _apply(Future<void> Function() mutate) async {
    await mutate();
    await widget.controller?.applySubtitleStyle();
    await widget.onStyleChanged?.call();
    if (mounted) setState(() {});
    widget.onInteract();
  }

  /// Reset every subtitle-style pref to its default value.
  Future<void> _resetToDefault() => _apply(() async {
    await _prefs.setSubtitleFont('');
    await _prefs.setSubtitleColorHex('#FFFFFFFF');
    await _prefs.setSubtitleTextOpacity(1.0);
    await _prefs.setSubtitleOutlineType('soft');
    await _prefs.setSubtitleOutlineColorHex('#000000FF');
    await _prefs.setSubtitleOutlineWidth(2.0);
    await _prefs.setSubtitleBgOpacity(0.0);
    await _prefs.setSubtitlePosition(95);
    await _prefs.setSubtitleScale(1.0);
  });

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
    final font = _prefs.subtitleFont;
    final colorHex = _prefs.subtitleColorHex.toUpperCase();
    final size = _prefs.subtitleScale;
    Widget header(String id, String title) => SettingsSearchTarget.reveal(
      context,
      title,
      (_) => _SheetSectionHeader(title),
      id: id,
      onlyById: true,
    );
    final styleControls = <Widget>[
      header('font', context.l10n.font),
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: h * 0.28),
        child: ListView(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          children: [
            for (final f in kBundledSubtitleFonts)
              _SheetRow(
                label: f.isEmpty ? context.l10n.defaultLabel : f,
                subtitle: _downloading.contains(f)
                    ? context.l10n.downloading
                    : ((_fontAvailable[f] ?? true)
                          ? null
                          : context.l10n.tapToDownloadFont),
                loading: _downloading.contains(f),
                active: font == f,
                onTap: () => _pickFont(f),
              ),
            // The user's own fonts. Always local, so they skip the
            // download/availability dance entirely.
            for (final f in _customFonts.keys)
              _SheetRow(
                label: f,
                active: font == f,
                onTap: () => _pickFont(f),
                onRemove: () => _removeCustomFont(f),
              ),
            _SheetRow(
              label: context.l10n.addFont,
              icon: Icons.upload_file,
              active: false,
              onTap: _addCustomFont,
            ),
          ],
        ),
      ),
      header('textColour', context.l10n.textColour),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final hex in _colorHexes)
              _ColorSwatch(
                color: _colorFromHex(hex),
                label: _subtitleColourLabel(context.l10n, hex),
                active: colorHex == hex,
                onTap: () => _apply(() => _prefs.setSubtitleColorHex(hex)),
              ),
          ],
        ),
      ),
      header('textOpacity', context.l10n.textOpacity),
      _SliderRow(
        value: _prefs.subtitleTextOpacity,
        min: 0.1,
        max: 1,
        divisions: 9,
        label: '${(_prefs.subtitleTextOpacity * 100).round()}%',
        onChanged: (v) => _apply(() => _prefs.setSubtitleTextOpacity(v)),
      ),
      header('outlineStyle', context.l10n.outlineStyle),
      // Subtitles that carry their own styling (.ass signs, karaoke)
      // keep it while styled subtitles are on — that is the whole
      // point of that switch — so say so here rather than let this
      // sheet look broken for those tracks.
      if (_prefs.styledSubtitles)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
          child: Text(
            context.l10n.ownStylingKept,
            style: AppText.caption.copyWith(color: AppColors.textTertiary),
          ),
        ),
      for (final (id, _) in kSubtitleOutlineTypes)
        _SheetRow(
          label: _subtitleOutlineLabel(context.l10n, id),
          active: _prefs.subtitleOutlineType == id,
          onTap: () => _apply(() => _prefs.setSubtitleOutlineType(id)),
        ),
      header('outlineColour', context.l10n.outlineColour),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final hex in _colorHexes)
              _ColorSwatch(
                color: _colorFromHex(hex),
                label: _subtitleColourLabel(context.l10n, hex),
                active: _prefs.subtitleOutlineColorHex.toUpperCase() == hex,
                onTap: () =>
                    _apply(() => _prefs.setSubtitleOutlineColorHex(hex)),
              ),
          ],
        ),
      ),
      header('outlineWidth', context.l10n.outlineWidth),
      _SliderRow(
        value: _prefs.subtitleOutlineWidth,
        min: 0,
        max: 8,
        divisions: 16,
        label: _prefs.subtitleOutlineWidth.toStringAsFixed(1),
        onChanged: (v) => _apply(() => _prefs.setSubtitleOutlineWidth(v)),
      ),
      header('background', context.l10n.background),
      _SliderRow(
        value: _prefs.subtitleBgOpacity,
        min: 0,
        max: 1,
        divisions: 10,
        label: '${(_prefs.subtitleBgOpacity * 100).round()}%',
        onChanged: (v) => _apply(() => _prefs.setSubtitleBgOpacity(v)),
      ),
      header('positionLabel', context.l10n.positionLabel),
      _SliderRow(
        value: _prefs.subtitlePosition.toDouble(),
        min: 0,
        max: 100,
        divisions: 100,
        label:
            '${_prefs.subtitlePosition}% · ${_prefs.subtitlePosition >= 50 ? context.l10n.positionBottom : context.l10n.positionTop}',
        onChanged: (v) => _apply(() => _prefs.setSubtitlePosition(v.round())),
      ),
      header('subtitleSize', context.l10n.subtitleSize),
      _SliderRow(
        value: size.clamp(0.25, 5.0),
        min: 0.25,
        max: 5.0,
        divisions: 95,
        label: '${(size * 100).round()}%',
        onChanged: (v) => _apply(() => _prefs.setSubtitleScale(v)),
      ),
      if (widget.settingsPage)
        header('resetToDefault', context.l10n.resetToDefault),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: OutlinedButton.icon(
          onPressed: _resetToDefault,
          icon: const Icon(Icons.restart_alt_rounded, size: 19),
          label: Text(context.l10n.resetToDefault),
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.textPrimary,
            side: BorderSide(color: AppColors.hairline),
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
        ),
      ),
    ];
    final preview = Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      height: 92,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF33405E), Color(0xFF0E121B)],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Text(
          context.l10n.theQuickBrownFox,
          textAlign: TextAlign.center,
          style: buildSubtitleTextStyle(_prefs, fontSize: 22.0 * size),
        ),
      ),
    );
    if (widget.settingsPage) {
      return SettingsScaffold(
        title: context.l10n.subtitleStyle,
        body: SettingsSearchList(
          padding: const EdgeInsets.only(bottom: 20),
          children: [preview, ...styleControls],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            margin: const EdgeInsets.symmetric(vertical: 10),
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.surface2,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
            child: Text(context.l10n.subtitleStyle, style: AppText.headline),
          ),
          // Live WYSIWYG preview — built with the SAME buildSubtitleTextStyle as
          // the real overlay, so what you see here is what renders on the video.
          preview,
          Flexible(child: ListView(shrinkWrap: true, children: styleControls)),
        ],
      ),
    );
  }

  static Color _colorFromHex(String hex) {
    // Stored as #RRGGBBAA → Flutter wants 0xAARRGGBB.
    final h = hex.replaceFirst('#', '');
    if (h.length != 8) return Colors.white;
    final rgb = h.substring(0, 6);
    final a = h.substring(6, 8);
    return Color(int.parse('$a$rgb', radix: 16));
  }
}

/// A circular colour swatch with a label, accent-ringed when active.
class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch({
    required this.color,
    required this.label,
    required this.active,
    required this.onTap,
  });
  final Color color;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(
              color: active ? AppColors.accent : AppColors.hairline,
              width: active ? 3 : 1,
            ),
          ),
          child: active
              ? Icon(
                  Icons.check_rounded,
                  size: 18,
                  color: color.computeLuminance() > 0.5
                      ? Colors.black
                      : Colors.white,
                )
              : null,
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: AppText.caption.copyWith(
            color: active ? AppColors.accent : AppColors.textSecondary,
          ),
        ),
      ],
    );
    // TV: GestureDetector isn't D-pad focusable, so colours can't be selected.
    // Wrap in TvFocusable (OK selects, shows a focus ring). Mobile keeps the tap.
    if (sl<AppMode>().isTv) {
      return TvFocusable(onTap: onTap, child: content);
    }
    return GestureDetector(onTap: onTap, child: content);
  }
}

/// A labelled slider row used inside the Subtitle-style sheet.
class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.label,
    required this.onChanged,
  });
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String label;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    // On TV a focused Slider swallows D-pad ↑/↓ (you can't move off it). Swap in
    // a focusable ◄ value ► stepper: ◄/► adjust, ↑/↓ move to the next control.
    if (sl<AppMode>().isTv) {
      final step = (max - min) / divisions;
      return _TvStepperRow(
        label: label,
        onDec: value <= min
            ? null
            : () => onChanged((value - step).clamp(min, max)),
        onInc: value >= max
            ? null
            : () => onChanged((value + step).clamp(min, max)),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Row(
        children: [
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: AppColors.accent,
                thumbColor: AppColors.accent,
                inactiveTrackColor: AppColors.surface2,
              ),
              child: Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                divisions: divisions,
                onChanged: onChanged,
              ),
            ),
          ),
          SizedBox(
            width: 64,
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: AppText.body.copyWith(
                color: AppColors.accent,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// TV replacement for [_SliderRow]'s slider: one full-width focusable row so
/// D-pad ▲/▼ reliably land on it (edge buttons get skipped by directional
/// focus, and a Slider would trap ▲/▼). When focused (accent ring), ◀ decreases
/// and ▶ increases; ▲/▼/OK pass through to move to the next control.
class _TvStepperRow extends StatefulWidget {
  const _TvStepperRow({required this.label, this.onDec, this.onInc});
  final String label;
  final VoidCallback? onDec;
  final VoidCallback? onInc;
  @override
  State<_TvStepperRow> createState() => _TvStepperRowState();
}

class _TvStepperRowState extends State<_TvStepperRow> {
  bool _focused = false;

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent)
      return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.onDec?.call();
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.onInc?.call();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored; // ▲/▼/OK propagate → focus traversal
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      onKeyEvent: _onKey,
      onFocusChange: (f) => setState(() => _focused = f),
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: _focused
              ? AppColors.accent.withValues(alpha: 0.16)
              : Colors.transparent,
          border: Border.all(
            color: _focused ? AppColors.accent : AppColors.surface2,
            width: _focused ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.chevron_left,
              color: widget.onDec == null
                  ? AppColors.textTertiary
                  : AppColors.accent,
            ),
            Expanded(
              child: Text(
                widget.label,
                textAlign: TextAlign.center,
                style: AppText.body.copyWith(
                  color: AppColors.accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Icon(
              Icons.chevron_right,
              color: widget.onInc == null
                  ? AppColors.textTertiary
                  : AppColors.accent,
            ),
          ],
        ),
      ),
    );
  }
}

/// Play/pause button whose icon MORPHS between play and pause (the YouTube
/// style) instead of a hard swap. Driven by [playing]; sits in a soft ringed
/// circle. Pure UI — [onTap] is the same togglePlay call as before.
/// Soft, rounded play/pause — the stock [AnimatedIcons]
/// morph uses sharp, blocky shapes; the `_rounded` variants have the pill
/// corners we want. Cross-fades + gently scales between the two on toggle.
class _SheetSurface extends StatelessWidget {
  const _SheetSurface({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Material 3 sheet: a tonal card with rounded corners (a floating card in landscape).
    final media = MediaQuery.of(context);
    final landscape = media.size.width > media.size.height;
    const radius = Radius.circular(28);
    // Landscape only: the menu can dock to the left or right edge as a tall card.
    final dock = landscape
        ? sl<PlaybackPrefs>().playerSheetSide
        : PlaybackPrefs.playerSheetBottom;
    final side = dock != PlaybackPrefs.playerSheetBottom;
    return Align(
      alignment: !side
          ? Alignment.bottomCenter
          : dock == PlaybackPrefs.playerSheetLeft
          ? Alignment.centerLeft
          : Alignment.centerRight,
      // iOS: a tap anywhere outside the card closes the sheet.
      child: TapRegion(
        enabled: Platform.isIOS,
        onTapOutside: (_) => Navigator.maybePop(context),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: side ? 360 : 560,
            // iOS: leave a strip of barrier above a tall bottom sheet so a tap
            // there still closes it (it used to fill the screen).
            maxHeight: side
                ? media.size.height * 0.92
                : Platform.isIOS
                ? media.size.height * 0.85
                : double.infinity,
          ),
          child: Padding(
            padding: side
                ? const EdgeInsets.symmetric(horizontal: 16, vertical: 8)
                : EdgeInsets.only(bottom: landscape ? 16 : 0),
            child: Material(
              color: _m3Surface,
              elevation: 6,
              shadowColor: Colors.black,
              borderRadius: landscape
                  ? const BorderRadius.all(radius)
                  : const BorderRadius.vertical(top: radius),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  12,
                  16,
                  12,
                  landscape
                      ? 12
                      : media.padding.bottom + (Platform.isIOS ? 8 : 20),
                ),
                // iOS: the inset is added above, so the SafeArea some callers
                // wrap around their content must not add it a second time.
                child: Platform.isIOS
                    ? MediaQuery.removePadding(
                        context: context,
                        removeBottom: true,
                        child: child,
                      )
                    : child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Colour-adjustment sheet: quick-preset chips + individual sliders for mpv's
/// video equalizer (brightness/contrast/saturation/gamma/hue, -100..100). Live
/// preview on drag; persists on release.
class _ColorSheet extends StatefulWidget {
  const _ColorSheet({required this.controller, required this.onInteract});
  final PlayerCubit controller;
  final VoidCallback onInteract;
  @override
  State<_ColorSheet> createState() => _ColorSheetState();
}

class _ColorSheetState extends State<_ColorSheet> {
  late int _b, _c, _s, _g, _h;

  static const _quick = [
    'natural',
    'anime',
    'anime_vibrant',
    'vivid',
    'cinema',
    'grayscale',
  ];

  @override
  void initState() {
    super.initState();
    final p = sl<PlaybackPrefs>();
    _b = p.colorBrightness;
    _c = p.colorContrast;
    _s = p.colorSaturation;
    _g = p.colorGamma;
    _h = p.colorHue;
  }

  void _applyPreset(ColorProfile prof) {
    widget.controller.applyColorPreset(prof);
    setState(() {
      _b = prof.brightness;
      _c = prof.contrast;
      _s = prof.saturation;
      _g = prof.gamma;
      _h = prof.hue;
    });
    widget.onInteract();
  }

  Widget _slider(String label, String prop, int value, ValueChanged<int> set) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label, style: AppText.body),
              Text(
                value > 0 ? '+$value' : '$value',
                style: AppText.body.copyWith(
                  color: value == 0 ? AppColors.textTertiary : AppColors.accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: AppColors.accent,
              thumbColor: AppColors.accent,
              inactiveTrackColor: AppColors.textSecondary.withValues(
                alpha: 0.3,
              ),
              overlayColor: AppColors.accent.withValues(alpha: 0.2),
            ),
            child: Slider(
              min: -100,
              max: 100,
              divisions: 200,
              value: value.toDouble(),
              label: '$value',
              onChanged: (v) {
                set(v.round());
                widget.controller.previewColor(prop, v.round());
              },
              onChangeEnd: (v) => widget.controller.setColor(prop, v.round()),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.surface2,
                borderRadius: BorderRadius.circular(2),
              ),
              child: const SizedBox(width: 36, height: 4),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(context.l10n.colour, style: AppText.headline),
              TextButton(
                onPressed: () {
                  widget.controller.resetColor();
                  setState(() => _b = _c = _s = _g = _h = 0);
                  widget.onInteract();
                },
                child: Text(context.l10n.reset),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final id in _quick)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: GestureDetector(
                    onTap: () => _applyPreset(ColorProfiles.byId(id)),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surface2,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Text(
                        ColorProfiles.byId(id).label,
                        style: AppText.body,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
            children: [
              _slider(
                context.l10n.brightness,
                'brightness',
                _b,
                (v) => setState(() => _b = v),
              ),
              _slider(
                context.l10n.contrast,
                'contrast',
                _c,
                (v) => setState(() => _c = v),
              ),
              _slider(
                context.l10n.saturation,
                'saturation',
                _s,
                (v) => setState(() => _s = v),
              ),
              _slider(
                context.l10n.gamma,
                'gamma',
                _g,
                (v) => setState(() => _g = v),
              ),
              _slider(
                context.l10n.hue,
                'hue',
                _h,
                (v) => setState(() => _h = v),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A sheet whose options are one wrapping row of chips rather than a vertical
/// list. For short lists of short values — the kind where a full-height list
/// costs the whole screen for six words. Same grab handle and header as
/// [_SheetColumn] so the two read as the same family.
class _SheetChips extends StatelessWidget {
  const _SheetChips({
    required this.header,
    required this.labels,
    required this.selected,
    required this.onSelect,
  });

  final String header;
  final List<String> labels;
  final int selected; // -1 = nothing matches
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: Text(header, style: _sheetHeading),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 0, 0, 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < labels.length; i++)
                Material(
                  color: Colors.white.withValues(
                    alpha: i == selected ? 0.14 : 0.09,
                  ),
                  shape: StadiumBorder(
                    side: i == selected
                        ? BorderSide(color: AppColors.accent, width: 2)
                        : BorderSide.none,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => onSelect(i),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      child: Text(
                        labels[i],
                        style: AppText.body.copyWith(
                          color: Colors.white,
                          fontWeight: i == selected
                              ? FontWeight.w700
                              : FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The big, bold heading of a sheet.
TextStyle get _sheetHeading => const TextStyle(
  color: Colors.white,
  fontSize: 24,
  fontWeight: FontWeight.w400,
);

/// Material 3 tonal colours for the player sheets: the app accent (which follows Material You)
/// at different tones. The native Android sheets derive theirs the same way.
Color _m3Tone(double lightness, [double? saturation]) {
  final hsl = HSLColor.fromColor(AppColors.accent);
  return hsl
      .withSaturation(saturation ?? hsl.saturation.clamp(0.0, 0.7))
      .withLightness(lightness)
      .toColor();
}

Color get _m3Surface => _m3Tone(0.115, 0.12);
Color get _m3Container => _m3Tone(0.22);
Color get _m3OnContainer => _m3Tone(0.92, 0.9);
Color get _m3Ring => _m3Tone(0.80);

/// The picked-row mark: a ring with a dot inside, in the accent colour.
class _PickedRing extends StatelessWidget {
  const _PickedRing();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: _m3Ring, width: 2),
      ),
      child: Center(
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(shape: BoxShape.circle, color: _m3Ring),
        ),
      ),
    );
  }
}

class _SheetColumn extends StatelessWidget {
  const _SheetColumn({required this.header, required this.children});
  final String header;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          child: Text(header, style: _sheetHeading),
        ),
        // Cap the list height so a long sheet (e.g. the ~25-language translate
        // list) scrolls instead of overflowing and clipping at whatever fits.
        // Short sheets are shorter than the cap, so shrinkWrap still sizes them
        // to their content and they look/behave exactly as before.
        Flexible(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.6,
            ),
            child: ListView(shrinkWrap: true, children: children),
          ),
        ),
      ],
    );
  }
}

/// Source-picker row label: the provider's per-source name with its resolution
/// appended (e.g. "MovieBox (Hindi Audio) · 1080p"), so the quality shows even
/// when the source carries its own name. Skips a non-resolution quality
/// ("auto"/empty) and never doubles up a resolution the name already contains.
String _sourceLabelWithQuality(String label, String? quality) {
  final q = (quality ?? '').trim();
  if (q.isEmpty || q.toLowerCase() == 'auto') return label;
  if (label.toLowerCase().contains(q.toLowerCase())) return label;
  return '$label · $q';
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({
    required this.label,
    required this.active,
    required this.onTap,
    this.icon,
    this.subtitle,
    this.toggleValue,
    this.loading = false,
    this.onRemove,
    this.onLongPress,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// Optional trailing icon (e.g. upload for "Load from file…").
  final IconData? icon;

  /// Optional secondary line under the label — explains what a setting does
  /// (e.g. for jargon like "Audio normalization") so it's self-describing.
  final String? subtitle;

  /// When non-null, the row is a toggle: renders a trailing Switch reflecting
  /// this value (instead of the icon/check), and stays plain (no accent tint).
  final bool? toggleValue;

  /// Show a trailing spinner (e.g. while a font downloads).
  final bool loading;

  /// When non-null the row gets a trailing remove button — used by the fonts
  /// the user added themselves, which are the only rows that can be deleted.
  /// Kept as a button rather than a long-press so it is discoverable.
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    // The picked row is a soft white tint with a ring on the right; others are plain.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: toggleValue == null && active
            ? _m3Container
            : Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: AppText.body.copyWith(
                          color: toggleValue == null && active
                              ? _m3OnContainer
                              : Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          style: AppText.caption.copyWith(
                            color: Colors.white.withValues(alpha: 0.72),
                            fontSize: 12.5,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (loading)
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.accent,
                    ),
                  )
                else if (toggleValue != null)
                  Switch.adaptive(
                    value: toggleValue!,
                    onChanged: (_) => onTap(),
                    activeThumbColor: AppColors.accent,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  )
                else if (icon != null)
                  Icon(icon, color: AppColors.textSecondary, size: 20)
                else ...[
                  if (active) const _PickedRing(),
                  if (onRemove != null)
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      // Free localised label so the bare icon isn't silent to
                      // screen readers.
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).deleteButtonTooltip,
                      color: AppColors.textSecondary,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(),
                      padding: const EdgeInsetsDirectional.only(start: 8),
                      onPressed: onRemove,
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A −/value/+ stepper for a sync delay (subtitle or audio), in 0.25s steps.
/// Holds its own value so the sheet updates live.
class _DelayAdjuster extends StatefulWidget {
  const _DelayAdjuster({
    required this.label,
    required this.initial,
    required this.onChanged,
    this.sync,
  });
  final String label;
  final Duration initial;
  final ValueChanged<Duration> onChanged;

  /// When set, shows the Aniyomi-style two-tap auto-sync below the stepper.
  /// [capture] records a tap (voice/text) and returns the applied delta (ms)
  /// once both are set; [currentMs] reads the resulting delay; [voiceOn]/
  /// [textOn] report which point is currently captured (for the highlight).
  final ({
    int? Function(bool voice) capture,
    void Function() clear,
    int Function() currentMs,
    bool Function() voiceOn,
    bool Function() textOn,
  })?
  sync;

  @override
  State<_DelayAdjuster> createState() => _DelayAdjusterState();
}

class _DelayAdjusterState extends State<_DelayAdjuster> {
  late int _ms = widget.initial.inMilliseconds;
  static const int _step = 250;

  // The two-tap captures themselves live on the controller (via [widget.sync])
  // so they survive closing the sheet; here we only hold the transient note.
  String? _note;
  Timer? _noteTimer;

  @override
  void dispose() {
    _noteTimer?.cancel();
    super.dispose();
  }

  void _bump(int delta) {
    setState(() => _ms = (_ms + delta).clamp(-30000, 30000));
    widget.onChanged(Duration(milliseconds: _ms));
  }

  void _capture(bool voice) {
    final delta = widget.sync!.capture(voice);
    if (delta != null) {
      // Both points captured → the controller applied the offset; mirror it.
      setState(() => _ms = widget.sync!.currentMs().clamp(-30000, 30000));
      final s = (delta / 1000).toStringAsFixed(2);
      _flashNote(context.l10n.alignedDelay('${delta >= 0 ? '+' : ''}$s'));
    } else {
      setState(() {}); // reflect the single-capture highlight
    }
  }

  void _flashNote(String msg) {
    _noteTimer?.cancel();
    setState(() => _note = msg);
    _noteTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _note = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final secs = (_ms / 1000).toStringAsFixed(2);
    final shown = _ms > 0 ? '+${secs}s' : '${secs}s';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.label,
                  style: AppText.body.copyWith(color: AppColors.textPrimary),
                ),
              ),
              _stepBtn(
                Icons.remove_rounded,
                () => _bump(-_step),
                semanticLabel: context.l10n.decreaseDelay(
                  widget.label.toLowerCase(),
                ),
              ),
              SizedBox(
                width: 72,
                child: Text(
                  shown,
                  textAlign: TextAlign.center,
                  style: AppText.body.copyWith(
                    color: _ms == 0
                        ? AppColors.textSecondary
                        : AppColors.accent,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              _stepBtn(
                Icons.add_rounded,
                () => _bump(_step),
                semanticLabel: context.l10n.increaseDelay(
                  widget.label.toLowerCase(),
                ),
              ),
              IconButton(
                tooltip: context.l10n.reset,
                icon: const Icon(
                  Icons.restart_alt_rounded,
                  color: AppColors.textSecondary,
                  size: 20,
                ),
                onPressed: _ms == 0 ? null : () => _bump(-_ms),
              ),
            ],
          ),
        ),
        if (widget.sync != null) _syncSection(),
      ],
    );
  }

  Widget _syncSection() {
    final s = widget.sync!;
    final voiceOn = s.voiceOn();
    final textOn = s.textOn();
    // Progress-aware hint so it's obvious what to do next (and that a capture
    // is still pending after you reopen the sheet).
    final hint =
        _note ??
        (voiceOn
            ? context.l10n.subtitleSyncVoiceCaptured
            : textOn
            ? context.l10n.subtitleSyncTextCaptured
            : context.l10n.subtitleSyncHint);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  hint,
                  style: AppText.caption.copyWith(
                    color: (_note != null || voiceOn || textOn)
                        ? AppColors.accent
                        : AppColors.textTertiary,
                  ),
                ),
              ),
              // Cancel a pending capture without applying anything.
              if (voiceOn || textOn)
                InkWell(
                  onTap: () {
                    s.clear();
                    _noteTimer?.cancel();
                    setState(() => _note = null);
                  },
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Text(
                      context.l10n.clear,
                      style: AppText.caption.copyWith(
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _syncBtn(
                  context.l10n.voiceHeard,
                  Icons.hearing_rounded,
                  voiceOn,
                  () => _capture(true),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _syncBtn(
                  context.l10n.subtitleSeen,
                  Icons.subtitles_rounded,
                  textOn,
                  () => _capture(false),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _syncBtn(String label, IconData icon, bool done, VoidCallback onTap) {
    return Material(
      color: done
          ? AppColors.accent.withValues(alpha: 0.18)
          : AppColors.surface2,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 18,
                color: done ? AppColors.accent : AppColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(
                    color: done ? AppColors.accent : AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stepBtn(IconData icon, VoidCallback onTap, {String? semanticLabel}) =>
      Semantics(
        button: true,
        label: semanticLabel,
        child: Material(
          color: AppColors.surface2,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(icon, color: AppColors.textPrimary, size: 20),
            ),
          ),
        ),
      );
}

/// "Stats for nerds" info panel — shows the user-selected [fields] (keys from
/// [kPlayerInfoFields]) in a translucent top-left card, refreshed ~1×/sec.
/// Read-only; auto-shown with the controls.
class _SheetSectionHeader extends StatelessWidget {
  const _SheetSectionHeader(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
      child: Text(
        label.toUpperCase(),
        style: AppText.caption.copyWith(
          color: AppColors.textTertiary,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

/// What to call a track in the picker: its own name when that name says
/// something, otherwise the language it reports, otherwise [fallback].
///
/// The language is spelled out rather than shown as the code the stream
/// carries, so this reads "English" and not "eng".
///
/// [titleSaysSomething] is [_titlesSaySomething] over the whole list, because
/// whether a title is worth showing cannot be judged one track at a time.
String _trackLabel(
  String? title,
  String? language,
  String fallback, {
  bool titleSaysSomething = true,
}) {
  final name = title?.trim();
  if (titleSaysSomething && name != null && name.isNotEmpty) return name;
  final lang = language?.trim();
  if (lang != null && lang.isNotEmpty) {
    return languageOfSource(lang)?.name ?? lang;
  }
  return fallback;
}

/// Whether a set of track titles is worth showing at all.
///
/// Two ways they are not. A release can stamp its own branding into every
/// track — one source labels all of its audio AND its subtitles
/// a site name plus a dot, which names nothing and makes two audio tracks look
/// identical — so a title shared by every track is no title. And a title with
/// no spaces but a dot in it is a domain or a filename, not a name, which
/// catches the same thing when there is only one track to compare.
bool _titlesSaySomething(Iterable<String?> titles) {
  final named = titles
      .map((t) => t?.trim() ?? '')
      .where((t) => t.isNotEmpty)
      .toList();
  if (named.isEmpty) return false;
  if (named.every((t) => !t.contains(' ') && t.contains('.'))) return false;
  return named.length < 2 || named.toSet().length > 1;
}
