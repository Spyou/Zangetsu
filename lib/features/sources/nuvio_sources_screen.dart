import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/app_mode.dart';
import '../../core/logging/app_logger.dart';
import '../../core/di/injector.dart';
import '../../core/nuvio/nuvio_manager.dart';
import '../../core/nuvio/nuvio_models.dart';
import '../../core/nuvio/nuvio_provider.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_action_chip.dart';
import '../../core/tv/tv_alert_dialog.dart';
import '../../core/tv/tv_back_button.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/tv/tv_list_focusable.dart';
import '../../core/tv/tv_text_field.dart';
import '../../l10n/l10n.dart';
import 'locked_sources_banner.dart';
import 'nuvio_tester_sheet.dart';

/// Management screen for Nuvio JS plugin repositories, per-scraper toggles,
/// Stremio Mode / grouping toggles, and the In-App Plugin Tester.
class NuvioSourcesScreen extends StatefulWidget {
  const NuvioSourcesScreen({super.key, this.manager, this.provider});

  final NuvioManager? manager;
  final NuvioProvider? provider;

  @override
  State<NuvioSourcesScreen> createState() => _NuvioSourcesScreenState();
}

class _NuvioSourcesScreenState extends State<NuvioSourcesScreen> {
  NuvioManager get _manager => widget.manager ?? sl<NuvioManager>();
  NuvioProvider get _provider => widget.provider ?? sl<NuvioProvider>();
  bool get _isTv => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

