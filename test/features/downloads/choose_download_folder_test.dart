import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/download/chapter_download.dart';
import 'package:watch_app/core/download/chapter_download_store.dart';
import 'package:watch_app/core/download/chapter_downloader.dart';
import 'package:watch_app/core/download/download_folder_importer.dart';
import 'package:watch_app/core/download/download_manager.dart';
import 'package:watch_app/core/download/download_prefs.dart';
import 'package:watch_app/core/download/download_record.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/reading/read_store.dart';
import 'package:watch_app/core/repository/catalogue_repository.dart';
import 'package:watch_app/features/downloads/choose_download_folder.dart';
import 'package:watch_app/features/downloads/downloads_screen.dart';
import 'package:watch_app/features/settings/download_location_screen.dart';
import 'package:watch_app/l10n/l10n.dart';

class _Repo extends Fake implements CatalogueRepository {}

/// The real manager's records, without the parts that need a device.
class _Manager extends DownloadManager {
  _Manager() : super(_Repo());

  @override
  Future<void> pruneMissing() async {}
}

class _Downloader extends ChangeNotifier implements ChapterDownloader {
  @override
  Map<String, ChapterDownload> get inFlight => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Importer extends Fake implements DownloadFolderImporter {
  _Importer(this.manager);
  final DownloadManager manager;
  final folders = <String>[];
  ImportResult result = (episodes: 1, chapters: 0, other: 0);
  bool fails = false;

  @override
  Future<ImportResult> importFrom(String treeUri) async {
    folders.add(treeUri);
    if (fails) throw Exception('no access');
    if (result.episodes > 0) manager.addRestored([_record('e1')]);
    return result;
  }
}

DownloadRecord _record(
  String id, {
  DownloadStatus status = DownloadStatus.done,
  String? path,
}) => DownloadRecord(
  id: id,
  sourceId: 's',
  showId: 'show',
  showTitle: 'Silver Harbor',
  showUrl: '/show',
  episodeId: id,
  episodeUrl: '/$id',
  episodeTitle: id,
  category: 'sub',
  quality: 'best',
  status: status,
  filePath: path,
  createdAt: 1,
);

const _folder =
    'content://com.android.externalstorage.documents/tree/'
    'primary%3ADownload%2FZangetsu';

void main() {
  late Directory directory;
  late _Manager manager;
  late _Importer importer;
  late DownloadPrefs prefs;
  final realPicker = pickDownloadFolder;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('choose_folder_');
    Hive.init(directory.path);
    await Hive.openBox(DownloadPrefs.boxName);
    await Hive.openBox<Map>(DownloadManager.boxName);
    await Hive.openBox<Map>(ChapterDownloadStore.boxName);
    await Hive.openBox<Map>(ResumeStore.boxName);
    await Hive.openBox<Map>(ReadStore.boxName);
    manager = _Manager();
    importer = _Importer(manager);
    prefs = DownloadPrefs();
    final sl = GetIt.instance;
    sl.registerSingleton<AppMode>(const AppMode(isTv: false));
    sl.registerSingleton<DownloadManager>(manager);
    sl.registerSingleton<DownloadPrefs>(prefs);
    sl.registerSingleton<ChapterDownloadStore>(ChapterDownloadStore());
    sl.registerSingleton<ChapterDownloader>(_Downloader());
    sl.registerSingleton<ResumeStore>(ResumeStore());
    sl.registerSingleton<ReadStore>(ReadStore());
    sl.registerSingleton<DownloadFolderImporter>(importer);
    pickDownloadFolder = () async => Uri.parse(_folder);
  });

  tearDown(() async {
    pickDownloadFolder = realPicker;
    await GetIt.instance.reset();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> open(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(390, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: screen,
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Hive writes to disk, which needs real time to pass.
  Future<void> choose(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.text('Choose folder…'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> settleToast(WidgetTester tester) async {
    // One toast queue is shared by every test in the process.
    FToast().removeQueuedCustomToasts();
    await tester.pumpAndSettle();
  }

  testWidgets('a restored show appears after choosing a folder', (
    tester,
  ) async {
    await open(tester, const DownloadsScreen(showBack: false));
    await choose(tester);
    expect(importer.folders, [_folder]);
    expect(prefs.locationUri, _folder);
    expect(find.text('Silver Harbor'), findsOneWidget);
    expect(find.textContaining('Episodes: 1'), findsOneWidget);
    await settleToast(tester);
  });

  testWidgets('cancelling the picker changes nothing', (tester) async {
    pickDownloadFolder = () async => null;
    await open(tester, const DownloadsScreen(showBack: false));
    await choose(tester);
    expect(importer.folders, isEmpty);
    expect(prefs.locationUri, isNull);
    expect(find.text('Choose folder…'), findsOneWidget);
  });

  testWidgets('says so when the folder has no downloads', (tester) async {
    importer.result = (episodes: 0, chapters: 0, other: 3);
    await open(tester, const DownloadsScreen(showBack: false));
    await choose(tester);
    expect(
      find.text('No Zangetsu downloads found in this folder'),
      findsOneWidget,
    );
    await settleToast(tester);
  });

  testWidgets('an unreadable folder leaves the button usable', (tester) async {
    importer.fails = true;
    await open(tester, const DownloadsScreen(showBack: false));
    await choose(tester);
    expect(find.textContaining("Couldn't read this folder"), findsOneWidget);
    expect(readingDownloadFolder.value, isFalse);
    await settleToast(tester);
  });

  testWidgets('no button where downloads cannot be restored', (tester) async {
    GetIt.instance.unregister<DownloadFolderImporter>();
    await open(tester, const DownloadsScreen(showBack: false));
    expect(find.text('Episodes you download appear here'), findsOneWidget);
    expect(find.text('Choose folder…'), findsNothing);
  });

  testWidgets('says whether downloads survive an uninstall', (tester) async {
    await open(tester, const DownloadLocationScreen());
    expect(find.textContaining('Files stay if you uninstall'), findsOneWidget);

    // A drive picked in an older version.
    await tester.runAsync(
      () => prefs.setLocation('/storage/1A2B/Android/data/app', 'USB'),
    );
    await tester.pumpWidget(const SizedBox());
    await open(tester, const DownloadLocationScreen());
    expect(
      find.textContaining('Uninstalling Zangetsu deletes downloads'),
      findsOneWidget,
    );
  });

  testWidgets('an iPhone folder is saved as a plain path', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      pickDownloadFolder = () async =>
          Uri.parse('file:///private/var/My%20Shows%20100%25/');
      await open(tester, const DownloadLocationScreen());
      expect(find.text('Inside the app'), findsOneWidget);
      expect(
        find.textContaining('Uninstalling Zangetsu deletes downloads'),
        findsOneWidget,
      );

      await tester.runAsync(() async {
        await tester.tap(find.text('Inside the app'));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(prefs.locationUri, '/private/var/My Shows 100%');
      expect(importer.folders, ['/private/var/My Shows 100%']);
      expect(find.text('My Shows 100%'), findsOneWidget);
      expect(
        find.textContaining('Files stay if you uninstall'),
        findsOneWidget,
      );
      await settleToast(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('only missing downloads are wanted back', () async {
    final file = await File('${directory.path}/e.mp4').writeAsString('v');
    manager.addRestored([
      _record('here', path: file.path),
      _record('gone', path: '${directory.path}/nope.mp4'),
      _record('active', status: DownloadStatus.downloading),
      _record('failed', status: DownloadStatus.failed),
    ]);
    expect(await manager.wantsRestored('new'), isTrue);
    expect(await manager.wantsRestored('here'), isFalse);
    expect(await manager.wantsRestored('gone'), isTrue);
    expect(await manager.wantsRestored('active'), isFalse);
    expect(await manager.wantsRestored('failed'), isTrue);
  });
}
