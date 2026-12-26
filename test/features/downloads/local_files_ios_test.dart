import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/download/cbz_image.dart';
import 'package:watch_app/core/download/download_prefs.dart';
import 'package:watch_app/core/download/local_files_ios.dart';
import 'package:watch_app/core/download/local_videos.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/features/downloads/local_list_ui.dart';
import 'package:watch_app/features/downloads/local_videos_tab.dart';

void main() {
  const channel = MethodChannel('com.spyou.watch_app/device');
  late String photos;

  setUp(() async {
    await Hive.openBox(DownloadPrefs.boxName, bytes: Uint8List(0));
    await Hive.openBox<Map>(ResumeStore.boxName, bytes: Uint8List(0));
    photos = 'none';
    final sl = GetIt.instance;
    sl.registerSingleton<DownloadPrefs>(DownloadPrefs());
    sl.registerSingleton<ResumeStore>(ResumeStore());
    sl.registerSingleton<LocalVideoLibrary>(
      IosVideoLibrary(downloaded: () => const [], prefs: sl<DownloadPrefs>()),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final args = call.arguments as Map? ?? const {};
          switch (call.method) {
            case 'photosAccess':
              if (args['ask'] == true) photos = 'all';
              return photos;
            case 'pickFolder':
              return 'file:///private/var/My%20Shows%20100%25/';
            case 'localVideos':
              return [
                if (photos != 'none')
                  {'uri': 'photos:A/L0/001', 'path': 'Photos/IMG_1.MOV'},
                if (args['folder'] != null)
                  {'uri': '/private/var/a.mkv', 'path': 'My Shows 100%/a.mkv'},
              ];
          }
          return null;
        });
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

  testWidgets('a folder is enough without Photos', (tester) async {
    await open(tester);
    expect(find.text('Allow access'), findsOneWidget);
    await tester.tap(find.text('Choose folder…'));
    await tester.pumpAndSettle();
    // Once for the chosen folder, once in the list.
    expect(find.text('My Shows 100%'), findsNWidgets(2));
    expect(find.text('Photos'), findsNothing);

    await tester.tap(find.text('Allow access'));
    await tester.pumpAndSettle();
    expect(find.text('Photos'), findsOneWidget);
    expect(find.text('Allow access'), findsNothing);
  });

  testWidgets('Photos is enough without a folder', (tester) async {
    await open(tester);
    await tester.tap(find.text('Allow access'));
    await tester.pumpAndSettle();
    expect(find.text('Photos'), findsOneWidget);
    expect(find.text('Choose folder…'), findsOneWidget);
  });

  testWidgets('a search with no result keeps the folder row', (tester) async {
    photos = 'all';
    await open(tester, query: 'zzz');
    expect(find.text('Choose folder…'), findsOneWidget);
    expect(find.byIcon(Icons.search_off_rounded), findsOneWidget);
  });

  test('names a folder from either phone', () {
    expect(
      localFolderName('file:///var/My%20Shows%20100%25/'),
      'My Shows 100%',
    );
    expect(
      localFolderName('content://x/tree/primary%3ABooks%2FManga'),
      'Manga',
    );
  });

  test('finds the cover inside an archive', () async {
    final dir = await Directory.systemTemp.createTemp('cover');
    addTearDown(() => dir.delete(recursive: true));
    Future<List<int>?> coverOf(List<String> names) async {
      final zip = Archive();
      for (final (i, n) in names.indexed) {
        zip.addFile(ArchiveFile(n, 1, [i]));
      }
      final file = File('${dir.path}/${names.length}.cbz');
      await file.writeAsBytes(ZipEncoder().encode(zip));
      return archiveCover(file.path);
    }

    expect(await coverOf(['a.txt', '1.jpg', 'x/Cover.png']), [2]);
    expect(await coverOf(['a.txt', '1.jpg']), [1]);
    expect(await coverOf(['a.txt']), null);
  });
}
