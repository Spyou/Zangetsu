import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:gal/gal.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/di/injector.dart';
import '../../core/profiles/viewer_profile.dart';
import '../../core/cache/app_image_cache.dart';
import '../../core/profiles/profile_avatar_reference.dart';
import '../../core/profiles/viewer_profile_avatar.dart';
import '../auth/auth_cubit.dart';
import '../../core/stats/stats_model.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/settings_search_target.dart';
import '../settings/settings_scaffold.dart';
import 'stats_cubit.dart';

/// The active profile's private numbers: what they have watched and read, when,
/// and what they like. Plain facts only; nothing here is a score or a rank.
class StatsScreen extends StatelessWidget {
  const StatsScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      BlocProvider(create: (_) => StatsCubit(), child: const _StatsView());
}

class _StatsView extends StatefulWidget {
  const _StatsView();

  @override
  State<_StatsView> createState() => _StatsViewState();
}

// Chart colours that sit well with any theme accent.
const _sage = Color(0xFFA8D1B4);
const _sand = Color(0xFFCDC6A0);
const _steel = Color(0xFF8FB0C9);
const _stone = Color(0xFF6F6D63);
const _weekdays = [
  'Mondays',
  'Tuesdays',
  'Wednesdays',
  'Thursdays',
  'Fridays',
  'Saturdays',
  'Sundays',
];
const _partNames = ['morning', 'afternoon', 'evening', 'night'];

String _n(num v) => v.round().toString().replaceAllMapped(
  RegExp(r'\B(?=(\d{3})+(?!\d))'),
  (_) => ',',
);

/// Bar height: nothing is a faint thin line, anything else is at least a
/// visible stub so a quiet week doesn't look like a busy one.
double _barH(int v, int max, double full) =>
    v <= 0 ? 3 : math.max(full * 0.14, full * v / math.max(1, max));

/// A tonal fill: the theme accent over the card colour.
Color _tone(double alpha, {Color? over}) => Color.alphaBlend(
  AppColors.accent.withValues(alpha: alpha),
  over ?? AppColors.settingsCard,
);

class _StatsViewState extends State<_StatsView> {
  bool _reading = false;

  /// Draws the share card off-screen, saves it as a picture and opens the
  /// share sheet.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Ready before the share sheet opens.
    precacheImage(
      const AssetImage('assets/brand/zangetsu-logo-for-dark.png'),
      context,
    );
  }

  /// Loads the logo and the profile photo (at most 2 seconds) so the card
  /// appears complete; the sheet shows a skeleton meanwhile.
  Future<void> _preload(String? photo) async {
    try {
      await Future.wait([
        precacheImage(
          const AssetImage('assets/brand/zangetsu-logo-for-dark.png'),
          context,
        ),
        if (photo != null && photo.isNotEmpty && !isKlipyAvatarReference(photo))
          precacheImage(AppImageCache.imageProvider(photo), context),
      ]).timeout(const Duration(seconds: 2));
    } catch (_) {
      // Show the card anyway; a missing photo falls back to the icon.
    }
  }

  /// Opens the preview sheet at once; the picture is only made when a button
  /// is pressed.
  void _share(TrackStats s) {
    final profile = sl<ViewerProfileStore>().activeProfile;
    final photo = profilePhotoForFace(
      profile: profile,
      accountPhotoUrl: sl.isRegistered<AuthCubit>()
          ? sl<AuthCubit>().state.avatarUrl
          : null,
    );
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _ShareSheet(
        loading: _preload(photo),
        card: _ShareCard(
          stats: s,
          reading: _reading,
          profile: profile,
          photoUrl: photo,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<StatsCubit>().state;
    final s = _reading ? state.reading : state.watching;
    final unit = _reading ? 'chapters' : 'episodes';

    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: 'Stats',
      actions: [
        IconButton(
          tooltip: 'Share',
          onPressed: () => _share(s),
          icon: Icon(Icons.ios_share_rounded, color: AppColors.accent),
        ),
      ],
      body: SettingsSearchList(
        padding: const EdgeInsets.only(top: 12, bottom: 36),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: _TrackTabs(
              reading: _reading,
              onChanged: (v) => setState(() => _reading = v),
            ),
          ),
          _Pad(_Hero(stats: s, reading: _reading, unit: unit)),
          const SizedBox(height: 10),
          _Pad(_Tiles(stats: s, reading: _reading)),
          const _Gap(),
          const _Heading('Activity'),
          _Pad(_ActivityCard(stats: s, unit: unit)),
          const SizedBox(height: 10),
          _Pad(
            _Panel(
              title: 'Best day of the week',
              child: _WeekdayChart(stats: s, unit: unit),
            ),
          ),
          const SizedBox(height: 10),
          _Pad(
            _Panel(
              title: 'Time of day',
              child: _DayPartChart(stats: s, reading: _reading, unit: unit),
            ),
          ),
          const _Gap(),
          _Heading(
            'Taste',
            trailing: s.genres.isEmpty
                ? null
                : 'based on ${s.genreTitles} of ${s.titlesStartedForGenres} titles',
          ),
          _Pad(
            _Panel(
              title: 'Genres',
              child: s.genres.isEmpty
                  ? const _Empty('Genres show up as you add titles to My List.')
                  : _Genres(stats: s),
            ),
          ),
          const SizedBox(height: 10),
          _Pad(
            _Panel(
              title: 'Balance',
              child: s.balanceA + s.balanceB == 0
                  ? const _Empty('Nothing yet.')
                  : _Balance(stats: s, reading: _reading),
            ),
          ),
          const SizedBox(height: 10),
          _Pad(
            _Panel(
              title: 'You are',
              child: s.chips.isEmpty
                  ? const _Empty('Labels appear as your habits build up.')
                  : _Chips(stats: s),
            ),
          ),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;
  @override
  Widget build(BuildContext context) =>
      Text(text, style: AppText.body.copyWith(color: AppColors.textTertiary));
}

class _Pad extends StatelessWidget {
  const _Pad(this.child);
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: child,
  );
}

class _Gap extends StatelessWidget {
  const _Gap();
  @override
  Widget build(BuildContext context) => const SizedBox(height: 26);
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {this.trailing});
  final String text;
  final String? trailing;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
    child: Row(
      children: [
        Text(text, style: AppText.headline),
        if (trailing != null) ...[
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              trailing!,
              textAlign: TextAlign.end,
              style: AppText.caption.copyWith(color: AppColors.textTertiary),
            ),
          ),
        ],
      ],
    ),
  );
}

