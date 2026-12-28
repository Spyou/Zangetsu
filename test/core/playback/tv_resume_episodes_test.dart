import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/metadata/episode_metadata_service.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/episode_title.dart';
import 'package:watch_app/core/playback/tv_resume_episodes.dart';
import 'package:watch_app/core/playback/watch_history.dart';
import 'package:watch_app/core/repository/catalogue_repository.dart';

const _list = [Episode(id: '5', title: 'Episode 5', number: 5, url: 'u')];

EpisodeMeta _named(String title) => (
  title: title,
  overview: null,
  image: null,
  rating: null,
  runtime: null,
  airDate: null,
);

class _Repo implements CatalogueRepository {
  String? category;

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);

  @override
  Future<List<Episode>> episodes(
    String url, {
    String category = 'sub',
    String? sourceId,
  }) async {
    this.category = category;
    return _list;
  }
}

class _Names extends EpisodeMetadataService {
  _Names({this.never = false}) : super(Dio());
  final bool never;

  @override
  Future<Map<int, EpisodeMeta>> animeEpisodeMeta(int malId) => never
      ? Completer<Map<int, EpisodeMeta>>().future
      : Future.value({5: _named('Anime $malId')});

  @override
  Future<Map<int, EpisodeMeta>> tvEpisodeMeta(int tmdbId, int season) async => {
    5: _named('Series $tmdbId'),
  };
}

HistoryEntry _entry(String url, {int? malId}) => HistoryEntry(
  sourceId: 'zm',
  showId: 's',
  showTitle: 'Show',
  showUrl: url,
  category: 'sub',
  episodeId: '5',
  episodeNumber: 5,
  episodeUrl: 'u',
  position: Duration.zero,
  duration: Duration.zero,
  updatedAt: 0,
  malId: malId,
);

void main() {
  late _Repo repo;
  void setUpWith(_Names names) {
    repo = _Repo();
    sl.registerSingleton<CatalogueRepository>(repo);
    sl.registerSingleton<EpisodeMetadataService>(names);
  }

  tearDown(sl.reset);

  Future<String?> label(HistoryEntry e, {String? category}) async =>
      episodePresenceDetails(
        (await tvResumeEpisodes(
          e,
          category: category,
          nameWait: const Duration(milliseconds: 20),
        )).single,
      );

  test('anime and series get their episode names', () async {
    setUpWith(_Names());
    expect(await label(_entry('https://x', malId: 7)), 'Episode 5 · Anime 7');
    expect(await label(_entry('zm://anime/mal:9')), 'Episode 5 · Anime 9');
    expect(
      await label(_entry('zm://tv/tmdb:3'), category: 'dub'),
      'Episode 5 · Series 3',
    );
    expect(repo.category, 'dub');
  });

  test('a slow or impossible lookup still plays', () async {
    setUpWith(_Names(never: true));
    expect(await label(_entry('https://x', malId: 7)), 'Episode 5');
    expect(await label(_entry('https://x')), 'Episode 5');
  });
}
