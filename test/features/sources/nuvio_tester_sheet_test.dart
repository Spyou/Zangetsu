import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/nuvio/nuvio_stream_parser.dart';
import 'package:watch_app/features/sources/nuvio_tester_sheet.dart';
import 'package:watch_app/l10n/app_localizations.dart';

class _MemManager extends NuvioManager {
  @override
  bool get isInitialized => true;

  @override
  List<NuvioScraper> get scrapers => const [
    NuvioScraper(
      uid: 'repo1:alpha',
      repoId: 'repo1',
      manifestId: 'alpha',
      name: 'AlphaScraper',
      scriptUrl: 'https://repo.test/alpha.js',
      filename: 'alpha.js',
      version: '1.0.0',
      supportedTypes: ['movie', 'tv'],
      updatedAtMs: 1,
    ),
  ];

  @override
  NuvioScraper? scraperByUid(String uid) =>
      scrapers.where((s) => s.uid == uid).firstOrNull;
}

class _MockTestProvider extends NuvioProvider {
  _MockTestProvider(this.handler)
    : super(
        manager: _MemManager(),
        runtime: NuvioRuntime(useBackgroundIsolate: false),
      );

  final Future<NuvioTestResult> Function({
    NuvioScraper? scraper,
    String? directScriptUrl,
    required String tmdbId,
    required String mediaType,
    int? season,
    int? episode,
  })
  handler;

  @override
  Future<NuvioTestResult> testScraper({
    NuvioScraper? scraper,
    String? directScriptUrl,
    required String tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    CancelToken? cancelToken,
    Duration? timeout,
  }) => handler(
    scraper: scraper,
    directScriptUrl: directScriptUrl,
    tmdbId: tmdbId,
    mediaType: mediaType,
    season: season,
    episode: episode,
  );
}

void main() {
  Widget wrap(Widget child) => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );

  testWidgets(
    'displays loading state, success streams, headers, and console logs',
    (tester) async {
      final pending = Completer<NuvioTestResult>();
      final mgr = _MemManager();
      final provider = _MockTestProvider(
        ({
          scraper,
          directScriptUrl,
          required tmdbId,
          required mediaType,
          season,
          episode,
        }) => pending.future,
      );

      await tester.pumpWidget(
        wrap(NuvioTesterSheet(manager: mgr, provider: provider)),
      );
      await tester.pump();

      // Switch to TV Series to reveal Season / Episode inputs.
      await tester.tap(find.byKey(const Key('nuvio_tester_type_tv')));
      await tester.pump();
      expect(
        find.byKey(const Key('nuvio_tester_season_field')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('nuvio_tester_episode_field')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('nuvio_tester_run_btn')));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const Key('nuvio_tester_cancel_btn')), findsOneWidget);

      pending.complete(
        const NuvioTestResult(
          targetLabel: 'AlphaScraper',
          tmdbId: '550',
          mediaType: 'tv',
          season: 1,
          episode: 1,
          rawStreamCount: 1,
          elapsed: Duration(milliseconds: 145),
          streams: [
            NuvioParsedStream(
              name: 'Mirror 1',
              title: 'Full HD Stream',
              url: 'https://stream.test/master.m3u8',
              quality: '1080p',
              headers: {'Referer': 'https://ref.test/'},
              container: SourceContainer.hls,
              subtitles: [],
              scraperName: 'AlphaScraper',
              scraperUid: 'repo1:alpha',
            ),
          ],
          logs: [NuvioLogEntry(level: 'log', message: 'Resolved mirror 1')],
        ),
      );
      await tester.pump();

      expect(find.text('1 stream(s) · 145 ms'), findsOneWidget);
      expect(find.text('Mirror 1 · Full HD Stream'), findsOneWidget);
      expect(find.text('1080p'), findsOneWidget);
      expect(find.text('https://stream.test/master.m3u8'), findsOneWidget);
      expect(find.textContaining('Referer: https://ref.test/'), findsOneWidget);
      expect(find.text('Console logs (1)'), findsOneWidget);
      expect(find.text('[LOG] Resolved mirror 1'), findsOneWidget);
    },
  );

  testWidgets('displays error and console logs when direct script run fails', (
    tester,
  ) async {
    final mgr = _MemManager();
    String? receivedUrl;
    final provider = _MockTestProvider(({
      scraper,
      directScriptUrl,
      required tmdbId,
      required mediaType,
      season,
      episode,
    }) async {
      receivedUrl = directScriptUrl;
      return const NuvioTestResult(
        targetLabel: 'https://raw.test/custom.js',
        tmdbId: '550',
        mediaType: 'movie',
        rawStreamCount: 0,
        streams: [],
        elapsed: Duration(milliseconds: 30),
        error: 'ReferenceError: missing is not defined',
        logs: [NuvioLogEntry(level: 'error', message: 'Failure inside plugin')],
      );
    });

    await tester.pumpWidget(
      wrap(NuvioTesterSheet(manager: mgr, provider: provider)),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('nuvio_tester_mode_direct')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('nuvio_tester_url_field')),
      'https://raw.test/custom.js',
    );
    await tester.tap(find.byKey(const Key('nuvio_tester_run_btn')));
    await tester.pump();

    expect(receivedUrl, 'https://raw.test/custom.js');
    expect(find.byKey(const Key('nuvio_tester_error')), findsOneWidget);
    expect(find.text('ReferenceError: missing is not defined'), findsOneWidget);
    expect(find.text('[ERROR] Failure inside plugin'), findsOneWidget);
  });
}