  bool _busy = false;
  final Set<String> _refreshingRepoIds = {};
  final Set<String> _expandedRepoIds = {};
  String? _bannerError;

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _promptAddRepo() async {
    final l10n = context.l10n;
    final focus = _isTv ? FocusManager.instance.primaryFocus : null;
    final ctrl = TextEditingController();
    String? url;

    if (_isTv) {
      url = await showTvAlertDialog<String>(
        context,
        title: l10n.addRepository,
        body: TvTextField(
          key: const Key('nuvio_add_repo_input'),
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: l10n.nuvioManifestUrlLabel,
            hintText: l10n.nuvioAddRepoHint,
          ),
          onSubmitted: (v) => Navigator.of(context, rootNavigator: true).pop(v),
        ),
        actions: [
          TvAlertAction(
            label: l10n.cancel,
            onTap: () => Navigator.of(context, rootNavigator: true).pop(null),
          ),
          TvAlertAction(
            label: l10n.addRepo,
            primary: true,
            autofocus: true,
            onTap: () => Navigator.of(
              context,
              rootNavigator: true,
            ).pop(ctrl.text.trim()),
          ),
        ],
      );
    } else {
      url = await showDialog<String>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          backgroundColor: AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: AppColors.hairline),
          ),
          title: Text(
            l10n.addRepository,
            style: AppText.headline.copyWith(color: AppColors.textPrimary),
          ),
          content: TextField(
            key: const Key('nuvio_add_repo_input'),
            controller: ctrl,
            autofocus: true,
            keyboardType: TextInputType.url,
            style: AppText.body.copyWith(color: AppColors.textPrimary),
            decoration: InputDecoration(
              labelText: l10n.nuvioManifestUrlLabel,
              hintText: l10n.nuvioAddRepoHint,
              filled: true,
              fillColor: AppColors.surface2,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AppColors.hairline),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AppColors.hairline),
              ),
            ),
            onSubmitted: (v) => Navigator.of(dialogCtx).pop(v.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(null),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              key: const Key('nuvio_add_repo_submit'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(dialogCtx).pop(ctrl.text.trim()),
              child: Text(l10n.addRepo),
            ),
          ],
        ),
      );
    }

    ctrl.dispose();
    if (_isTv && mounted) focus?.requestFocus();
    if (url == null || url.trim().isEmpty || !mounted) return;

    setState(() {
      _busy = true;
      _bannerError = null;
    });
    try {
      await _manager.addRepo(url.trim());
      if (mounted) _toast(context.l10n.nuvioRepoAdded);
    } catch (e) {
      AppLogger.instance.log('[nuvio] UI addRepo failed: $e', level: 'E');
      if (mounted) {
        setState(() => _bannerError = context.l10n.failedToAddRepository('$e'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshRepo(NuvioRepo repo) async {
    if (_refreshingRepoIds.contains(repo.id)) return;
    setState(() {
      _refreshingRepoIds.add(repo.id);
      _bannerError = null;
    });
    try {
      await _manager.refreshRepo(repo.id);
      if (mounted) _toast(context.l10n.nuvioRepoRefreshed);
    } catch (e) {
      if (mounted) {
        setState(
          () => _bannerError = context.l10n.nuvioRepoRefreshFailed('$e'),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _refreshingRepoIds.remove(repo.id));
      }
    }
  }

  Future<void> _confirmRemoveRepo(NuvioRepo repo) async {
    final l10n = context.l10n;
    final focus = _isTv ? FocusManager.instance.primaryFocus : null;
    final bool? confirmed;
    if (_isTv) {
      confirmed = await showTvAlertDialog<bool>(
        context,
        title: l10n.removeRepo,
        body: Text(
          l10n.nuvioConfirmRemoveRepo(repo.name),
          style: AppText.body.copyWith(color: AppColors.textSecondary),
        ),
        actions: [
          TvAlertAction(
            label: l10n.cancel,
            autofocus: true,
            onTap: () => Navigator.of(context, rootNavigator: true).pop(false),
          ),
          TvAlertAction(
            label: l10n.remove,
            primary: true,
            onTap: () => Navigator.of(context, rootNavigator: true).pop(true),
          ),
        ],
      );
    } else {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          backgroundColor: AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: AppColors.hairline),
          ),
          title: Text(
            l10n.removeRepo,
            style: AppText.headline.copyWith(color: AppColors.textPrimary),
          ),
          content: Text(
            l10n.nuvioConfirmRemoveRepo(repo.name),
            style: AppText.body.copyWith(color: AppColors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              key: const Key('nuvio_confirm_remove_btn'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              child: Text(l10n.remove),
            ),
          ],
        ),
      );
    }
    if (_isTv && mounted) focus?.requestFocus();
    if (confirmed == true) {
      try {
        await _manager.removeRepo(repo.id);
        _expandedRepoIds.remove(repo.id);
      } catch (e) {
        AppLogger.instance.log('[nuvio] UI removeRepo failed: $e', level: 'E');
      }
    }
  }

  Future<void> _openSettings(NuvioScraper scraper) async {
    final manager = _manager;
    await showDialog<void>(
      context: context,
      builder: (_) => _PluginSettingsDialog(
        scraper: scraper,
        manager: manager,
        isTv: _isTv,
      ),
    );
  }

  void _openTester({NuvioScraper? scraper}) {
    showNuvioTesterDialog(
      context,
      manager: _manager,
      provider: _provider,
      initialScraper: scraper,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: _isTv
          ? null
          : AppBar(
              backgroundColor: AppColors.bg,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              titleSpacing: 4,
              title: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      l10n.nuvioPlugins,
                      style: AppText.barTitle,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _BetaPill(label: l10n.nuvioBetaBadge),
                ],
              ),
              actions: [
                IconButton(
                  key: const Key('nuvio_open_tester_btn'),
                  tooltip: l10n.nuvioTestPlugin,
                  onPressed: () => _openTester(),
                  icon: const Icon(Icons.science_outlined),
                ),
                IconButton(
                  key: const Key('nuvio_add_repo_btn'),
                  tooltip: l10n.addRepo,
                  onPressed: _busy ? null : _promptAddRepo,
                  icon: const Icon(Icons.add_rounded),
                ),
              ],
              bottom: const PreferredSize(
                preferredSize: Size.fromHeight(1),
                child: Divider(
                  height: 1,
                  thickness: 1,
                  color: AppColors.hairline,
                ),
              ),
            ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: _manager,
          builder: (context, _) {
            final repos = _manager.repos;
            final scrapers = _manager.scrapers;
            final enabledCount = scrapers.where((s) => s.enabled).length;

            final controls = <Widget>[
              if (_isTv) ...[
                Row(
                  children: [
                    const TvBackButton(autofocus: true),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              l10n.nuvioPlugins,
                              style: AppText.largeTitle,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 10),
                          _BetaPill(label: l10n.nuvioBetaBadge),
                        ],
                      ),
                    ),
                    TvActionChip(
                      key: const Key('nuvio_open_tester_btn'),
                      label: l10n.nuvioTestPlugin,
                      icon: Icons.science_outlined,
                      emphasized: false,
                      onTap: () => _openTester(),
                    ),
                    const SizedBox(width: 12),
                    TvActionChip(
                      key: const Key('nuvio_add_repo_btn'),
                      label: l10n.addRepo,
                      icon: Icons.add_rounded,
                      onTap: _busy ? () {} : _promptAddRepo,
                    ),
                  ],
                ),
                const SizedBox(height: 18),
              ],
              const LockedSourcesBanner(),
              _OverviewCard(
                repoCount: repos.length,
                activeCount: enabledCount,
                totalCount: scrapers.length,
              ),
              const SizedBox(height: 20),
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: 4,
                  bottom: 10,
                ),
                child: Text(l10n.nuvioSettingsLabel, style: AppText.overline),
              ),
              _SettingsPanel(
                isTv: _isTv,
                globalEnabled: _manager.globalEnabled,
                stremioModeEnabled: _manager.enableInStremioMode,
                groupByRepoEnabled: _manager.groupByRepo,
                maxConcurrentPlugins: _manager.maxConcurrentPlugins,
                activeCount: enabledCount,
                totalCount: scrapers.length,
                onGlobalChanged: (v) => _manager.setGlobalEnabled(v),
                onStremioChanged: (v) =>
                    _manager.setEnableInStremioMode(v),
                onGroupByRepoChanged: (v) => _manager.setGroupByRepo(v),
                onMaxConcurrentChanged: (v) =>
                    _manager.setMaxConcurrentPlugins(v),
              ),
              if (_busy) ...[
                const SizedBox(height: 14),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    color: AppColors.accent,
                    backgroundColor: AppColors.surface2,
                  ),
                ),
              ],
              if (_bannerError != null) ...[
                const SizedBox(height: 14),
                Container(
                  key: const Key('nuvio_error_banner'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.accentSoft,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: AppColors.accent.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        color: AppColors.accent,
                        size: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _bannerError!,
                          style: AppText.caption.copyWith(
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: l10n.close,
                        onPressed: () => setState(() => _bannerError = null),
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 22),
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: 4,
                  bottom: 10,
                ),
                child: Text(l10n.nuvioReposLabel, style: AppText.overline),
              ),
              if (repos.isEmpty)
                _EmptyStateCard(
                  isTv: _isTv,
                  onAddRepo: _busy ? null : _promptAddRepo,
                ),
            ];
            final byRepo = <String, List<NuvioScraper>>{};
            for (final scraper in scrapers) {
              byRepo.putIfAbsent(scraper.repoId, () => []).add(scraper);
            }
            final rows = <Widget Function()>[];
            for (final repo in repos) {
              final plugins = byRepo[repo.id] ?? const <NuvioScraper>[];
              final expanded = _expandedRepoIds.contains(repo.id);
              rows.add(() => _RepoSection(
                key: ValueKey(repo.id),
                isTv: _isTv,
                repo: repo,
                enabledCount: plugins.where((s) => s.enabled).length,
                totalCount: plugins.length,
                expanded: expanded,
                refreshing: _refreshingRepoIds.contains(repo.id),
                onRefresh: () => _refreshRepo(repo),
                onRemove: () => _confirmRemoveRepo(repo),
                onExpand: () => setState(() {
                  if (expanded) {
                    _expandedRepoIds.remove(repo.id);
                  } else {
                    _expandedRepoIds.add(repo.id);
                  }
                }),
              ));
              if (expanded) {
                for (final scraper in plugins) {
                  rows.add(() => ColoredBox(
                    key: ValueKey(scraper.uid),
                    color: AppColors.settingsCard,
                    child: _ScraperRow(
                      isTv: _isTv,
                      scraper: scraper,
                      repoName: repo.name,
                      globalEnabled: _manager.globalEnabled,
                      onToggle: (enabled) => _manager.setScraperEnabled(
                        scraper.uid, enabled,
                      ),
                      onTest: () => _openTester(scraper: scraper),
                      onSettings: scraper.settings.isEmpty && !scraper.hasSettings
                          ? null
                          : () => _openSettings(scraper),
                    ),
                  ));
                }
              }
              rows.add(() => const SizedBox(height: 14));
            }
            return ListView.builder(
              padding: EdgeInsets.symmetric(
                horizontal: _isTv ? 40 : 16,
                vertical: _isTv ? 24 : 16,
              ),
              itemCount: controls.length + rows.length,
              itemBuilder: (context, index) => index < controls.length
                  ? controls[index]
                  : rows[index - controls.length](),
            );
          },
        ),
      ),
    );
  }
}

