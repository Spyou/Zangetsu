import 'dart:io';

import 'package:flutter/material.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/global_messenger.dart';
import '../../core/ui/settings_widgets.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/lnreader/lnreader_manager.dart';
import '../../core/mangayomi/mangayomi_manager.dart';
import '../../core/mihon/mihon_manager.dart';
import '../../core/nuvio/nuvio_manager.dart';
import '../../core/provider/cloudstream_provider.dart';
import '../../core/provider/provider_manager.dart';
import '../../core/provider/provider_registry.dart';
import '../../core/stremio/stremio_manager.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_settings_panel.dart';
import '../../core/tv/tv_two_panels.dart';
import 'aniyomi_sources_screen.dart';
import 'cloudstream_sources_screen.dart';
import 'stremio_sources_screen.dart';
import 'lnreader_sources_screen.dart';
import 'mangayomi_sources_screen.dart';
import 'mihon_sources_screen.dart';
import 'nuvio_sources_screen.dart';
import 'provider_updates.dart';
import 'tv_source_widgets.dart';
import 'zangetsu_sources_screen.dart';
import '../../l10n/l10n.dart';
import 'package:watch_app/features/settings/settings_route.dart';

// CloudStream/Aniyomi don't have a dedicated brand color in AppColors, so we
// keep small local tints here — same "@ ~15%" recipe as AppColors.accentSoft.
const _csBlue = Color(0xFF4D9DFF);
const _aniGreen = Color(0xFF4DD68C);

/// Providers hub — every provider ecosystem, each opening its own screen. Stateful only so counts refresh when the
/// user returns from an ecosystem screen (install/remove there is reflected
/// here without re-entering the hub).
///
/// Reached via `SourcesScreen` (Settings → Providers), on both phone and TV.
class ProvidersHubScreen extends StatefulWidget {
  const ProvidersHubScreen({super.key});

  @override
  State<ProvidersHubScreen> createState() => _ProvidersHubScreenState();
}

class _ProvidersHubScreenState extends State<ProvidersHubScreen> {
  @override
  void initState() {
    super.initState();
    // The page shows right away; the counts follow as each check ends.
    if (!sl<AppMode>().isTv) checkProviderUpdates();
  }

  Future<void> _open(Widget screen) async {
    await Navigator.push(
      context,
      SettingsContainerExpandRoute(builder: (_) => screen),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return sl<AppMode>().isTv
        ? _HubTvView(open: _open)
        : _HubPhoneView(open: _open);
  }
}

// ---------------------------------------------------------------------------
// Phone
// ---------------------------------------------------------------------------

class _HubPhoneView extends StatelessWidget {
  const _HubPhoneView({required this.open});
  final void Function(Widget screen) open;

