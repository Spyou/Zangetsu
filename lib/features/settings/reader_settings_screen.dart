import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/reading/reader_prefs.dart';
import '../../core/reading/manga_translation/manga_page_translation_models.dart';
import '../../core/reading/manga_translation/manga_page_translation_service.dart';
import '../../core/reading/manga_translation/manga_translation_languages.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_toast.dart';
import '../../l10n/l10n.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/settings_search_target.dart';
import '../reader/manga_page_translation_settings_sheet.dart';
import '../reader/novel_reader_screen.dart' show novelFontFamily;
import '../reader/manga_translation_appearance_sheet.dart';
import 'settings_route.dart';
import 'settings_hierarchy.dart';
import 'settings_page_sections.dart';
import 'settings_scaffold.dart';
import 'settings_controls.dart';
import 'tap_zones_screen.dart';

/// Global reader defaults — manga and novel. These are the same
/// [ReaderPrefs] keys the in-reader settings sheets write; the manga
/// reader's per-series overrides (Direction/Fit chips there) sit on TOP of
/// whatever's set here and win when present, so this screen only ever
/// changes what an unmodified title falls back to.
///
/// Deliberately built from the SAME row language as the rest of Settings
/// (Playback, Interface…): compact rows showing the current value on the
/// right, tap to open a small picker — not the in-reader sheet's inline
/// segmented controls, which read as a heavy wall of pills on a full screen.
class ReaderSettingsScreen extends StatefulWidget {
  const ReaderSettingsScreen({
    super.key,
    this.mobilePage,
    this.translationAnchor,
  });

  final SettingsPageId? mobilePage;
  final String? translationAnchor;

  @override
  State<ReaderSettingsScreen> createState() => _ReaderSettingsScreenState();
}

class _ReaderSettingsScreenState extends State<ReaderSettingsScreen> {
  ReaderPrefs get _prefs => sl<ReaderPrefs>();
  final MangaPageTranslationService _translationService =
      MangaPageTranslationService();

  static const List<(String, String)> _directionOptions = [
    ('ltr', 'Left to right'),
    ('rtl', 'Right to left'),
    ('vertical', 'Vertical'),
  ];
  static const List<(String, String)> _fitOptions = [
    ('contain', 'Contain'),
    ('width', 'Width'),
    ('height', 'Height'),
    ('original', 'Original'),
    ('smart', 'Smart'),
  ];
  static const List<(String, String)> _backgroundOptions = [
    ('black', 'Black'),
    ('white', 'White'),
    ('gray', 'Gray'),
    ('system', 'Theme'),
  ];
  static const List<(String, String)> _filterOptions = [
    ('none', 'None'),
    ('grayscale', 'Grayscale'),
    ('invert', 'Invert'),
    ('sepia', 'Sepia'),
  ];
  static const List<(String, String)> _orientationOptions = [
    ('system', 'System'),
    ('portrait', 'Portrait'),
    ('landscape', 'Landscape'),
  ];
  static const List<(String, String)> _fontOptions = [
    ('inter', 'Inter'),
    ('serif', 'Serif'),
    ('system', 'System'),
  ];
  static const List<(String, String)> _textDirectionOptions = [
    ('auto', 'Auto'),
    ('ltr', 'Left to right'),
    ('rtl', 'Right to left'),
  ];
  static const List<(String, String)> _themeOptions = [
    ('dark', 'Dark'),
    ('black', 'Black'),
    ('sepia', 'Sepia'),
    ('gray', 'Gray'),
    ('paper', 'Paper'),
  ];

  String _labelOf(List<(String, String)> options, String value) {
    for (final (v, l) in options) {
      if (v == value) return l;
    }
    return value;
  }

