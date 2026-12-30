part of 'stremio_sources_screen.dart';

ThemeData _stremioTvTheme(ThemeData theme) {
  ButtonStyle focusedButtons(ButtonStyle? style) {
    final original = style ?? const ButtonStyle();
    return original.copyWith(
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.focused) &&
                !states.contains(WidgetState.disabled)
            ? Colors.white
            : original.backgroundColor?.resolve(states),
      ),
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.focused) &&
                !states.contains(WidgetState.disabled)
            ? Colors.black
            : original.foregroundColor?.resolve(states),
      ),
      side: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.focused) &&
                !states.contains(WidgetState.disabled)
            ? const BorderSide(color: Colors.white, width: 2)
            : original.side?.resolve(states),
      ),
    );
  }

  return theme.copyWith(
    focusColor: Colors.white.withValues(alpha: .2),
    iconButtonTheme: IconButtonThemeData(
      style: focusedButtons(theme.iconButtonTheme.style),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: focusedButtons(theme.filledButtonTheme.style),
    ),
    switchTheme: theme.switchTheme.copyWith(
      trackOutlineWidth: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? 2
            : theme.switchTheme.trackOutlineWidth?.resolve(states),
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? Colors.white
            : theme.switchTheme.trackOutlineColor?.resolve(states),
      ),
      overlayColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? Colors.white.withValues(alpha: .2)
            : theme.switchTheme.overlayColor?.resolve(states),
      ),
    ),
  );
}

Widget _stremioTvConfigureDialog(
  BuildContext dialog,
  TextEditingController controller,
  String name,
) => TvAlertDialog(
  title: 'Update $name',
  body: TvTextField(
    controller: controller,
    keyboardType: TextInputType.url,
    autocorrect: false,
    enableSuggestions: false,
    decoration: const InputDecoration(
      labelText: 'Configured addon URL',
      hintText: 'Paste the URL from the addon settings page',
    ),
  ),
  actions: [
    TvAlertAction(
      label: 'Cancel',
      autofocus: true,
      onTap: () => Navigator.of(dialog).pop(),
    ),
    TvAlertAction(
      label: 'Save',
      primary: true,
      onTap: () => Navigator.of(dialog).pop(controller.text),
    ),
  ],
);

Widget _stremioTvRemoveDialog(BuildContext dialog, String name) =>
    TvAlertDialog(
      title: 'Remove addon?',
      body: Text(name),
      actions: [
        TvAlertAction(
          label: 'Cancel',
          autofocus: true,
          onTap: () => Navigator.of(dialog).pop(false),
        ),
        TvAlertAction(
          label: 'Remove',
          primary: true,
          onTap: () => Navigator.of(dialog).pop(true),
        ),
      ],
    );

/// The addon manager on TV. Every action lives in [host]; this lays them out
/// for the D-pad.
class _StremioTvView extends StatelessWidget {
  const _StremioTvView({required this.host});

  final _StremioSourcesScreenState host;

  Future<void> _add(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => TvAlertDialog(
        title: context.l10n.stremioAdd,
        body: TvTextField(
          controller: host._url,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          autofocus: true,
          onSubmitted: (_) => Navigator.of(dialog).pop(true),
          decoration: InputDecoration(hintText: context.l10n.stremioUrl),
        ),
        actions: [
          TvAlertAction(
            label: context.l10n.cancel,
            onTap: () => Navigator.of(dialog).pop(false),
          ),
          TvAlertAction(
            label: context.l10n.stremioInstall,
            primary: true,
            onTap: () => Navigator.of(dialog).pop(true),
          ),
        ],
      ),
    );
    if (ok == true && host.mounted) await host._add();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      host._manager,
      if (sl.isRegistered<StremioSync>()) sl<StremioSync>(),
    ]),
    builder: (context, _) {
      final l10n = context.l10n;
      final all = host._manager.installations;
      final on = all.where((i) => i.enabled).length;
      return TvSourcesPage(
        icon: Icons.movie_filter_outlined,
        tint: const Color(0xFFA78BFA),
        title: 'Stremio',
        subtitle: '$on of ${all.length} on',
        tabs: [
          for (final (icon, label, shown) in [
            (Icons.extension_outlined, l10n.stremioAddons, all),
            (
              Icons.grid_view_rounded,
              l10n.stremioCatalogues,
              all.where((i) => i.catalogs.isNotEmpty).toList(),
            ),
            (
              Icons.info_outline_rounded,
              l10n.metadata,
              all.where((i) => i.supports('meta')).toList(),
            ),
            (
              Icons.play_circle_outline_rounded,
              l10n.stremioStreams,
              all.where((i) => i.supports('stream')).toList(),
            ),
            (
              Icons.subtitles_outlined,
              l10n.subtitles,
              all.where((i) => i.supports('subtitles')).toList(),
            ),
          ])
            TvSourcesTab(
              icon: icon,
              label: label,
              count: shown.length,
              help: 'Turn addons on or off, and set them up',
              body: _list(l10n, shown),
            ),
        ],
        actions: [
          TvSourcesAction(
            icon: Icons.add_rounded,
            label: l10n.stremioAdd,
            help: l10n.stremioFootnote,
            onTap: () => _add(context),
          ),
        ],
      );
    },
  );

  Widget _list(AppLocalizations l10n, List<StremioInstallation> shown) {
    final syncError = sl.isRegistered<StremioSync>()
        ? sl<StremioSync>().lastError
        : null;
    return TvSourcesList(
      itemCount: shown.length,
      indexOf: (key) {
        final i = shown.indexWhere((s) => ValueKey(s.id) == key);
        return i < 0 ? null : i;
      },
      emptyIcon: Icons.extension_outlined,
      emptyMessage: l10n.stremioEmpty,
      top: [
        if (syncError != null)
          Row(
            children: [
              Expanded(
                child: TvSourceNote('${l10n.stremioSyncPending}. $syncError'),
              ),
              TvSourceButton(
                label: l10n.stremioRetrySync,
                accent: true,
                semanticLabel: l10n.stremioRetrySync,
                onTap: sl<StremioSync>().refresh,
              ),
            ],
          ),
      ],
      itemBuilder: (context, i) => _row(context, shown[i]),
    );
  }

  Widget _row(BuildContext context, StremioInstallation addon) {
    final name = addon.name;
    final on = addon.enabled;
    return TvSourceRow(
      key: ValueKey(addon.id),
      name: name,
      detail: _StremioSourcesScreenState._capabilities(context.l10n, addon),
      leading: StremioAddonIcon(url: addon.logo, size: 36),
      isOn: on,
      dim: !on,
      help: on
          ? 'OK to turn it off. Right for more'
          : 'OK to turn it on. Right for more',
      semanticLabel: '$name, ${on ? 'on' : 'off'}',
      onTap: () => _toggle(context, addon),
      actions: [
        TvSourceButton(
          icon: Icons.tune_rounded,
          semanticLabel: '$name, settings',
          help: 'Order, link and Home rows of $name',
          onTap: () => TvSettingsPanel.maybeOf(
            context,
          )?.open(_StremioTvAddonPage(host: host, id: addon.id)),
        ),
        TvSourceButton(
          icon: Icons.delete_outline_rounded,
          semanticLabel: '$name, remove',
          help: 'Remove $name',
          onTap: () => host._remove(addon),
        ),
      ],
    );
  }

  void _toggle(BuildContext context, StremioInstallation addon) => host._run(
    () => host._manager.setEnabled(addon.id, !addon.enabled),
    addon.enabled ? context.l10n.stremioDisabled : context.l10n.stremioEnabled,
  );
}

