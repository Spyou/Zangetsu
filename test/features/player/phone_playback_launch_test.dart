import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/stremio/stremio_provider.dart' show stremioSourceId;
import 'package:watch_app/core/stremio/stremio_ref.dart';
import 'package:watch_app/core/tracker/tracker.dart';
import 'package:watch_app/core/tracker/tracker_hub.dart';
import 'package:watch_app/features/player/phone_playback_launch.dart';
import 'package:watch_app/features/player/player_controller.dart'
    show mergeArrivedSourceLists;

class _RecordingTrackerHub extends TrackerHub {
  _RecordingTrackerHub() : super(const []);

  int calls = 0;
  int? malId;
  String? title;
  int? tmdbId;
  bool? tmdbIsTv;
  String? imdbId;
  int? episode;
  int? season;
  int? seasonEpisode;

  @override
  Future<void> scrobble({
    int? malId,
    String? title,
    int? tmdbId,
    bool tmdbIsTv = false,
    String? imdbId,
    required int episode,
    int? season,
    int? seasonEpisode,
    MediaKind kind = MediaKind.anime,
    bool novel = false,
    bool auto = true,
    bool simklLive = false,
  }) async {
    calls++;
    this.malId = malId;
    this.title = title;
    this.tmdbId = tmdbId;
    this.tmdbIsTv = tmdbIsTv;
    this.imdbId = imdbId;
    this.episode = episode;
    this.season = season;
    this.seasonEpisode = seasonEpisode;
  }
}

VideoSource _src({
  String url = 'https://cdn.test/ep1.mp4',
  SourceContainer container = SourceContainer.mp4,
  Map<String, String>? headers,
  List<Subtitle> subtitles = const [],
}) => VideoSource(
  url: url,
  container: container,
  headers: headers,
  subtitles: subtitles,
);