  /// A row that shows its current value on the right and opens a small
  /// option-picker sheet on tap — the app-wide Settings pattern (mirrors
  /// `_pickSearchLayout` in settings_screen.dart), so this screen reads like
  /// every other Settings sub-page rather than a wall of segmented pills.
  Widget _pickerRow({
    required IconData icon,
    required String title,
    required List<(String, String)> options,
    required String current,
    required Future<void> Function(String) onPicked,
  }) {
    return SettingsTile(
      icon: icon,
      title: title,
      onTap: () => _openPicker(title, options, current, onPicked),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _labelOf(options, current),
            style: AppText.caption.copyWith(
              color: SettingsPresentation.subtitleColor(context),
            ),
          ),
          const SizedBox(width: 6),
          Icon(
            Icons.chevron_right_rounded,
            color: SettingsPresentation.chevronColor(context),
            size: 20,
          ),
        ],
      ),
    );
  }

  Future<void> _openPicker(
    String title,
    List<(String, String)> options,
    String current,
    Future<void> Function(String) onPicked,
  ) async {
    final picked = await showSettingsOptionSheet<String>(
      context,
      title: title,
      options: [
        for (final (v, l) in options) SettingsSheetOption(value: v, title: l),
      ],
      current: current,
    );
    if (picked == null) return;
    await onPicked(picked);
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    if (widget.translationAnchor case final anchor?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openMangaTranslationSettings(anchor: anchor);
      });
    }
  }

  Future<void> _openMangaTranslationSettings({String? anchor}) async {
    try {
      final sourceLanguages = MangaTranslationLanguages.ocrIntersection(
        await _translationService.supportedOcrLanguages(),
      );
      final offlineLanguages = MangaTranslationLanguages.offlineIntersection(
        await _translationService.supportedOfflineLanguages(),
      );
      if (!mounted) return;
      if (sourceLanguages.isEmpty) {
        showAppToast(context, context.l10n.mangaTranslationError);
        return;
      }

      final prefs = _prefs;
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (context) {
          final sheet = MangaPageTranslationSettingsSheet(
            sourceLanguages: sourceLanguages,
            onlineTargetLanguages: MangaTranslationLanguages.online,
            offlineTargetLanguages: offlineLanguages,
            initialSourceLanguage: prefs.mangaTranslationSourceLanguage,
            initialTargetLanguage: prefs.mangaTranslationTargetLanguage,
            initialEngine: prefs.mangaTranslationEngine,
            initialProvider: prefs.mangaOnlineTranslationProvider,
            settingsOnly: true,
            onSelectionChanged: (source, target, engine, provider) {
              unawaited(
                _persistMangaTranslationSelection(
                  prefs,
                  source,
                  target,
                  engine,
                  provider,
                ),
              );
            },
            onCheckProviderKey: _translationService.isProviderConfigured,
            onSaveProviderKey: _translationService.saveProviderKey,
            onDeleteProviderKey: _translationService.removeProviderKey,
          );
          return anchor == null
              ? sheet
              : SettingsSearchTarget(title: '', id: anchor, child: sheet);
        },
      );
    } on Object {
      if (mounted) showAppToast(context, context.l10n.mangaTranslationError);
    }
  }

  Future<void> _openMangaTranslationAppearanceSettings() async {
    final prefs = _prefs;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: SettingsPresentation.sheetColor(context),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => MangaTranslationAppearanceSheet(prefs: prefs),
    );
  }

  Future<void> _persistMangaTranslationSelection(
    ReaderPrefs prefs,
    String source,
    String target,
    MangaTranslationEngine engine,
    MangaOnlineTranslationProvider provider,
  ) async {
    try {
      await prefs.setMangaTranslationSourceLanguage(source);
      await prefs.setMangaTranslationTargetLanguage(target);
      await prefs.setMangaTranslationEngine(engine);
      await prefs.setMangaOnlineTranslationProvider(provider);
    } on Object {
      // A failed preference write should not block the rest of Reader settings.
    }
  }

  /// A boolean row — same shape as `PlaybackSettingsScreen._toggleRow`.
  Widget _toggleRow({
    required IconData icon,
    required String title,
    required bool value,
    required ValueChanged<bool> onChanged,
    String? subtitle,
  }) {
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

  /// A labelled slider row — same shape as
  /// `PlaybackSettingsScreen._megaSkipDurationRow`: holds the value locally
  /// while dragging and persists once on release.
  Widget _sliderRow({
    required IconData icon,
    required String title,
    required double value,
    required double min,
    required double max,
    int? divisions,
    required String Function(double) format,
    required Future<void> Function(double) onChangeEnd,
  }) {
    double val = value.clamp(min, max);
    final slider = StatefulBuilder(
      builder: (context, setLocal) => widget.mobilePage != null
          ? SettingsSlider(
              title: title,
              value: val,
              min: min,
              max: max,
              divisions: divisions,
              format: format,
              onChanged: (value) => setLocal(() => val = value),
              onChangeEnd: (value) async {
                await onChangeEnd(value);
                if (mounted) setState(() {});
              },
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(15, 10, 15, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(icon, color: AppColors.textSecondary, size: 20),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          title,
                          style: AppText.body.copyWith(
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                      Text(
                        format(val),
                        style: AppText.body.copyWith(
                          color: AppColors.accent,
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
                      trackHeight: 3,
                    ),
                    child: Slider(
                      min: min,
                      max: max,
                      divisions: divisions,
                      value: val,
                      label: format(val),
                      onChanged: (v) => setLocal(() => val = v),
                      onChangeEnd: (v) async {
                        await onChangeEnd(v);
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                ],
              ),
            ),
    );
    return SettingsSearchTarget.reveal(context, title, (_) => slider);
  }

  List<Widget> _mobileSections(
    BuildContext context,
    SettingsPageId page,
    List<Widget> legacyGroups,
  ) {
    final l = context.l10n;
    final sections = SettingsPageSections(legacyGroups);
    return switch (page) {
      SettingsPageId.manga => sections.buildSections([
        (
          label: l.modeManga,
          ids: const ['readingMode', 'fit', 'paperPageTurn', 'showPageNumber'],
          id: 'modeManga',
        ),
        (
          label: l.display,
          ids: const [
            'background',
            'colourFilter',
            'orientationLock',
            'doublePageLandscape',
            'cropBorders',
            'preloadPages',
            'keepScreenOn',
            'readerFullscreen',
          ],
          id: 'display',
        ),
        (label: l.gestures, ids: const ['tapZones'], id: 'gestures'),
        (
          label: l.mangaTranslationSettings,
          ids: const ['mangaTranslationSettings', 'mangaTranslationAppearance'],
          id: 'mangaTranslationSettings',
        ),
      ]),
      SettingsPageId.novel => [
        SettingsSectionLabel(l.settingsPreview, first: true),
        SettingsCard(
          children: [
            Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                _prefs.marginWidth.clamp(12, 48).toDouble(),
                16,
                _prefs.marginWidth.clamp(12, 48).toDouble(),
                16,
              ),
              child: Text(
                l.theQuickBrownFox,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontFamily: novelFontFamily(_prefs.fontFamily),
                  fontSize: _prefs.fontSize,
                  height: _prefs.lineHeight,
                ),
              ),
            ),
          ],
        ),
        ...sections.buildSections([
          (
            label: l.display,
            ids: const [
              'font',
              'theme',
              'fontSize',
              'lineHeight',
              'margin',
              'justifyText',
              'textDirection',
              'paragraphSpacing',
            ],
            id: 'display',
          ),
          (
            label: l.modeNovel,
            ids: const [
              'paginated',
              'novelPaperPageTurn',
              'keepScreenOn',
              'readerFullscreen',
            ],
            id: 'modeNovel',
          ),
        ], hasPrecedingSection: true),
      ],
      _ => legacyGroups,
    };
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _prefs;
    final legacyGroups = <Widget>[
      SettingsSectionLabel(context.l10n.modeManga, first: true),
      SettingsCard(
        children: [
          SettingsAnchoredRow(
            id: 'readingMode',
            child: _pickerRow(
              icon: Icons.swap_horiz_rounded,
              title: context.l10n.readingMode,
              options: _directionOptions,
              current: prefs.direction,
              onPicked: prefs.setDirection,
            ),
          ),
          SettingsAnchoredRow(
            id: 'fit',
            child: _pickerRow(
              icon: Icons.fit_screen_outlined,
              title: context.l10n.fit,
              options: _fitOptions,
              current: prefs.fitMode,
              onPicked: prefs.setFitMode,
            ),
          ),
          SettingsAnchoredRow(
            id: 'paperPageTurn',
            child: _toggleRow(
              icon: Icons.auto_stories_outlined,
              title: context.l10n.paperPageTurn,
              value: prefs.paperPageTurn,
              onChanged: (v) async {
                await prefs.setPaperPageTurn(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'showPageNumber',
            child: _toggleRow(
              icon: Icons.format_list_numbered_rounded,
              title: context.l10n.showPageNumber,
              value: prefs.showPageNumber,
              onChanged: (v) async {
                await prefs.setShowPageNumber(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'background',
            child: _pickerRow(
              icon: Icons.format_paint_outlined,
              title: context.l10n.background,
              options: _backgroundOptions,
              current: prefs.mangaBackground,
              onPicked: prefs.setMangaBackground,
            ),
          ),
          SettingsAnchoredRow(
            id: 'colourFilter',
            child: _pickerRow(
              icon: Icons.filter_b_and_w_rounded,
              title: context.l10n.colourFilter,
              options: _filterOptions,
              current: prefs.colorFilter,
              onPicked: prefs.setColorFilter,
            ),
          ),
          SettingsAnchoredRow(
            id: 'orientationLock',
            child: _pickerRow(
              icon: Icons.screen_rotation_outlined,
              title: context.l10n.orientationLock,
              options: _orientationOptions,
              current: prefs.orientation,
              onPicked: prefs.setOrientation,
            ),
          ),
          SettingsAnchoredRow(
            id: 'doublePageLandscape',
            child: _toggleRow(
              icon: Icons.vertical_split_rounded,
              title: context.l10n.doublePageLandscape,
              subtitle: context.l10n.pairFacingPagesInALandscapeSpread,
              value: prefs.doublePageLandscape,
              onChanged: (v) async {
                await prefs.setDoublePageLandscape(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'cropBorders',
            child: _toggleRow(
              icon: Icons.crop_outlined,
              title: context.l10n.cropBorders,
              subtitle: context.l10n.trimNearUniformEdgeMarginsFromAPage,
              value: prefs.cropBorders,
              onChanged: (v) async {
                await prefs.setCropBorders(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'preloadPages',
            child: _sliderRow(
              icon: Icons.layers_outlined,
              title: context.l10n.preloadPages,
              value: prefs.preloadCount.toDouble(),
              min: 1,
              max: 8,
              divisions: 7,
              format: (v) => '${v.round()}',
              onChangeEnd: (v) => prefs.setPreloadCount(v.round()),
            ),
          ),
          SettingsAnchoredRow(
            id: 'keepScreenOn',
            child: _toggleRow(
              icon: Icons.screen_lock_portrait_outlined,
              title: context.l10n.keepScreenOn,
              value: prefs.keepScreenOn,
              onChanged: (v) async {
                await prefs.setKeepScreenOn(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'readerFullscreen',
            child: _toggleRow(
              icon: Icons.fullscreen_rounded,
              title: context.l10n.readerFullscreen,
              value: prefs.fullscreen,
              onChanged: (v) async {
                await prefs.setFullscreen(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'mangaTranslationSettings',
            child: SettingsTile(
              icon: Icons.translate_rounded,
              title: context.l10n.mangaTranslationSettings,
              onTap: _openMangaTranslationSettings,
            ),
          ),
          SettingsAnchoredRow(
            id: 'mangaTranslationAppearance',
            child: SettingsTile(
              icon: Icons.palette_outlined,
              title: context.l10n.mangaTranslationAppearance,
              subtitle: context.l10n.mangaTranslationAppearanceSubtitle,
              onTap: _openMangaTranslationAppearanceSettings,
            ),
          ),
        ],
      ),
      SettingsSectionLabel(context.l10n.gestures),
      SettingsCard(
        children: [
          SettingsAnchoredRow(
            id: 'tapZones',
            child: Builder(
              builder: (rowContext) => SettingsTile(
                icon: Icons.touch_app_outlined,
                title: context.l10n.tapZones,
                subtitle: context.l10n.whatTappingEachPartOfThePageDoes,
                onTap: () => pushSettingsRoute<void>(
                  context,
                  SettingsContainerExpandRoute<void>(
                    originRect: settingsNavigatorOriginRect(rowContext),
                    builder: (_) => const TapZonesScreen(),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      SettingsSectionLabel(context.l10n.modeNovel),
      SettingsCard(
        children: [
          SettingsAnchoredRow(
            id: 'font',
            child: _pickerRow(
              icon: Icons.font_download_outlined,
              title: context.l10n.font,
              options: _fontOptions,
              current: prefs.fontFamily,
              onPicked: prefs.setFontFamily,
            ),
          ),
          SettingsAnchoredRow(
            id: 'theme',
            child: _pickerRow(
              icon: Icons.style_outlined,
              title: context.l10n.theme,
              options: _themeOptions,
              current: prefs.theme,
              onPicked: prefs.setTheme,
            ),
          ),
          SettingsAnchoredRow(
            id: 'fontSize',
            child: _sliderRow(
              icon: Icons.format_size_rounded,
              title: context.l10n.fontSize,
              value: prefs.fontSize,
              min: 12,
              max: 28,
              format: (v) => v.round().toString(),
              onChangeEnd: prefs.setFontSize,
            ),
          ),
          SettingsAnchoredRow(
            id: 'lineHeight',
            child: _sliderRow(
              icon: Icons.format_line_spacing_rounded,
              title: context.l10n.lineHeight,
              value: prefs.lineHeight,
              min: 1.2,
              max: 2.4,
              format: (v) => v.toStringAsFixed(1),
              onChangeEnd: prefs.setLineHeight,
            ),
          ),
          SettingsAnchoredRow(
            id: 'margin',
            child: _sliderRow(
              icon: Icons.format_indent_increase_rounded,
              title: context.l10n.margin,
              value: prefs.marginWidth,
              min: 0,
              max: 48,
              format: (v) => '${v.round()}',
              onChangeEnd: prefs.setMarginWidth,
            ),
          ),
          SettingsAnchoredRow(
            id: 'justifyText',
            child: _toggleRow(
              icon: Icons.format_align_justify_rounded,
              title: context.l10n.justifyText,
              value: prefs.textAlignJustify,
              onChanged: (v) async {
                await prefs.setTextAlignJustify(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'textDirection',
            child: _pickerRow(
              icon: Icons.format_textdirection_r_to_l_rounded,
              title: context.l10n.textDirection,
              options: _textDirectionOptions,
              current: prefs.textDirection,
              onPicked: prefs.setTextDirection,
            ),
          ),
          SettingsAnchoredRow(
            id: 'paragraphSpacing',
            child: _sliderRow(
              icon: Icons.view_stream_outlined,
              title: context.l10n.paragraphSpacing,
              value: prefs.paragraphSpacing,
              min: 0,
              max: 24,
              format: (v) => '${v.round()}',
              onChangeEnd: prefs.setParagraphSpacing,
            ),
          ),
          SettingsAnchoredRow(
            id: 'paginated',
            child: _toggleRow(
              icon: Icons.auto_stories_outlined,
              title: context.l10n.paginated,
              subtitle: context.l10n.bookStylePagesInsteadOfAContinuousScroll,
              value: prefs.novelPaginated,
              onChanged: (v) async {
                await prefs.setNovelPaginated(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          if (prefs.novelPaginated)
            SettingsAnchoredRow(
              id: 'novelPaperPageTurn',
              child: _toggleRow(
                icon: Icons.auto_stories_outlined,
                title: context.l10n.paperPageTurn,
                value: prefs.novelPaperPageTurn,
                onChanged: (v) async {
                  await prefs.setNovelPaperPageTurn(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
          SettingsAnchoredRow(
            id: 'keepScreenOn',
            child: _toggleRow(
              icon: Icons.screen_lock_portrait_outlined,
              title: context.l10n.keepScreenOn,
              value: prefs.keepScreenOn,
              onChanged: (v) async {
                await prefs.setKeepScreenOn(v);
                if (mounted) setState(() {});
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'readerFullscreen',
            child: _toggleRow(
              icon: Icons.fullscreen_rounded,
              title: context.l10n.readerFullscreen,
              value: prefs.fullscreen,
              onChanged: (v) async {
                await prefs.setFullscreen(v);
                if (mounted) setState(() {});
              },
            ),
          ),
        ],
      ),
    ];
    final page = useMobileSettings ? widget.mobilePage : null;
    final body = SettingsSearchList(
      padding: const EdgeInsets.only(top: 4, bottom: 28),
      children: page == null
          ? legacyGroups
          : _mobileSections(context, page, legacyGroups),
    );
    if (page == null) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: floatingGlassPageAppBar(
          settingsAppBar(context.l10n.reader),
          keepBottom: false,
        ),
        body: body,
      );
    }
    return SettingsScaffold(title: page.label(context.l10n), body: body);
  }
}