class _BetaPill extends StatelessWidget {
  const _BetaPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('nuvio_beta_badge'),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.accentSoft,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: AppText.overline.copyWith(
          color: AppColors.accent,
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

class _OverviewCard extends StatelessWidget {
  const _OverviewCard({
    required this.repoCount,
    required this.activeCount,
    required this.totalCount,
  });

  final int repoCount;
  final int activeCount;
  final int totalCount;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        color: AppColors.settingsCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.hairline),
      ),
      child: IntrinsicHeight(
        child: Row(
          children: [
            _stat('$repoCount', l10n.nuvioStatRepos, emphasized: false),
            const VerticalDivider(width: 1, color: AppColors.hairline),
            _stat(
              '$activeCount',
              l10n.nuvioStatActive,
              emphasized: activeCount > 0,
            ),
            const VerticalDivider(width: 1, color: AppColors.hairline),
            _stat('$totalCount', l10n.nuvioStatPlugins, emphasized: false),
          ],
        ),
      ),
    );
  }

  Widget _stat(String value, String label, {required bool emphasized}) {
    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style: AppText.title.copyWith(
              fontSize: 20,
              color: emphasized ? AppColors.accent : AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: AppText.caption.copyWith(color: AppColors.textTertiary),
          ),
        ],
      ),
    );
  }
}

