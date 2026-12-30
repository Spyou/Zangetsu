import '../../core/ui/floating_glass_header.dart';
import 'locked_sources_banner.dart';
import 'package:flutter/material.dart';
import 'package:zangetsu_source_bridge/stremio.dart' show StremioCatalog;
import 'package:url_launcher/url_launcher.dart';

import '../../core/ui/floating_glass_header.dart';
import '../../core/di/injector.dart';
import '../../core/app_mode.dart';
import '../../core/stremio/stremio_manager.dart';
import '../../core/stremio/stremio_sync.dart';
import '../../core/stremio/stremio_addon_icon.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_alert_dialog.dart';
import '../../core/tv/tv_settings_panel.dart';
import '../../core/tv/tv_text_field.dart';
import '../../core/ui/global_messenger.dart';
import '../../l10n/l10n.dart';
import 'tv_source_widgets.dart';

part 'stremio_sources_screen_tv.dart';

/// Addon manager: install by URL, enable/disable, configure and remove.
class StremioSourcesScreen extends StatefulWidget {
  const StremioSourcesScreen({super.key});

  @override
  State<StremioSourcesScreen> createState() => _StremioSourcesScreenState();
}

class _StremioSourcesScreenState extends State<StremioSourcesScreen> {
  final _url = TextEditingController();
  var _busy = false;
  String _filter = 'All';
  FocusNode? _tvUrlFocus;

  bool get _isTv => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

  StremioManager get _manager => sl<StremioManager>();

