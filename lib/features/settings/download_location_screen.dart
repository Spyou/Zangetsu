import 'settings_scaffold.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/download/download_manager.dart';
import '../../core/download/download_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/settings_search_target.dart';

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

/// Lets the user pick a custom SAF directory for MP4 downloads, or reset
/// back to the default Downloads › Zangetsu location.
class DownloadLocationScreen extends StatefulWidget {
  const DownloadLocationScreen({super.key});

  @override
  State<DownloadLocationScreen> createState() => _DownloadLocationScreenState();
}

class _DownloadLocationScreenState extends State<DownloadLocationScreen> {
  // Detected drives (internal + any SD/USB/SSD) — the CloudStream-style list
  // that works without the SAF picker. Loaded from the native side.
  List<({String path, String label, bool removable})> _volumes = const [];

  @override
  void initState() {
    super.initState();
    _loadVolumes();
  }

  Future<void> _loadVolumes() async {
    final v = await sl<DownloadManager>().listDownloadVolumes();
    if (mounted) setState(() => _volumes = v);
  }

  @override
  Widget build(BuildContext context) {
    final prefs = sl<DownloadPrefs>();
    final current = prefs.locationUri;
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: context.l10n.downloadLocation,
      body: SettingsSearchList(
        padding: const EdgeInsets.only(top: 4, bottom: 28),
        children: [
          SettingsSectionLabel(
            context.l10n.currentLocation,
            first: true,
            searchId: 'currentLocation',
          ),
          SettingsCard(
            children: [
              SettingsTile(
                icon: Icons.folder_rounded,
                title: downloadDestinationLabel(
                  keepPrivate: prefs.keepPrivate,
                  locationLabel: prefs.locationLabel,
                  publicFallback: context.l10n.downloadsZangetsu,
                ),
              ),
            ],
          ),
          // While the private toggle is on, a picked folder is OVERRIDDEN — the
          // file never leaves app storage. Offering the drive list and the
          // folder picker then is a lie: they look actionable but change
          // nothing. Hide them instead, so the screen states one truth.
          if (!prefs.keepPrivate && _volumes.isNotEmpty) ...[
            SettingsSectionLabel(context.l10n.availableDrives),
            SettingsCard(
              children: [
                for (final v in _volumes)
                  SettingsTile(
                    icon: v.removable
                        ? Icons.sd_storage_rounded
                        : Icons.smartphone_rounded,
                    title: v.label,
                    subtitle: v.removable
                        ? context.l10n.removableDrive
                        : context.l10n.onThisDevice,
                    iconAccent: current == v.path,
                    trailing: current == v.path
                        ? Icon(
                            Icons.check_rounded,
                            color: AppColors.accent,
                            size: 20,
                          )
                        : null,
                    onTap: () async {
                      await sl<DownloadPrefs>().setLocation(v.path, v.label);
                      if (mounted) setState(() {});
                    },
                  ),
              ],
            ),
          ],
          if (!prefs.keepPrivate)
            SettingsCard(
              children: [
                SettingsTile(
                  icon: Icons.folder_open_outlined,
                  searchId: 'chooseFolder',
                  title: context.l10n.chooseFolder,
                  onTap: () async {
                    final uri = await FileDownloader().uri.pickDirectory(
                      persistedUriPermission: true,
                    );
                    if (uri == null) return; // canceled
                    await sl<DownloadPrefs>().setLocation(
                      uri.toString(),
                      folderLabelFromUri(uri),
                    );
                    if (mounted) setState(() {});
                  },
                ),
                if (prefs.locationUri != null)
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
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
            child: Text(
              context.l10n.newDownloadsSaveHere,
              style: AppText.caption.copyWith(
                color: useMobileSettings
                    ? SettingsPresentation.subtitleColor(context)
                    : AppColors.textTertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