  // Recounts when something is installed, enabled or updated while the page is
  // open. The Zangetsu registry can't be listened to, but only its own screen
  // and Update all change it, and both rebuild this.
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      providerUpdateProgress,
      sl<CloudStreamManager>(),
      sl<AniyomiManager>(),
      sl<MihonManager>(),
      if (sl.isRegistered<LnReaderManager>()) sl<LnReaderManager>(),
      if (sl.isRegistered<NuvioManager>()) sl<NuvioManager>(),
      if (sl.isRegistered<MangayomiManager>()) sl<MangayomiManager>(),
      if (sl.isRegistered<StremioManager>()) sl<StremioManager>(),
    ]),
    builder: (context, _) => _body(context),
  );

  Widget _body(BuildContext context) {
    final l10n = context.l10n;
    final updates = pendingProviderUpdates();
    final progress = providerUpdateProgress.value;

    String count(int n) => switch (n) {
      0 => l10n.srcNoSourcesYet,
      1 => l10n.srcOneSource,
      _ => l10n.sourcesCount(n),
    };
    final addons = sl.isRegistered<StremioManager>()
        ? sl<StremioManager>().installations.length
        : 0;

    var total = 0;
    Widget row(
      String name,
      String logo,
      Widget screen, {
      int? sources,
      String? detail,
      SourceProvider? provider,
    }) {
      total += sources ?? 0;
      final waiting = updates.where((u) => u.provider == provider).length;
      final action = provider == null
          ? null
          : progress?.provider == provider
          ? l10n.srcLeft(progress!.left)
          : progress?.waiting.contains(provider) ?? false
          ? l10n.srcWaiting
          : waiting > 0
          ? '${l10n.update} $waiting'
          : null;
      return SettingsTile(
        key: ValueKey(name),
        icon: Icons.extension_rounded,
        leading: _ProviderLogo(logo),
        title: name,
        subtitle: detail ?? count(sources ?? 0),
        onTap: () => open(screen),
        trailing: action == null
            ? null
            : ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 132),
                child: _ActionButton(
                  label: action,
                  onPressed: progress == null ? () => _update(provider) : null,
                ),
              ),
      );
    }

    // CloudStream, Aniyomi and Mihon extensions only run on Android.
    final android = Platform.isAndroid;
    final sections = [
      (
        l10n.modeStreaming,
        [
          row(
            l10n.zangetsu,
            'zangetsu',
            const ZangetsuSourcesScreen(),
            sources: sl<ProviderRegistry>().getAll().length,
            provider: SourceProvider.zangetsu,
          ),
          if (android) ...[
            row(
              l10n.cloudStream,
              'cloudstream',
              const CloudStreamSourcesScreen(),
              sources: sl<CloudStreamManager>().repoGroups.fold<int>(
                0,
                (n, g) => n + g.sources.length,
              ),
              provider: SourceProvider.cloudStream,
            ),
            row(
              l10n.aniyomi,
              'aniyomi',
              const AniyomiSourcesScreen(),
              sources: sl<AniyomiManager>().all.length,
              provider: SourceProvider.aniyomi,
            ),
          ],
          if (sl.isRegistered<StremioManager>())
            row(
              'Stremio',
              'stremio',
              const StremioSourcesScreen(),
              detail: addons == 0
                  ? l10n.srcNoAddonsYet
                  : l10n.srcAddonCount(addons),
            ),
          if (sl.isRegistered<NuvioManager>())
            row(
              l10n.nuvioPluginsTitle,
              'nuvio',
              const NuvioSourcesScreen(),
              detail: l10n.nuvioScraperCount(
                sl<NuvioManager>().scrapers.length,
              ),
            ),
        ],
      ),
      (
        l10n.srcGroupReading,
        [
          if (android)
            row(
              l10n.mihon,
              'mihon',
              const MihonSourcesScreen(),
              sources: sl<MihonManager>().all.length,
              provider: SourceProvider.mihon,
            ),
          if (sl.isRegistered<LnReaderManager>())
            row(
              l10n.lnreader,
              'lnreader',
              const LnReaderSourcesScreen(),
              sources: sl<LnReaderManager>().installedSources.length,
            ),
        ],
      ),
      (
        l10n.srcGroupUniversal,
        [
          if (sl.isRegistered<MangayomiManager>())
            row(
              'Mangayomi',
              'mangayomi',
              const MangayomiSourcesScreen(),
              sources: sl<MangayomiManager>().installed.length,
              provider: SourceProvider.mangayomi,
            ),
        ],
      ),
    ].where((s) => s.$2.isNotEmpty).toList();

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: floatingGlassPageAppBar(
        AppBar(
          // The bar's height is fixed, so its text can only grow a little.
          title: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.1,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.providers,
                        style: AppText.barTitle.copyWith(height: 1.2),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        count(total),
                        style: AppText.caption.copyWith(
                          height: 1.2,
                          color: AppColors.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (progress != null || updates.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 180),
                    child: _ActionButton(
                      height: 40,
                      label: progress != null
                          ? l10n.srcProgress(progress.at, progress.of)
                          : l10n.srcUpdateAllCount(updates.length),
                      onPressed: progress == null ? _update : null,
                    ),
                  ),
                const SizedBox(width: 4),
              ],
            ),
          ),
        ),
      ),
      body: ListView(
        padding: EdgeInsets.only(
          top: 10,
          bottom: 24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          for (final (i, (title, rows)) in sections.indexed) ...[
            SettingsSectionLabel(title, first: i == 0),
            SettingsCard(children: rows),
          ],
        ],
      ),
    );
  }

  Future<void> _update([SourceProvider? only]) async {
    final result = await updateProviders(only);
    if (result == null) return;
    final (:updated, :failed) = result;
    showGlobalSnack(
      [
        if (updated > 0 || failed == 0) globalL10n.srcSourcesUpdated(updated),
        if (failed > 0) globalL10n.srcSourcesNotUpdated(failed),
      ].join(', '),
    );
  }
}

class _ProviderLogo extends StatelessWidget {
  const _ProviderLogo(this.name);

  /// File name in assets/icon/providers.
  final String name;

  @override
  Widget build(BuildContext context) {
    // The others are shapes, so they sit on a dark circle instead.
    final round = const {
      'aniyomi',
      'mihon',
      'lnreader',
      'mangayomi',
    }.contains(name);
    return Container(
      width: 40,
      height: 40,
      padding: EdgeInsets.all(round ? 0 : 7),
      decoration: BoxDecoration(
        color: round ? null : AppColors.bg,
        shape: BoxShape.circle,
      ),
      child: Image.asset(
        'assets/icon/providers/$name.png',
        cacheWidth: 160,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
      ),
    );
  }
}

