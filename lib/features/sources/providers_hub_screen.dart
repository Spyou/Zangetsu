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
import '../../core/tv/tv_back_button.dart';
import '../../core/tv/tv_list_focusable.dart';
import 'aniyomi_sources_screen.dart';
import 'cloudstream_sources_screen.dart';
import 'stremio_sources_screen.dart';
import 'lnreader_sources_screen.dart';
import 'mangayomi_sources_screen.dart';
import 'mihon_sources_screen.dart';
import 'nuvio_sources_screen.dart';
import 'provider_updates.dart';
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
    return sl<AppMode>().isTv ? const _HubTvView() : _HubPhoneView(open: _open);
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

class _HubTvView extends StatefulWidget {
  const _HubTvView();

  @override
  State<_HubTvView> createState() => _HubTvViewState();
}

class _HubTvViewState extends State<_HubTvView> {
  Future<void> _open(Widget screen) async {
    await Navigator.push(
      context,
      SettingsContainerExpandRoute(builder: (_) => screen),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final mangayomi = sl.isRegistered<MangayomiManager>()
        ? sl<MangayomiManager>()
        : null;
    // Same live-count listenables as the phone hub so install/enable on an
    // ecosystem screen is reflected when the user returns (and while this
    // route is still under the stack).
    return ListenableBuilder(
      listenable: Listenable.merge([
        sl<CloudStreamManager>(),
        sl<AniyomiManager>(),
        sl<MihonManager>(),
        if (mangayomi != null) mangayomi,
        if (sl.isRegistered<StremioManager>()) sl<StremioManager>(),
      ]),
      builder: (context, _) => _body(context, mangayomi),
    );
  }

  Widget _body(BuildContext context, MangayomiManager? mangayomi) {
    final zangetsuCount = sl<ProviderRegistry>().getAll().length;
    final showCs = Platform.isAndroid;
    final showAniyomi = Platform.isAndroid;
    final mangayomiCount = mangayomi?.installed.length ?? 0;
    var autofocusAssigned = false;

    Widget row({
      required IconData icon,
      required String title,
      required String subtitle,
      required Color tint,
      required VoidCallback onTap,
    }) {
      final autofocus = !autofocusAssigned;
      autofocusAssigned = true;
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TvListFocusable(
          autofocus: autofocus,
          semanticLabel: title,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: tint.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: tint, size: 22),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, style: AppText.headline),
                      const SizedBox(height: 3),
                      Text(subtitle, style: AppText.caption),
                    ],
                  ),
                ),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: AppColors.textTertiary,
                  size: 22,
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Header (Back) and list are separate traversal groups so D-pad up from
    // the first ecosystem row lands on Back — not a stray focusable in the
    // title row — and down from Back enters the list at the autofocused row.
    // Mihon / LNReader stay phone-only (those screens have no TV branch).
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FocusTraversalGroup(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 48, 16),
                child: Row(
                  children: [
                    const TvBackButton(),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        context.l10n.providers,
                        style: AppText.largeTitle,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: FocusTraversalGroup(
                child: ListView(
                  // Clip to the list's own box: the page is a little taller than
                  // the TV screen, so it scrolls, and unclipped rows slid over the
                  // header and hid Back and the title. The top/side padding
                  // leaves room for the focus ring instead.
                  padding: const EdgeInsets.fromLTRB(40, 12, 40, 48),
                  children: [
                    if (mangayomi != null)
                      row(
                        icon: Icons.extension_rounded,
                        title: 'Mangayomi',
                        subtitle: '$mangayomiCount installed',
                        tint: const Color(0xFF8B9CF6),
                        onTap: () => _open(const MangayomiSourcesScreen()),
                      ),
                    row(
                      icon: Icons.dns_rounded,
                      title: context.l10n.zangetsuProviders,
                      subtitle: '$zangetsuCount installed',
                      tint: AppColors.accent,
                      onTap: () => _open(const ZangetsuSourcesScreen()),
                    ),
                    if (sl.isRegistered<NuvioManager>())
                      row(
                        icon: Icons.extension_outlined,
                        title: context.l10n.nuvioPluginsTitle,
                        subtitle: context.l10n.nuvioScraperCount(
                          sl<NuvioManager>().scrapers.length,
                        ),
                        tint: AppColors.accent,
                        onTap: () => _open(const NuvioSourcesScreen()),
                      ),
                    if (sl.isRegistered<StremioManager>())
                      row(
                        icon: Icons.movie_filter_outlined,
                        title: 'Stremio',
                        subtitle:
                            '${sl<StremioManager>().installations.length} addons',
                        tint: const Color(0xFFA78BFA),
                        onTap: () => _open(const StremioSourcesScreen()),
                      ),
                    if (showCs)
                      row(
                        icon: Icons.extension_outlined,
                        title: context.l10n.cloudStream,
                        subtitle: _csSubtitle(),
                        tint: _csBlue,
                        onTap: () => _open(const CloudStreamSourcesScreen()),
                      ),
                    if (showAniyomi)
                      row(
                        icon: Icons.movie_filter_outlined,
                        title: context.l10n.aniyomi,
                        subtitle: _aniyomiSubtitle(),
                        tint: _aniGreen,
                        onTap: () => _open(const AniyomiSourcesScreen()),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
