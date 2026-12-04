import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/companion/tv_search_source_bridge.dart';

void main() {
  final bridge = TvSearchSourceBridge.instance;
  final owner = Object();
  late StreamController<Object?> changes;
  late List<(String, String)> flips;
  late Map<String, dynamic> filters;

  /// Attaches a fake TV Search page; [withFilters] false leaves out the
  /// filter handler, like a page that cannot filter.
  void attach({bool withFilters = true}) {
    bridge.attach(
      owner,
      snapshot: () => {
        'id': 'meta:anilist',
        'name': 'AniList',
        'sources': [
          {'id': 'meta:anilist', 'name': 'AniList'},
        ],
        'filters': filters,
      },
      onSwitch: (_) {},
      onFilter: withFilters
          ? (key, id) {
              flips.add((key, id));
              filters = {'count': flips.length, 'groups': const []};
            }
          : null,
      changes: changes.stream,
    );
  }

  setUp(() {
    // Apple reads the snapshot directly, so nothing is sent to Android's
    // native receiver during these tests.
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    changes = StreamController<Object?>.broadcast();
    flips = [];
    filters = {'count': 0, 'groups': const []};
  });

  tearDown(() async {
    bridge.detach(owner);
    await changes.close();
    debugDefaultTargetPlatformOverride = null;
  });

  test('without a TV Search page the command is refused', () {
    expect(
      () => bridge.handleFilter({'key': 'genres', 'value': 'Action'}),
      throwsStateError,
    );
  });

  test('a page without filters refuses the command', () {
    attach(withFilters: false);
    expect(
      () => bridge.handleFilter({'key': 'genres', 'value': 'Action'}),
      throwsStateError,
    );
  });

  test('flips the choice and replies with the updated filters', () {
    attach();
    final reply = bridge.handleFilter({'key': 'genres', 'value': 'Action'});
    expect(flips, [('genres', 'Action')]);
    expect(reply['ok'], isTrue);
    final source = reply['searchSource'] as Map<String, dynamic>;
    expect(source['id'], 'meta:anilist');
    expect((source['filters'] as Map)['count'], 1);
  });

  test('clear needs no value', () {
    attach();
    bridge.handleFilter({'key': 'clear'});
    expect(flips, [('clear', '')]);
  });

  test('a malformed request is refused before reaching the page', () {
    attach();
    for (final request in <Map<String, dynamic>>[
      {'value': 'Action'},
      {'key': 7, 'value': 'Action'},
      {'key': 'genres'},
      {'key': 'genres', 'value': 3},
    ]) {
      expect(
        () => bridge.handleFilter(request),
        throwsStateError,
        reason: '$request',
      );
    }
    expect(flips, isEmpty);
  });

  test('after detach the command is refused again', () {
    attach();
    bridge.detach(owner);
    expect(
      () => bridge.handleFilter({'key': 'genres', 'value': 'Action'}),
      throwsStateError,
    );
    expect(flips, isEmpty);
  });

  group('searchSources', () {
    late List<Set<String>> applied;

    /// Attaches a page that records the Sources sheet's picks.
    void attachSources() {
      applied = [];
      bridge.attach(
        owner,
        snapshot: () => {
          'id': 'all',
          'name': 'All sources',
          'sources': const [],
          'on': const ['first'],
        },
        onSwitch: (_) {},
        onSources: applied.add,
        changes: changes.stream,
      );
    }

    test('runs the search on every id turned on', () {
      attachSources();
      final reply = bridge.handleSources({
        'ids': ['meta:anilist', 'first', 'films'],
      });
      expect(applied, [
        {'meta:anilist', 'first', 'films'},
      ]);
      expect(reply['ok'], isTrue);
      expect(reply['searchSource'], isA<Map>());
    });

    test('nothing turned on is refused', () {
      attachSources();
      expect(() => bridge.handleSources({'ids': const []}), throwsStateError);
      expect(() => bridge.handleSources({}), throwsStateError);
      expect(applied, isEmpty);
    });

    test('a page that cannot take several sources refuses', () {
      attach();
      expect(
        () => bridge.handleSources({
          'ids': ['first'],
        }),
        throwsStateError,
      );
    });
  });
}