class _SettingsPanel extends StatelessWidget {
  const _SettingsPanel({
    required this.isTv,
    required this.globalEnabled,
    required this.stremioModeEnabled,
    required this.groupByRepoEnabled,
    required this.maxConcurrentPlugins,
    required this.activeCount,
    required this.totalCount,
    required this.onGlobalChanged,
    required this.onStremioChanged,
    required this.onGroupByRepoChanged,
    required this.onMaxConcurrentChanged,
  });

  final bool isTv;
  final bool globalEnabled;
  final bool stremioModeEnabled;
  final bool groupByRepoEnabled;
  final int maxConcurrentPlugins;
  final int activeCount;
  final int totalCount;
  final ValueChanged<bool> onGlobalChanged;
  final ValueChanged<bool> onStremioChanged;
  final ValueChanged<bool> onGroupByRepoChanged;
  final ValueChanged<int> onMaxConcurrentChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.settingsCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        children: [
          _switchRow(
            switchKey: const Key('nuvio_global_switch'),
            icon: Icons.bolt_rounded,
            accentIcon: true,
            title: l10n.nuvioGlobalToggle,
            subtitle: l10n.nuvioGlobalToggleSubtitle,
            badgeText: l10n.nuvioScraperCount(activeCount, totalCount),
            value: globalEnabled,
            onChanged: onGlobalChanged,
          ),
          const Divider(height: 1, color: AppColors.hairline),
          _switchRow(
            switchKey: const Key('nuvio_stremio_mode_switch'),
            icon: Icons.movie_filter_outlined,
            accentIcon: false,
            title: l10n.nuvioStremioModeToggle,
            subtitle: l10n.nuvioStremioModeSubtitle,
            value: stremioModeEnabled,
            onChanged: onStremioChanged,
          ),
          const Divider(height: 1, color: AppColors.hairline),
          _switchRow(
            switchKey: const Key('nuvio_group_by_repo_switch'),
            icon: Icons.workspaces_outlined,
            accentIcon: false,
            title: l10n.nuvioGroupByRepoToggle,
            subtitle: l10n.nuvioGroupByRepoSubtitle,
            value: groupByRepoEnabled,
            onChanged: onGroupByRepoChanged,
          ),
          const Divider(height: 1, color: AppColors.hairline),
          _concurrencyRow(context),
        ],
      ),
    );
  }

  Widget _concurrencyRow(BuildContext context) {
    final l10n = context.l10n;
    final canDec = maxConcurrentPlugins > NuvioManager.minConcurrentPlugins;
    final canInc =
        maxConcurrentPlugins < NuvioManager.maxConcurrentPluginsLimit;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.surface2,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.tune_rounded,
              color: AppColors.textSecondary,
              size: 19,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.nuvioConcurrencyToggle,
                  style: AppText.body.copyWith(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.nuvioConcurrencySubtitle,
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            decoration: BoxDecoration(
              color: AppColors.surface2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.hairline),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _stepperBtn(
                  buttonKey: const Key('nuvio_concurrency_dec_btn'),
                  icon: Icons.remove_rounded,
                  semanticLabel: l10n.nuvioConcurrencyDecrease,
                  enabled: canDec,
                  onTap: () =>
                      onMaxConcurrentChanged(maxConcurrentPlugins - 1),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '$maxConcurrentPlugins',
                    key: const Key('nuvio_concurrency_value'),
                    style: AppText.body.copyWith(
                      color: AppColors.accent,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                _stepperBtn(
                  buttonKey: const Key('nuvio_concurrency_inc_btn'),
                  icon: Icons.add_rounded,
                  semanticLabel: l10n.nuvioConcurrencyIncrease,
                  enabled: canInc,
                  onTap: () =>
                      onMaxConcurrentChanged(maxConcurrentPlugins + 1),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepperBtn({
    required Key buttonKey,
    required IconData icon,
    required String semanticLabel,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    if (isTv) {
      return TvFocusable(
        key: buttonKey,
        variant: TvFocusVariant.pill,
        scale: 1.0,
        semanticLabel: semanticLabel,
        onTap: enabled ? onTap : () {},
        builder: (focused) => Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(
            icon,
            size: 18,
            color: focused
                ? Colors.black
                : (enabled ? AppColors.textPrimary : AppColors.textTertiary),
          ),
        ),
      );
    }
    return IconButton(
      key: buttonKey,
      tooltip: semanticLabel,
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      padding: const EdgeInsets.all(4),
      visualDensity: VisualDensity.compact,
      onPressed: enabled ? onTap : null,
      icon: Icon(
        icon,
        size: 18,
        color: enabled ? AppColors.textPrimary : AppColors.textTertiary,
      ),
    );
  }

  Widget _switchRow({
    required Key switchKey,
    required IconData icon,
    required bool accentIcon,
    required String title,
    required String subtitle,
    String? badgeText,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accentIcon ? AppColors.accentSoft : AppColors.surface2,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              icon,
              color: accentIcon ? AppColors.accent : AppColors.textSecondary,
              size: 19,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppText.body.copyWith(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (badgeText != null) ...[
            const SizedBox(width: 8),
            _Badge(label: badgeText),
          ],
          const SizedBox(width: 8),
          Switch(
            key: switchKey,
            value: value,
            activeThumbColor: AppColors.accent,
            onChanged: onChanged,
          ),
        ],
      ),
    );
    if (!isTv) return row;
    return TvListFocusable(
      semanticLabel: title,
      onTap: () => onChanged(!value),
      child: ExcludeFocus(child: row),
    );
  }
}

class _EmptyStateCard extends StatelessWidget {
  const _EmptyStateCard({required this.isTv, required this.onAddRepo});

  final bool isTv;
  final VoidCallback? onAddRepo;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.settingsCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.surface2,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.extension_outlined,
              size: 26,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            l10n.nuvioRepoEmpty,
            textAlign: TextAlign.center,
            style: AppText.body.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 16),
          if (isTv)
            TvActionChip(
              label: l10n.addRepository,
              icon: Icons.add_rounded,
              onTap: onAddRepo ?? () {},
            )
          else
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: onAddRepo,
              icon: const Icon(Icons.add_rounded),
              label: Text(l10n.addRepository),
            ),
        ],
      ),
    );
  }
}