/// Update, in the theme's colour. Without [onPressed] it is only a status, and
/// a tap on it does nothing.
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.label,
    required this.onPressed,
    this.height = 34,
  });

  final String label;
  final VoidCallback? onPressed;
  final double height;

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accent;
    final onAccent =
        ThemeData.estimateBrightnessForColor(accent) == Brightness.dark
        ? Colors.white
        : Colors.black;
    return FilledButton(
      onPressed: onPressed,
      style:
          FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: onAccent,
            disabledBackgroundColor: Color.alphaBlend(
              accent.withValues(alpha: 0.2),
              Colors.black54,
            ),
            disabledForegroundColor: Colors.white,
            elevation: 0,
            minimumSize: Size(0, height),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: AppText.button.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ).copyWith(
            // Pressing squares it off a little.
            shape: WidgetStateProperty.resolveWith(
              (states) => RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  states.contains(WidgetState.pressed) ? 10 : height / 2,
                ),
              ),
            ),
          ),
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}

String _csSubtitle() {
  final groups = sl<CloudStreamManager>().repoGroups;
  final installed = groups.fold<int>(0, (sum, g) => sum + g.sources.length);
  return '$installed installed · ${groups.length} repo${groups.length == 1 ? '' : 's'}';
}

String _aniyomiSubtitle() {
  final installed = sl<AniyomiManager>().all.length;
  return '$installed installed';
}

// ---------------------------------------------------------------------------
// TV
// ---------------------------------------------------------------------------

/// The provider types TV can use, one row each. Shown in Settings → Sources
/// and on the TV hub. Mihon and LNReader stay phone-only.
class TvProviderRows extends StatelessWidget {
  const TvProviderRows({super.key, required this.open});

  final Future<void> Function(Widget screen) open;

  @override
  Widget build(BuildContext context) {
    final mangayomi = sl.isRegistered<MangayomiManager>()
        ? sl<MangayomiManager>()
        : null;
    final nuvio = sl.isRegistered<NuvioManager>() ? sl<NuvioManager>() : null;
    final stremio = sl.isRegistered<StremioManager>()
        ? sl<StremioManager>()
        : null;
    Widget row(
      IconData icon,
      Color tint,
      String title,
      String detail,
      Widget screen,
    ) => TvSettingsRow(
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: tint.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: tint, size: 20),
      ),
      title: title,
      detail: detail,
      height: 56,
      help: 'Add, update and remove sources, or turn them on and off',
      trailing: const TvSettingsValue(''),
      onTap: () => open(screen),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([
        sl<CloudStreamManager>(),
        sl<AniyomiManager>(),
        ?mangayomi,
        ?nuvio,
        ?stremio,
      ]),
      builder: (context, _) => Column(
        children: [
          if (mangayomi != null)
            row(
              Icons.extension_rounded,
              const Color(0xFF8B9CF6),
              'Mangayomi',
              '${mangayomi.installed.length} installed',
              const MangayomiSourcesScreen(),
            ),
          row(
            Icons.dns_rounded,
            AppColors.accent,
            context.l10n.zangetsuProviders,
            '${sl<ProviderRegistry>().getAll().length} installed',
            const ZangetsuSourcesScreen(),
          ),
          if (nuvio != null)
            row(
              Icons.extension_outlined,
              AppColors.accent,
              context.l10n.nuvioPluginsTitle,
              context.l10n.nuvioScraperCount(nuvio.scrapers.length),
              const NuvioSourcesScreen(),
            ),
          if (stremio != null)
            row(
              Icons.movie_filter_outlined,
              const Color(0xFFA78BFA),
              'Stremio',
              '${stremio.installations.length} addons',
              const StremioSourcesScreen(),
            ),
          if (Platform.isAndroid) ...[
            row(
              Icons.extension_outlined,
              _csBlue,
              context.l10n.cloudStream,
              _csSubtitle(),
              const CloudStreamSourcesScreen(),
            ),
            row(
              Icons.movie_filter_outlined,
              _aniGreen,
              context.l10n.aniyomi,
              _aniyomiSubtitle(),
              const AniyomiSourcesScreen(),
            ),
          ],
        ],
      ),
    );
  }
}

/// The provider types on their own, for the "add a source" buttons outside
/// Settings.
class _HubTvView extends StatelessWidget {
  const _HubTvView({required this.open});

  final Future<void> Function(Widget screen) open;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.bg,
    body: TvSourcesInset(
      child: Center(
        child: TvPanelBox(
          width: 660,
          child: TvSettingsPanelPage(
            title: context.l10n.providers,
            body: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 14),
              child: TvProviderRows(open: open),
            ),
          ),
        ),
      ),
    ),
  );
}
