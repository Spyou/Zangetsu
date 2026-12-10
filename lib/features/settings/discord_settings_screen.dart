import '../../core/ui/settings_search_target.dart';
import 'settings_scaffold.dart';
import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/discord/discord_config.dart';
import '../../core/discord/discord_presence.dart';
import '../../core/discord/discord_rpc.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/settings_widgets.dart';

/// Connect Discord (OAuth in the external browser — no token scraping) and
/// toggle Rich Presence. Presence shows what you're watching/browsing on your
/// profile while the app is open. Tokens live only on this device.
class DiscordSettingsScreen extends StatefulWidget {
  const DiscordSettingsScreen({super.key});

  @override
  State<DiscordSettingsScreen> createState() => _DiscordSettingsScreenState();
}

class _DiscordSettingsScreenState extends State<DiscordSettingsScreen> {
  DiscordRpc get _rpc => sl<DiscordRpc>();
  bool _busy = false;

  Future<void> _connect() async {
    if (_busy) return;
    setState(() => _busy = true);
    var ok = false;
    try {
      ok = await _rpc.connect();
    } catch (_) {
      _rpc.lastAuthError =
          'Could not complete Discord login. Please try again.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_rpc.lastAuthError ?? 'Discord login failed')),
      );
      return;
    }
    await _rpc.setEnabled(true);
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.l10n.discordConnected)));
  }

  Future<void> _disconnect() async {
    final ok = await AppDialog.confirm(
      context,
      title: context.l10n.disconnectDiscord,
      message: context.l10n.disconnectDiscordBody,
      confirmLabel: context.l10n.disconnect,
      destructive: true,
    );
    if (ok != true) return;
    await _rpc.logout();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final connected = _rpc.loggedIn;
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: context.l10n.discord,
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: SettingsSearchList(
            padding: const EdgeInsets.symmetric(vertical: 16),
            children: [
              if (!DiscordConfig.configured)
                SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.warning_amber_rounded,
                      title: context.l10n.notConfigured,
                      subtitle: context
                          .l10n
                          .aDiscordApplicationIDMustBeSetInTheBuildFirst,
                      subtitleMaxLines: null,
                    ),
                  ],
                ),
              SettingsCard(
                children: [
                  if (connected)
                    SettingsTile(
                      icon: Icons.person_rounded,
                      title: _rpc.displayName.isNotEmpty
                          ? _rpc.displayName
                          : _rpc.username.isNotEmpty
                          ? _rpc.username
                          : context.l10n.discord,
                      subtitle: _rpc.username.isNotEmpty
                          ? '@${_rpc.username}'
                          : null,
                      leading: _rpc.avatarUrl.isNotEmpty
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(
                                useMobileSettings ? 12 : 21,
                              ),
                              child: Image.network(
                                _rpc.avatarUrl,
                                width: useMobileSettings ? 40 : 42,
                                height: useMobileSettings ? 40 : 42,
                                fit: BoxFit.cover,
                                errorBuilder: (_, error, stackTrace) =>
                                    SizedBox(
                                      width: useMobileSettings ? 40 : 42,
                                      height: useMobileSettings ? 40 : 42,
                                      child: const Icon(Icons.person_rounded),
                                    ),
                              ),
                            )
                          : null,
                    )
                  else
                    SettingsTile(
                      autofocus: true,
                      icon: Icons.link_rounded,
                      iconAccent: true,
                      searchId: 'connectDiscord',
                      title: _busy
                          ? context.l10n.connectingEllipsis
                          : context.l10n.connectDiscord,
                      subtitle: _busy
                          ? null
                          : context.l10n.signInSoYourStatusCanShow,
                      subtitleMaxLines: null,
                      onTap: _busy ? null : _connect,
                      trailing: _busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.arrow_forward_rounded),
                    ),
                  if (connected)
                    SettingsTile(
                      autofocus: true,
                      icon: Icons.gamepad_outlined,
                      iconAccent: true,
                      searchId: 'richPresence',
                      title: context.l10n.richPresence,
                      subtitle: context.l10n.showWhatYouReWatchingOnYourProfile,
                      subtitleMaxLines: null,
                      onTap: () => _setEnabled(!_rpc.enabled),
                      trailing: Switch.adaptive(
                        value: _rpc.enabled,
                        activeThumbColor: useMobileSettings
                            ? null
                            : AppColors.accent,
                        onChanged: _setEnabled,
                      ),
                    ),
                ],
              ),
              if (connected) ...[
                const SizedBox(height: 12),
                SettingsCard(
                  children: [
                    _statusRow(),
                    _switchRow(
                      icon: Icons.pause_circle_outline_rounded,
                      searchId: 'presenceShowWhenPaused',
                      title: context.l10n.presenceShowWhenPaused,
                      value: _rpc.showWhenPaused,
                      preference: 'showPaused',
                    ),
                    _switchRow(
                      icon: Icons.explore_outlined,
                      searchId: 'presenceBrowsingTitle',
                      title: context.l10n.presenceBrowsingTitle,
                      value: _rpc.browsingShowsTitle,
                      preference: 'browsingTitle',
                    ),
                  ],
                ),
              ],
              SettingsSectionLabel(context.l10n.presencePreview, muted: true),
              _preview(),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                child: Text(
                  context.l10n.discordPresenceBlurb,
                  style: AppText.caption.copyWith(
                    color: useMobileSettings
                        ? SettingsPresentation.subtitleColor(context)
                        : AppColors.textTertiary,
                  ),
                ),
              ),
              if (connected)
                SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.logout_rounded,
                      searchId: 'disconnect',
                      title: context.l10n.disconnect,
                      destructive: true,
                      onTap: _disconnect,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<(String, String, IconData, Color)> get _statusOptions => [
    (
      'online',
      context.l10n.presenceOnline,
      Icons.circle,
      const Color(0xFF23A55A),
    ),
    (
      'idle',
      context.l10n.presenceIdle,
      Icons.dark_mode_rounded,
      const Color(0xFFF0B232),
    ),
    (
      'dnd',
      context.l10n.presenceDnd,
      Icons.do_not_disturb_on_rounded,
      const Color(0xFFF23F43),
    ),
    (
      'invisible',
      context.l10n.presenceInvisible,
      Icons.radio_button_unchecked_rounded,
      AppColors.textSecondary,
    ),
  ];

  SettingsTile _statusRow() {
    final option = _statusOptions.firstWhere(
      (item) => item.$1 == _rpc.presenceStatus,
    );
    return SettingsTile(
      icon: option.$3,
      searchId: 'discordOnlineStatus',
      title: context.l10n.discordOnlineStatus,
      subtitle: option.$2,
      onTap: _pickStatus,
    );
  }

  Future<void> _pickStatus() async {
    final selected = await AppDialog.show<String>(
      context,
      title: context.l10n.discordOnlineStatus,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final option in _statusOptions)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Builder(
                builder: (tileContext) {
                  final mobile = useMobileSettings;
                  final scheme = Theme.of(tileContext).colorScheme;
                  final cardBg = mobile
                      ? SettingsPresentation.cardColor(tileContext)
                      : AppColors.surface2;
                  final accent = mobile
                      ? SettingsPresentation.accent(tileContext, cardBg)
                      : AppColors.accent;
                  final selected = option.$1 == _rpc.presenceStatus;
                  return Material(
                    color: selected
                        ? accent.withValues(alpha: 0.12)
                        : (mobile
                              ? SettingsPresentation.iconBadgeFill(tileContext)
                              : AppColors.surface2),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: selected
                            ? accent.withValues(alpha: 0.35)
                            : Colors.transparent,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      selected: selected,
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      minLeadingWidth: 28,
                      horizontalTitleGap: 12,
                      leading: Container(
                        width: 32,
                        height: 32,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: option.$4.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(option.$3, color: option.$4, size: 17),
                      ),
                      title: Text(
                        option.$2,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.body.copyWith(
                          color: mobile
                              ? scheme.onSurface
                              : AppColors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      trailing: selected
                          ? Icon(Icons.check_rounded, color: accent, size: 20)
                          : const SizedBox(width: 20),
                      onTap: () => Navigator.of(
                        context,
                        rootNavigator: true,
                      ).pop(option.$1),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
      actions: [
        TvAlertAction(
          label: context.l10n.cancel,
          onTap: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
      ],
    );
    if (selected == null || selected == _rpc.presenceStatus) return;
    await _rpc.setPresencePref('presenceStatus', selected);
    if (mounted) setState(() {});
  }

  Future<void> _setEnabled(bool value) async {
    await _rpc.setEnabled(value);
    if (mounted) setState(() {});
  }

  SettingsTile _switchRow({
    required IconData icon,
    required String title,
    required bool value,
    required String preference,
    required String searchId,
  }) {
    Future<void> save(bool next) async {
      await _rpc.setPresencePref(preference, next);
      if (mounted) setState(() {});
    }

    return SettingsTile(
      icon: icon,
      title: title,
      searchId: searchId,
      onTap: () => save(!value),
      trailing: Switch.adaptive(
        value: value,
        activeThumbColor: useMobileSettings ? null : AppColors.accent,
        onChanged: save,
      ),
    );
  }

  Widget _preview() {
    const title = 'BLEACH: Thousand-Year Blood War';
    const episode = 'Episode 1 · The Blood Warfare';
    return Builder(
      builder: (context) {
        final mobile = useMobileSettings;
        final scheme = Theme.of(context).colorScheme;
        final cardBg = mobile
            ? SettingsPresentation.cardColor(context)
            : AppColors.settingsCard;
        final accent = mobile
            ? SettingsPresentation.accent(context, cardBg)
            : AppColors.accent;
        final primary = mobile ? scheme.onSurface : AppColors.textPrimary;
        final secondary = mobile
            ? SettingsPresentation.subtitleColor(context)
            : AppColors.textSecondary;
        final mutedFill = mobile
            ? SettingsPresentation.iconBadgeFill(context)
            : AppColors.surface2;

        return SettingsCard(
          children: [
            Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Watching ${discordSourceLine(_rpc.nameSrc, title: title, episode: episode, appText: DiscordConfig.appName)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.body.copyWith(color: primary),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 88,
                        height: 88,
                        child: Stack(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Image.network(
                                'https://images.metahub.space/poster/small/tt14986406/img',
                                width: 80,
                                height: 80,
                                fit: BoxFit.cover,
                                cacheWidth: 240,
                                excludeFromSemantics: true,
                                errorBuilder: (_, error, stackTrace) =>
                                    Container(
                                      width: 80,
                                      height: 80,
                                      color: mutedFill,
                                      alignment: Alignment.center,
                                      child: Icon(
                                        Icons.movie_outlined,
                                        color: secondary,
                                      ),
                                    ),
                              ),
                            ),
                            Positioned(
                              right: 0,
                              bottom: 0,
                              child: Container(
                                padding: const EdgeInsets.all(2),
                                decoration: BoxDecoration(
                                  color: cardBg,
                                  shape: BoxShape.circle,
                                ),
                                child: ClipOval(
                                  child: Image.asset(
                                    'assets/icon/app_icon.png',
                                    width: 28,
                                    height: 28,
                                    excludeFromSemantics: true,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              discordSourceLine(
                                _rpc.detailsSrc,
                                title: title,
                                episode: episode,
                                appText: DiscordConfig.appName,
                              ),
                              style: AppText.headline.copyWith(
                                height: 1.3,
                                color: primary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              discordSourceLine(
                                _rpc.stateSrc,
                                title: title,
                                episode: episode,
                                appText: 'on ${DiscordConfig.appName}',
                              ),
                              style: AppText.body.copyWith(
                                fontSize: 13,
                                color: secondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  LinearProgressIndicator(
                    value: 0.5,
                    minHeight: 3,
                    borderRadius: BorderRadius.circular(4),
                    color: accent,
                    backgroundColor: mutedFill,
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '12:00',
                        style: AppText.caption.copyWith(color: secondary),
                      ),
                      Text(
                        '24:00',
                        style: AppText.caption.copyWith(color: secondary),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: mutedFill,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      context.l10n.presenceButtonLabelHint,
                      textAlign: TextAlign.center,
                      style: AppText.body.copyWith(
                        color: secondary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
