import 'settings_scaffold.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';
import '../../core/tracker/tracker.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/settings_widgets.dart';

/// Connect / disconnect any [Tracker] (AniList, MyAnimeList, Simkl) and toggle
/// its auto-sync. Connecting opens the provider's OAuth consent in the browser;
/// the token returns via the `zangetsu://…` deep link captured by the service.
class TrackerSettingsScreen extends StatefulWidget {
  const TrackerSettingsScreen({super.key, required this.tracker});

  final Tracker tracker;

  @override
  State<TrackerSettingsScreen> createState() => _TrackerSettingsScreenState();
}

class _TrackerSettingsScreenState extends State<TrackerSettingsScreen> {
  Tracker get _t => widget.tracker;
  bool _busy = false;

  Future<void> _connect() async {
    setState(() => _busy = true);
    final ok = await _t.connect();
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? context.l10n.connectedAs(_t.viewerName ?? '')
              : context.l10n.trackerConnectionCanceled(_t.displayName),
        ),
      ),
    );
  }

  Future<void> _disconnect() async {
    final ok = await AppDialog.confirm(
      context,
      title: context.l10n.disconnectTrackerQuestion(_t.displayName),
      message: context.l10n.trackerDisconnectBody(_t.displayName),
      confirmLabel: context.l10n.disconnect,
      destructive: true,
    );
    if (ok == true) await _t.disconnect();
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: _t.displayName,
      body: AnimatedBuilder(
        animation: _t,
        builder: (context, _) {
          final connected = _t.isConnected;
          return ListView(
            padding: const EdgeInsets.only(top: 8, bottom: 24),
            children: [
              _header(connected),
              if (!connected)
                SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.link_rounded,
                      title: _busy
                          ? context.l10n.connectingEllipsis
                          : context.l10n.connectTracker(_t.displayName),
                      subtitle: _busy
                          ? null
                          : context.l10n.signInToLinkYourAccount,
                      onTap: _busy ? null : _connect,
                      trailing: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : null,
                    ),
                  ],
                )
              else ...[
                SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.sync_rounded,
                      title: context.l10n.autoSync,
                      subtitle: context.l10n.updateTrackerAsYouWatch(
                        _t.displayName,
                      ),
                      trailing: Switch.adaptive(
                        value: _t.autoSync,
                        activeThumbColor: useMobileSettings
                            ? null
                            : AppColors.accent,
                        onChanged: (v) => setState(() => _t.autoSync = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.logout_rounded,
                      title: context.l10n.disconnect,
                      destructive: true,
                      onTap: _disconnect,
                    ),
                  ],
                ),
              ],
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                child: Text(
                  'When you start an anime it’s marked Watching, each '
                  'episode you finish updates the count, and a status you set on '
                  'a title is pushed to ${_t.displayName}. Anime only.',
                  style: AppText.caption.copyWith(
                    color: useMobileSettings
                        ? SettingsPresentation.subtitleColor(context)
                        : AppColors.textTertiary,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _header(bool connected) {
    final mobile = useMobileSettings;
    return Builder(
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        final cardBg = mobile
            ? SettingsPresentation.cardColor(context)
            : AppColors.surface;
        final accent = mobile
            ? SettingsPresentation.accent(context, cardBg)
            : AppColors.accent;
        final secondary = mobile
            ? SettingsPresentation.subtitleColor(context)
            : AppColors.textTertiary;

        return Container(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(mobile ? 22 : 14),
            border: mobile
                ? Border.all(color: SettingsPresentation.borderColor(context))
                : null,
          ),
          child: Row(
            children: [
              if (connected && (_t.viewerAvatar?.isNotEmpty ?? false))
                ClipOval(
                  child: CachedNetworkImage(
                    imageUrl: _t.viewerAvatar!,
                    width: 52,
                    height: 52,
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => _fallbackAvatar(context),
                  ),
                )
              else
                _fallbackAvatar(context),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      connected
                          ? (_t.viewerName ?? _t.displayName)
                          : _t.displayName,
                      style: AppText.headline.copyWith(
                        fontWeight: FontWeight.w600,
                        color: mobile
                            ? scheme.onSurface
                            : AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      connected ? 'Connected' : 'Not connected',
                      style: AppText.caption.copyWith(
                        color: connected ? accent : secondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _fallbackAvatar(BuildContext context) {
    final mobile = useMobileSettings;
    return Container(
      width: 52,
      height: 52,
      decoration: BoxDecoration(
        color: mobile
            ? SettingsPresentation.iconBadgeFill(context)
            : AppColors.surface2,
        shape: BoxShape.circle,
      ),
      child: Icon(
        Icons.person_rounded,
        color: mobile
            ? SettingsPresentation.iconBadgeForeground(context)
            : AppColors.textTertiary,
      ),
    );
  }
}
