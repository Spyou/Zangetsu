import 'settings_page_sections.dart';
import '../../core/ui/settings_search_target.dart';
import 'settings_scaffold.dart';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../core/di/injector.dart';
import '../../core/metadata/tmdb.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/poster_source/custom_poster_prefs.dart';
import '../../core/poster_source/custom_poster_url_resolver.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/poster_card.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/tv/tv_adapt.dart';

const _previewItem = MediaItem(
  id: 'tmdb:tv:76479',
  title: 'The Boys',
  englishTitle: 'The Boys',
  cover: '${Tmdb.img}/w500/in1R2dDc421JxsoRWaIIAqVI2KE.jpg',
  banner: '${Tmdb.img}/w780/bq28ajZaoMyzEIm6REelqyqtEDZ.jpg',
  url: 'preview:the-boys',
  type: ProviderType.movie,
  sourceId: 'poster-preview',
  genres: ['Action'],
  isAdult: true,
  tmdbId: 76479,
  tmdbIsTv: true,
);

const _previewItems = [
  _previewItem,
  MediaItem(
    id: 'tmdb:tv:1396',
    title: 'Breaking Bad',
    englishTitle: 'Breaking Bad',
    cover: '${Tmdb.img}/w500/ggFHVNu6YYI5L9pCfOacjizRGt.jpg',
    banner: '${Tmdb.img}/w780/bsNm9z2TJfe0WO3RedPGWQ8mG1X.jpg',
    url: 'preview:breaking-bad',
    type: ProviderType.movie,
    sourceId: 'poster-preview',
    genres: ['Crime'],
  ),
  MediaItem(
    id: 'tmdb:tv:94605',
    title: 'Arcane',
    englishTitle: 'Arcane',
    cover: '${Tmdb.img}/w500/fqldf2t8ztc9aiwn3k6mlX3tvRT.jpg',
    url: 'preview:arcane',
    type: ProviderType.movie,
    sourceId: 'poster-preview',
    genres: ['Animation'],
  ),
];

class PosterCardSettingsScreen extends StatefulWidget {
  const PosterCardSettingsScreen({super.key});

  @override
  State<PosterCardSettingsScreen> createState() =>
      _PosterCardSettingsScreenState();
}

class _PosterCardSettingsScreenState extends State<PosterCardSettingsScreen> {
  PlaybackPrefs get prefs => sl<PlaybackPrefs>();

  Future<void> _change(Future<void> change) async {
    await change;
    if (mounted) setState(() {});
  }