class _RepoSection extends StatelessWidget {
  const _RepoSection({
    super.key,
    required this.isTv,
    required this.repo,
    required this.enabledCount,
    required this.totalCount,
    required this.expanded,
    required this.refreshing,
    required this.onRefresh,
    required this.onRemove,
    required this.onExpand,
  });

  final bool isTv;
  final NuvioRepo repo;
  final int enabledCount;
  final int totalCount;
  final bool expanded;
  final bool refreshing;
  final VoidCallback onRefresh;
  final VoidCallback onRemove;
  final VoidCallback onExpand;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final author = repo.author?.trim();
    final description = repo.description?.trim();
    return Container(
      decoration: BoxDecoration(
        color: AppColors.settingsCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 10, 12),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.surface2,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.inventory_2_outlined,
                    color: AppColors.textSecondary,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              repo.name,
                              style: AppText.body.copyWith(
                                color: AppColors.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (repo.version != null &&
                              repo.version!.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            _Badge(label: 'v${repo.version}'),
                          ],
                          const SizedBox(width: 6),
                          _Badge(
                            label: l10n.nuvioRepoEnabledCount(enabledCount, totalCount),
                          ),
                        ],
                      ),
                      if (author != null &&
                          author.isNotEmpty &&
                          author.toLowerCase() != repo.name.trim().toLowerCase())
                        Text(
                          author,
                          style: AppText.caption.copyWith(
                            color: AppColors.textTertiary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      if (description != null && description.isNotEmpty)
                        Text(
                          description,
                          style: AppText.caption.copyWith(
                            color: AppColors.textSecondary,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      const SizedBox(height: 2),
                      Text(
                        repo.manifestUrl,
                        style: AppText.caption.copyWith(
                          color: AppColors.textTertiary,
                          fontSize: 12,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (refreshing)
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.accent,
                      ),
                    ),
                  )
                else
                  _actionButton(
                    key: Key('nuvio_refresh_${repo.id}'),
                    icon: Icons.refresh_rounded,
                    tooltip: l10n.refresh,
                    onTap: onRefresh,
                  ),
                _actionButton(
                  key: Key('nuvio_remove_${repo.id}'),
                  icon: Icons.delete_outline_rounded,
                  tooltip: l10n.removeRepo,
                  onTap: onRemove,
                ),
                _actionButton(
                  key: Key('nuvio_expand_${repo.id}'),
                  icon: expanded ? Icons.expand_less : Icons.expand_more,
                  tooltip: expanded ? l10n.nuvioCollapseRepo : l10n.nuvioExpandRepo,
                  onTap: onExpand,
                ),
              ],
            ),
          ),
          if (repo.lastError != null && repo.lastError!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
              child: Text(
                repo.lastError!,
                style: AppText.caption.copyWith(
                  color: AppColors.accent,
                  fontSize: 12,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _actionButton({
    required Key key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    if (!isTv) {
      return IconButton(
        key: key,
        tooltip: tooltip,
        onPressed: onTap,
        icon: Icon(icon, color: AppColors.textSecondary, size: 20),
      );
    }
    return TvFocusable(
      key: key,
      variant: TvFocusVariant.float,
      scale: 1.04,
      borderRadius: 10,
      semanticLabel: tooltip,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(icon, color: AppColors.textSecondary, size: 20),
      ),
    );
  }
}

class _ScraperRow extends StatelessWidget {
  const _ScraperRow({
    required this.isTv,
    required this.scraper,
    required this.repoName,
    required this.globalEnabled,
    required this.onToggle,
    required this.onTest,
    this.onSettings,
  });

  final bool isTv;
  final NuvioScraper scraper;
  final String repoName;
  final bool globalEnabled;
  final ValueChanged<bool> onToggle;
  final VoidCallback onTest;
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final author = scraper.author?.trim();
    final description = scraper.description?.trim();
    final language = scraper.contentLanguage?.trim();
    final logo = Uri.tryParse(scraper.logo?.trim() ?? '');
    final settingsIcon = Icon(
      Icons.settings_outlined,
      color: globalEnabled ? AppColors.accent : AppColors.textSecondary,
    );
    const fallbackLogo = Center(
      child: Icon(
        Icons.extension_rounded,
        color: AppColors.textSecondary,
        size: 20,
      ),
    );
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: AppColors.surface2,
              borderRadius: BorderRadius.circular(8),
            ),
            child: logo != null &&
                    (logo.scheme == 'http' || logo.scheme == 'https') &&
                    logo.host.isNotEmpty
                ? CachedNetworkImage(
                    imageUrl: logo.toString(),
                    memCacheWidth: 108,
                    memCacheHeight: 108,
                    fit: BoxFit.cover,
                    placeholder: (_, _) => fallbackLogo,
                    errorWidget: (_, _, _) => fallbackLogo,
                  )
                : fallbackLogo,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (author != null &&
                    author.isNotEmpty &&
                    author.toLowerCase() != repoName.trim().toLowerCase())
                  Text(
                    author,
                    style: AppText.caption.copyWith(
                      color: AppColors.textTertiary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                Text(
                  scraper.name,
                  style: AppText.body.copyWith(
                    color: globalEnabled
                        ? AppColors.textPrimary
                        : AppColors.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (description != null && description.isNotEmpty)
                  Text(
                    description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.caption.copyWith(
                      color: AppColors.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (scraper.version.isNotEmpty)
                      _Badge(label: 'v${scraper.version}'),
                    if (language != null && language.isNotEmpty)
                      _Badge(label: language.toUpperCase()),
                    for (final type in scraper.supportedTypes)
                      _Badge(label: type.toUpperCase()),
                  ],
                ),
              ],
            ),
          ),
          if (onSettings case final open?)
            if (isTv)
              TvFocusable(
                key: Key('nuvio_settings_${scraper.uid}'),
                variant: TvFocusVariant.float,
                scale: 1.04,
                borderRadius: 10,
                semanticLabel: l10n.nuvioPluginSettings,
                onTap: open,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: settingsIcon,
                ),
              )
            else
              IconButton(
                key: Key('nuvio_settings_${scraper.uid}'),
                tooltip: l10n.nuvioPluginSettings,
                onPressed: open,
                icon: settingsIcon,
              ),
          if (isTv)
            TvFocusable(
              key: Key('nuvio_test_${scraper.uid}'),
              variant: TvFocusVariant.float,
              scale: 1.04,
              borderRadius: 10,
              semanticLabel: l10n.nuvioTestPlugin,
              onTap: onTest,
              child: const Padding(
                padding: EdgeInsets.all(8),
                child: Icon(
                  Icons.play_arrow_rounded,
                  color: AppColors.textSecondary,
                ),
              ),
            )
          else
            IconButton(
              key: Key('nuvio_test_${scraper.uid}'),
              tooltip: l10n.nuvioTestPlugin,
              onPressed: onTest,
              icon: const Icon(
                Icons.play_arrow_rounded,
                color: AppColors.textSecondary,
              ),
            ),
          if (isTv)
            ExcludeFocus(
              child: Switch(
                key: Key('nuvio_switch_${scraper.uid}'),
                value: scraper.enabled,
                activeThumbColor: AppColors.accent,
                onChanged: onToggle,
              ),
            )
          else
            Switch(
              key: Key('nuvio_switch_${scraper.uid}'),
              value: scraper.enabled,
              activeThumbColor: AppColors.accent,
              onChanged: onToggle,
            ),
        ],
      ),
    );

    if (!isTv) return row;
    return TvFocusable(
      variant: TvFocusVariant.row,
      borderRadius: 10,
      onTap: () => onToggle(!scraper.enabled),
      child: row,
    );
  }
}

