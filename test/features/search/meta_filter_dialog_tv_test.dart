import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/tv/tv_focusable.dart';
import 'package:watch_app/core/zmode/metadata_filters.dart';
import 'package:watch_app/core/zmode/zmode_ids.dart';
import 'package:watch_app/features/search/meta_filter_dialog_tv.dart';
import 'package:watch_app/l10n/app_localizations.dart';

/// Holds the value popped from the page after Apply / Back.
class _Picked {
  MetaFilters? value;
  bool closed = false;
}

/// Opens the Filters & Genres page on a 1280x720 TV and returns where its
/// result lands.
Future<_Picked> _openPage(
  WidgetTester t, {
  MetaFilters current = const MetaFilters(),
  ZKind kind = ZKind.anime,
  bool showStatus = true,
}) async {
  final picked = _Picked();
  await t.binding.setSurfaceSize(const Size(1280, 720));
  addTearDown(() => t.binding.setSurfaceSize(null));

  await t.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                picked.value = await showMetaFilterDialogTv(
                  ctx,
                  kind,
                  current,
                  showStatus: showStatus,
                );
                picked.closed = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  return picked;
}

Future<void> _apply(WidgetTester t) async {
  await t.tap(find.byKey(const ValueKey('tv-meta-filter-apply')));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('one page holds the genre grid, the option rows and Apply', (
    t,
  ) async {
    await _openPage(t);

    expect(find.byKey(const ValueKey('tv-meta-filter-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-meta-filter-genres')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-meta-filter-apply')), findsOneWidget);
    for (final row in ['sort', 'format', 'status', 'season', 'year']) {
      expect(
        find.byKey(ValueKey('tv-meta-filter-$row')),
        findsOneWidget,
        reason: row,
      );
    }
    // Nothing picked yet: Apply carries no count.
    expect(find.text('Apply'), findsOneWidget);
  });

  testWidgets('the first genre tile takes focus, not Apply', (t) async {
    await _openPage(t);

    final action = t.widget<TvFocusable>(
      find.descendant(
        of: find.byKey(const ValueKey('tv-genre-Action')),
        matching: find.byType(TvFocusable),
      ),
    );
    expect(action.autofocus, isTrue);
    final apply = t.widget<TvFocusable>(
      find.descendant(
        of: find.byKey(const ValueKey('tv-meta-filter-apply')),
        matching: find.byType(TvFocusable),
      ),
    );
    expect(apply.autofocus, isFalse);
  });

  testWidgets('D-pad can select a genre then apply it', (t) async {
    final picked = await _openPage(t);

    // First genre (Action) is focused; OK toggles it and ticks the tile.
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('tv-genre-Action')),
        matching: find.byIcon(Icons.check_rounded),
      ),
      findsOneWidget,
    );

    await _apply(t);
    expect(picked.value, isNotNull);
    expect(picked.value!.genres, ['Action']);
  });

  testWidgets('chips pick sort, format and score; a second tap turns one '
      'back to Any', (t) async {
    final picked = await _openPage(t);

    await t.tap(find.byKey(const ValueKey('tv-meta-filter-sort-Top rated')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('tv-meta-filter-format-Movie')));
    await t.pump();
    final score = find.byKey(const ValueKey('tv-meta-filter-score-80+'));
    await t.ensureVisible(score);
    await t.pumpAndSettle();
    await t.tap(score);
    await t.pump();
    // A chip drops a second press within 250 ms of real time (a wall-clock
    // guard the test's fake clock does not move), so let that pass first.
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await t.tap(find.byKey(const ValueKey('tv-meta-filter-format-Movie')));
    await t.pump();

    await _apply(t);
    expect(picked.value!.sort, MetaSort.score);
    expect(picked.value!.format, isNull);
    expect(picked.value!.minScore, 80);
  });

  testWidgets('Reset clears every pick but keeps the 18+ setting', (t) async {
    final picked = await _openPage(
      t,
      current: const MetaFilters(
        adult: true,
        genres: ['Action'],
        format: MetaFormat.tv,
      ),
    );

    expect(find.text('Apply · 2'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('tv-meta-filter-reset')));
    await t.pumpAndSettle();
    expect(find.text('Apply'), findsOneWidget);

    await _apply(t);
    expect(picked.value!.genres, isEmpty);
    expect(picked.value!.format, isNull);
    expect(picked.value!.adult, isTrue);
  });

  testWidgets('Back leaves without applying', (t) async {
    final picked = await _openPage(t);
    await t.tap(find.byKey(const ValueKey('tv-genre-Action')));
    await t.pump();

    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(picked.closed, isTrue);
    expect(picked.value, isNull);
  });

  testWidgets('movie catalogues have no Season row; Status can be hidden', (
    t,
  ) async {
    await _openPage(t, kind: ZKind.movie, showStatus: false);

    expect(find.byKey(const ValueKey('tv-meta-filter-season')), findsNothing);
    expect(find.byKey(const ValueKey('tv-meta-filter-status')), findsNothing);
    expect(find.byKey(const ValueKey('tv-meta-filter-sort')), findsOneWidget);
  });

  testWidgets('hides the adult genre while 18+ is off', (t) async {
    await _openPage(t, current: const MetaFilters(adult: false));

    expect(metaGenresFor(ZKind.anime), isNot(contains(kAdultGenre)));
    expect(find.byKey(ValueKey('tv-genre-$kAdultGenre')), findsNothing);
    expect(find.byKey(const ValueKey('tv-genre-Action')), findsOneWidget);
  });

  testWidgets('offers the adult genre once 18+ is on', (t) async {
    await _openPage(t, current: const MetaFilters(adult: true));

    // The grid is lazy, so scroll down to where the genre sorts.
    await t.scrollUntilVisible(
      find.byKey(ValueKey('tv-genre-$kAdultGenre')),
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('tv-meta-filter-genres')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.byKey(ValueKey('tv-genre-$kAdultGenre')), findsOneWidget);
  });
}