/// Everything about one addon, in the right panel.
class _StremioTvAddonPage extends StatelessWidget {
  const _StremioTvAddonPage({required this.host, required this.id});

  final _StremioSourcesScreenState host;
  final String id;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host._manager,
    builder: (context, _) {
      final l10n = context.l10n;
      final manager = host._manager;
      final all = manager.installations;
      final addon = manager.byId(id);
      if (addon == null) return const SizedBox.shrink();
      final homeRows = [
        for (final c in addon.catalogs)
          if (!c.extras.any((e) => e.isRequired)) c,
      ];
      final description = addon.description?.trim() ?? '';
      return TvSettingsPanelPage(
        title: addon.name,
        body: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TvSettingsRow(
                icon: Icons.arrow_upward_rounded,
                title: l10n.stremioMoveUp,
                help: 'Addons are asked in this order',
                dim: all.first.id == id,
                // Stays focusable at the end of the list, so the cursor does
                // not vanish after the last move.
                onTap: all.first.id == id
                    ? () {}
                    : () => host._run(
                        () => manager.move(id, -1),
                        l10n.stremioMoved,
                      ),
              ),
              TvSettingsRow(
                icon: Icons.arrow_downward_rounded,
                title: l10n.stremioMoveDown,
                help: 'Addons are asked in this order',
                dim: all.last.id == id,
                // Stays focusable at the end of the list, so the cursor does
                // not vanish after the last move.
                onTap: all.last.id == id
                    ? () {}
                    : () => host._run(
                        () => manager.move(id, 1),
                        l10n.stremioMoved,
                      ),
              ),
              if (addon.configurable)
                TvSettingsRow(
                  icon: Icons.settings_outlined,
                  title: l10n.stremioConfigure,
                  help: 'Opens the settings page of this addon',
                  trailing: const TvSettingsValue(''),
                  onTap: () => host._openConfiguration(addon),
                ),
              TvSettingsRow(
                icon: Icons.edit_outlined,
                title: l10n.stremioUpdateUrl,
                help: l10n.stremioPasteUrl,
                trailing: const TvSettingsValue(''),
                onTap: () => host._configure(addon),
              ),
              TvSettingsRow(
                icon: Icons.delete_outline_rounded,
                title: l10n.remove,
                help: 'Remove ${addon.name}',
                destructive: true,
                onTap: () async {
                  await host._remove(addon);
                  if (context.mounted && manager.byId(id) == null) {
                    Navigator.of(context).pop();
                  }
                },
              ),
              if (homeRows.isNotEmpty) ...[
                TvSettingsHeading(l10n.stremioHomeRows),
                for (final c in homeRows) _homeRow(l10n, addon, c),
              ],
              TvSettingsHeading(l10n.stremioVersion(addon.version)),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 0),
                child: Text(
                  [
                    _StremioSourcesScreenState._capabilities(l10n, addon),
                    if (description.isNotEmpty) description,
                  ].join('\n'),
                  style: AppText.body.copyWith(
                    fontSize: 14.5,
                    height: 1.4,
                    color: const Color(0xFFB2B2BE),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _homeRow(
    AppLocalizations l10n,
    StremioInstallation addon,
    StremioCatalog c,
  ) {
    final shown = addon.isCatalogVisible(c.type, c.id);
    final type = c.type == 'series' ? l10n.srcSeries : l10n.srcMovies;
    return TvSettingsRow(
      icon: Icons.view_carousel_outlined,
      title: '${c.name} · $type',
      help: l10n.stremioHomeRowsHint,
      trailing: TvSettingsSwitch(value: shown),
      onTap: () => host._run(
        () => host._manager.setCatalogVisible(id, c.type, c.id, !shown),
        shown ? l10n.stremioRowHidden : l10n.stremioRowShown,
      ),
    );
  }
}
