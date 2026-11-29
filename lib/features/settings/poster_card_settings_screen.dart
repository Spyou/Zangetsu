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
  }) {
    void flip(bool selected) => _change(save(selected));
    return SettingsTile(
      icon: icon,
      title: title,
      subtitle: subtitle,
      subtitleMaxLines: 2,
      onTap: enabled ? () => flip(!value) : null,
      trailing: Switch.adaptive(
        value: value,
        activeThumbColor: AppColors.accent,
        onChanged: enabled ? flip : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = prefs.posterCardLayout == PosterCardLayout.wide;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: settingsAppBar('Poster cards'),
      body: ListView(
        padding: const EdgeInsets.only(top: 4, bottom: 32),
        children: [
          const SettingsSectionLabel('Preview', first: true),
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
                              const VerticalDivider(
                                width: 12,
                                thickness: 1,
                                color: AppColors.textTertiary,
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
          const SettingsSectionLabel('Shape'),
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
              style: AppText.caption,
            ),
          ),
          const SettingsSectionLabel('Size'),
          SettingsCard(
            children: [
              _sizeControl(
                'Portrait card size',
                prefs.posterPortraitSize,
                prefs.setPosterPortraitSize,
              ),
              _sizeControl(
                'Landscape card size',
                prefs.posterLandscapeSize,
                prefs.setPosterLandscapeSize,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Text(
              'Card size applies to poster rows and grids throughout the app.',
              style: AppText.caption,
            ),
          ),
          const SettingsSectionLabel('Title'),
          SettingsCard(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(bottom: 10),
                      child: Text('Title placement'),
                    ),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<PosterTitlePlacement>(
                        segments: const [
                          ButtonSegment(
                            value: PosterTitlePlacement.adaptive,
                            label: Text('Automatic'),
                          ),
                          ButtonSegment(
                            value: PosterTitlePlacement.inside,
                            label: Text('Inside image'),
                          ),
                          ButtonSegment(
                            value: PosterTitlePlacement.below,
                            label: Text('Below image'),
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
                'Title artwork',
                'Use the real logo when available; otherwise show text',
                prefs.posterTitleStyle == PosterTitleStyle.artwork,
                (enabled) => prefs.setPosterTitleStyle(
                  enabled ? PosterTitleStyle.artwork : PosterTitleStyle.text,
                ),
              ),
            ],
          ),
          const SettingsSectionLabel('Labels'),
          SettingsCard(
            children: [
              _switch(
                Icons.hd_outlined,
                'Quality',
                'Shown when the source reports it',
                prefs.posterQualityBadge,
                prefs.setPosterQualityBadge,
              ),
              _switch(
                Icons.subtitles_outlined,
                'Sub / dub',
                'Shown when the source reports it',
                prefs.posterAudioBadge,
                prefs.setPosterAudioBadge,
              ),
              _switch(
                Icons.star_outline_rounded,
                'Score',
                'Catalogue rating when available',
                prefs.posterScoreBadge,
                prefs.setPosterScoreBadge,
              ),
              _switch(
                Icons.category_outlined,
                'Genre',
                wide
                    ? 'First available genre'
                    : 'Only available on landscape cards',
                prefs.posterGenreBadge,
                prefs.setPosterGenreBadge,
                enabled: wide,
              ),
              _switch(
                Icons.eighteen_up_rating_outlined,
                '18+ rating',
                'Only for titles explicitly marked adult',
                prefs.posterAdultBadge,
                prefs.setPosterAdultBadge,
              ),
              _switch(
                Icons.timelapse_rounded,
                'Watch progress',
                'Only where your tracker supplies a watched count',
                prefs.posterProgressBadge,
                prefs.setPosterProgressBadge,
              ),
            ],
          ),
          const SettingsSectionLabel('Custom Poster Source'),
          CustomPosterSourceSection(),
        ],
      ),
    );
  }

  Widget _sizeControl(
    String title,
    PosterCardSize size,
    Future<void> Function(PosterCardSize) save,
  ) => Padding(
    padding: const EdgeInsets.all(12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(title)),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<PosterCardSize>(
            segments: const [
              ButtonSegment(value: PosterCardSize.small, label: Text('Small')),
              ButtonSegment(
                value: PosterCardSize.standard,
                label: Text('Default'),
              ),
              ButtonSegment(value: PosterCardSize.large, label: Text('Large')),
            ],
            selected: {size},
            onSelectionChanged: (selected) => _change(save(selected.first)),
          ),
        ),
      ],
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

    return SettingsCard(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ValueListenableBuilder<int>(
              valueListenable: CustomPosterPrefs.revision,
              builder: (context, _, _) {
                return SettingsTile(
                  icon: Icons.image_outlined,
                  title: 'Use custom posters',
                  subtitle: 'Replace posters with art from an external service',
                  subtitleMaxLines: 2,
                  onTap: () =>
                      CustomPosterPrefs.setEnabled(!CustomPosterPrefs.enabled),
                  trailing: Switch.adaptive(
                    value: CustomPosterPrefs.enabled,
                    activeThumbColor: AppColors.accent,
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
                  title: 'Hide labels on custom posters',
                  subtitle:
                      'Custom art often includes its own ratings — hide our badges so they do not overlap',
                  subtitleMaxLines: 2,
                  onTap: () => CustomPosterPrefs.setHideLabelsOnCustom(
                    !CustomPosterPrefs.hideLabelsOnCustom,
                  ),
                  trailing: Switch.adaptive(
                    value: CustomPosterPrefs.hideLabelsOnCustom,
                    activeThumbColor: AppColors.accent,
                    onChanged: CustomPosterPrefs.setHideLabelsOnCustom,
                  ),
                );
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                'Enter a poster URL pattern from an external service (e.g. RPDB, PostersPlus). Placeholders like {imdb_id}, {tmdb_id}, {id}, {type}, {shape} are replaced per title. If a placeholder has no value, the original poster is kept.',
                style: AppText.caption.copyWith(color: AppColors.textSecondary),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: TextField(
                controller: _controller,
                onChanged: _onPatternChanged,
                maxLines: 2,
                style: AppText.body.copyWith(
                  fontFamily: 'monospace',
                ),
                decoration: InputDecoration(
                  labelText: 'URL pattern',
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
                          foregroundColor: AppColors.accent,
                          side: BorderSide(color: AppColors.accent),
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
                  'Custom poster source is active',
                  style: AppText.caption.copyWith(color: AppColors.accent),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Text(
                  'Apply custom posters to',
                  style: AppText.body.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              ValueListenableBuilder<int>(
                valueListenable: CustomPosterPrefs.revision,
                builder: (context, _, _) {
                  return Column(
                    children: [
                      for (final surface in CustomPosterSurface.values)
                        _SurfaceToggleRow(
                          surface: surface,
                        ),
                    ],
                  );
                },
              ),
            ],
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                'Supported placeholders: {id}, {id_type}, {typed_id}, {type}, {shape}, {imdb_id}, {tmdb_id}, {tvdb_id}, {kitsu_id}, {anilist_id}, {mal_id}, {anidb_id}. Optional form: {imdb_id?}. Pipe syntax: {imdb_id|tmdb_id|tvdb_id}.',
                style: AppText.caption.copyWith(
                  color: AppColors.textTertiary,
                ),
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
        return 'Home rows';
      case CustomPosterSurface.continueWatching:
        return 'Continue Watching';
      case CustomPosterSurface.collections:
        return 'Collections';
      case CustomPosterSurface.library:
        return 'My List / Library';
      case CustomPosterSurface.search:
        return 'Search results';
      case CustomPosterSurface.details:
        return 'Detail screen (Recommendations, Relations)';
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = CustomPosterPrefs.isSurfaceEnabled(surface);
    return SettingsTile(
      icon: Icons.check_circle_outline,
      title: _label(context, surface),
      subtitle: '',
      subtitleMaxLines: 1,
      onTap: () {
        CustomPosterPrefs.setSurfaceEnabled(surface, !enabled);
      },
      trailing: Switch.adaptive(
        value: enabled,
        activeThumbColor: AppColors.accent,
        onChanged: (v) => CustomPosterPrefs.setSurfaceEnabled(surface, v),
      ),
    );
  }
}
