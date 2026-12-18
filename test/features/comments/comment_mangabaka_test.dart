import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/features/comments/comment_mangabaka.dart';
import 'package:watch_app/features/comments/comments_subject.dart';

Map<String, dynamic> row(
  int id,
  String title, {
  String type = 'manhwa',
  String state = 'active',
  int? mergedWith,
  int? mal,
  String? romanized,
  String? native,
  List<String> alt = const [],
}) => {
  'id': id,
  'state': state,
  'merged_with': mergedWith,
  'title': title,
  'romanized_title': romanized,
  'native_title': native,
  'type': type,
  'secondary_titles': {
    'en': [
      for (final t in alt) {'type': 'en', 'title': t, 'note': null},
    ],
  },
  'source': {
    'my_anime_list': {'id': mal},
    'anilist': {'id': 5},
  },
};

void main() {
  searchTests();
  group('pickMangabaka', () {
    final rows = [
      row(3397, 'Solo Leveling', mal: 121496, native: '나 혼자만 레벨업'),
      row(85266, 'Solo Leveling', type: 'novel', mal: 121497),
      row(1252, 'Solo Leveling: Ragnarok'),
      row(3368, 'The Privilege of the Second Life is Power Leveling'),
    ];

    test('a manhwa title finds the manhwa, a novel the novel', () {
      expect(pickMangabaka(rows, 'Solo Leveling', novel: false), (
        id: 3397,
        malId: 121496,
      ));
      expect(pickMangabaka(rows, 'Solo Leveling', novel: true), (
        id: 85266,
        malId: 121497,
      ));
    });

    test('case and punctuation do not matter, a part of a title does', () {
      expect(pickMangabaka(rows, 'solo-leveling!', novel: false)?.id, 3397);
      expect(pickMangabaka(rows, 'Solo', novel: false), isNull);
      expect(
        pickMangabaka(rows, 'Solo Leveling Ragnarok', novel: false)?.id,
        1252,
      );
      expect(pickMangabaka(rows, 'Leveling', novel: false), isNull);
    });

    test('the native and romanized titles count too', () {
      expect(pickMangabaka(rows, '나 혼자만 레벨업', novel: false)?.id, 3397);
    });

    test('no MAL id on MangaBaka gives a null malId, not a wrong one', () {
      final m = pickMangabaka(rows, 'Solo Leveling: Ragnarok', novel: false);
      expect(m, (id: 1252, malId: null));
    });

    test('two series with the same title is not a match', () {
      final twins = [row(1, 'Same Name'), row(2, 'Same Name', type: 'manga')];
      expect(pickMangabaka(twins, 'Same Name', novel: false), isNull);
    });

    test('the wrong kind alone is not a match', () {
      final onlyNovel = [row(9, 'Only Novel', type: 'novel')];
      expect(pickMangabaka(onlyNovel, 'Only Novel', novel: false), isNull);
      final onlyManga = [row(8, 'Only Manga', type: 'manga')];
      expect(pickMangabaka(onlyManga, 'Only Manga', novel: true), isNull);
    });

    test('merged and inactive series are skipped', () {
      expect(
        pickMangabaka(
          [row(1, 'Gone', mergedWith: 2), row(3, 'Gone', state: 'merged')],
          'Gone',
          novel: false,
        ),
        isNull,
      );
    });

    test('alternate titles only count when no real title matches', () {
      final altOnly = [
        row(1, 'Real Name', alt: ['Other Name']),
      ];
      expect(pickMangabaka(altOnly, 'Other Name', novel: false)?.id, 1);
      final both = [
        row(1, 'Real Name', alt: ['Shared']),
        row(2, 'Shared'),
      ];
      expect(pickMangabaka(both, 'Shared', novel: false)?.id, 2);
      final twoAlt = [
        row(1, 'A', alt: ['Shared']),
        row(2, 'B', alt: ['Shared']),
      ];
      expect(pickMangabaka(twoAlt, 'Shared', novel: false), isNull);
    });

    test('junk input never throws and never matches', () {
      expect(pickMangabaka(const [], 'x y', novel: false), isNull);
      expect(pickMangabaka(['str', 5, null, {}], 'x y', novel: false), isNull);
      expect(pickMangabaka(rows, '', novel: false), isNull);
      expect(pickMangabaka(rows, '  ', novel: false), isNull);
      expect(pickMangabaka(rows, 'a', novel: false), isNull);
      expect(
        pickMangabaka(
          [row(1, 'Fine Title')..['id'] = '1'],
          'Fine Title',
          novel: false,
        ),
        isNull,
      );
    });
  });

  group('mangabakaForTitle', () {
    setUp(clearMangabakaCache);

    test('remembers a hit and a clear miss, not a failure', () async {
      var calls = 0;
      Future<List<dynamic>> hit(String q) async {
        calls++;
        return [row(7, 'Cached Title', mal: 70)];
      }

      expect(
        (await mangabakaForTitle(
          'Cached Title',
          novel: false,
          search: hit,
        ))?.id,
        7,
      );
      await mangabakaForTitle('cached  title', novel: false, search: hit);
      expect(calls, 1);

      calls = 0;
      Future<List<dynamic>> miss(String q) async {
        calls++;
        return const [];
      }

      expect(
        await mangabakaForTitle('Nothing Here', novel: false, search: miss),
        isNull,
      );
      await mangabakaForTitle('Nothing Here', novel: false, search: miss);
      expect(calls, 1);

      calls = 0;
      Future<List<dynamic>> boom(String q) async {
        calls++;
        throw Exception('offline');
      }

      expect(
        await mangabakaForTitle('Flaky One', novel: false, search: boom),
        isNull,
      );
      await mangabakaForTitle('Flaky One', novel: false, search: boom);
      expect(calls, 2, reason: 'a failure must be retried');
    });

    test(
      'a novel and a manga of the same title are looked up separately',
      () async {
        var calls = 0;
        Future<List<dynamic>> s(String q) async {
          calls++;
          return [row(1, 'Both Kinds'), row(2, 'Both Kinds', type: 'novel')];
        }

        expect(
          (await mangabakaForTitle('Both Kinds', novel: false, search: s))?.id,
          1,
        );
        expect(
          (await mangabakaForTitle('Both Kinds', novel: true, search: s))?.id,
          2,
        );
        expect(calls, 2);
      },
    );
  });

  group('thread keys', () {
    const reading = ProviderType.manga;

    test('MAL wins; MangaBaka is used only without a MAL id', () {
      const both = CommentTarget(type: reading, malId: 5, mangabakaId: 9);
      expect(both.showKey, 'mal:5');
      expect(both.subject(number: 3), 'mal:5:ch:3');
      const mb = CommentTarget(type: reading, mangabakaId: 9);
      expect(mb.showKey, 'mb:9');
      expect(mb.subject(number: 12.5), 'mb:9:ch:12.5');
      expect(mb.subject(), isNull);
    });

    test('novels work the same, anime and movies never use MangaBaka', () {
      expect(
        const CommentTarget(
          type: ProviderType.novel,
          mangabakaId: 4,
        ).subject(number: 1),
        'mb:4:ch:1',
      );
      expect(
        const CommentTarget(type: ProviderType.anime, mangabakaId: 4).showKey,
        isNull,
      );
      expect(
        const CommentTarget(type: ProviderType.movie, mangabakaId: 4).showKey,
        isNull,
      );
    });

    test('the chapter tag reads for both', () {
      expect(CommentTarget.tag('mb:9:ch:12.5'), 'CH 12.5');
      expect(CommentTarget.tag('mal:9:ch:3'), 'CH 3');
      expect(CommentTarget.tag('mb:9'), isNull);
    });
  });
}

