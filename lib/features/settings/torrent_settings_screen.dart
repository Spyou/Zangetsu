import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/torrent/torrent_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/settings_search_target.dart';
import '../../core/ui/settings_widgets.dart';
import '../../l10n/l10n.dart';
import 'settings_scaffold.dart';

/// Per-torrent behavior settings — currently just the mobile-data gate that
/// defaults off (Wi-Fi only) to protect users from unintended data usage.
class TorrentSettingsScreen extends StatefulWidget {
  const TorrentSettingsScreen({super.key});

  @override
  State<TorrentSettingsScreen> createState() => _TorrentSettingsScreenState();
}

class _TorrentSettingsScreenState extends State<TorrentSettingsScreen> {
  @override
  Widget build(BuildContext context) {
    final allowMobile = sl<TorrentPrefs>().allowMobileData;
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: context.l10n.torrents,
      body: SettingsSearchList(
        padding: const EdgeInsets.only(top: 4, bottom: 28),
        children: [
          SettingsSectionLabel(
            context.l10n.dataSection,
            first: true,
            searchId: 'useMobileDataForTorrents',
          ),
          SettingsCard(
            children: [
              SettingsTile(
                icon: Icons.signal_cellular_alt_rounded,
                title: context.l10n.useMobileDataForTorrents,
                onTap: () async {
                  await sl<TorrentPrefs>().setAllowMobileData(!allowMobile);
                  if (mounted) setState(() {});
                },
                trailing: Switch.adaptive(
                  value: allowMobile,
                  activeThumbColor: useMobileSettings ? null : AppColors.accent,
                  onChanged: (v) async {
                    await sl<TorrentPrefs>().setAllowMobileData(v);
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
            child: Text(
              context.l10n.torrentsOffWifiBlurb,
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