  Widget _switch(
    IconData icon,
    String title,
    String subtitle,
    bool value,
    Future<void> Function(bool) save, {
    bool enabled = true,
    String? searchId,
  }) {
    void flip(bool selected) => _change(save(selected));
    return SettingsTile(
      icon: icon,
      title: title,
      searchId: searchId,
      subtitle: subtitle,
      subtitleMaxLines: 2,
      onTap: enabled ? () => flip(!value) : null,
      trailing: Switch.adaptive(
        value: value,
        activeThumbColor: useMobileSettings ? null : AppColors.accent,
        onChanged: enabled ? flip : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = prefs.posterCardLayout == PosterCardLayout.wide;
    final l = context.l10n;
    final mobile = useMobileSettings;
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: useMobileSettings
          ? context.l10n.settingsPosterAppearance
          : 'Poster cards',
      body: SettingsSearchList(
        padding: const EdgeInsets.only(top: 4, bottom: 32),
        children: [
          SettingsSectionLabel(
            mobile ? l.settingsPreview : 'Preview',
            first: true,
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final gridColumns = posterGridColumns(context);
              final sampleCount = gridColumns
                  .clamp(1, _previewItems.length)
                  .toInt();
              final rowWidth = constraints.maxWidth.clamp(0.0, 440.0);
              final width =
                  (rowWidth - 32 - 12 * (gridColumns - 1)) / gridColumns;
              final previewWidth =
                  (width * sampleCount + 12 * (sampleCount - 1) + 32)
                      .clamp(0.0, rowWidth)
                      .toDouble();
              final height = posterCellHeight(
                width,
                textScaler: MediaQuery.textScalerOf(context),
                wide: wide,
                titleInside: posterTitleInside(context, wide: wide),
              );
              return SizedBox(
                height: height + 12,
                child: Center(
                  child: SizedBox(
                    width: previewWidth,
                    height: height,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        children: [
                          for (var index = 0; index < sampleCount; index++) ...[
                            if (index == 1)
                              VerticalDivider(
                                width: 12,
                                thickness: 1,
                                color: mobile
                                    ? SettingsPresentation.dividerColor(context)
                                    : AppColors.textTertiary,
                              )
                            else if (index > 1)
                              const SizedBox(width: 12),
                            SizedBox(
                              width: width,
                              height: height,
                              child: PosterCard(
                                title: _previewItems[index].title,
                                imageUrl: _previewItems[index].cover,
                                wideImageUrl: _previewItems[index].banner,
                                logoItem: index == 0 ? _previewItem : null,
                                cellWidth: width,
                                qualityBadge: index == 0 ? 'HD' : null,
                                genres: _previewItems[index].genres,
                                isAdult: _previewItems[index].isAdult,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          SettingsSectionLabel(
            mobile ? l.settingsPosterShape : 'Shape',
            searchId: 'settingsPosterShape',
          ),
          SettingsCard(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<PosterCardLayout>(
                    segments: const [
                      ButtonSegment(
                        value: PosterCardLayout.portrait,
                        label: Text('Portrait'),
                        icon: Icon(Icons.crop_portrait_rounded),
                      ),
                      ButtonSegment(
                        value: PosterCardLayout.wide,
                        label: Text('Landscape'),
                        icon: Icon(Icons.crop_landscape_rounded),
                      ),
                    ],
                    selected: {prefs.posterCardLayout},
                    onSelectionChanged: (value) =>
                        _change(prefs.setPosterCardLayout(value.first)),
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Text(
              'Landscape uses a backdrop when available. Otherwise the full poster fits without cropping.',
              style: AppText.caption.copyWith(
                color: mobile
                    ? SettingsPresentation.subtitleColor(context)
                    : AppColors.textTertiary,
              ),
            ),
          ),
          SettingsSectionLabel(mobile ? l.subtitleSize : 'Size'),
          SettingsCard(
            children: [
              SettingsAnchoredRow(
                id: 'settingsPortraitSize',
                child: _sizeControl(
                  mobile ? l.settingsPortraitSize : 'Portrait card size',
                  prefs.posterPortraitSize,
                  prefs.setPosterPortraitSize,
                ),
              ),
              SettingsAnchoredRow(
                id: 'settingsLandscapeSize',
                child: _sizeControl(
                  mobile ? l.settingsLandscapeSize : 'Landscape card size',
                  prefs.posterLandscapeSize,
                  prefs.setPosterLandscapeSize,
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Text(
              'Card size applies to poster rows and grids throughout the app.',
              style: AppText.caption.copyWith(
                color: mobile
                    ? SettingsPresentation.subtitleColor(context)
                    : AppColors.textTertiary,
              ),
            ),
          ),
          SettingsSectionLabel(
            mobile ? l.settingsTitlePlacement : 'Title',
            searchId: 'settingsTitlePlacement',
          ),
          SettingsCard(
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!mobile)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 10),
                        child: Text('Title placement'),
                      ),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<PosterTitlePlacement>(
                        segments: [
                          ButtonSegment(
                            value: PosterTitlePlacement.adaptive,
                            label: Text(mobile ? l.auto : 'Automatic'),
                          ),
                          ButtonSegment(
                            value: PosterTitlePlacement.inside,
                            label: Text(
                              mobile ? l.settingsInsideImage : 'Inside image',
                            ),
                          ),
                          ButtonSegment(
                            value: PosterTitlePlacement.below,
                            label: Text(
                              mobile ? l.settingsBelowImage : 'Below image',
                            ),
                          ),
                        ],
                        selected: {prefs.posterTitlePlacement},
                        onSelectionChanged: (value) =>
                            _change(prefs.setPosterTitlePlacement(value.first)),
                      ),
                    ),
                  ],
                ),
              ),
              _switch(
                Icons.title_rounded,
                mobile ? l.settingsTitleArtwork : 'Title artwork',
                'Use the real logo when available; otherwise show text',
                prefs.posterTitleStyle == PosterTitleStyle.artwork,
                (enabled) => prefs.setPosterTitleStyle(
                  enabled ? PosterTitleStyle.artwork : PosterTitleStyle.text,
                ),
                searchId: 'settingsTitleArtwork',
              ),
            ],
          ),
          SettingsSectionLabel(
            l.settingsPosterBadgeStyle,
            searchId: 'settingsPosterBadgeStyle',
          ),
          SettingsCard(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<PosterBadgeStyle>(
                    segments: [
                      ButtonSegment(
                        value: PosterBadgeStyle.tinted,
                        label: Text(l.settingsPosterBadgeTinted),
                      ),
                      ButtonSegment(
                        value: PosterBadgeStyle.classic,
                        label: Text(l.settingsPosterBadgeClassic),
                      ),
                    ],
                    selected: {prefs.posterBadgeStyle},
                    onSelectionChanged: (value) =>
                        _change(prefs.setPosterBadgeStyle(value.first)),
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Text(
              prefs.posterBadgeStyle == PosterBadgeStyle.tinted
                  ? l.settingsPosterBadgeTintedDescription
                  : l.settingsPosterBadgeClassicDescription,
              style: AppText.caption.copyWith(
                color: mobile
                    ? SettingsPresentation.subtitleColor(context)
                    : AppColors.textTertiary,
              ),
            ),
          ),
          SettingsSectionLabel(mobile ? l.settingsPosterLabels : 'Labels'),
          SettingsCard(
            children: [
              _switch(
                Icons.hd_outlined,
                mobile ? l.quality : 'Quality',
                'Shown when the source reports it',
                prefs.posterQualityBadge,
                prefs.setPosterQualityBadge,
                searchId: 'quality',
              ),
              _switch(
                Icons.subtitles_outlined,
                mobile ? l.settingsPosterAudioLabel : 'Sub / dub',
                'Shown when the source reports it',
                prefs.posterAudioBadge,
                prefs.setPosterAudioBadge,
                searchId: 'settingsPosterAudioLabel',
              ),
              _switch(
                Icons.star_outline_rounded,
                mobile ? l.score : 'Score',
                'Catalogue rating when available',
                prefs.posterScoreBadge,
                prefs.setPosterScoreBadge,
                searchId: 'score',
              ),
              _switch(
                Icons.category_outlined,
                mobile ? l.genres : 'Genre',
                wide
                    ? 'First available genre'
                    : 'Only available on landscape cards',
                prefs.posterGenreBadge,
                prefs.setPosterGenreBadge,
                searchId: 'genres',
                enabled: wide,
              ),
              _switch(
                Icons.eighteen_up_rating_outlined,
                mobile ? l.settingsPosterAdultLabel : '18+ rating',
                'Only for titles explicitly marked adult',
                prefs.posterAdultBadge,
                prefs.setPosterAdultBadge,
                searchId: 'settingsPosterAdultLabel',
              ),
              _switch(
                Icons.timelapse_rounded,
                mobile ? l.settingsPosterProgress : 'Watch progress',
                'Only where your tracker supplies a watched count',
                prefs.posterProgressBadge,
                prefs.setPosterProgressBadge,
                searchId: 'settingsPosterProgress',
              ),
            ],
          ),
          SettingsSectionLabel(context.l10n.customPosterSection),
          CustomPosterSourceSection(),
        ],
      ),
    );
  }

  Widget _sizeControl(
    String title,
    PosterCardSize size,
    Future<void> Function(PosterCardSize) save,
  ) => Builder(
    builder: (context) => Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              title,
              style: AppText.headline.copyWith(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: SettingsPresentation.useMobile(context)
                    ? Theme.of(context).colorScheme.onSurface
                    : AppColors.textPrimary,
              ),
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<PosterCardSize>(
              segments: const [
                ButtonSegment(
                  value: PosterCardSize.small,
                  label: Text('Small'),
                ),
                ButtonSegment(
                  value: PosterCardSize.standard,
                  label: Text('Default'),
                ),
                ButtonSegment(
                  value: PosterCardSize.large,
                  label: Text('Large'),
                ),
              ],
              selected: {size},
              onSelectionChanged: (selected) => _change(save(selected.first)),
            ),
          ),
        ],
      ),
    ),
  );
}

class CustomPosterSourceSection extends StatefulWidget {
  const CustomPosterSourceSection({super.key});
  @override
  State<CustomPosterSourceSection> createState() =>
      CustomPosterSourceSectionState();
}

class CustomPosterSourceSectionState extends State<CustomPosterSourceSection> {
  late TextEditingController _controller;
  String? _validationError;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: CustomPosterPrefs.pattern);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onPatternChanged(String value) {
    setState(() {
      _dirty = value != CustomPosterPrefs.pattern;
      _validationError = CustomPosterUrlResolver.validatePattern(value);
    });
  }

  Future<void> _save() async {
    await CustomPosterPrefs.setPattern(_controller.text);
    setState(() {
      _dirty = false;
      _controller.text = CustomPosterPrefs.pattern;
    });
  }

  Future<void> _clear() async {
    await CustomPosterPrefs.clearPattern();
    setState(() {
      _dirty = false;
      _controller.clear();
      _validationError = null;
    });
  }

  Future<void> _reset() async {
    await CustomPosterPrefs.reset();
    setState(() {
      _dirty = false;
      _controller.text = CustomPosterPrefs.pattern;
      _validationError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isActive = CustomPosterPrefs.pattern.trim().isNotEmpty;
    final mobile = SettingsPresentation.useMobile(context);
    final scheme = Theme.of(context).colorScheme;
    final cardSurface = mobile
        ? SettingsPresentation.cardColor(context)
        : AppColors.settingsCard;
    final accent = mobile
        ? SettingsPresentation.accent(context, cardSurface)
        : AppColors.accent;
    final secondary = mobile
        ? SettingsPresentation.subtitleColor(context)
        : AppColors.textSecondary;

    return SettingsCard(
      children: [
        ValueListenableBuilder<int>(
          valueListenable: CustomPosterPrefs.revision,
          builder: (context, _, _) {
            return SettingsTile(
              icon: Icons.image_outlined,
              searchId: 'customPosterUse',
              title: l10n.customPosterUse,
              subtitle: l10n.customPosterUseSub,
              subtitleMaxLines: 2,
              onTap: () =>
                  CustomPosterPrefs.setEnabled(!CustomPosterPrefs.enabled),
              trailing: Switch.adaptive(
                value: CustomPosterPrefs.enabled,
                activeThumbColor: useMobileSettings ? null : AppColors.accent,
                onChanged: (v) => CustomPosterPrefs.setEnabled(v),
              ),
            );
          },
        ),
        ValueListenableBuilder<int>(
          valueListenable: CustomPosterPrefs.revision,
          builder: (context, _, _) {
            return SettingsTile(
              icon: Icons.label_off_outlined,
              searchId: 'customPosterHideLabels',
              title: l10n.customPosterHideLabels,
              subtitle: l10n.customPosterHideLabelsSub,
              subtitleMaxLines: 2,
              onTap: () => CustomPosterPrefs.setHideLabelsOnCustom(
                !CustomPosterPrefs.hideLabelsOnCustom,
              ),
              trailing: Switch.adaptive(
                value: CustomPosterPrefs.hideLabelsOnCustom,
                activeThumbColor: useMobileSettings ? null : AppColors.accent,
                onChanged: CustomPosterPrefs.setHideLabelsOnCustom,
              ),
            );
          },
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                l10n.customPosterHelp(
                  '{imdb_id}, {tmdb_id}, {id}, {type}, {shape}',
                ),
                style: AppText.caption.copyWith(color: secondary),
              ),
            ),
            SettingsAnchoredRow(
              id: 'customPosterUrlLabel',
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: tvTextField(
                  TextField(
                    controller: _controller,
                    onChanged: _onPatternChanged,
                    maxLines: 2,
                    style: AppText.body.copyWith(
                      fontFamily: 'monospace',
                      color: mobile ? scheme.onSurface : AppColors.textPrimary,
                    ),
                    decoration: InputDecoration(
                      labelText: l10n.customPosterUrlLabel,
                      hintText:
                          'https://example.com/poster?id={imdb_id}&type={type}',
                      errorText: _validationError,
                      border: const OutlineInputBorder(),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      // Never persist a pattern the resolver would reject.
                      onPressed: _dirty && _validationError == null
                          ? _save
                          : null,
                      child: Text(l10n.save),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: isActive ? _clear : null,
                      child: Text(l10n.clear),
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (isActive)
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _reset,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: accent,
                          side: BorderSide(color: accent),
                        ),
                        child: Text(l10n.reset),
                      ),
                    ),
                ],
              ),
            ),
            if (isActive) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  l10n.customPosterActive,
                  style: AppText.caption.copyWith(color: accent),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Text(
                  l10n.customPosterApplyTo,
                  style: AppText.body.copyWith(
                    fontWeight: FontWeight.w600,
                    color: mobile ? scheme.onSurface : AppColors.textPrimary,
                  ),
                ),
              ),
              ValueListenableBuilder<int>(
                valueListenable: CustomPosterPrefs.revision,
                builder: (context, _, _) {
                  final surfaces = CustomPosterSurface.values;
                  return Column(
                    children: [
                      for (var i = 0; i < surfaces.length; i++) ...[
                        if (i > 0) SettingsCard.rowDivider(context),
                        _SurfaceToggleRow(surface: surfaces[i]),
                      ],
                    ],
                  );
                },
              ),
            ],
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                l10n.customPosterPlaceholders(
                  '{id}, {id_type}, {typed_id}, {type}, {shape}, {imdb_id}, {tmdb_id}, {tvdb_id}, {kitsu_id}, {anilist_id}, {mal_id}, {anidb_id}',
                  '{imdb_id?}',
                  '{imdb_id|tmdb_id|tvdb_id}',
                ),
                style: AppText.caption.copyWith(color: secondary),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SurfaceToggleRow extends StatelessWidget {
  const _SurfaceToggleRow({required this.surface});

  final CustomPosterSurface surface;

  static String _label(BuildContext context, CustomPosterSurface surface) {
    switch (surface) {
      case CustomPosterSurface.home:
        return context.l10n.customPosterSurfaceHome;
      case CustomPosterSurface.continueWatching:
        return context.l10n.customPosterSurfaceContinue;
      case CustomPosterSurface.collections:
        return context.l10n.customPosterSurfaceCollections;
      case CustomPosterSurface.library:
        return context.l10n.customPosterSurfaceLibrary;
      case CustomPosterSurface.search:
        return context.l10n.customPosterSurfaceSearch;
      case CustomPosterSurface.details:
        return context.l10n.customPosterSurfaceDetails;
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = CustomPosterPrefs.isSurfaceEnabled(surface);
    return SettingsTile(
      icon: Icons.check_circle_outline,
      title: _label(context, surface),
      searchId: switch (surface) {
        CustomPosterSurface.home => 'customPosterSurfaceHome',
        CustomPosterSurface.continueWatching => 'customPosterSurfaceContinue',
        CustomPosterSurface.collections => 'customPosterSurfaceCollections',
        CustomPosterSurface.library => 'customPosterSurfaceLibrary',
        CustomPosterSurface.search => 'customPosterSurfaceSearch',
        CustomPosterSurface.details => 'customPosterSurfaceDetails',
      },
      subtitleMaxLines: 1,
      onTap: () {
        CustomPosterPrefs.setSurfaceEnabled(surface, !enabled);
      },
      trailing: Switch.adaptive(
        value: enabled,
        activeThumbColor: useMobileSettings ? null : AppColors.accent,
        onChanged: (v) => CustomPosterPrefs.setSurfaceEnabled(surface, v),
      ),
    );
  }
}
