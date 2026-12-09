import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/features/sources/nuvio_tester_sheet.dart';

void main() {
  Future<void> pump(
    WidgetTester tester,
    Future<List<VideoSource>> Function(String, NuvioQuery, CancelToken) run,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NuvioTesterSheet(scrapers: const {}, run: run),
        ),
      ),
    );
    await tester.enterText(find.byKey(const Key('nuvio-tester-id')), '42');
    await tester.tap(find.byKey(const Key('nuvio_tester_run_btn')));
    await tester.pump();
  }

  testWidgets(
    'reports the host and header count without exposing URL or headers',
    (tester) async {
      await pump(tester, (id, query, _) async {
        expect(id, 'nuvio');
        expect(query, const NuvioQuery(tmdbId: '42', mediaType: 'movie'));
        return const [
          VideoSource(
            url: 'https://media.test/private?password=secret-value',
            headers: {'Authorization': 'secret-value'},
            quality: '1080p',
            label: 'Fixture',
          ),
        ];
      });
      expect(find.text('media.test'), findsOneWidget);
      expect(find.text('1080p'), findsOneWidget);
      expect(find.text('Headers: 1'), findsOneWidget);
      expect(find.textContaining('secret-value'), findsNothing);
    },
  );

  testWidgets('shows empty and error results', (tester) async {
    await pump(tester, (_, _, _) async => []);
    expect(find.text('No streams found.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('nuvio_tester_run_btn')));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await pump(tester, (_, _, _) async => throw StateError('secret-value'));
    expect(find.text('Could not complete the action.'), findsOneWidget);
    expect(find.textContaining('secret-value'), findsNothing);
  });

  testWidgets('cancel stops the run and drops its late result', (tester) async {
    final pending = Completer<List<VideoSource>>();
    CancelToken? token;
    await pump(tester, (_, _, cancel) {
      token = cancel;
      return pending.future;
    });
    await tester.tap(find.byKey(const Key('nuvio_tester_cancel_btn')));
    await tester.pump();
    expect(token?.isCancelled, isTrue);
    pending.complete(const [VideoSource(url: 'https://late.test')]);
    await tester.pump();
    expect(find.text('late.test'), findsNothing);
  });
}