class _Stub implements HttpClientAdapter {
  _Stub(this.replies);
  final List<(int, String, Map<String, List<String>>)> replies;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final r =
        replies[calls++ < replies.length ? calls - 1 : replies.length - 1];
    return ResponseBody.fromString(
      r.$2,
      r.$1,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
        ...r.$3,
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void searchTests() {
  group('searchMangabaka', () {
    const ok = '{"status":200,"data":[{"id":1,"title":"A B"}]}';
    Dio dio(_Stub s) => Dio()..httpClientAdapter = s;

    test('a 200 is an answer', () async {
      final r = await searchMangabaka('a b', dio: dio(_Stub([(200, ok, {})])));
      expect(r.length, 1);
    });

    test('429 waits the retry-after once and then succeeds', () async {
      final stub = _Stub([
        (
          429,
          '{}',
          {
            'retry-after': ['3'],
          },
        ),
        (200, ok, {}),
      ]);
      final waits = <Duration>[];
      final r = await searchMangabaka(
        'a b',
        dio: dio(stub),
        wait: (d) async => waits.add(d),
      );
      expect(r.length, 1);
      expect(stub.calls, 2);
      expect(waits, [const Duration(seconds: 3)]);
    });

    test(
      'still limited after the wait is a failure, not "no results"',
      () async {
        final stub = _Stub([(429, '{}', {})]);
        await expectLater(
          searchMangabaka('a b', dio: dio(stub), wait: (_) async {}),
          throwsA(isA<StateError>()),
        );
        expect(stub.calls, 2);
      },
    );

    test('an error or an odd body is a failure too', () async {
      for (final r in [
        (404, '{}'),
        (200, '[]'),
        (200, '{"data":5}'),
        (503, 'x'),
      ]) {
        await expectLater(
          searchMangabaka('a b', dio: dio(_Stub([(r.$1, r.$2, {})]))),
          throwsA(anything),
          reason: '${r.$1} ${r.$2}',
        );
      }
    });

    test('a limited reply is not remembered as "no match"', () async {
      clearMangabakaCache();
      var calls = 0;
      Future<List<dynamic>> limited(String q) async {
        calls++;
        throw StateError('429');
      }

      await mangabakaForTitle('Limited Title', novel: false, search: limited);
      await mangabakaForTitle('Limited Title', novel: false, search: limited);
      expect(calls, 2);
    });
  });
}