void main() {
  test('native movie display data retains the real playable row', () {
    final data = phoneWatchPageData(
      episodes: const [
        Episode(id: 'film', title: 'Episode 1', number: 1, url: '/film'),
      ],
      showTitle: 'Film title',
      isMovie: true,
    );
    final row = (data['episodes'] as List).single as Map;
    expect(row['index'], 0);
    expect(row['heading'], 'Film title');
    expect(row['title'], 'Film title');
    expect(row['subtitle'], isEmpty);
    expect(row['number'], isNull);
  });

  test('watch actions reject stale sessions and invalid episode indices', () {
    int? index(Map<String, dynamic>? args, {bool open = true}) =>
        phoneWatchActionIndex(
          args,
          sessionId: 7,
          episodeCount: 3,
          playerOpen: open,
        );
    expect(index({'sessionId': 7, 'index': 2}), 2);
    expect(index({'sessionId': 6, 'index': 2}), isNull);
    expect(index({'sessionId': 7, 'index': 2}, open: false), isNull);
    for (final value in [-1, 3, 1.5, '1', null]) {
      expect(index({'sessionId': 7, 'index': value}), isNull);
    }
    expect(index(null), isNull);
  });

  group('phoneMimeFor', () {
    test('an HLS container is hinted even when the url has no extension', () {
      // Tokenised urls carry no .m3u8, so without the hint ExoPlayer builds a
      // progressive MediaSource and the stream never starts.
      expect(
        phoneMimeFor(
          _src(url: 'https://cdn.test/s?t=abc', container: SourceContainer.hls),
        ),
        'application/x-mpegURL',
      );
    });

    test('extensions are recognised on their own', () {
      expect(
        phoneMimeFor(_src(url: 'https://a/b.m3u8')),
        'application/x-mpegURL',
      );
      expect(
        phoneMimeFor(_src(url: 'https://a/b.mpd')),
        'application/dash+xml',
      );
      expect(phoneMimeFor(_src(url: 'https://a/b.mp4')), 'video/mp4');
    });

    test('an unknown url gets no hint, so ExoPlayer sniffs it', () {
      expect(phoneMimeFor(_src(url: 'https://a/stream')), isNull);
    });
  });

  group('phonePlayerArgs', () {
    Map<String, dynamic> args({
      VideoSource? source,
      int positionMs = 0,
      bool megaSkip = true,
      int megaSkipSeconds = 85,
      bool softwareDecoding = false,
      String? decoderMode,
      bool nativeCacheEnabled = false,
      int nativeCacheMb = 128,
      bool diskCacheEnabled = false,
      int diskCacheGb = 2,
      bool autoPip = false,
      bool holdSpeed = true,
      bool portraitVideoEdgeToEdge = false,
      String? loadingArtwork,
      String? loadingLogo,
    }) => phonePlayerArgs(
      source: source ?? _src(),
      positionMs: positionMs,
      title: 'A Show',
      episodeLabel: 'Episode 1',
      episodeLabels: const ['Episode 1', 'Episode 2'],
      startIndex: 0,
      accentColor: 0xFFFF4D5E,
      softwareDecoding: softwareDecoding,
      decoderMode: decoderMode,
      nativeCacheEnabled: nativeCacheEnabled,
      nativeCacheMb: nativeCacheMb,
      diskCacheEnabled: diskCacheEnabled,
      diskCacheGb: diskCacheGb,
      autoPip: autoPip,
      defaultSpeed: 1.0,
      holdSpeed: holdSpeed,
      portraitVideoEdgeToEdge: portraitVideoEdgeToEdge,
      loadingArtwork: loadingArtwork,
      loadingLogo: loadingLogo,
      bufferParams: const {
        'minBufferMs': 15000,
        'maxBufferMs': 50000,
        'targetBufferBytes': 0,
        'backBufferMs': 30000,
      },
      subtitleScale: 1.0,
      subtitleFgColor: 0xFFFFFFFF,
      subtitleBgColor: 0x00000000,
      subtitleEdgeColor: 0xFF000000,
      subtitlePreference: '',
      autoResume: true,
      keepScreenOn: false,
      autoplayNext: true,
      seekSeconds: 15,
      megaSkip: megaSkip,
      megaSkipSeconds: megaSkipSeconds,
    );

    test('native launch carries optional artwork and logo separately', () {
      expect(args(), isNot(contains('loadingArtwork')));
      expect(args(), isNot(contains('loadingLogo')));
      final payload = args(
        loadingArtwork: 'https://example.com/still.jpg',
        loadingLogo: 'https://example.com/logo.png',
      );
      expect(payload['loadingArtwork'], 'https://example.com/still.jpg');
      expect(payload['loadingLogo'], 'https://example.com/logo.png');
    });

    test(
      'MegaSkip preserves its toggle and amount separately from double-tap seeking',
      () {
        expect(args()['megaSkip'], isTrue);
        expect(args()['megaSkipSeconds'], 85);
        final custom = args(megaSkip: false, megaSkipSeconds: 30);
        expect(custom['megaSkip'], isFalse);
        expect(custom['megaSkipSeconds'], 30);
        expect(custom['seekSeconds'], 15);
        expect(args(megaSkipSeconds: 1)['megaSkipSeconds'], 5);
        expect(args(megaSkipSeconds: 999)['megaSkipSeconds'], 180);
      },
    );

    test(
      'native launch carries automatic decoder compatibility by default',
      () {
        expect(args()['decoderMode'], 'auto');
      },
    );

    test(
      'native launch preserves decoder choices and legacy software flag',
      () {
        for (final mode in ['auto', 'copy', 'direct', 'sw']) {
          expect(args(decoderMode: mode)['decoderMode'], mode);
        }
        expect(args(softwareDecoding: true)['decoderMode'], 'sw');
        final explicit = args(softwareDecoding: true, decoderMode: 'direct');
        expect(explicit['decoderMode'], 'direct');
        expect(explicit['softwareDecoding'], isTrue);
      },
    );

    test(
      'extra native caches are opt-in and transmitted with bounded amounts',
      () {
        expect(args()['nativeCacheEnabled'], isFalse);
        expect(args()['diskCacheEnabled'], isFalse);
        final configured = args(
          nativeCacheEnabled: true,
          nativeCacheMb: 99999,
          diskCacheEnabled: true,
          diskCacheGb: -5,
        );
        expect(configured['nativeCacheEnabled'], isTrue);
        expect(configured['nativeCacheMb'], 2000);
        expect(configured['diskCacheEnabled'], isTrue);
        expect(configured['diskCacheGb'], 1);
      },
    );

    test('carries the stream, the resume position and the episode list', () {
      final a = args(positionMs: 90000);
      expect(a['url'], 'https://cdn.test/ep1.mp4');
      expect(a['positionMs'], 90000);
      expect(a['episodeCount'], 2);
      expect(a['startIndex'], 0);
      expect(a['episodeLabels'], ['Episode 1', 'Episode 2']);
    });

    test('headers survive as a map and default to empty, never null', () {
      expect(args()['headers'], <String, String>{});
      final withHeaders = args(
        source: _src(headers: {'Referer': 'https://host/'}),
      );
      expect(withHeaders['headers'], {'Referer': 'https://host/'});
    });

    test('subtitles are flattened into three parallel lists', () {
      final a = args(
        source: _src(
          subtitles: const [
            Subtitle(url: 'https://a/en.vtt', lang: 'en', label: 'English'),
            Subtitle(url: 'https://a/es.vtt', lang: 'es'),
          ],
        ),
      );
      expect(a['subUrls'], ['https://a/en.vtt', 'https://a/es.vtt']);
      expect(a['subLangs'], ['en', 'es']);
      // A subtitle with no label falls back to its language, so the picker
      // never shows a blank row.
      expect(a['subLabels'], ['English', 'es']);
    });

    test('buffer params are spread in, not nested', () {
      final a = args();
      expect(a['minBufferMs'], 15000);
      expect(a['maxBufferMs'], 50000);
      expect(a['backBufferMs'], 30000);
    });

    test('carries the orientation and watch-page metadata', () {
      final a = phonePlayerArgs(
        title: 'A Show',
        episodeLabel: 'Episode 1',
        episodeLabels: const ['Episode 1', 'Episode 2'],
        startIndex: 0,
        accentColor: 0xFFFF4D5E,
        softwareDecoding: false,
        defaultSpeed: 1.0,
        bufferParams: const {},
        subtitleScale: 1.0,
        subtitleFgColor: 0xFFFFFFFF,
        subtitleBgColor: 0x00000000,
        subtitleEdgeColor: 0xFF000000,
        subtitlePreference: '',
        autoResume: true,
        keepScreenOn: true,
        autoplayNext: true,
        seekSeconds: 10,
        playerOrientation: 'system',
        showDescription: 'The show saga.',
        availableCategories: const ['sub', 'dub'],
        source: _src(),
      );
      expect(a['playerOrientation'], 'system');
      expect(a['showDescription'], 'The show saga.');
      expect(a['availableCategories'], ['sub', 'dub']);
    });

    test('carries autoPip from prefs for the native player', () {
      expect(args()['autoPip'], isFalse);
      expect(args(autoPip: true)['autoPip'], isTrue);
    });

    test('carries the hold-to-speed preference for the native player', () {
      expect(args()['holdSpeed'], isTrue);
      expect(args(holdSpeed: false)['holdSpeed'], isFalse);
    });

    test('portrait video margins are opt-in for the native player', () {
      expect(args()['portraitVideoEdgeToEdge'], isFalse);
      expect(
        args(portraitVideoEdgeToEdge: true)['portraitVideoEdgeToEdge'],
        isTrue,
      );
    });

    test('carries the subtitle position for the native player', () {
      expect(args()['subtitlePosition'], 95);
      final custom = phonePlayerArgs(
        title: 'A Show',
        episodeLabel: 'Episode 1',
        episodeLabels: const ['Episode 1'],
        startIndex: 0,
        accentColor: 0xFFFF4D5E,
        softwareDecoding: false,
        defaultSpeed: 1.0,
        bufferParams: const {},
        subtitleScale: 1.0,
        subtitleFgColor: 0xFFFFFFFF,
        subtitleBgColor: 0x00000000,
        subtitleEdgeColor: 0xFF000000,
        subtitlePreference: '',
        subtitlePosition: 40,
        autoResume: true,
        keepScreenOn: true,
        autoplayNext: true,
        seekSeconds: 10,
      );
      expect(custom['subtitlePosition'], 40);
    });

    test('carries phone playback settings and subtitle metadata', () {
      final a = args(
        source: _src(
          subtitles: const [
            Subtitle(
              url: 'https://a/en',
              lang: 'en',
              format: 'srt',
              isDefault: true,
            ),
            Subtitle(url: 'https://a/es', lang: 'es'),
          ],
        ),
      );

      expect(a['autoResume'], isTrue);
      expect(a['keepScreenOn'], isFalse);
      expect(a['autoplayNext'], isTrue);
      expect(a['seekSeconds'], 15);
      expect(a['subtitleEdgeColor'], 0xFF000000);
      expect(a['subtitlePreference'], '');
      expect(a['subFormats'], ['srt', '']);
      expect(a['subDefaults'], [true, false]);
    });
  });

  group('phoneSourceMap', () {
    test(
      'native subtitle labels include the addon without changing language',
      () {
        final map = phoneSourceMap(
          _src(
            subtitles: const [
              Subtitle(
                url: 'https://subs/en.srt',
                lang: 'eng',
                label: 'English',
                providerName: 'Subtitle Addon',
              ),
            ],
          ),
          0,
        );
        expect(map['subLabels'], ['English · Subtitle Addon']);
        expect(map['subLangs'], ['eng']);
        expect(map['subUrls'], ['https://subs/en.srt']);
      },
    );

    test('carries source and subtitle metadata for the native picker', () {
      final map = phoneSourceMap(
        _src(
          subtitles: const [
            Subtitle(
              url: 'https://a/en',
              lang: 'en',
              format: 'srt',
              isDefault: true,
            ),
          ],
        ),
        3,
      );

      expect(map['label'], 'Server 4');
      expect(map['subFormats'], ['srt']);
      expect(map['subDefaults'], [true]);
    });
  });

  group('phoneSubtitleMime', () {
    test('prefers provider format over the URL', () {
      expect(
        phoneSubtitleMime('srt', 'https://a/subtitle.vtt'),
        'application/x-subrip',
      );
      expect(phoneSubtitleMime('ass', 'https://a/subtitle.vtt'), 'text/x-ssa');
      expect(
        phoneSubtitleMime('dfxp', 'https://a/subtitle.vtt'),
        'application/ttml+xml',
      );
    });

    test('falls back to the URL extension', () {
      expect(phoneSubtitleMime(null, 'https://a/subtitle.vtt'), 'text/vtt');
      expect(phoneSubtitleMime(null, 'https://a/subtitle.ssa'), 'text/x-ssa');
      expect(
        phoneSubtitleMime(null, 'https://a/subtitle.dfxp'),
        'application/ttml+xml',
      );
      expect(phoneSubtitleMime(null, 'https://a/subtitle'), 'text/vtt');
    });
  });

  group('phoneScrobbleOnLaunch', () {
    late _RecordingTrackerHub hub;

    setUp(() {
      hub = _RecordingTrackerHub();
      sl.registerSingleton<TrackerHub>(hub);
      addTearDown(() async {
        if (sl.isRegistered<TrackerHub>()) {
          await sl.unregister<TrackerHub>();
        }
      });
    });

    test(
      'forwards tracker metadata for a positive whole episode number',
      () async {
        const episode = Episode(
          id: 'e1',
          title: 'Episode 1',
          number: 1,
          url: '/e1',
          season: 2,
        );

        await phoneScrobbleOnLaunch(
          episode: episode,
          episodes: const [episode],
          malId: 123,
          scrobbleTitle: 'Tracked Show',
          tmdbId: 456,
          tmdbIsTv: true,
          imdbId: 'tt1234567',
        );

        expect(hub.calls, 1);
        expect(hub.malId, 123);
        expect(hub.title, 'Tracked Show');
        expect(hub.tmdbId, 456);
        expect(hub.tmdbIsTv, isTrue);
        expect(hub.imdbId, 'tt1234567');
        expect(hub.episode, 1);
        expect(hub.season, 2);
        expect(hub.seasonEpisode, 1);
      },
    );

    test(
      'does not scrobble non-positive or non-whole episode numbers',
      () async {
        for (final number in <double>[0, 1.5]) {
          final episode = Episode(
            id: 'e$number',
            title: 'Episode $number',
            number: number,
            url: '/e$number',
            season: 2,
          );
          await phoneScrobbleOnLaunch(
            episode: episode,
            episodes: [episode],
            malId: 123,
            scrobbleTitle: 'Tracked Show',
            tmdbId: 456,
            tmdbIsTv: true,
            imdbId: 'tt1234567',
          );
        }

        expect(hub.calls, 0);
      },
    );

    test('does not scrobble an infinite episode number', () async {
      const episode = Episode(
        id: 'e∞',
        title: 'Episode infinity',
        number: double.infinity,
        url: '/e∞',
      );

      await phoneScrobbleOnLaunch(episode: episode, episodes: const [episode]);

      expect(hub.calls, 0);
    });

    test('does not scrobble a peek episode', () async {
      const episode = Episode(
        id: 'e1',
        title: 'Episode 1',
        number: 1,
        url: '/e1',
      );

      await phoneScrobbleOnLaunch(
        episode: episode,
        episodes: const [episode],
        peek: true,
      );

      expect(hub.calls, 0);
    });
  });

  group('phoneShouldScrobbleOnProgress', () {
    bool should({
      bool open = true,
      bool peek = false,
      bool done = false,
      int pos = 0,
      int dur = 1000,
      bool ended = false,
    }) => phoneShouldScrobbleOnProgress(
      playerOpen: open,
      peek: peek,
      alreadyScrobbled: done,
      positionMs: pos,
      durationMs: dur,
      ended: ended,
    );

    test('opening and closing straight away never counts', () {
      expect(should(pos: 0), isFalse);
      expect(should(pos: 5), isFalse);
      expect(should(pos: 500), isFalse);
    });

    test('counts once past 92% or when the stream ends', () {
      expect(should(pos: 919), isFalse);
      expect(should(pos: 920), isTrue);
      expect(should(pos: 300, ended: true), isTrue);
      // No length reported: only a natural end counts.
      expect(should(pos: 900, dur: 0), isFalse);
      expect(should(pos: 900, dur: 0, ended: true), isTrue);
    });

    test('once per episode, and never while closed or peeking', () {
      expect(should(pos: 990, done: true), isFalse);
      expect(should(pos: 990, open: false), isFalse);
      expect(should(pos: 990, peek: true), isFalse);
    });
  });

  test('returns normally without a registered TrackerHub', () async {
    const episode = Episode(
      id: 'e1',
      title: 'Episode 1',
      number: 1,
      url: '/e1',
    );

    expect(sl.isRegistered<TrackerHub>(), isFalse);
    await expectLater(
      phoneScrobbleOnLaunch(episode: episode, episodes: const [episode]),
      completes,
    );
  });

  group('phoneMirrorLabel', () {
    test('prefers the provider name', () {
      final s = VideoSource(
        url: 'https://a/1',
        container: SourceContainer.mp4,
        label: 'Vidhide',
        quality: '1080p',
      );
      expect(phoneMirrorLabel(s, 0), 'Vidhide');
    });

    test('falls back to the quality when there is no name', () {
      final s = VideoSource(
        url: 'https://a/2',
        container: SourceContainer.mp4,
        quality: '720p',
      );
      expect(phoneMirrorLabel(s, 1), '720p');
    });

    test('never returns blank — an unnamed mirror gets its number', () {
      // A blank row in the picker is unpickable; the index is 0-based and the
      // label is 1-based, so index 2 reads "Server 3".
      final s = VideoSource(url: 'https://a/3', container: SourceContainer.mp4);
      expect(phoneMirrorLabel(s, 2), 'Server 3');
    });
  });

  // Covers `PlayerCubit.mergeArrivedStreams(episodeUrl, streams)` via its pure
  // core `mergeArrivedSourceLists`: the cubit itself cannot be constructed
  // under `flutter test` (`Player()` needs media_kit native init — verified by
  // probe), so the episode guard + emit live on the method while every
  // ordering/dedupe assertion lands here. The method delegates with no extra
  // logic besides the guard and a no-change emit skip.
  group('mergeArrivedStreams', () {
    test(
      'late stream arrivals merge by position without interrupting playback',
      () {
        // Open on streams [A]; deliver cumulative arrival [B, A, C] for the same
        // episode; expect quality list [B, A, C] and playing stream still A.
        final a = VideoSource(
          url: 'https://cdn.test/a.mp4',
          container: SourceContainer.mp4,
          quality: '720p',
        );
        final b = VideoSource(
          url: 'https://cdn.test/b.mp4',
          container: SourceContainer.mp4,
          quality: '1080p',
        );
        final c = VideoSource(
          url: 'https://cdn.test/c.mp4',
          container: SourceContainer.mp4,
          quality: '480p',
        );
        final merged = mergeArrivedSourceLists([a], [b, a, c]);
        expect(merged.map((s) => s.url), [b.url, a.url, c.url]);
        // The open entry keeps its identity, so the Sources sheet's playing tick
        // (value equality against `state.active`, which the method never touches)
        // survives the merge.
        expect(identical(merged[1], a), isTrue);
      },
    );

    test('duplicate arrival URLs collapse to their first occurrence', () {
      final a = VideoSource(
        url: 'https://cdn.test/a.mp4',
        container: SourceContainer.mp4,
        quality: '720p',
      );
      final b = VideoSource(
        url: 'https://cdn.test/b.mp4',
        container: SourceContainer.mp4,
        quality: '1080p',
      );
      final merged = mergeArrivedSourceLists([a], [b, a, b]);
      expect(merged.map((s) => s.url), [b.url, a.url]);
    });

    test('open entries the arrivals omit are kept, arrival order first', () {
      final a = VideoSource(
        url: 'https://cdn.test/a.mp4',
        container: SourceContainer.mp4,
        quality: '720p',
      );
      final b = VideoSource(
        url: 'https://cdn.test/b.mp4',
        container: SourceContainer.mp4,
        quality: '1080p',
      );
      final merged = mergeArrivedSourceLists([a], [b]);
      expect(merged.map((s) => s.url), [b.url, a.url]);
    });

    test(
      'nothing new arrives yields the same URL order (method skips emit)',
      () {
        final a = VideoSource(
          url: 'https://cdn.test/a.mp4',
          container: SourceContainer.mp4,
          quality: '720p',
        );
        final merged = mergeArrivedSourceLists([a], [a]);
        expect(merged.map((s) => s.url), [a.url]);
        expect(identical(merged[0], a), isTrue);
      },
    );
  });

  group(
    'mergeArrivedSourceLists keeps every option the full resolve showed',
    () {
      VideoSource mk(
        String url, {
        String? quality,
        List<Subtitle> subs = const [],
      }) => VideoSource(
        url: url,
        quality: quality,
        container: SourceContainer.mp4,
        headers: null,
        kind: AudioKind.sub,
        audioLang: 'sub',
        subtitles: subs,
      );

      test('same URL, DIFFERENT quality - both survive', () {
        // The gap: url-keyed dedup dropped the 720p entry, so a quality the full
        // resolve would have shown simply disappeared.
        final out = mergeArrivedSourceLists(const [], [
          mk('https://x/a', quality: '1080p'),
          mk('https://x/a', quality: '720p'),
        ]);
        expect(out.map((e) => e.quality).toList(), ['1080p', '720p']);
      });

      test('same URL, different subtitles - both survive', () {
        final out = mergeArrivedSourceLists(const [], [
          mk(
            'https://x/a',
            subs: [const Subtitle(lang: 'en', label: '', url: 'u1')],
          ),
          mk(
            'https://x/a',
            subs: [const Subtitle(lang: 'hi', label: '', url: 'u2')],
          ),
        ]);
        expect(
          out.length,
          2,
          reason: 'a different subtitle track is a different option',
        );
      });

      test('a TRUE duplicate still collapses', () {
        final out = mergeArrivedSourceLists(const [], [
          mk('https://x/a', quality: '1080p'),
          mk('https://x/a', quality: '1080p'),
        ]);
        expect(out.length, 1, reason: 'the same option twice is one option');
      });

      test(
        'the already-playing entry is the SAME object, so the tick survives',
        () {
          final open = mk('https://x/a', quality: '1080p');
          final out = mergeArrivedSourceLists(
            [open],
            [mk('https://x/a', quality: '1080p')],
          );
          expect(identical(out.first, open), isTrue);
        },
      );
    },
  );

  group('autoDownloadedPhoneSubtitle', () {
    test('skipped when the source already has subtitles', () async {
      var called = false;
      final got = await autoDownloadedPhoneSubtitle(
        existing: const [Subtitle(url: 'https://x/a.srt', lang: 'en')],
        autoDownload: true,
        hasIdentifiers: true,
        iso2: 'eng',
        fetch: () async {
          called = true;
          return [];
        },
      );
      expect(got, isNull);
      expect(called, isFalse);
    });

    test(
      'skipped when the preference is off or nothing identifies the title',
      () async {
        var called = false;
        Future<List<({String lang, String url})>> noFetch() async {
          called = true;
          return [];
        }

        expect(
          await autoDownloadedPhoneSubtitle(
            existing: const [],
            autoDownload: false,
            hasIdentifiers: true,
            iso2: 'eng',
            fetch: noFetch,
          ),
          isNull,
        );
        expect(
          await autoDownloadedPhoneSubtitle(
            existing: const [],
            autoDownload: true,
            hasIdentifiers: false,
            iso2: 'eng',
            fetch: noFetch,
          ),
          isNull,
        );
        expect(called, isFalse);
      },
    );

    test('maps the first result to a default track', () async {
      final got = await autoDownloadedPhoneSubtitle(
        existing: const [],
        autoDownload: true,
        hasIdentifiers: true,
        iso2: 'eng',
        fetch: () async => [(lang: 'en', url: 'https://x/b.srt')],
      );
      expect(got?.url, 'https://x/b.srt');
      expect(got?.lang, 'en');
      expect(got?.format, 'srt');
      expect(got?.isDefault, isTrue);
    });

    test('empty results and blank urls yield nothing', () async {
      expect(
        await autoDownloadedPhoneSubtitle(
          existing: const [],
          autoDownload: true,
          hasIdentifiers: true,
          iso2: 'eng',
          fetch: () async => [],
        ),
        isNull,
      );
      expect(
        await autoDownloadedPhoneSubtitle(
          existing: const [],
          autoDownload: true,
          hasIdentifiers: true,
          iso2: 'eng',
          fetch: () async => [(lang: '', url: '  ')],
        ),
        isNull,
      );
    });
  });

  group('useSameServerNext', () {
    test('Stremio follows the same server while prefetch is on', () {
      expect(
        useSameServerNext(
          sourceId: stremioSourceId,
          episodeUrl: 'x',
          prefetchOn: true,
        ),
        isTrue,
      );
      expect(
        useSameServerNext(
          sourceId: 'other',
          episodeUrl: StremioRef(
            installationId: 'a',
            type: 'series',
            itemId: 'tt1',
            videoId: 'tt1:1:2',
          ).encode(),
          prefetchOn: true,
        ),
        isTrue,
      );
    });

    test('every other source keeps the normal pick', () {
      for (final id in ['allanime', 'zm', 'cs:Some', 'ani:12', 'mihon:x']) {
        expect(
          useSameServerNext(
            sourceId: id,
            episodeUrl: 'https://x/ep/2',
            prefetchOn: true,
          ),
          isFalse,
          reason: id,
        );
      }
    });

    test('with prefetch off nothing uses it, Stremio included', () {
      expect(
        useSameServerNext(
          sourceId: stremioSourceId,
          episodeUrl: 'x',
          prefetchOn: false,
        ),
        isFalse,
      );
    });
  });
}
