import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/download/download_prefs.dart';
import 'package:watch_app/core/download/local_videos.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/share/local_video_link.dart';
import 'package:watch_app/features/downloads/local_videos_tab.dart';

void main() {
  late LocalVideoAccess access;
  late List<bool> asked;

  setUp(() async {
    // In memory: a widget test's fake clock never lets a disk write finish.
    await Hive.openBox(DownloadPrefs.boxName, bytes: Uint8List(0));
    await Hive.openBox<Map>(ResumeStore.boxName, bytes: Uint8List(0));
    access = LocalVideoAccess.all;
    asked = [];
    final sl = GetIt.instance;
    sl.registerSingleton<DownloadPrefs>(DownloadPrefs());
    sl.registerSingleton<ResumeStore>(ResumeStore());
    sl.registerSingleton<LocalVideoLibrary>(
      LocalVideoLibrary(
        downloaded: () => const [],
        access: ({required ask}) async {
          asked.add(ask);
          if (ask) access = LocalVideoAccess.all;
          return access;
        },
        query: () async => [
          for (final (i, path) in const [
            '/storage/emulated/0/Movies/Paper Foxes.mp4',
            '/storage/emulated/0/DCIM/Camera/trip.mp4',
          ].indexed)
            {
              'uri': 'content://media/external/video/media/$i',
              'path': path,
              'size': 1024 * 1024,
              'durationMs': 3723000,
            },
        ],
      ),
    );
  });

  tearDown(() async {
    await GetIt.instance.reset();
    await Hive.close();
  });

  Future<void> open(WidgetTester tester, {String query = ''}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LocalVideosTab(query: query)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('asks only when the button is tapped', (tester) async {
    access = LocalVideoAccess.none;
    await open(tester);
    expect(asked, [false]);
    expect(find.text('Movies'), findsNothing);
    await tester.tap(find.text('Allow access'));
    await tester.pumpAndSettle();
    expect(asked, [false, true]);
    expect(find.text('Movies'), findsOneWidget);
  });

  testWidgets('offers the rest when only some videos are allowed', (
    tester,
  ) async {
    access = LocalVideoAccess.some;
    await open(tester);
    expect(find.text('Movies'), findsOneWidget);
    await tester.tap(find.text('Allow all'));
    await tester.pumpAndSettle();
    expect(find.text('Allow all'), findsNothing);
  });

  testWidgets('a folder opens to its videos', (tester) async {
    await open(tester);
    await tester.tap(find.text('Movies'));
    await tester.pumpAndSettle();
    expect(find.text('Paper Foxes.mp4'), findsOneWidget);
    expect(find.text('1:02:03'), findsOneWidget);
    expect(find.text('trip.mp4'), findsNothing);

    // The player saves from its own window while the list is behind it.
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await ResumeStore().save(
      LocalVideoLink.sourceId,
      LocalVideoLink.sourceId,
      'content://media/external/video/media/0',
      const Duration(minutes: 30),
      const Duration(hours: 1),
    );
    await tester.pump();
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, .5);
  });

  testWidgets('search looks through every folder', (tester) async {
    await open(tester, query: 'TRIP');
    expect(find.text('trip.mp4'), findsOneWidget);
    expect(find.text('Camera'), findsNothing);
  });

  testWidgets('a hidden folder stays hidden until asked for', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('More').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hide folder'));
    await tester.pumpAndSettle();
    expect(find.text('Camera'), findsNothing);
    await tester.tap(find.text('Show hidden folders (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Camera'), findsOneWidget);
  });

  testWidgets('delete lets the phone ask, and asks itself for a folder', (
    tester,
  ) async {
    final calls = <Map>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.spyou.watch_app/device'),
          (call) async {
            if (call.method != 'deleteVideos') return null;
            calls.add(call.arguments as Map);
            // An older phone, which won't ask.
            return call.arguments['confirmed'] == true ? true : null;
          },
        );
    await open(tester);
    await tester.longPress(find.text('Movies'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete all'));
    await tester.pumpAndSettle();
    expect(calls.single['confirmed'], false);
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(calls.last['confirmed'], true);
    expect(calls.last['uris'], ['content://media/external/video/media/0']);
  });

  test('finishing your own file is not counted in Stats', () async {
    var finished = 0;
    final store = ResumeStore(onEpisodeFinished: (_) => finished++);
    const hour = Duration(hours: 1);
    await store.save(
      LocalVideoLink.sourceId,
      LocalVideoLink.sourceId,
      'content://1',
      hour,
      hour,
    );
    expect(finished, 0);
    expect(store.finishedSummary().count, 0);
    expect(
      store
          .get(LocalVideoLink.sourceId, LocalVideoLink.sourceId, 'content://1')
          ?.finished,
      isTrue,
    );
  });
}
