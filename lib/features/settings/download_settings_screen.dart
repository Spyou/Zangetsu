import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/download/download_manager.dart';
import '../../core/download/download_prefs.dart';
import '../../core/download/download_service.dart';
import '../../core/ui/settings_search_target.dart';
import '../../core/ui/settings_widgets.dart';
import '../../l10n/l10n.dart';
import 'settings_controls.dart';
import 'settings_page_sections.dart';
import 'settings_scaffold.dart';

class DownloadSettingsScreen extends StatefulWidget {
  const DownloadSettingsScreen({super.key, this.asSheet = false});
  final bool asSheet;

  @override
  State<DownloadSettingsScreen> createState() => _DownloadSettingsScreenState();
}

class _DownloadSettingsScreenState extends State<DownloadSettingsScreen> {
  final _prefs = sl<DownloadPrefs>();
  late int _parallel = _prefs.parallelDownloads;
  late int _connections = _prefs.connectionsPerDownload;
  bool _liveSupported = false;
  bool _liveEnabled = false;

  @override
  void initState() {
    super.initState();
    _loadLiveUpdates();
  }

  Future<void> _loadLiveUpdates() async {
    final state = await DownloadService.liveUpdates();
    if (!mounted) return;
    setState(() {
      _liveSupported = state.supported;
      _liveEnabled = state.enabled;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final controls = [
      SettingsSectionLabel(l.downloadSettings, first: true),
      SettingsCard(
        children: [
          SettingsAnchoredRow(
            id: 'parallelDownloads',
            child: SettingsSlider(
              title: l.parallelDownloads,
              description: l.parallelDownloadsSubtitle,
              value: _parallel.toDouble(),
              min: DownloadPrefs.parallelMin.toDouble(),
              max: DownloadPrefs.parallelMax.toDouble(),
              divisions: DownloadPrefs.parallelMax - DownloadPrefs.parallelMin,
              format: (value) => value.round().toString(),
              onChanged: (value) => setState(() => _parallel = value.round()),
              onChangeEnd: (value) {
                final count = value.round();
                _prefs.setParallelDownloads(count);
                sl<DownloadManager>().setParallel(count);
              },
            ),
          ),
          SettingsAnchoredRow(
            id: 'connectionsPerDownload',
            child: SettingsSlider(
              title: l.connectionsPerDownload,
              description: l.connectionsPerDownloadSubtitle,
              value: _connections.toDouble(),
              min: DownloadPrefs.connectionsMin.toDouble(),
              max: DownloadPrefs.connectionsMax.toDouble(),
              divisions:
                  DownloadPrefs.connectionsMax - DownloadPrefs.connectionsMin,
              format: (value) => value.round().toString(),
              onChanged: (value) =>
                  setState(() => _connections = value.round()),
              onChangeEnd: (value) =>
                  _prefs.setConnectionsPerDownload(value.round()),
            ),
          ),
          if (_liveSupported) ...[
            SwitchListTile(
              title: const Text('Live download updates'),
              subtitle: const Text(
                'Show active download progress on supported Android system surfaces.',
              ),
              value: _liveEnabled,
              onChanged: (value) async {
                await DownloadService.setLiveUpdates(value);
                if (mounted) setState(() => _liveEnabled = value);
              },
            ),
            ListTile(
              title: const Text('System Live Update settings'),
              trailing: const Icon(Icons.open_in_new),
              onTap: DownloadService.openPromotionSettings,
            ),
          ],
        ],
      ),
    ];
    if (widget.asSheet) {
      return SettingsPresentation(
        child: SettingsControls(
          child: Builder(
            builder: (sheetContext) => Material(
              color: SettingsPresentation.sheetColor(sheetContext),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(24),
              ),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(top: 12, bottom: 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            sheetContext,
                          ).colorScheme.onSurface.withValues(alpha: 0.24),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      ...controls,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return SettingsScaffold(
      title: l.downloadSettings,
      body: SettingsSearchList(
        padding: const EdgeInsets.only(top: 4, bottom: 28),
        children: controls,
      ),
    );
  }
}
