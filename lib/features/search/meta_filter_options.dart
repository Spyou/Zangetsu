import 'package:flutter/widgets.dart';

import '../../core/zmode/metadata_filters.dart';
import '../../core/zmode/zmode_ids.dart';
import '../../l10n/l10n.dart';
import 'meta_filter_dialog_tv.dart';

/// Years offered in the Year filter, newest first.
List<int> metaFilterYears() {
  final now = DateTime.now().year;
  return [for (var y = now; y > now - 25; y--) y];
}

/// Whether [kind] is a movie / TV catalogue (no seasons, two formats).
bool metaKindIsVideo(ZKind kind) => kind == ZKind.movie || kind == ZKind.tv;

/// Formats [kind]'s catalogue can filter by.
List<MetaFormat> metaFormatsFor(ZKind kind) {
  if (metaKindIsVideo(kind)) return const [MetaFormat.tv, MetaFormat.movie];
  if (kind == ZKind.anime) {
    return const [
      MetaFormat.tv,
      MetaFormat.movie,
      MetaFormat.ova,
      MetaFormat.special,
    ];
  }
  return const [];
}

/// Minimum scores offered in the score filter.
const metaFilterScores = [50, 60, 70, 80, 90];

/// One choice inside a [MetaFilterGroup].
@immutable
class MetaFilterChoice {
  /// Choice [id] (enum name, year or genre) shown as [label].
  const MetaFilterChoice(this.id, this.label, {required this.on});

  /// Value sent back to pick this choice.
  final String id;

  /// Text shown for it.
  final String label;

  /// Whether it is picked now.
  final bool on;

  /// Wire form for the phone remote.
  Map<String, dynamic> toJson() => {'id': id, 'label': label, 'on': on};
}

/// One titled filter row (Genres, Sort, Format...).
@immutable
class MetaFilterGroup {
  /// Group [key] titled [title]; [multi] allows several picks (genres).
  const MetaFilterGroup(
    this.key,
    this.title,
    this.choices, {
    this.multi = false,
  });

  /// Stable key the phone sends back (`genres`, `sort`, `format`...).
  final String key;

  /// Row title.
  final String title;

  /// The choices in display order.
  final List<MetaFilterChoice> choices;

  /// True when several choices can be on together.
  final bool multi;

  /// Wire form for the phone remote.
  Map<String, dynamic> toJson() => {
    'key': key,
    'title': title,
    'multi': multi,
    'choices': [for (final c in choices) c.toJson()],
  };
}

/// Every filter row for [kind] with what [f] has picked, in the same order
/// as the TV Filters & Genres page.
List<MetaFilterGroup> metaFilterGroups(
  BuildContext context,
  ZKind kind,
  MetaFilters f, {
  bool showStatus = true,
}) {
  final l10n = context.l10n;
  final formats = metaFormatsFor(kind);
  return [
    MetaFilterGroup('genres', l10n.genres, [
      for (final g in metaGenresFor(kind, adult: f.adult))
        MetaFilterChoice(g, g, on: f.genres.contains(g)),
    ], multi: true),
    MetaFilterGroup('sort', l10n.sortBy, [
      for (final s in MetaSort.values)
        MetaFilterChoice(s.name, metaSortLabel(context, s), on: f.sort == s),
    ]),
    if (formats.isNotEmpty)
      MetaFilterGroup('format', l10n.format, [
        for (final v in formats)
          MetaFilterChoice(v.name, metaFormatLabel(v), on: f.format == v),
      ]),
    if (showStatus)
      MetaFilterGroup('status', l10n.status, [
        for (final v in MetaStatus.values)
          MetaFilterChoice(v.name, metaStatusLabel(v), on: f.status == v),
      ]),
    if (!metaKindIsVideo(kind))
      MetaFilterGroup('season', l10n.season, [
        for (final v in MetaSeason.values)
          MetaFilterChoice(v.name, metaSeasonLabel(v), on: f.season == v),
      ]),
    MetaFilterGroup('year', l10n.year, [
      for (final y in metaFilterYears())
        MetaFilterChoice('$y', '$y', on: f.year == y),
    ]),
    MetaFilterGroup('score', l10n.minimumScore, [
      for (final s in metaFilterScores)
        MetaFilterChoice('$s', '$s+', on: f.minScore == s),
    ]),
  ];
}

/// [f] with choice [id] of group [key] flipped, the way the TV page does
/// it: a genre toggles; any other choice turns on, or back to Any when it
/// was already on (sort stays on its pick). Null for an unknown key or id,
/// or a genre not in [genres] (the catalogue's list) when that is given.
MetaFilters? metaFilterToggled(
  MetaFilters f,
  String key,
  String id, {
  List<String>? genres,
}) {
  T? byName<T extends Enum>(List<T> values) {
    for (final v in values) {
      if (v.name == id) return v;
    }
    return null;
  }

  switch (key) {
    case 'genres':
      if (genres != null && !genres.contains(id) && !f.genres.contains(id)) {
        return null;
      }
      final next = [...f.genres];
      next.contains(id) ? next.remove(id) : next.add(id);
      return f.copyWith(genres: next);
    case 'sort':
      final v = byName(MetaSort.values);
      return v == null ? null : f.copyWith(sort: v);
    case 'format':
      final v = byName(MetaFormat.values);
      if (v == null) return null;
      return f.format == v
          ? f.copyWith(clearFormat: true)
          : f.copyWith(format: v);
    case 'status':
      final v = byName(MetaStatus.values);
      if (v == null) return null;
      return f.status == v
          ? f.copyWith(clearStatus: true)
          : f.copyWith(status: v);
    case 'season':
      final v = byName(MetaSeason.values);
      if (v == null) return null;
      return f.season == v
          ? f.copyWith(clearSeason: true)
          : f.copyWith(season: v);
    case 'year':
      final v = int.tryParse(id);
      if (v == null) return null;
      return f.year == v ? f.copyWith(clearYear: true) : f.copyWith(year: v);
    case 'score':
      final v = int.tryParse(id);
      if (v == null) return null;
      return f.minScore == v
          ? f.copyWith(clearScore: true)
          : f.copyWith(minScore: v);
  }
  return null;
}
