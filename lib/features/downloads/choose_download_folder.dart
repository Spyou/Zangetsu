import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/download/download_folder_importer.dart';
import '../../core/download/download_prefs.dart';
import '../../core/download/local_files_ios.dart';
import '../../core/logging/app_logger.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/states.dart';
import '../../l10n/l10n.dart';
import '../settings/download_location_screen.dart' show folderLabelFromUri;
import 'local_list_ui.dart' show localFolderName;

/// The system folder picker. Swapped out in tests.
@visibleForTesting
Future<Uri?> Function() pickDownloadFolder = () =>
    defaultTargetPlatform == TargetPlatform.iOS
    ? pickFolderIos()
    : FileDownloader().uri.pickDirectory(
        // Android opens at the top of storage otherwise, where no folder can
        // be used and Zangetsu is hard to find.
        startLocationUri: defaultTargetPlatform == TargetPlatform.android
            ? _zangetsuFolder
            : null,
        persistedUriPermission: true,
      );

/// Downloads/Zangetsu, where downloads go unless another folder was chosen.
final Uri _zangetsuFolder = Uri.parse(
  'content://com.android.externalstorage.documents/document/'
  'primary%3ADownload%2FZangetsu',
);

/// True while a chosen folder is being read.
final ValueNotifier<bool> readingDownloadFolder = ValueNotifier(false);

/// Lets the user choose where downloads are saved, and brings back any
/// downloads already in that folder.
///
/// [searching] is for people who came to find old downloads: they are told
/// when there were none. Someone only picking an empty folder isn't.
Future<void> chooseDownloadFolder(
  BuildContext context, {
  bool searching = false,
}) async {
  if (readingDownloadFolder.value) return;
  // The button goes away as soon as a download is restored, so the message is
  // shown from the screen instead.
  final screen = Scaffold.maybeOf(context)?.context ?? context;
  final uri = await pickDownloadFolder();
  if (uri == null) return;
  // An iPhone folder is a plain path.
  final folder = uri.isScheme('file')
      ? uri.toFilePath().replaceFirst(RegExp(r'/$'), '')
      : uri.toString();
  await sl<DownloadPrefs>().setLocation(
    folder,
    uri.isScheme('file')
        ? localFolderName(uri.toString())
        : folderLabelFromUri(uri),
  );
  if (!sl.isRegistered<DownloadFolderImporter>()) return;

  readingDownloadFolder.value = true;
  try {
    final found = await sl<DownloadFolderImporter>().importFrom(folder);
    if (!screen.mounted) return;
    if (found.episodes + found.chapters > 0) {
      showAppToast(
        screen,
        screen.l10n.downloadsFound(found.episodes, found.chapters),
      );
    } else if (searching) {
      showAppToast(screen, screen.l10n.noDownloadsInFolder);
    }
  } catch (e) {
    AppLogger.instance.log('[download.import] $e', level: 'E');
    if (screen.mounted) {
      showAppToast(screen, screen.l10n.couldNotReadFolder);
    }
  } finally {
    readingDownloadFolder.value = false;
  }
}

/// An empty downloads tab. Where old downloads can be brought back, it offers
/// to choose their folder.
class EmptyDownloads extends StatelessWidget {
  const EmptyDownloads({super.key, required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    if (!sl.isRegistered<DownloadFolderImporter>()) {
      return EmptyState(icon: icon, message: message);
    }
    final l10n = context.l10n;
    return ValueListenableBuilder<bool>(
      valueListenable: readingDownloadFolder,
      builder: (context, reading, _) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: EmptyState(
          icon: icon,
          message: reading
              ? l10n.readingFolder
              : '$message\n\n${l10n.haveDownloadsOnPhone}',
          actionLabel: reading ? null : l10n.chooseFolder,
          onAction: () => chooseDownloadFolder(context, searching: true),
        ),
      ),
    );
  }
}