  @override
  void dispose() {
    _tvUrlFocus?.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, String success) async {
    if (_busy) return;
    final focus = _isTv ? FocusManager.instance.primaryFocus : null;
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(success)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_message(error))));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (focus != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || focus.context == null) return;
            if (focus.canRequestFocus) {
              focus.requestFocus();
              Scrollable.ensureVisible(focus.context!, alignment: .5);
            }
          });
        }
      }
    }
  }

  static String _message(Object error) {
    if (error is StremioInstallException) return error.message;
    return globalL10n.stremioRequestFailed;
  }

  Future<void> _add() async {
    if (_url.text.trim().isEmpty) return;
    await _run(() async {
      await _manager.install(_url.text);
      if (mounted) _url.clear();
    }, context.l10n.stremioInstalled);
    if (_isTv && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _tvUrlFocus?.requestFocus();
      });
    }
  }

  Future<void> _configure(StremioInstallation installation) async {
    final controller = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (dialog) => _isTv
          ? _stremioTvConfigureDialog(dialog, controller, installation.name)
          : AlertDialog(
              title: Text(context.l10n.stremioUpdateName(installation.name)),
              content: TextField(
                controller: controller,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: context.l10n.stremioConfiguredUrl,
                  hintText: context.l10n.stremioPasteUrl,
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialog).pop(),
                  child: Text(context.l10n.cancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialog).pop(controller.text),
                  child: Text(context.l10n.save),
                ),
              ],
            ),
    );
    controller.dispose();
    if (!mounted || url == null || url.trim().isEmpty) return;
    await _run(
      () => _manager.configure(installation.id, url),
      context.l10n.stremioUpdated,
    );
  }

  Future<void> _remove(StremioInstallation installation) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => _isTv
          ? _stremioTvRemoveDialog(dialog, installation.name)
          : AlertDialog(
              title: Text(context.l10n.stremioRemoveQuestion),
              content: Text(installation.name),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialog).pop(false),
                  child: Text(context.l10n.cancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialog).pop(true),
                  child: Text(context.l10n.remove),
                ),
              ],
            ),
    );
    if (ok != true || !mounted) return;
    await _run(
      () => _manager.remove(installation.id),
      context.l10n.stremioRemoved,
    );
  }

  Future<void> _openConfiguration(StremioInstallation installation) async {
    final raw = installation.configurationUrl;
    final base = raw == null ? await _manager.baseUri(installation.id) : null;
    if (!mounted) return;
    final uri = raw == null
        ? base?.replace(path: '${base.path}/configure')
        : Uri.tryParse(raw);
    if (uri == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.l10n.stremioNoSettings)));
      return;
    }
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.stremioSettingsFailed)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isTv) return _StremioTvView(host: this);
    final screen = Scaffold(
      backgroundColor: AppColors.bg,
      appBar: floatingGlassPageAppBar(
        AppBar(
          backgroundColor: AppColors.bg,
          title: Text(context.l10n.stremioTitle, style: AppText.barTitle),
        ),
      ),
      body: ListenableBuilder(
        listenable: _manager,
        builder: (context, _) {
          final all = _manager.installations;
          final installations = all
              .where(
                (i) => switch (_filter) {
                  'Catalogues' => i.catalogs.isNotEmpty,
                  'Metadata' => i.supports('meta'),
                  'Streams' => i.supports('stream'),
                  'Subtitles' => i.supports('subtitles'),
                  _ => true,
                },
              )
              .toList();
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
            children: [
              const LockedSourcesBanner(),
              if (sl.isRegistered<StremioSync>())
                ListenableBuilder(
                  listenable: sl<StremioSync>(),
                  builder: (context, _) => sl<StremioSync>().lastError == null
                      ? const SizedBox.shrink()
                      : _panel(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                context.l10n.stremioSyncPending,
                                style: AppText.headline,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                sl<StremioSync>().lastError!,
                                style: AppText.body,
                              ),
                              TextButton.icon(
                                onPressed: () {
                                  sl<StremioSync>().refresh();
                                },
                                icon: const Icon(Icons.sync),
                                label: Text(context.l10n.stremioRetrySync),
                              ),
                            ],
                          ),
                        ),
                ),
              _sectionLabel(context.l10n.overview),
              _panel(
                child: IntrinsicHeight(
                  child: Row(
                    children: [
                      _stat('${all.length}', context.l10n.stremioAddons),
                      const VerticalDivider(width: 1),
                      _stat(
                        '${all.where((i) => i.enabled).length}',
                        context.l10n.nuvioStatActive,
                      ),
                      const VerticalDivider(width: 1),
                      _stat(
                        '${all.where((i) => i.enabled).fold<int>(0, (sum, i) => sum + i.catalogs.length)}',
                        context.l10n.stremioCatalogues,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 22),
              _sectionLabel(context.l10n.stremioAdd),
              _panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_isTv)
                      TvTextField(
                        controller: _url,
                        focusNode: _tvUrlFocus ??= FocusNode(
                          debugLabel: 'stremio-addon-url',
                        ),
                        autofocus: true,
                        enabled: !_busy,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        enableSuggestions: false,
                        onSubmitted: (_) => _busy ? null : _add(),
                        decoration: InputDecoration(
                          hintText: context.l10n.stremioUrl,
                        ),
                      )
                    else
                      TextField(
                        controller: _url,
                        enabled: !_busy,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        enableSuggestions: false,
                        onSubmitted: (_) => _busy ? null : _add(),
                        decoration: InputDecoration(
                          hintText: context.l10n.stremioUrl,
                          filled: true,
                          fillColor: AppColors.bg.withValues(alpha: .3),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(18),
                            borderSide: BorderSide.none,
                          ),
                          contentPadding: const EdgeInsets.all(18),
                        ),
                      ),
                    const SizedBox(height: 16),
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _url,
                      builder: (context, value, _) => FilledButton(
                        onPressed: _busy || value.text.trim().isEmpty
                            ? null
                            : _add,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18),
                          ),
                        ),
                        child: Text(
                          _busy
                              ? context.l10n.stremioWait
                              : context.l10n.stremioInstall,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              _sectionLabel(context.l10n.stremioInstalledAddons),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (filter, label) in [
                      ('All', context.l10n.all),
                      ('Catalogues', context.l10n.stremioCatalogues),
                      ('Metadata', context.l10n.metadata),
                      ('Streams', context.l10n.stremioStreams),
                      ('Subtitles', context.l10n.subtitles),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(label),
                          selected: _filter == filter,
                          showCheckmark: false,
                          shape: const StadiumBorder(),
                          side: _isTv
                              ? WidgetStateBorderSide.resolveWith(
                                  (states) =>
                                      states.contains(WidgetState.focused)
                                      ? const BorderSide(
                                          color: Colors.white,
                                          width: 2,
                                        )
                                      : BorderSide.none,
                                )
                              : BorderSide.none,
                          backgroundColor: AppColors.surface,
                          selectedColor: AppColors.accentSoft,
                          labelStyle: AppText.caption.copyWith(
                            color: _filter == filter
                                ? AppColors.textPrimary
                                : AppColors.textSecondary,
                            fontWeight: _filter == filter
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          onSelected: (_) => setState(() => _filter = filter),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (installations.isEmpty)
                Text(context.l10n.stremioEmpty, style: AppText.caption),
              for (final installation in installations)
                Card(
                  key: _isTv
                      ? ValueKey('tv-stremio-addon:${installation.id}')
                      : null,
                  margin: const EdgeInsets.only(bottom: 12),
                  color: AppColors.surface,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(28),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: AppColors.bg.withValues(alpha: .25),
                                borderRadius: BorderRadius.circular(18),
                              ),
                              child: StremioAddonIcon(
                                url: installation.logo,
                                size: 44,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(installation.name, style: AppText.title),
                                  const SizedBox(height: 6),
                                  Text(
                                    context.l10n.stremioVersion(
                                      installation.version,
                                    ),
                                    style: AppText.caption,
                                  ),
                                ],
                              ),
                            ),
                            Switch(
                              value: installation.enabled,
                              activeThumbColor: AppColors.accent,
                              // TV draws its focus ring with the outline.
                              inactiveThumbColor: _isTv
                                  ? null
                                  : AppColors.textSecondary,
                              inactiveTrackColor: _isTv
                                  ? null
                                  : AppColors.surface2,
                              trackOutlineColor: _isTv
                                  ? null
                                  : const WidgetStatePropertyAll(
                                      Colors.transparent,
                                    ),
                              onChanged: _busy
                                  ? null
                                  : (enabled) => _run(
                                      () => _manager.setEnabled(
                                        installation.id,
                                        enabled,
                                      ),
                                      enabled
                                          ? context.l10n.stremioEnabled
                                          : context.l10n.stremioDisabled,
                                    ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          alignment: WrapAlignment.end,
                          children: [
                            IconButton(
                              tooltip: context.l10n.stremioMoveUp,
                              icon: const Icon(Icons.arrow_upward_rounded),
                              onPressed:
                                  _busy || all.first.id == installation.id
                                  ? null
                                  : () => _run(
                                      () => _manager.move(installation.id, -1),
                                      context.l10n.stremioMoved,
                                    ),
                            ),
                            IconButton(
                              tooltip: context.l10n.stremioMoveDown,
                              icon: const Icon(Icons.arrow_downward_rounded),
                              onPressed: _busy || all.last.id == installation.id
                                  ? null
                                  : () => _run(
                                      () => _manager.move(installation.id, 1),
                                      context.l10n.stremioMoved,
                                    ),
                            ),
                            if (installation.configurable)
                              IconButton(
                                tooltip: context.l10n.stremioConfigure,
                                onPressed: _busy
                                    ? null
                                    : () => _openConfiguration(installation),
                                icon: const Icon(Icons.settings_outlined),
                              ),
                            IconButton(
                              tooltip: context.l10n.stremioUpdateUrl,
                              onPressed: _busy
                                  ? null
                                  : () => _configure(installation),
                              icon: const Icon(Icons.edit_outlined),
                            ),
                            IconButton(
                              tooltip: context.l10n.remove,
                              onPressed: _busy
                                  ? null
                                  : () => _remove(installation),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ),
                        const Divider(height: 28),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            _badge(
                              installation.enabled
                                  ? context.l10n.stremioActive
                                  : context.l10n.stremioOff,
                            ),
                            _badge(
                              context.l10n.stremioResourceCount(
                                installation.resources.length,
                              ),
                            ),
                            _badge(
                              context.l10n.stremioCatalogueCount(
                                installation.catalogs.length,
                              ),
                            ),
                            if (installation.configurable)
                              _badge(context.l10n.stremioConfigurable),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _capabilities(context.l10n, installation),
                          style: AppText.caption,
                        ),
                        if (installation.description?.isNotEmpty == true) ...[
                          const SizedBox(height: 8),
                          Text(
                            installation.description!,
                            style: AppText.caption,
                          ),
                        ],
                        if (installation.catalogs.any(
                          (c) => !c.extras.any((e) => e.isRequired),
                        ))
                          _isTv
                              ? ExpansionTile(
                                  tilePadding: EdgeInsets.zero,
                                  title: Text(context.l10n.stremioHomeRows),
                                  subtitle: Text(
                                    context.l10n.stremioHomeRowsHint,
                                  ),
                                  children: [
                                    for (final catalog in installation.catalogs)
                                      if (!catalog.extras.any(
                                        (e) => e.isRequired,
                                      ))
                                        SwitchListTile(
                                          title: Text(
                                            '${catalog.name} · ${catalog.type == 'series' ? context.l10n.srcSeries : context.l10n.srcMovies}',
                                          ),
                                          value: installation.isCatalogVisible(
                                            catalog.type,
                                            catalog.id,
                                          ),
                                          onChanged: _busy
                                              ? null
                                              : (visible) => _run(
                                                  () => _manager
                                                      .setCatalogVisible(
                                                        installation.id,
                                                        catalog.type,
                                                        catalog.id,
                                                        visible,
                                                      ),
                                                  visible
                                                      ? context
                                                            .l10n
                                                            .stremioRowShown
                                                      : context
                                                            .l10n
                                                            .stremioRowHidden,
                                                ),
                                        ),
                                  ],
                                )
                              : _homeRows(installation),
                        const SizedBox(height: 8),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              Text(context.l10n.stremioFootnote, style: AppText.caption),
            ],
          );
        },
      ),
    );
    return _isTv
        ? Theme(data: _stremioTvTheme(Theme.of(context)), child: screen)
        : screen;
  }

  /// Which of an addon's catalogues show as rows on Home.
  Widget _homeRows(StremioInstallation installation) {
    final rows = [
      for (final c in installation.catalogs)
        if (!c.extras.any((e) => e.isRequired))
          (c, installation.isCatalogVisible(c.type, c.id)),
    ];
    final shown = rows.where((r) => r.$2).length;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(top: 4, bottom: 8),
      // The default draws a white line above and below when open.
      shape: const Border(),
      collapsedShape: const Border(),
      iconColor: AppColors.accent,
      collapsedIconColor: AppColors.textSecondary,
      title: Text(context.l10n.stremioHomeRows, style: AppText.headline),
      subtitle: Text(
        context.l10n.nuvioRepoEnabledCount(shown, rows.length),
        style: AppText.caption.copyWith(color: AppColors.textSecondary),
      ),
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Column(
            children: [
              for (final (i, (catalog, visible)) in rows.indexed)
                Padding(
                  padding: EdgeInsets.only(top: i == 0 ? 0 : 3),
                  child: Material(
                    color: AppColors.bg.withValues(alpha: .4),
                    borderRadius: BorderRadius.circular(6),
                    clipBehavior: Clip.antiAlias,
                    child: SwitchListTile(
                      contentPadding: const EdgeInsets.fromLTRB(16, 2, 12, 2),
                      title: Text(
                        catalog.name,
                        style: AppText.headline.copyWith(
                          fontSize: 15,
                          color: visible
                              ? AppColors.textPrimary
                              : AppColors.textSecondary,
                        ),
                      ),
                      subtitle: Text(
                        catalog.type == 'series'
                            ? context.l10n.srcSeries
                            : context.l10n.srcMovies,
                        style: AppText.caption.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                      activeThumbColor: AppColors.accent,
                      inactiveThumbColor: AppColors.textSecondary,
                      inactiveTrackColor: AppColors.surface2,
                      trackOutlineColor: const WidgetStatePropertyAll(
                        Colors.transparent,
                      ),
                      value: visible,
                      onChanged: _busy
                          ? null
                          : (on) => _run(
                              () => _manager.setCatalogVisible(
                                installation.id,
                                catalog.type,
                                catalog.id,
                                on,
                              ),
                              on
                                  ? context.l10n.stremioRowShown
                                  : context.l10n.stremioRowHidden,
                            ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(text, style: AppText.overline),
  );

  Widget _panel({required Widget child}) => Container(
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(28),
    ),
    child: child,
  );

  Widget _stat(String value, String label) => Expanded(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        children: [
          Text(value, style: AppText.title),
          const SizedBox(height: 4),
          Text(label, style: AppText.caption),
        ],
      ),
    ),
  );

  Widget _badge(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: AppColors.bg.withValues(alpha: .3),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Text(text, style: AppText.caption.copyWith(fontSize: 11)),
  );

  static String _capabilities(
    AppLocalizations l10n,
    StremioInstallation installation,
  ) {
    // German nouns keep their capital; the rest reads as one sentence.
    String word(String label) =>
        l10n.localeName == 'de' ? label : label.toLowerCase();
    final catalogs = installation.catalogs.length;
    final parts = <String>[
      if (catalogs > 0) l10n.stremioCatalogueCount(catalogs),
      if (installation.supports('stream')) word(l10n.stremioStreams),
      if (installation.supports('meta')) word(l10n.metadata),
      if (installation.supports('subtitles')) word(l10n.subtitles),
    ];
    final serves = parts.isEmpty ? l10n.stremioNoBrowsable : parts.join(' · ');
    if (catalogs == 0) {
      return l10n.stremioNeedsCatalogue(serves);
    }
    return serves;
  }
}