class _PluginSettingsDialog extends StatefulWidget {
  const _PluginSettingsDialog({
    required this.scraper,
    required this.manager,
    required this.isTv,
  });

  final NuvioScraper scraper;
  final NuvioManager manager;
  final bool isTv;

  @override
  State<_PluginSettingsDialog> createState() => _PluginSettingsDialogState();
}

class _PluginSettingsDialogState extends State<_PluginSettingsDialog> {
  final _controllers = <String, TextEditingController>{};
  late List<NuvioSetting> _fields;
  late Map<String, dynamic> _values;
  bool _loading = false;
  bool _loadFailed = false;
  bool _edited = false;

  @override
  void initState() {
    super.initState();
    _fields = widget.scraper.settings;
    _values = widget.manager.scraperConfig(widget.scraper);
    if (widget.scraper.hasSettings && !widget.scraper.settingsResolved) {
      _loading = true;
      _loadSettings();
    }
  }

  Future<void> _loadSettings() async {
    try {
      final fields = await widget.manager.resolveSettings(widget.scraper);
      if (!mounted) return;
      final values = widget.manager.scraperConfig(widget.scraper);
      setState(() {
        if (!_edited) {
          _fields = fields;
          _values = values;
          _syncControllers();
        }
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  void _retry() {
    setState(() {
      _loadFailed = false;
      _loading = true;
    });
    _loadSettings();
  }

  void _syncControllers() {
    for (final entry in _controllers.entries) {
      entry.value.text = _values[entry.key]?.toString() ?? '';
    }
  }

  String? _invalidField;
  bool _saving = false;
  bool _saveFailed = false;

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _reset() {
    setState(() {
      _edited = true;
      _invalidField = null;
      _saveFailed = false;
      _values = {
        for (final field in _fields)
          if (field.defaultValue != null) field.key: field.defaultValue,
      };
      _syncControllers();
    });
  }

  Future<void> _save() async {
    final values = Map<String, dynamic>.of(_values);
    for (final field in _fields) {
      if (field.type == NuvioSettingType.info ||
          field.type == NuvioSettingType.select ||
          field.type == NuvioSettingType.toggle) {
        continue;
      }
      final text = _controllers[field.key]?.text;
      if (text == null) continue;
      if (field.type == NuvioSettingType.number && text.trim().isEmpty) {
        values.remove(field.key);
        continue;
      }
      final value = field.normalize(text);
      if (value == null) {
        setState(() => _invalidField = field.key);
        return;
      }
      values[field.key] = value;
    }

    setState(() {
      _saving = true;
      _invalidField = null;
      _saveFailed = false;
    });
    try {
      await widget.manager.setScraperConfig(widget.scraper.uid, values);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveFailed = true;
        });
      }
    }
  }

  Widget _buildField(NuvioSetting field) {
    if (field.type == NuvioSettingType.info) {
      return Card(
        child: ListTile(
          leading: const Icon(Icons.info_outline),
          title: field.label.isEmpty ? null : Text(field.label),
          subtitle: field.description == null ? null : Text(field.description!),
        ),
      );
    }
    final value = _values[field.key];
    void update(Object? value) => setState(() {
      _edited = true;
      _values[field.key] = value;
    });
    final description = field.description;
    if (field.type == NuvioSettingType.toggle) {
      return SwitchListTile(
        title: Text(field.label),
        subtitle: description == null ? null : Text(description),
        value: value == true,
        onChanged: _saving ? null : update,
        contentPadding: EdgeInsets.zero,
      );
    }
    final decoration = InputDecoration(
      labelText: field.label,
      hintText: field.placeholder,
      helperText: description,
      helperMaxLines: 3,
      errorText: _invalidField == field.key ? context.l10n.nuvioInvalidNumber : null,
    );
    if (field.type == NuvioSettingType.select) {
      return InputDecorator(
        decoration: decoration,
        child: DropdownButtonHideUnderline(
          child: DropdownButton<Object>(
            isExpanded: true,
            value: field.normalize(value),
            items: [
              for (final option in field.options.entries)
                DropdownMenuItem(value: option.key, child: Text(option.value)),
            ],
            onChanged: _saving ? null : update,
          ),
        ),
      );
    }

    final controller = _controllers.putIfAbsent(
      field.key,
      () => TextEditingController(text: value?.toString()),
    );
    final masked = field.type == NuvioSettingType.password;
    final keyboardType = field.type == NuvioSettingType.number
        ? const TextInputType.numberWithOptions(signed: true, decimal: true)
        : TextInputType.text;
    // Passwords use a local field so the TV companion keyboard does not
    // expose the value through its text bridge.
    if (widget.isTv && !masked) {
      return TvTextField(
        controller: controller,
        onChanged: (_) => _edited = true,
        enabled: !_saving,
        decoration: decoration,
        keyboardType: keyboardType,
      );
    }
    return TextField(
      key: ValueKey('nuvio_config_${field.key}'),
      controller: controller,
      onChanged: (_) => _edited = true,
      decoration: decoration,
      enabled: !_saving,
      keyboardType: keyboardType,
      obscureText: masked,
      enableSuggestions: !masked,
      autocorrect: !masked,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final editable = _fields.any((field) => field.type != NuvioSettingType.info);
    return AlertDialog(
      title: Text(widget.scraper.name),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_loading && _fields.isEmpty)
                const Center(child: CircularProgressIndicator())
              else if (_loadFailed)
                Text(l10n.error)
              else if (!_loading && _fields.isEmpty)
                Text(l10n.noResults),
              for (final field in _fields)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _buildField(field),
                ),
              if (_saveFailed) Text(l10n.error),
            ],
          ),
        ),
      ),
      actions: [
        if (_loadFailed)
          TextButton(
            onPressed: _saving ? null : _retry,
            child: Text(l10n.retry),
          ),
        if (editable)
          TextButton(
            onPressed: _saving ? null : _reset,
            child: Text(l10n.resetToDefaults),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(editable ? l10n.cancel : l10n.close),
        ),
        if (editable)
          FilledButton(
            onPressed: _saving || _loading ? null : _save,
            child: Text(l10n.save),
          ),
      ],
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.surface2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Text(
        label,
        style: AppText.caption.copyWith(
          color: AppColors.textSecondary,
          fontSize: 11,
        ),
      ),
    );
  }
}
