import 'settings_scaffold.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/download/download_folder_importer.dart';
import '../../core/download/download_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/settings_search_target.dart';
import '../downloads/choose_download_folder.dart';

/// A clear, human folder name derived from a SAF directory tree URI — the
/// SAME uri downloads are written into — so the label can never misname the
/// real target. E.g.
///   …/tree/primary%3AMovies          → "Internal storage › Movies"
///   …/tree/primary%3AMovies%2FAnime  → "Internal storage › Movies › Anime"
///   …/tree/1A2B-3C4D%3ADownloads     → "SD card › Downloads"
String folderLabelFromUri(Uri treeUri) {
  final segs = treeUri.pathSegments;
  final docId = segs.isEmpty ? '' : Uri.decodeComponent(segs.last);
  final colon = docId.indexOf(':');
  final volume = colon < 0 ? '' : docId.substring(0, colon);
  final path = colon < 0 ? docId : docId.substring(colon + 1);
  final root = volume.isEmpty
      ? null
      : (volume == 'primary' ? 'Internal storage' : 'SD card');
  final parts = path.split('/').where((p) => p.isNotEmpty).toList();
  if (root == null && parts.isEmpty) return 'Folder';
  return [?root, ...parts].join(' › ');
}

bool get _isIPhone => defaultTargetPlatform == TargetPlatform.iOS;

/// Where downloads go when no folder was chosen.
String defaultDownloadFolder(AppLocalizations l10n) =>
    _isIPhone ? l10n.insideTheApp : l10n.downloadsZangetsu;

/// Lets the user choose the one folder downloads go to, or go back to the
/// default Downloads › Zangetsu.
class DownloadLocationScreen extends StatefulWidget {
  const DownloadLocationScreen({super.key});

  @override
  State<DownloadLocationScreen> createState() => _DownloadLocationScreenState();
}

class _DownloadLocationScreenState extends State<DownloadLocationScreen> {
  @override
  Widget build(BuildContext context) {
    final prefs = sl<DownloadPrefs>();
    final current = prefs.locationUri;
    // Only where a reinstalled app can find its old downloads again.
    final canRestore = sl.isRegistered<DownloadFolderImporter>();
    final survives = _isIPhone
        ? current != null
        : current == null || isUriPath(current);
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: context.l10n.downloadLocation,
      body: SettingsSearchList(
        padding: const EdgeInsets.only(top: 4, bottom: 28),
        children: [
          SettingsSectionLabel(
            context.l10n.saveDownloadsTo,
            first: true,
            searchId: 'currentLocation',
          ),
          SettingsCard(
            children: [
              SettingsTile(
                icon: Icons.folder_rounded,
                searchId: 'chooseFolder',
                title:
                    prefs.locationLabel ?? defaultDownloadFolder(context.l10n),
                // The private switch only moves videos, so chapters still
                // land here with it on.
                subtitle: [
                  prefs.keepPrivate
                      ? context.l10n.mangaAndNovels
                      : context.l10n.videosMangaAndNovels,
                  if (canRestore)
                    survives
                        ? context.l10n.filesStayAfterUninstall
                        : context.l10n.uninstallDeletesDownloads,
                ].join('\n'),
                subtitleMaxLines: null,
                trailing: ValueListenableBuilder<bool>(
                  valueListenable: readingDownloadFolder,
                  builder: (context, reading, _) => reading
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(
                          context.l10n.change,
                          style: AppText.body.copyWith(
                            color: AppColors.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
                onTap: () async {
                  await chooseDownloadFolder(context);
                  if (mounted) setState(() {});
                },
              ),
              if (current != null)
                SettingsTile(
                  icon: Icons.restore_rounded,
                  searchId: 'resetToDefault',
                  title: context.l10n.resetToDefault,
                  onTap: () async {
                    await sl<DownloadPrefs>().setLocation(null, null);
                    if (mounted) setState(() {});
                  },
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
            child: Text(
              [
                context.l10n.newDownloadsSaveHere,
                if (canRestore) context.l10n.oldDownloadsComeBack,
              ].join('\n'),
              style: AppText.caption.copyWith(
                color: SettingsPresentation.subtitleColor(context),
              ),
            ),
          ),
          // Its own section label, like every other group on this screen: without
          // one the toggle card butts straight against the folder card above and
          // reads as part of it. This is the gap that separates them.
          SettingsSectionLabel(context.l10n.privacy),
          SettingsCard(
            children: [
              SettingsTile(
                icon: Icons.lock_outline_rounded,
                searchId: 'keepDownloadsPrivate',
                title: context.l10n.keepDownloadsPrivate,
                subtitle: context.l10n.keepDownloadsPrivateSubtitle,
                subtitleMaxLines: null,
                onTap: () async {
                  await prefs.setKeepPrivate(!prefs.keepPrivate);
                  if (mounted) setState(() {});
                },
                trailing: Switch.adaptive(
                  value: prefs.keepPrivate,
                  activeThumbColor: useMobileSettings ? null : AppColors.accent,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: (v) async {
                    await prefs.setKeepPrivate(v);
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
