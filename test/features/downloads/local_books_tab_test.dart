import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/backup/library_backup.dart';
import 'package:watch_app/core/download/download_folder_importer.dart';
import 'package:watch_app/core/download/download_prefs.dart';
import 'package:watch_app/core/download/local_books.dart';
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/reading/read_store.dart';
import 'package:watch_app/features/downloads/local_books_tab.dart';

void main() {
  late List<ScannedFile> files;
  late List<List<String>> deleted;

  ScannedFile file(String path, int size, int modified) => (
    uri: 'content://x/document/$path',
    path: path,
    size: size,
    modified: modified,
  );

  setUp(() async {
    await Hive.openBox(DownloadPrefs.boxName, bytes: Uint8List(0));
    await Hive.openBox<Map>(ReadStore.boxName, bytes: Uint8List(0));
    files = [
      file('Alpha/Ch 1.cbz', 10, 1),
      file('Alpha/Ch 2.cbz', 10, 1),
      file('Beta/Ch 1.cbz', 900, 2),
      file('Beta/cover.jpg', 1, 2),
      file('Gamma/Ch 1.cbz', 50, 3),
    ];
    deleted = [];
    final sl = GetIt.instance;
    sl.registerSingleton<DownloadPrefs>(DownloadPrefs());
    sl.registerSingleton<ReadStore>(ReadStore());
    sl.registerSingleton<LocalBookLibrary>(
      LocalBookLibrary(
        prefs: sl<DownloadPrefs>(),
        downloaded: () => const [],
        pick: () async => Uri.parse('content://x/tree/primary%3AManga'),
        scan: (_) async => files,
      ),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.spyou.watch_app/device'),
          (call) async {
            if (call.method != 'deleteDocuments') return null;
            final uris = (call.arguments['uris'] as List).cast<String>();
            deleted.add(uris);
            files.removeWhere((f) => uris.contains(f.uri));
            return true;
          },
        );
  });

  tearDown(() async {
    await GetIt.instance.reset();
    await Hive.close();
  });

  Future<void> open(WidgetTester tester, {String query = ''}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalBooksTab(mode: ContentMode.manga, query: query),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (find.text('Choose folder…').evaluate().isNotEmpty) {
      await tester.tap(find.text('Choose folder…'));
      await tester.pumpAndSettle();
    }
  }

  List<String> shown(WidgetTester tester) {
    final names = ['Alpha', 'Beta', 'Gamma'];
    final at = {
      for (final n in names)
        if (find.text(n).evaluate().isNotEmpty)
          n: tester.getTopLeft(find.text(n)).dy,
    };
    return at.keys.toList()..sort((a, b) => at[a]!.compareTo(at[b]!));
  }

  testWidgets('choosing a folder lists its manga, sorted as picked', (
    tester,
  ) async {
    await open(tester);
    expect(shown(tester), ['Alpha', 'Beta', 'Gamma']);
    expect(find.textContaining('2 Chapters'), findsOneWidget);

    await DownloadPrefs().setLocalSort('newest');
    await open(tester, query: 'a');
    expect(shown(tester), ['Gamma', 'Beta', 'Alpha']);
    await DownloadPrefs().setLocalSort('largest');
    await open(tester, query: '');
    expect(shown(tester), ['Beta', 'Gamma', 'Alpha']);
  });

  testWidgets('delete asks first, then removes only that manga', (
    tester,
  ) async {
    await open(tester);
    await tester.longPress(find.text('Beta'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(deleted, isEmpty);

    await tester.longPress(find.text('Beta'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(deleted, [
      // Its cover too, or that would be listed as a manga.
      [
        'content://x/document/Beta/Ch 1.cbz',
        'content://x/document/Beta/cover.jpg',
      ],
    ]);
    expect(shown(tester), ['Alpha', 'Gamma']);
  });

  testWidgets('shows chapters, and one can be deleted', (tester) async {
    await open(tester);
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    expect(find.text('Ch 2'), findsOneWidget);
    expect(find.text('Read'), findsOneWidget);

    await tester.longPress(find.text('Ch 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark as read'));
    await tester.pumpAndSettle();
    expect(find.text('Continue'), findsOneWidget);

    await tester.longPress(find.text('Ch 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(deleted.single, ['content://x/document/Alpha/Ch 1.cbz']);
    expect(find.text('Ch 1'), findsNothing);
    expect(find.text('Ch 2'), findsOneWidget);
  });

  test('own books stay out of Stats and backups', () async {
    var finished = 0;
    final store = ReadStore(onChapterFinished: () => finished++);
    await store.save('local:manga', 'a', 'b', pos: 9, total: 10);
    await store.save('src', 'a', 'b', pos: 9, total: 10);
    expect(finished, 1);
    expect(store.finishedSummary().count, 1);
    final saved = LibraryBackup().build()['readPositions'] as Map;
    expect(saved.keys, ['src::a::b']);
  });
}
