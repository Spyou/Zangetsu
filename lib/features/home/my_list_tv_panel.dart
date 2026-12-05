import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/cache/app_image_cache.dart';
import '../../core/di/injector.dart';
import '../../core/models/media_detail.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/models/watch_status.dart';
import '../../core/playback/watch_history.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/zmode/metadata_repository.dart';
import '../../core/zmode/zmode_ids.dart';
import 'cubit/my_list_cubit.dart';

/// Whether [item] is a series in the catalogue: its `zm://tv/...` link says
/// so even when the saved `tmdbIsTv` flag was lost.
bool _isCatalogueSeries(MediaItem item) =>
    ZmodeIds.parseShow(item.url)?.kind == ZKind.tv;

/// Episodes (or chapters) watched through, read from the last one played:
/// that one counts once it is finished. Null for titles without episode
/// numbers, such as movies.
int? episodesWatchedFrom(HistoryEntry h) {
  final n = h.episodeNumber;
  if (n == null || n <= 0) return null;
  final watched = h.finished ? n.floor() : n.ceil() - 1;
  return watched > 0 ? watched : null;
}

/// Catalogue copy shown on top of what a list entry carries.
class MyListTvPanelMeta {
  /// Creates the copy for one title.
  const MyListTvPanelMeta({this.year, this.description, this.episodeCount});

  /// Release year, when the catalogue reports one.
  final String? year;

  /// Plain-text synopsis, when the catalogue reports one.
  final String? description;

  /// Number of episodes or chapters the catalogue lists, when known.
  final int? episodeCount;
}

/// The top-left copy of the TV My List page for one entry, shown over the
/// Home-style backdrop: the logo (or title), a type / year / episodes line
/// with the rating, the list status with progress, and a short synopsis.
///
/// Display only; the backdrop stage swaps it as focus moves.
class MyListTvStageInfo extends StatelessWidget {
  /// Creates the copy for [entry].
  const MyListTvStageInfo({
    super.key,
    required this.entry,
    required this.logoUrl,
    this.lookupItem,
    this.reading = false,
    this.lastWatched,
  });

  /// The entry shown.
  final MyListEntry entry;

  /// The latest episode played of this title on this device, for own-list
  /// entries, which carry no progress of their own. Null when never played.
  final HistoryEntry? lastWatched;

  /// Title logo art, when one is known.
  final String? logoUrl;

  /// Maps a list item to the item to look its copy up by. Tracker stubs
  /// carry no catalogue url until they are re-keyed. Null uses the item.
  final MediaItem Function(MediaItem item)? lookupItem;

  /// Reading mode: says "Chapter" instead of "Episode".
  final bool reading;

  /// Catalogue copy per title, kept across focus moves.
  static final Map<String, Future<MyListTvPanelMeta?>> _metaCache = {};

  /// Year, synopsis and episode count, fetched once per title. Only
  /// catalogue (`zm://`) titles are looked up, and only up to the first
  /// answer, so moving over a poster never scrapes a source.
  static Future<MyListTvPanelMeta?> _metaFor(MediaItem m) {
    if (!ZmodeIds.isZ(m.url) || !sl.isRegistered<MetadataRepository>()) {
      return Future.value(null);
    }
    if (_metaCache.length > 200) _metaCache.clear();
    return _metaCache.putIfAbsent(m.url, () {
      MyListTvPanelMeta of(MediaDetail d) => MyListTvPanelMeta(
        year: d.year,
        description: d.description,
        episodeCount: d.episodes.isEmpty ? null : d.episodes.length,
      );
      final done = Completer<MyListTvPanelMeta?>();
      unawaited(
        sl<MetadataRepository>()
            .detail(
              m.url,
              onPartial: (d) {
                if (!done.isCompleted) done.complete(of(d));
              },
              abandoned: () => done.isCompleted,
            )
            .then((d) {
              if (!done.isCompleted) done.complete(of(d));
            })
            .catchError((Object _) {
              if (!done.isCompleted) done.complete(null);
            }),
      );
      return done.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => null,
      );
    });
  }

  @override
  Widget build(BuildContext context) => _MyListTvPanelInfo(
    entry: entry,
    logoUrl: logoUrl,
    meta: _metaFor(lookupItem?.call(entry.item) ?? entry.item),
    reading: reading,
    lastWatched: lastWatched,
  );
}

