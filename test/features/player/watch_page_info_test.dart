import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/features/player/watch_page_info.dart';

Episode _ep({
  String title = '',
  double? number,
  int? season,
  String? description,
  String? metaTitle,
  String? thumbnail,
  String? unavailable,
  int? runtimeMinutes,
  String? date,
}) => Episode(
  id: 'e$number',
  title: title,
  number: number,
  url: 'https://x/$number',
  season: season,
  thumbnail: thumbnail,
  description: description,
  metaTitle: metaTitle,
  unavailable: unavailable,
  runtimeMinutes: runtimeMinutes,
  date: date,
);

void main() {
  group('watch time format', () {
    test('pads minutes and seconds', () {
      expect(formatWatchTime(const Duration(seconds: 0)), '00:00');
      expect(formatWatchTime(const Duration(minutes: 3, seconds: 7)), '03:07');
      expect(
        formatWatchTime(const Duration(hours: 1, minutes: 2, seconds: 3)),
        '1:02:03',
      );
    });
  });

  group('watch page episode list', () {
    test('episode numbers survive the mapping for jump-to-episode', () {
      final rows = watchPageEpisodes(
        episodes: [_ep(title: 'A', number: 47)],
        currentIndex: -1,
      );
      expect(rows.single.number, 47);
    });

    test('season chips filter the rows but keep real indices', () {
      final eps = [
        _ep(title: 'A', number: 1, season: 1),
        _ep(title: 'B', number: 17, season: 2),
      ];
      final rows = watchPageEpisodes(episodes: eps, currentIndex: 1, season: 2);
      expect(rows.length, 1);
      expect(rows.single.index, 1);
      expect(rows.single.current, isTrue);
    });

    test('lists every episode detail-style with the playing one marked', () {
      final eps = [
        _ep(title: 'The Fall', number: 1, season: 1),
        _ep(
          title: 'Second',
          number: 2,
          runtimeMinutes: 24,
          date: '2024-01-01',
          description: 'A great second episode.',
        ),
        _ep(title: 'Third', number: 3),
      ];
      final rows = watchPageEpisodes(episodes: eps, currentIndex: 1);
      expect(rows.length, 3);
      expect(rows[0].index, 0);
      expect(rows[0].heading, '1. The Fall');
      expect(rows[0].current, isFalse);
      expect(rows[1].index, 1);
      expect(rows[1].current, isTrue);
      expect(rows[1].meta, '24 min  ·  2024-01-01');
      expect(rows[1].synopsis, 'A great second episode.');
      expect(rows[2].current, isFalse);
    });

    test('generic titles fall back to Episode N', () {
      final rows = watchPageEpisodes(
        episodes: [_ep(title: 'Ep. 3', number: 3)],
        currentIndex: -1,
      );
      expect(rows.single.label, 'Episode 3');
      expect(rows.single.heading, 'Episode 3');
    });

    test('episode art wins, show cover fills the gaps', () {
      final rows = watchPageEpisodes(
        episodes: [
          _ep(title: 'A', number: 1, thumbnail: 'https://x/ep1.jpg'),
          _ep(title: 'B', number: 2),
        ],
        currentIndex: -1,
        coverFallback: 'https://x/cover.jpg',
      );
      expect(rows[0].thumb, 'https://x/ep1.jpg');
      expect(rows[1].thumb, 'https://x/cover.jpg');
    });

    test('the full list always shows, even solo episodes', () {
      final rows = watchPageEpisodes(
        episodes: [_ep(title: 'A', number: 1)],
        currentIndex: 0,
      );
      expect(rows.single.current, isTrue);
    });

    test('known-missing episodes carry their reason', () {
      final rows = watchPageEpisodes(
        episodes: [
          _ep(title: 'A', number: 1, unavailable: 'Not out yet'),
          _ep(title: 'B', number: 2),
        ],
        currentIndex: -1,
      );
      expect(rows[0].unavailableReason, 'Not out yet');
      expect(rows[1].unavailableReason, isNull);
    });
  });

  group('watch page header', () {
    test('show snapshot fills a missing episode description', () {
      final h = resolveWatchPageHeader(
        episode: _ep(title: 'T', number: 1),
        showTitle: 'Show',
        showDescription: 'The show saga.',
      );
      expect(h.description, 'The show saga.');
    });

    test('episode description wins over the show snapshot', () {
      final h = resolveWatchPageHeader(
        episode: _ep(title: 'T', number: 1, description: 'This episode.'),
        showTitle: 'Show',
        showDescription: 'The show saga.',
      );
      expect(h.description, 'This episode.');
    });

    test('blank snapshot hides the section', () {
      final h = resolveWatchPageHeader(
        episode: _ep(title: 'T', number: 1),
        showDescription: '  ',
      );
      expect(h.description, isNull);
    });

    test('anime episode shows its title with show and S/E line', () {
      final h = resolveWatchPageHeader(
        episode: _ep(title: 'The Fall', number: 1, season: 1),
        showTitle: 'Attack on Titan',
      );
      expect(h.title, 'The Fall');
      expect(h.subtitle, 'Attack on Titan · S1 E1');
    });

    test('generic source titles fall back to Episode N', () {
      final h = resolveWatchPageHeader(
        episode: _ep(title: 'Episode 12', number: 12),
        showTitle: 'Show',
      );
      expect(h.title, 'Episode 12');
    });

    test('S1 E3 prefixes are cleaned from the title', () {
      final h = resolveWatchPageHeader(
        episode: _ep(title: 'S1 E3 - The Choice', number: 3, season: 1),
        showTitle: 'Show',
      );
      expect(h.title, 'The Choice');
      expect(h.subtitle, 'Show · S1 E3');
    });

    test('movie without a number shows no episode label', () {
      final h = resolveWatchPageHeader(
        episode: _ep(title: 'The Movie'),
        showTitle: 'The Movie',
      );
      expect(h.title, 'The Movie');
      expect(h.subtitle, 'The Movie');
    });

    test('a movie row keeps its playback index without episode numbering', () {
      final rows = watchPageEpisodes(
        episodes: const [
          Episode(
            id: 'movie',
            title: 'Episode 1',
            number: 1,
            url: '/movie',
            runtimeMinutes: 110,
          ),
        ],
        currentIndex: 0,
        isMovie: true,
        showTitle: 'Film title',
      );
      expect(rows.single.index, 0);
      expect(rows.single.current, isTrue);
      expect(rows.single.heading, 'Film title');
      expect(rows.single.label, 'Film title');
      expect(rows.single.number, isNull);
      expect(rows.single.meta, '110 min');
      final header = resolveWatchPageHeader(
        episode: const Episode(
          id: 'm',
          title: 'Episode 1',
          number: 1,
          url: '/m',
        ),
        showTitle: 'Film title',
        isMovie: true,
      );
      expect(header.title, 'Film title');
      expect(header.subtitle, isEmpty);
    });

    test('a film shows the movie title with no episode subtitle', () {
      final h = resolveWatchPageHeader(
        episode: const Episode(id: '1', title: 'Suzume', number: 1, url: '/e'),
        showTitle: 'Suzume',
        showDescription: 'A door opens.',
        isMovie: true,
      );
      expect(h.title, 'Suzume');
      expect(h.subtitle, isEmpty);
      expect(h.description, 'A door opens.');
    });

    test('a film with no episode title falls back to the show title', () {
      final h = resolveWatchPageHeader(
        episode: const Episode(id: '1', title: '', number: 1, url: '/e'),
        showTitle: 'Suzume',
        isMovie: true,
      );
      expect(h.title, 'Suzume');
    });

    test('missing season shows only the episode number', () {
      final h = resolveWatchPageHeader(
        episode: _ep(title: 'Real Title', number: 5),
        showTitle: 'Show',
      );
      expect(h.subtitle, 'Show · E5');
    });

    test('empty description hides the section', () {
      expect(
        resolveWatchPageHeader(episode: _ep(title: 'T', number: 1)).description,
        isNull,
      );
      expect(
        resolveWatchPageHeader(
          episode: _ep(title: 'T', number: 1, description: '  '),
        ).description,
        isNull,
      );
      expect(
        resolveWatchPageHeader(
          episode: _ep(title: 'T', number: 1, description: 'A great ep.'),
        ).description,
        'A great ep.',
      );
    });
  });

  group('ambient mood color', () {
    test('averages the frame then boosts warmth', () {
      // Solid (200, 50, 50): mean 100, chroma x1.5, lifted +22.
      final bytes = ByteData(16);
      for (var i = 0; i < 4; i++) {
        bytes.setUint8(i * 4, 200);
        bytes.setUint8(i * 4 + 1, 50);
        bytes.setUint8(i * 4 + 2, 50);
        bytes.setUint8(i * 4 + 3, 255);
      }
      final c = ambientGlowColor(bytes, 2, 2);
      expect(c.top, const Color(0xFFFF2F2F));
      expect(c.bottom, const Color(0xFF8C1A1A));
    });

    test('empty input stays black', () {
      final c = ambientGlowColor(ByteData(0), 0, 0);
      expect(c.top, const Color(0xFF000000));
      expect(c.bottom, const Color(0xFF000000));
    });

    test('edge sampling captures independent left, right, top, and bottom zones', () {
      // 4x4 RGBA: left col red-heavy, right col blue-heavy, top/bottom rows distinct.
      final bytes = ByteData(4 * 4 * 4);
      void setPx(int x, int y, int r, int g, int b) {
        final o = (y * 4 + x) * 4;
        bytes.setUint8(o, r);
        bytes.setUint8(o + 1, g);
        bytes.setUint8(o + 2, b);
        bytes.setUint8(o + 3, 255);
      }

      for (var y = 0; y < 4; y++) {
        for (var x = 0; x < 4; x++) {
          if (x == 0) {
            setPx(x, y, 220, 40, 40);
          } else if (x == 3) {
            setPx(x, y, 40, 40, 220);
          } else if (y == 0) {
            setPx(x, y, 40, 220, 40);
          } else {
            setPx(x, y, 200, 180, 40);
          }
        }
      }

      final edges = ambientEdgeGlowColor(bytes, 4, 4);
      expect(edges.left.r, greaterThan(edges.left.b));
      expect(edges.right.b, greaterThan(edges.right.r));
      expect(edges.top.g, greaterThan(edges.bottom.g * 0.8));
      expect(edges.bottom.r, greaterThan(edges.top.r));
      expect(ambientEdgeLuminance(edges), greaterThanOrEqualTo(28));

      final empty = ambientEdgeGlowColor(ByteData(0), 0, 0);
      expect(empty.left, const Color(0xFF000000));
      expect(empty.right, const Color(0xFF000000));
      expect(empty.top, const Color(0xFF000000));
      expect(empty.bottom, const Color(0xFF000000));
    });

    test('smoothAmbientEdgeColors blends gently and resolves deadband/scene-cut transitions', () {
      const prev = (
        left: Color(0xFF404040),
        right: Color(0xFF404040),
        top: Color(0xFF404040),
        bottom: Color(0xFF404040),
        leftTop: Color(0xFF404040),
        leftBottom: Color(0xFF404040),
        rightTop: Color(0xFF404040),
        rightBottom: Color(0xFF404040),
      );
      const target = (
        left: Color(0xFF804040),
        right: Color(0xFF408040),
        top: Color(0xFF404080),
        bottom: Color(0xFFC0C0C0),
        leftTop: Color(0xFF804040),
        leftBottom: Color(0xFF804040),
        rightTop: Color(0xFF408040),
        rightBottom: Color(0xFF408040),
      );
      final blended = smoothAmbientEdgeColors(prev, target, factor: 0.5);
      expect(blended.left.r, closeTo((0x40 + 0x80) / 2 / 255, 0.02));
      expect(blended.right.g, closeTo((0x40 + 0x80) / 2 / 255, 0.02));
      expect(blended.top.b, closeTo((0x40 + 0x80) / 2 / 255, 0.02));

      // Deadband (<10) ignored.
      const jitter = (
        left: Color(0xFF464040),
        right: Color(0xFF404040),
        top: Color(0xFF404040),
        bottom: Color(0xFF404040),
        leftTop: Color(0xFF464040),
        leftBottom: Color(0xFF404040),
        rightTop: Color(0xFF404040),
        rightBottom: Color(0xFF404040),
      );
      expect(
        resolveAmbientEdgeTransition(prev, jitter, ready: true),
        isNull,
      );

      // Moderate (10..35) uses 750ms EMA.
      const moderate = (
        left: Color(0xFF584040),
        right: Color(0xFF404040),
        top: Color(0xFF404040),
        bottom: Color(0xFF404040),
        leftTop: Color(0xFF584040),
        leftBottom: Color(0xFF404040),
        rightTop: Color(0xFF404040),
        rightBottom: Color(0xFF404040),
      );
      final mod = resolveAmbientEdgeTransition(prev, moderate, ready: true)!;
      expect(mod.duration, kLandscapeAmbientFadeDuration);

      // Scene cut (>=36) snaps directly over 480ms.
      final cut = resolveAmbientEdgeTransition(prev, target, ready: true)!;
      expect(cut.duration, kLandscapeAmbientSceneCutFadeDuration);
      expect(cut.colors, target);

      // Cinema tone compresses white instead of neon clipping.
      final whiteCinema = cinemaMoodColor(255, 255, 255);
      expect((whiteCinema.r * 255).round(), inInclusiveRange(160, 195));
    });
  });
}