/// A rounded tonal card with an optional small caps title.
class _Panel extends StatelessWidget {
  const _Panel({required this.child, this.title});
  final Widget child;
  final String? title;
  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: AppColors.settingsCard,
      borderRadius: BorderRadius.circular(28),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title != null) ...[
          Text(
            title!.toUpperCase(),
            style: AppText.caption.copyWith(
              letterSpacing: 1.4,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
        ],
        child,
      ],
    ),
  );
}

class _Hero extends StatelessWidget {
  const _Hero({required this.stats, required this.reading, required this.unit});
  final TrackStats stats;
  final bool reading;
  final String unit;

  String get _lead {
    if (reading) {
      final n = stats.titlesStarted;
      return n == 0 ? 'Nothing read yet' : 'Across ${_n(n)} series';
    }
    return stats.watchedMs >= 60000
        ? '${watchTimeText(stats.watchedMs)} of watching'
        : 'Nothing finished yet';
  }

  @override
  Widget build(BuildContext context) {
    final maxWeek = stats.weeks.fold<int>(1, math.max);
    final delta = stats.thisMonth == 0
        ? null
        : '${stats.thisMonth > stats.lastMonth
              ? '↑ '
              : stats.thisMonth < stats.lastMonth
              ? '↓ '
              : ''}${_n(stats.thisMonth)} this month';
    return Semantics(
      container: true,
      label:
          '${reading ? 'Reading' : 'Watching'}, all time: ${_n(stats.total)} $unit. $_lead.${delta == null ? '' : ' $delta.'}',
      child: ExcludeSemantics(
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          decoration: BoxDecoration(
            color: _tone(0.20, over: AppColors.bg),
            borderRadius: BorderRadius.circular(32),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${reading ? 'READING' : 'WATCHING'} · ALL TIME',
                      style: AppText.caption.copyWith(
                        letterSpacing: 1.4,
                        color: AppColors.accent.withValues(alpha: 0.85),
                      ),
                    ),
                  ),
                  if (delta != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.accent.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        delta,
                        style: AppText.caption.copyWith(
                          color: AppColors.accent,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        _n(stats.total),
                        style: AppText.largeTitle.copyWith(
                          fontSize: 68,
                          height: 1,
                          letterSpacing: -2,
                          color: AppColors.accent,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    unit,
                    style: AppText.body.copyWith(
                      fontSize: 19,
                      color: AppColors.accent.withValues(alpha: 0.7),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(_lead, style: AppText.body.copyWith(fontSize: 16)),
              const SizedBox(height: 18),
              SizedBox(
                height: 54,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var w = 0; w < stats.weeks.length; w++) ...[
                      if (w > 0) const SizedBox(width: 5),
                      Expanded(
                        child: Container(
                          height: _barH(stats.weeks[w], maxWeek, 54),
                          decoration: BoxDecoration(
                            color: stats.weeks[w] == 0
                                ? AppColors.accent.withValues(alpha: 0.12)
                                : w == stats.weeks.length - 1
                                ? AppColors.accent
                                : AppColors.accent.withValues(alpha: 0.32),
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(6),
                              bottom: Radius.circular(3),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 7),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '12 weeks ago',
                    style: AppText.caption.copyWith(
                      color: AppColors.textTertiary,
                    ),
                  ),
                  Text(
                    'This week',
                    style: AppText.caption.copyWith(
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tiles extends StatelessWidget {
  const _Tiles({required this.stats, required this.reading});
  final TrackStats stats;
  final bool reading;

  @override
  Widget build(BuildContext context) {
    final first = reading
        ? (
            _n(
              stats.perActiveDay.round() == stats.perActiveDay
                  ? stats.perActiveDay
                  : double.parse(stats.perActiveDay.toStringAsFixed(1)),
            ),
            'Per day',
            Icons.menu_book_rounded,
          )
        : (
            '${(stats.avgEpisodeMs / 60000).round()}m',
            'Avg episode',
            Icons.schedule_rounded,
          );
    final tiles = [
      (first.$1, first.$2, first.$3, _tone(0.12)),
      (
        _n(stats.titlesFinished),
        'Finished',
        Icons.check_circle_outline_rounded,
        AppColors.settingsCard,
      ),
      (
        _n(reading ? stats.perTitle : stats.titlesStarted),
        reading ? 'Per title' : 'Started',
        Icons.layers_outlined,
        Color.alphaBlend(_sage.withValues(alpha: 0.14), AppColors.settingsCard),
      ),
    ];
    final big = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    Widget tile((String, String, IconData, Color) t) => Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 13),
      decoration: BoxDecoration(
        color: t.$4,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(t.$3, size: 22, color: AppColors.accent),
          const SizedBox(height: 12),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              t.$1,
              style: AppText.title.copyWith(
                fontSize: 26,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            t.$2.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.caption.copyWith(
              fontSize: 11,
              letterSpacing: 1.1,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
    if (big) {
      return Column(
        children: [
          for (final t in tiles) ...[
            SizedBox(width: double.infinity, child: tile(t)),
            const SizedBox(height: 10),
          ],
        ],
      );
    }
    return Row(
      children: [
        for (var i = 0; i < tiles.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: tile(tiles[i])),
        ],
      ],
    );
  }
}

class _ActivityCard extends StatelessWidget {
  const _ActivityCard({required this.stats, required this.unit});
  final TrackStats stats;
  final String unit;

  Color _cell(int level) => switch (level) {
    -1 => Colors.transparent,
    0 => AppColors.surface2,
    1 => AppColors.accent.withValues(alpha: 0.22),
    2 => AppColors.accent.withValues(alpha: 0.45),
    3 => AppColors.accent.withValues(alpha: 0.72),
    _ => AppColors.accent,
  };

  @override
  Widget build(BuildContext context) {
    return _Panel(
      child: Semantics(
        container: true,
        label:
            '${stats.streak}-day streak. Best streak ${stats.bestStreak} days. ${stats.activeDays} active days. ${stats.thisWeek} $unit this week.',
        child: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, c) {
                        const gap = 4.0;
                        final cell = ((c.maxWidth - gap * 11) / 12).clamp(
                          8.0,
                          24.0,
                        );
                        return Row(
                          children: [
                            for (var w = 0; w < stats.grid.length; w++) ...[
                              if (w > 0) const SizedBox(width: gap),
                              Column(
                                children: [
                                  for (var r = 0; r < 7; r++) ...[
                                    if (r > 0) const SizedBox(height: gap),
                                    Container(
                                      width: cell,
                                      height: cell,
                                      decoration: BoxDecoration(
                                        color: _cell(stats.grid[w][r]),
                                        borderRadius: BorderRadius.circular(
                                          cell / 3,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 18),
                  SizedBox(
                    width: 92,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '${stats.streak}',
                            style: AppText.largeTitle.copyWith(
                              fontSize: 44,
                              height: 1,
                              color: AppColors.accent,
                            ),
                          ),
                        ),
                        Text(
                          'day streak',
                          style: AppText.caption.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${_n(stats.thisWeek)} this week',
                          style: AppText.caption.copyWith(
                            color: AppColors.textTertiary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _Pill('Best streak', '${stats.bestStreak} days'),
                  _Pill('Active days', _n(stats.activeDays)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.label, this.value);
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    decoration: BoxDecoration(
      color: AppColors.surface2,
      borderRadius: BorderRadius.circular(99),
    ),
    child: Text.rich(
      TextSpan(
        text: '$label ',
        style: AppText.caption.copyWith(color: AppColors.textSecondary),
        children: [
          TextSpan(
            text: value,
            style: TextStyle(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    ),
  );
}

/// "<b>Fridays</b> are your busiest…" with the highlighted word in the accent.
Widget _insight(String before, String bold, String after) => Padding(
  padding: const EdgeInsets.only(top: 12),
  child: Text.rich(
    TextSpan(
      text: before,
      style: AppText.body,
      children: [
        TextSpan(
          text: bold,
          style: TextStyle(
            color: AppColors.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
        TextSpan(text: after),
      ],
    ),
  ),
);

class _WeekdayChart extends StatelessWidget {
  const _WeekdayChart({required this.stats, required this.unit});
  final TrackStats stats;
  final String unit;

  @override
  Widget build(BuildContext context) {
    const letters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
    final best = stats.busiestWeekday;
    if (best == null) {
      return const _Empty('Finish something to see your busiest day.');
    }
    final max = stats.weekdays.fold<int>(1, math.max);
    return Semantics(
      container: true,
      label:
          '${_weekdays[best]} are your busiest, ${stats.weekdays[best]} $unit.',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 92,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (var d = 0; d < 7; d++) ...[
                    if (d > 0) const SizedBox(width: 7),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Container(
                            height: _barH(stats.weekdays[d], max, 66),
                            decoration: BoxDecoration(
                              color: d == best
                                  ? AppColors.accent
                                  : stats.weekdays[d] == 0
                                  ? AppColors.surface2.withValues(alpha: 0.5)
                                  : AppColors.accent.withValues(alpha: 0.22),
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            letters[d],
                            style: AppText.caption.copyWith(
                              color: d == best
                                  ? AppColors.accent
                                  : AppColors.textTertiary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            _insight(
              '',
              _weekdays[best],
              ' are your busiest, ${_n(stats.weekdays[best])} $unit finished.',
            ),
          ],
        ),
      ),
    );
  }
}

class _DayPartChart extends StatelessWidget {
  const _DayPartChart({
    required this.stats,
    required this.reading,
    required this.unit,
  });
  final TrackStats stats;
  final bool reading;
  final String unit;

  @override
  Widget build(BuildContext context) {
    const colors = [_sage, _sand, null, _steel];
    final total = stats.parts.fold<int>(0, (a, b) => a + b);
    if (total == 0) {
      return const _Empty('Finish something to see when you do it most.');
    }
    final best = stats.busiestPart;
    Color colorOf(int i) => colors[i] ?? AppColors.accent;
    return Semantics(
      container: true,
      label:
          'You ${reading ? 'read' : 'watch'} most in the ${_partNames[best!.index]}.',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 46,
              child: Row(
                children: [
                  for (var i = 0; i < 4; i++)
                    if (stats.parts[i] > 0) ...[
                      Expanded(
                        flex: stats.parts[i],
                        child: Container(
                          margin: EdgeInsets.only(right: i < 3 ? 4 : 0),
                          decoration: BoxDecoration(
                            color: colorOf(i),
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ],
                ],
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 14,
              runSpacing: 6,
              children: [
                for (var i = 0; i < 4; i++)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: colorOf(i),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${_partNames[i][0].toUpperCase()}${_partNames[i].substring(1)} ${total == 0 ? 0 : (stats.parts[i] * 100 / total).round()}%',
                        style: AppText.caption.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            _insight(
              'You ${reading ? 'read' : 'watch'} most in the ',
              _partNames[best.index],
              ', ${(stats.parts[best.index] * 100 / total).round()}% of $unit.',
            ),
          ],
        ),
      ),
    );
  }
}

class _Genres extends StatelessWidget {
  const _Genres({required this.stats});
  final TrackStats stats;

  @override
  Widget build(BuildContext context) {
    final colors = [AppColors.accent, _sage, _sand, _steel, _stone];
    return Semantics(
      container: true,
      label:
          'Genres: ${[for (final g in stats.genres) '${g.name} ${g.percent}%'].join(', ')}',
      child: ExcludeSemantics(
        child: Row(
          children: [
            SizedBox(
              width: 112,
              height: 112,
              child: CustomPaint(
                painter: _DonutPainter([
                  for (final g in stats.genres) g.percent.toDouble(),
                ], colors),
              ),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                children: [
                  for (var i = 0; i < stats.genres.length; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: colors[i % colors.length],
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              stats.genres[i].name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.body.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                          Text(
                            '${stats.genres[i].percent}%',
                            style: AppText.body,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DonutPainter extends CustomPainter {
  _DonutPainter(this.values, this.colors);
  final List<double> values;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold<double>(0, (a, b) => a + b);
    if (total <= 0) return;
    const stroke = 16.0;
    final rect = Rect.fromLTWH(
      stroke / 2,
      stroke / 2,
      size.width - stroke,
      size.height - stroke,
    );
    var start = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      final sweep = 2 * math.pi * values[i] / total;
      canvas.drawArc(
        rect,
        start,
        math.max(0, sweep - 0.04),
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = colors[i % colors.length],
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutPainter old) =>
      old.values != values || old.colors != colors;
}

class _Balance extends StatelessWidget {
  const _Balance({required this.stats, required this.reading});
  final TrackStats stats;
  final bool reading;

  @override
  Widget build(BuildContext context) {
    final a = stats.balanceA;
    final b = stats.balanceB;
    final total = a + b;
    final aName = reading ? 'Manga' : 'Anime';
    final bName = reading ? 'Novels' : 'Movies & TV';
    final pa = (a * 100 / total).round();
    final lean = pa >= 60
        ? 'Leans ${aName.toLowerCase()}'
        : pa <= 40
        ? 'Leans ${bName.toLowerCase()}'
        : 'Evenly balanced';
    return Semantics(
      container: true,
      label: '$aName $pa%, $bName ${100 - pa}%. $lean.',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 16,
              child: Row(
                children: [
                  if (a > 0)
                    Expanded(
                      flex: a,
                      child: Container(
                        margin: EdgeInsets.only(right: b > 0 ? 4 : 0),
                        decoration: BoxDecoration(
                          color: AppColors.accent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  if (b > 0)
                    Expanded(
                      flex: b,
                      child: Container(
                        decoration: BoxDecoration(
                          color: AppColors.surface2,
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '$aName $pa%',
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                Text(
                  '$bName ${100 - pa}%',
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
            _insight('', lean, ''),
          ],
        ),
      ),
    );
  }
}

class _Chips extends StatelessWidget {
  const _Chips({required this.stats});
  final TrackStats stats;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final c in stats.chips)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                c,
                style: AppText.body.copyWith(
                  color: AppColors.accent,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 10),
      Text(
        'Just labels for fun. They change as you watch.',
        style: AppText.caption.copyWith(color: AppColors.textTertiary),
      ),
    ],
  );
}

/// The picture people share: flat, dark, one gold colour. Fixed colours so it
/// looks the same whatever the phone's theme.
class _ShareCard extends StatelessWidget {
  const _ShareCard({
    required this.stats,
    required this.reading,
    required this.profile,
    required this.photoUrl,
  });
  final TrackStats stats;
  final bool reading;
  final ViewerProfile profile;
  final String? photoUrl;

  static const _gold = Color(0xFFE3D27A);
  static const _bg = Color(0xFF121210);
  static const _muted = Color(0xFFA8A493);
  static const _dim = Color(0xFF6E6B5D);

  @override
  Widget build(BuildContext context) {
    final unit = reading ? 'chapters' : 'episodes';
    final maxWeek = stats.weeks.fold<int>(1, math.max);
    final lead = reading
        ? 'Across ${_n(stats.titlesStarted)} series'
        : '${watchTimeText(stats.watchedMs)} of watching';
    String one(double v) =>
        v == v.roundToDouble() ? _n(v) : v.toStringAsFixed(1);
    final facts = reading
        ? [
            (one(stats.perActiveDay), 'chapters a day'),
            (_n(stats.titlesFinished), 'finished'),
            (one(stats.perTitle), 'per title'),
          ]
        : [
            (_n(stats.titlesStarted), 'titles started'),
            (_n(stats.titlesFinished), 'finished'),
            (_n(stats.activeDays), 'active days'),
          ];
    final badge = [
      if (stats.chips.isNotEmpty) stats.chips.first,
      if (stats.streak > 0) '${stats.streak} day streak',
    ].join(' · ');
    final genres = [
      for (final g in stats.genres)
        if (g.name != 'Others') g.name,
    ].take(3).join(', ');
    final best = stats.busiestWeekday;

    TextStyle t(
      double size, {
      Color c = Colors.white,
      FontWeight? w,
      double? ls,
    }) => TextStyle(
      fontSize: size,
      color: c,
      fontWeight: w,
      letterSpacing: ls,
      decoration: TextDecoration.none,
      fontFamily: AppText.body.fontFamily,
      fontFamilyFallback: AppText.fontFamilyFallback,
    );
    Widget line(String before, String bold) => Text.rich(
      TextSpan(
        text: before,
        style: t(12, c: _muted),
        children: [
          TextSpan(
            text: bold,
            style: t(12, w: FontWeight.w500),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    final avatar = Container(
      width: 54,
      height: 54,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: const Color(0xFF2A2920),
        border: Border.all(color: _gold, width: 2),
      ),
      padding: const EdgeInsets.all(2),
      child: ClipOval(
        child: Center(
          child: ProfileAvatarFace(
            profile: profile,
            photoUrl: photoUrl,
            iconSize: 24,
            photoDiameter: 46,
          ),
        ),
      ),
    );

    return MediaQuery(
      data: const MediaQueryData(textScaler: TextScaler.noScaling),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Container(
          width: 360,
          height: 520,
          color: _bg,
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Image.asset(
                    'assets/brand/zangetsu-logo-for-dark.png',
                    height: 28,
                  ),
                  Text('MY STATS', style: t(10.5, c: _dim, ls: 1.3)),
                ],
              ),
              const SizedBox(height: 22),
              Row(
                children: [
                  avatar,
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          profile.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t(19, w: FontWeight.w600),
                        ),
                        if (badge.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: _gold.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Text(badge, style: t(11, c: _gold)),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    _n(stats.total),
                    style: t(
                      84,
                      c: _gold,
                      w: FontWeight.w300,
                      ls: -3,
                    ).copyWith(height: 1),
                  ),
                  const SizedBox(width: 10),
                  Text(unit, style: t(17, c: _muted)),
                ],
              ),
              const SizedBox(height: 6),
              Text(lead, style: t(13.5, c: _muted)),
              const SizedBox(height: 18),
              SizedBox(
                height: 38,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var w = 0; w < stats.weeks.length; w++) ...[
                      if (w > 0) const SizedBox(width: 4),
                      Expanded(
                        child: Container(
                          height: _barH(stats.weeks[w], maxWeek, 38),
                          decoration: BoxDecoration(
                            color: stats.weeks[w] == 0
                                ? _gold.withValues(alpha: 0.1)
                                : w == stats.weeks.length - 1
                                ? _gold
                                : _gold.withValues(alpha: 0.3),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(height: 1, color: Colors.white12),
              const SizedBox(height: 14),
              Row(
                children: [
                  for (final f in facts)
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(f.$1, style: t(21, w: FontWeight.w500)),
                          const SizedBox(height: 2),
                          Text(f.$2, style: t(10.5, c: _dim)),
                        ],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              if (genres.isNotEmpty) line('Likes ', genres),
              if (best != null) ...[
                const SizedBox(height: 4),
                line('Most active on ', _weekdays[best]),
              ],
              const Spacer(),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('LAST 12 WEEKS', style: t(10, c: _dim, ls: 1)),
                  Text('ZANGETSU.ONLINE', style: t(10, c: _dim, ls: 1)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Watching / Reading switch: a rounded track with a tonal pill, like the
/// mockup (the stock segmented button has square inner edges).
class _TrackTabs extends StatelessWidget {
  const _TrackTabs({required this.reading, required this.onChanged});
  final bool reading;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    Widget tab(bool value, IconData icon, String label) {
      final on = reading == value;
      return Expanded(
        child: Semantics(
          button: true,
          selected: on,
          label: label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onChanged(value),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: on
                    ? Color.alphaBlend(
                        AppColors.accent.withValues(alpha: 0.22),
                        AppColors.settingsCard,
                      )
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(99),
              ),
              child: ExcludeSemantics(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (!compact) ...[
                      Icon(
                        icon,
                        size: 20,
                        color: on ? AppColors.accent : AppColors.textSecondary,
                      ),
                      const SizedBox(width: 8),
                    ],
                    Text(
                      label,
                      style: AppText.body.copyWith(
                        fontWeight: FontWeight.w500,
                        color: on ? AppColors.accent : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: AppColors.settingsCard,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        children: [
          tab(false, Icons.tv_rounded, 'Watching'),
          const SizedBox(width: 6),
          tab(true, Icons.menu_book_rounded, 'Reading'),
        ],
      ),
    );
  }
}

/// Bottom sheet: the card as it will look, with Save and Share under it.
class _ShareSheet extends StatefulWidget {
  const _ShareSheet({required this.card, required this.loading});
  final Widget card;
  final Future<void> loading;

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  final _key = GlobalKey();
  bool _busy = false;
  bool _saved = false;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    widget.loading.whenComplete(() {
      if (mounted) setState(() => _ready = true);
    });
  }

  Future<Uint8List?> _png() async {
    final boundary =
        _key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;
    final image = await boundary.toImage(pixelRatio: 3);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  }

  Future<void> _run(Future<void> Function(Uint8List png) action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final png = await _png();
      if (png != null) await action(png);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not make the picture')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() => _run((png) async {
    final name = 'Zangetsu_stats_${DateTime.now().millisecondsSinceEpoch}';
    try {
      await Gal.putImageBytes(png, name: name);
    } on GalException {
      await Gal.requestAccess();
      await Gal.putImageBytes(png, name: name);
    }
    if (mounted) setState(() => _saved = true);
  });

  Future<void> _sharePng() => _run((png) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/zangetsu-stats.png');
    await file.writeAsBytes(png);
    await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.settingsCard,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.fromLTRB(
        20,
        10,
        20,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.textTertiary.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 14),
          Text('Share your stats', style: AppText.headline),
          const SizedBox(height: 14),
          Flexible(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: FittedBox(
                fit: BoxFit.contain,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: _ready
                      ? RepaintBoundary(key: _key, child: widget.card)
                      : const _ShareSkeleton(),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy || !_ready ? null : _save,
                  icon: Icon(
                    _saved ? Icons.check_rounded : Icons.download_rounded,
                    size: 20,
                  ),
                  label: Text(_saved ? 'Saved' : 'Save'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                    shape: const StadiumBorder(),
                    foregroundColor: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy || !_ready ? null : _sharePng,
                  icon: const Icon(Icons.ios_share_rounded, size: 20),
                  label: const Text('Share'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                    shape: const StadiumBorder(),
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.black,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Same size and layout as the card, pulsing like the app's other skeletons.
class _ShareSkeleton extends StatefulWidget {
  const _ShareSkeleton();
  @override
  State<_ShareSkeleton> createState() => _ShareSkeletonState();
}

class _ShareSkeletonState extends State<_ShareSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final color = Colors.white.withValues(alpha: 0.06 + 0.06 * _c.value);
        Widget block(double w, double h, {double r = 8}) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(r),
          ),
        );
        return Container(
          key: const ValueKey('skeleton'),
          width: 360,
          height: 520,
          color: const Color(0xFF121210),
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              block(120, 22),
              const SizedBox(height: 26),
              Row(
                children: [
                  block(54, 54, r: 27),
                  const SizedBox(width: 13),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      block(130, 18),
                      const SizedBox(height: 8),
                      block(160, 14, r: 99),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 30),
              block(170, 70, r: 12),
              const SizedBox(height: 14),
              block(220, 14),
              const SizedBox(height: 24),
              block(312, 38, r: 6),
              const SizedBox(height: 22),
              Row(
                children: [
                  block(70, 34),
                  const SizedBox(width: 38),
                  block(70, 34),
                  const SizedBox(width: 38),
                  block(70, 34),
                ],
              ),
              const SizedBox(height: 18),
              block(230, 12),
              const SizedBox(height: 8),
              block(180, 12),
            ],
          ),
        );
      },
    );
  }
}