/// The copy for one entry: logo or title, the type / year /
/// episodes line with the score, the status with progress, and up to four
/// lines of synopsis.
class _MyListTvPanelInfo extends StatelessWidget {
  /// Creates the copy for [entry].
  const _MyListTvPanelInfo({
    required this.entry,
    required this.logoUrl,
    required this.meta,
    required this.reading,
    this.lastWatched,
  });

  /// The entry shown.
  final MyListEntry entry;

  /// The latest episode played on this device, filling in progress for
  /// entries that carry none.
  final HistoryEntry? lastWatched;

  /// Title logo art, when one is known.
  final String? logoUrl;

  /// Catalogue copy, still loading or null when there is none.
  final Future<MyListTvPanelMeta?>? meta;

  /// Reading mode: chapters instead of episodes.
  final bool reading;

  /// The kind of title for the meta line.
  String get _typeLabel => switch (entry.item.type) {
    ProviderType.anime => 'Anime',
    ProviderType.movie =>
      entry.item.tmdbIsTv || entry.tmdbIsTv || _isCatalogueSeries(entry.item)
          ? 'Series'
          : 'Movie',
    ProviderType.manga => 'Manga',
    ProviderType.novel => 'Novel',
  };

  /// "Chapter" for reading titles, "Episode" for the rest.
  bool get _chapters =>
      reading ||
      entry.item.type == ProviderType.manga ||
      entry.item.type == ProviderType.novel;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<MyListTvPanelMeta?>(
      future: meta,
      builder: (context, snap) {
        final m = snap.data;
        final total = entry.totalEpisodes ?? m?.episodeCount;
        final unit = _chapters ? 'chapter' : 'episode';
        final parts = <String>[
          _typeLabel,
          if ((m?.year ?? '').isNotEmpty) m!.year!,
          if (total != null && total > 0)
            '$total ${total == 1 ? unit : '${unit}s'}',
        ];
        final desc = m?.description
            ?.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
            .replaceAll(RegExp(r'<[^>]*>'), '')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _titleOrLogo(context),
            const SizedBox(height: 10),
            Row(
              children: [
                Flexible(
                  child: Text(
                    parts.join('  •  '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (entry.item.score != null) ...[
                  const SizedBox(width: 12),
                  _MyListTvScoreChip(score: entry.item.score!),
                ],
              ],
            ),
            ..._status(total),
            if (desc != null && desc.isNotEmpty) ...[
              const SizedBox(height: 12),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    const style = TextStyle(
                      color: Color(0xDBFFFFFF),
                      fontSize: 13,
                      height: 1.45,
                    );
                    final lines = (box.maxHeight / (13 * 1.45)).floor().clamp(
                      0,
                      4,
                    );
                    if (lines == 0) return const SizedBox.shrink();
                    return Text(
                      desc,
                      maxLines: lines,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    );
                  },
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  /// The status line ("Watching  Episode 3 of 12 ... 9 left") and its
  /// progress bar. Empty for an entry saved without a status or progress.
  List<Widget> _status(int? total) {
    final status = entry.status;
    final last = lastWatched;
    final progress =
        entry.progress ?? (last == null ? null : episodesWatchedFrom(last));
    final resume = last == null ? null : _resumeLine(last);
    if (status == null && progress == null && resume == null) {
      return const [];
    }
    final word = _chapters ? 'Chapter' : 'Episode';
    final hasTotal = progress != null && total != null && total > 0;
    return [
      const SizedBox(height: 14),
      Row(
        children: [
          if (status != null) ...[
            Text(
              labelFor(status, reading: reading),
              style: TextStyle(
                color: AppColors.accent,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 8),
          ],
          if (progress != null)
            Flexible(
              child: Text(
                hasTotal ? '$word $progress of $total' : '$word $progress',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (hasTotal && total > progress) ...[
            const Spacer(),
            Text(
              '${total - progress} left',
              style: const TextStyle(
                color: AppColors.textTertiary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
      if (hasTotal) ...[
        const SizedBox(height: 7),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: SizedBox(
            height: 5,
            child: LinearProgressIndicator(
              value: (progress / total).clamp(0.0, 1.0),
              backgroundColor: Colors.white.withValues(alpha: 0.12),
              color: AppColors.accent,
            ),
          ),
        ),
      ],
      if (resume != null) ...[
        const SizedBox(height: 8),
        Text(
          resume,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: AppColors.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        // How far into that episode the viewer got, like Continue Watching.
        if (last!.duration.inMilliseconds > 0) ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox(
              height: 4,
              child: LinearProgressIndicator(
                value: last.progress.clamp(0.0, 1.0),
                backgroundColor: Colors.white.withValues(alpha: 0.12),
                color: AppColors.accent,
              ),
            ),
          ),
        ],
      ],
    ];
  }

  /// "Episode 6 · stopped at 12:31 of 23:40" for an episode left part way;
  /// null when the last one played was finished or never really started.
  String? _resumeLine(HistoryEntry h) {
    if (h.finished || h.position.inSeconds < 10) return null;
    final at = '${_clock(h.position)} of ${_clock(h.duration)}';
    final n = h.episodeNumber;
    if (n == null) return 'Stopped at $at';
    final word = _chapters ? 'Chapter' : 'Episode';
    final number = n == n.roundToDouble() ? '${n.round()}' : '$n';
    return '$word $number  •  stopped at $at';
  }

  /// `m:ss`, or `h:mm:ss` past an hour.
  static String _clock(Duration d) {
    final s = d.inSeconds;
    String two(int v) => v.toString().padLeft(2, '0');
    return s >= 3600
        ? '${s ~/ 3600}:${two(s % 3600 ~/ 60)}:${two(s % 60)}'
        : '${s ~/ 60}:${two(s % 60)}';
  }

  /// The logo art when there is one, else the title in large type.
  Widget _titleOrLogo(BuildContext context) {
    final logo = logoUrl;
    if (logo == null || logo.isEmpty) return _title();
    final mq = MediaQuery.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 62, maxWidth: 300),
      child: CachedNetworkImage(
        imageUrl: logo,
        cacheManager: AppImageCache.manager,
        fit: BoxFit.contain,
        alignment: AlignmentDirectional.centerStart.resolve(
          Directionality.of(context),
        ),
        memCacheWidth: (300 * mq.devicePixelRatio).round(),
        fadeInDuration: const Duration(milliseconds: 200),
        fadeOutDuration: const Duration(milliseconds: 150),
        placeholder: (_, _) => _title(),
        errorWidget: (_, _, _) => _title(),
      ),
    );
  }

  /// The title as big text, used when there is no logo or it is loading.
  Widget _title() => Text(
    entry.item.title,
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: AppText.largeTitle.copyWith(
      fontSize: 32,
      height: 1.05,
      letterSpacing: -0.6,
      fontWeight: FontWeight.w800,
    ),
  );
}

/// Small rating chip: the 0-100 catalogue score shown out of ten.
class _MyListTvScoreChip extends StatelessWidget {
  /// Creates the chip for [score].
  const _MyListTvScoreChip({required this.score});

  /// Catalogue score, 0-100.
  final int score;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFFF5C518),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        (score / 10).toStringAsFixed(1),
        style: const TextStyle(
          color: Colors.black,
          fontSize: 13,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}
