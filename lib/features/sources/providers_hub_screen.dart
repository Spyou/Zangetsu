import 'dart:io';

import 'package:flutter/material.dart';
import '../../core/ui/settings_widgets.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/lnreader/lnreader_manager.dart';
import '../../core/mangayomi/mangayomi_manager.dart';
import '../../core/mihon/mihon_manager.dart';
import '../../core/models/provider_info.dart';
import '../../core/provider/cloudstream_provider.dart';
import '../../core/provider/provider_manager.dart';
import '../../core/provider/provider_registry.dart';
import '../../core/stremio/stremio_manager.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/nuvio/nuvio_manager.dart';
import '../../core/nuvio/nuvio_provider.dart';
import '../../core/provider/provider_repo_registry.dart';
import '../../core/state/active_source_cubit.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_back_button.dart';
import '../../core/tv/tv_list_focusable.dart';
import '../../core/ui/source_switcher.dart';
import 'aniyomi_sources_screen.dart';
import 'bloc/sources_state.dart';
import 'cloudstream_sources_screen.dart';
import 'stremio_sources_screen.dart';
import 'lnreader_sources_screen.dart';
import 'mangayomi_sources_screen.dart';
import 'mihon_sources_screen.dart';
import 'nuvio_sources_screen.dart';
import 'zangetsu_sources_screen.dart';
import '../../l10n/l10n.dart';

const Widget _kChevron = Icon(
  Icons.chevron_right_rounded,
  color: AppColors.textTertiary,
  size: 22,
);

// CloudStream/Aniyomi don't have a dedicated brand color in AppColors, so we
// keep small local tints here — same "@ ~15%" recipe as AppColors.accentSoft.
const _csBlue = Color(0xFF4D9DFF);
const _aniGreen = Color(0xFF4DD68C);

/// Providers hub — lists the three provider ecosystems (Zangetsu always,
/// CloudStream/Aniyomi on Android only), each row pushing its dedicated
/// ecosystem screen (Tasks 1-3). Stateful only so counts refresh when the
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
  Future<void> _open(Widget screen) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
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

  @override
  Widget build(BuildContext context) {
    final mangayomi = sl.isRegistered<MangayomiManager>()
        ? sl<MangayomiManager>()
        : null;
    // Recompute the counts live when a source is installed / enabled / updated
    // while the hub is open (CS + Aniyomi managers are ChangeNotifiers). The
    // Zangetsu registry isn't a Listenable, but it can only be mutated from its
    // own screen, so its count refreshes on navigation back here anyway.
    return ListenableBuilder(
      listenable: Listenable.merge([
        sl<CloudStreamManager>(),
        sl<AniyomiManager>(),
        sl<MihonManager>(),
        if (mangayomi != null) mangayomi,
        if (sl.isRegistered<StremioManager>()) sl<StremioManager>(),
        if (sl.isRegistered<NuvioManager>()) sl<NuvioManager>(),
      ]),
      builder: (context, _) => _body(context, mangayomi),
    );
  }

  Widget _body(BuildContext context, MangayomiManager? mangayomi) {
    final zangetsuCount = sl<ProviderRegistry>().getAll().length;
    final showCs = Platform.isAndroid;
    final showAniyomi = Platform.isAndroid;
    // Mihon (manga extensions) boot-loads the same way Aniyomi does — the
    // load step is Android-only (M7) — so the row is gated identically.
    final showMihon = Platform.isAndroid;
    // LNReader (novel sources) is a JS provider, same as Zangetsu — no
    // platform gate needed. Gated on registration instead, so a minimal-GetIt
    // test that never registers LnReaderManager doesn't crash reading it,
    // same purpose the Mihon platform check serves.
    final showLnReader = sl.isRegistered<LnReaderManager>();

    final csGroups = sl<CloudStreamManager>().repoGroups;
    final csInstalled = csGroups.fold<int>(0, (s, g) => s + g.sources.length);
    final csRepos = csGroups.length;
    final aniCount = sl<AniyomiManager>().all.length;
    final mihonCount = sl<MihonManager>().all.length;
    final lnrCount = showLnReader
        ? sl<LnReaderManager>().installedSources.length
        : 0;
    final mangayomiCount = mangayomi?.installed.length ?? 0;

    // Read-only pending-update counts. Zangetsu reuses SourcesState's own
    // installed-vs-manifest comparison (same result the Zangetsu screen shows);
    // CS/Aniyomi/Mihon expose an aggregate updateCount. Nothing is fetched or
    // mutated.
    final zUpdates = SourcesState(
      installed: sl<ProviderRegistry>().getAll(),
      repos: sl<ProviderReposRegistry>().getAll(),
    ).updatableKeys.length;
    final csUpdates = showCs ? sl<CloudStreamManager>().updateCount : 0;
    final aniUpdates = showAniyomi ? sl<AniyomiManager>().updateCount : 0;
    final mihonUpdates = showMihon ? sl<MihonManager>().updateCount : 0;
    final totalUpdates = zUpdates + csUpdates + aniUpdates + mihonUpdates;

    final total =
        zangetsuCount +
        (showCs ? csInstalled : 0) +
        (showAniyomi ? aniCount : 0) +
        (showMihon ? mihonCount : 0) +
        (showLnReader ? lnrCount : 0) +
        mangayomiCount;
    final ecoCount =
        1 + (showCs ? 1 : 0) + (showAniyomi ? 1 : 0) + (showMihon ? 1 : 0);

    final activeId = sl<ActiveSourceCubit>().state;
    final activeName = activeId.isEmpty
        ? context.l10n.subtitleOutlineNone
        : _activeSourceLabel(activeId);
    final activeIsCs = activeId.startsWith('cs:');
    final activeIsAni = activeId.startsWith('ani:');
    final activeIsMihon = activeId.startsWith('mihon:');
    final activeIsLnReader = activeId.startsWith('lnr:');
    final activeIsMangayomi = activeId.startsWith('mg:');
    final activeIsZangetsu =
        activeId.isNotEmpty &&
        !activeIsCs &&
        !activeIsAni &&
        !activeIsMihon &&
        !activeIsMangayomi;

    // Manga/novel sources are also Zangetsu JS providers under the hood, but
    // get their own hub entry (Task E3) so reading sources read as visibly
    // separate from streaming. sourceTypeOf is the app's one ProviderType
    // resolver (core/ui/source_switcher.dart) — reused rather than
    // re-deriving a manga/novel check here.
    bool isReadingType(ProviderType t) =>
        t == ProviderType.manga || t == ProviderType.novel;
    // Still needed after the Zangetsu reading row was dropped: a JS reading
    // source can still be installed and active, and the Zangetsu STREAMING row
    // must not light up as ACTIVE when it is.
    final activeIsReading =
        activeIsZangetsu && isReadingType(sourceTypeOf(activeId));

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: settingsAppBar(context.l10n.providers),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
        children: [
          _HubHeader(
            total: total,
            // +1 for the always-shown Manga & Novel row — not a separate
            // ecosystem count (ecoCount itself is untouched, still just
            // Zangetsu/CS/Aniyomi/Mihon), just the header copy matching
            // what's on screen.
            ecoCount: ecoCount + (mangayomi == null ? 0 : 1),
            activeName: activeName,
            totalUpdates: totalUpdates,
          ),
          const SizedBox(height: 24),
          if (mangayomi != null) ...[
            const _SectionLabel('ALL'),
            const SizedBox(height: 12),
            _EcoRow(
              icon: Icons.extension_rounded,
              title: 'Mangayomi',
              desc: 'Streaming, manga, and novel sources',
              info:
                  '$mangayomiCount sources · ${mangayomi.repositories.length} repos',
              active: activeIsMangayomi,
              updateCount: mangayomi.updateCount,
              onTap: () => open(const MangayomiSourcesScreen()),
            ),
            const SizedBox(height: 28),
          ],
          const _SectionLabel('STREAMING'),
          const SizedBox(height: 12),
          _EcoRow(
            icon: Icons.dns_rounded,
            title: context.l10n.zangetsu,
            desc: 'Built-in JS providers',
            info: '$zangetsuCount sources',
            // Reading sources are Zangetsu providers too (activeIsZangetsu
            // alone doesn't distinguish), so exclude them here — the Manga &
            // Novel row owns the badge when a reading source is active. When
            // the active source is anime/movie, activeIsReading is false and
            // this is byte-identical to plain activeIsZangetsu, as before.
            active: activeIsZangetsu && !activeIsReading,
            updateCount: zUpdates,
            onTap: () => open(const ZangetsuSourcesScreen()),
          ),
          if (sl.isRegistered<StremioManager>()) ...[
            const SizedBox(height: 12),
            _EcoRow(
              icon: Icons.movie_filter_outlined,
              title: 'Stremio',
              desc: 'Addon catalogues, links and subtitles',
              info:
                  '${sl<StremioManager>().installations.length} addon'
                  '${sl<StremioManager>().installations.length == 1 ? '' : 's'}',
              active: activeId == stremioSourceId,
              updateCount: 0,
              onTap: () => open(const StremioSourcesScreen()),
            ),
          ],
          if (sl.isRegistered<NuvioManager>()) ...[
            const SizedBox(height: 12),
            _EcoRow(
              icon: Icons.bolt_rounded,
              title: context.l10n.nuvioPlugins,
              desc: context.l10n.nuvioPluginsDesc,
              info: context.l10n.nuvioScraperCount(
                sl<NuvioManager>().scrapers.where((s) => s.enabled).length,
                sl<NuvioManager>().scrapers.length,
              ),
              badge: context.l10n.nuvioBetaBadge,
              active: activeId == nuvioSourceId ||
                  activeId.startsWith(nuvioScraperPrefix) ||
                  activeId.startsWith(nuvioRepoPrefix) ||
                  (sl<NuvioManager>().globalEnabled &&
                      sl<NuvioManager>().enabledScrapers.isNotEmpty),
              updateCount: 0,
              onTap: () => open(const NuvioSourcesScreen()),
            ),
          ],
          if (showCs) ...[
            const SizedBox(height: 12),
            _EcoRow(
              icon: Icons.extension_outlined,
              title: context.l10n.cloudStream,
              desc: 'CloudStream extensions',
              info:
                  '$csInstalled sources · $csRepos repo${csRepos == 1 ? '' : 's'}',
              active: activeIsCs,
              updateCount: csUpdates,
              onTap: () => open(const CloudStreamSourcesScreen()),
            ),
          ],
          if (showAniyomi) ...[
            const SizedBox(height: 12),
            _EcoRow(
              icon: Icons.movie_filter_outlined,
              title: context.l10n.aniyomi,
              desc: 'Aniyomi extensions',
              info: '$aniCount sources',
              active: activeIsAni,
              updateCount: aniUpdates,
              onTap: () => open(const AniyomiSourcesScreen()),
            ),
          ],
          // Reading ecosystems live under their own header so a manga/novel
          // source never reads as a streaming one. Mihon (manga) and LNReader
          // (novel) sit side by side here — the Zangetsu reading row was
          // dropped because those JS sources are search-only (no
          // popular/latest), which left Home with nothing to render.
          //
          // Guarded on showMihon || showLnReader: Mihon is Android-only and
          // LNReader is gated on registration (see showLnReader above), so
          // the header only renders when at least one row will follow it —
          // otherwise off-Android it would show as a header with no rows.
          if (showMihon || showLnReader) ...[
            const SizedBox(height: 28),
            const _SectionLabel('MANGA & NOVEL'),
            const SizedBox(height: 12),
            if (showMihon)
              _EcoRow(
                icon: Icons.menu_book_outlined,
                title: context.l10n.mihon,
                desc: 'Mihon manga extensions',
                info: '$mihonCount sources',
                active: activeIsMihon,
                updateCount: mihonUpdates,
                onTap: () => open(const MihonSourcesScreen()),
              ),
            if (showMihon && showLnReader) const SizedBox(height: 12),
            if (showLnReader)
              _EcoRow(
                icon: Icons.auto_stories_outlined,
                title: context.l10n.lnreader,
                desc: 'Novel sources',
                info: '$lnrCount sources',
                active: activeIsLnReader,
                updateCount: 0,
                onTap: () => open(const LnReaderSourcesScreen()),
              ),
          ],
        ],
      ),
    );
  }
}

/// Small all-caps label that groups the ecosystem rows into Streaming vs
/// Manga & Novel. Uses the same [AppText.overline] the tracker sheet's section
/// labels use, so the hub matches the rest of the app.
class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.only(start: 4),
    child: Text(text, style: AppText.overline),
  );
}

/// Resolves an active-source id to its display name, mirroring the Settings
/// screen's `_activeLabel` (cs:/ani: prefixes route to their managers).
String _activeSourceLabel(String id) {
  if (id.startsWith('cs:')) {
    return sl<CloudStreamManager>().get(id)?.displayName ?? id;
  }
  if (id.startsWith('ani:')) {
    return sl<AniyomiManager>().get(id)?.displayName ?? id;
  }
  if (id.startsWith('mihon:')) {
    return sl<MihonManager>().get(id)?.displayName ?? id;
  }
  if (id.startsWith('lnr:')) {
    return sl.isRegistered<LnReaderManager>()
        ? (sl<LnReaderManager>().metaFor(id.substring(4))?.name ?? id)
        : id;
  }
  if (id == nuvioSourceId ||
      id.startsWith(nuvioScraperPrefix) ||
      id.startsWith(nuvioRepoPrefix)) {
    final mgr = sl.isRegistered<NuvioManager>() ? sl<NuvioManager>() : null;
    if (mgr != null && id.startsWith(nuvioRepoPrefix)) {
      return mgr.repoById(id.substring(nuvioRepoPrefix.length))?.name ?? id;
    }
    if (mgr != null && id.startsWith(nuvioScraperPrefix)) {
      return mgr.scraperByUid(id.substring(nuvioScraperPrefix.length))?.name ??
          id;
    }
    return 'Nuvio Plugins';
  }
  final e = sl<ProviderRegistry>().entryFor(id);
  if (e == null) return id;
  return e.displayName.isNotEmpty ? e.displayName : e.name;
}

/// Branded header — the app logo, the total source count and the currently
/// active source, so the screen opens with identity and real information.
class _HubHeader extends StatelessWidget {
  const _HubHeader({
    required this.total,
    required this.ecoCount,
    required this.activeName,
    required this.totalUpdates,
  });

  final int total;
  final int ecoCount;
  final String activeName;
  final int totalUpdates;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 54,
          height: 54,
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: AppColors.surface2,
            borderRadius: BorderRadius.circular(15),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.asset('assets/icon/app_icon.png', fit: BoxFit.cover),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$total sources ready',
                style: AppText.headline.copyWith(fontSize: 18),
              ),
              const SizedBox(height: 3),
              Text(
                '$ecoCount ecosystems · Active: $activeName',
                style: AppText.caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (totalUpdates > 0) ...[
                const SizedBox(height: 7),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.download_rounded,
                      color: AppColors.accent,
                      size: 15,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '$totalUpdates update${totalUpdates == 1 ? '' : 's'} available',
                      style: AppText.caption.copyWith(
                        color: AppColors.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// One ecosystem row — monochrome icon tile, title with an optional "Active"
/// tag, a description and a source/repo count line that gains an accent
/// "· N updates" note when that ecosystem has pending updates.
class _EcoRow extends StatelessWidget {
  const _EcoRow({
    required this.icon,
    required this.title,
    required this.desc,
    required this.info,
    required this.active,
    required this.updateCount,
    required this.onTap,
    this.badge,
  });

  final IconData icon;
  final String title;
  final String desc;
  final String info;
  final bool active;
  final int updateCount;
  final VoidCallback onTap;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.surface2,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: AppColors.textSecondary, size: 24),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            style: AppText.headline,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (badge != null) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.accent.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: AppColors.accent.withValues(alpha: 0.35),
                              ),
                            ),
                            child: Text(
                              badge!,
                              style: AppText.overline.copyWith(
                                color: AppColors.accent,
                                fontWeight: FontWeight.w700,
                                fontSize: 10,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ],
                        if (active) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.accent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'ACTIVE',
                              style: AppText.overline.copyWith(
                                color: AppColors.accent,
                                fontWeight: FontWeight.w700,
                                fontSize: 10,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(desc, style: AppText.caption),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            info,
                            style: AppText.caption.copyWith(
                              color: AppColors.textTertiary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (updateCount > 0)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(start: 6),
                            child: Text(
                              '· $updateCount update${updateCount == 1 ? '' : 's'}',
                              style: AppText.caption.copyWith(
                                color: AppColors.accent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              _kChevron,
            ],
          ),
        ),
      ),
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
    await Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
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
        if (sl.isRegistered<NuvioManager>()) sl<NuvioManager>(),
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
      String? badge,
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
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              style: AppText.headline,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (badge != null) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: AppColors.accent.withValues(
                                    alpha: 0.35,
                                  ),
                                ),
                              ),
                              child: Text(
                                badge,
                                style: AppText.overline.copyWith(
                                  color: AppColors.accent,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 10,
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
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
                    if (sl.isRegistered<StremioManager>())
                      row(
                        icon: Icons.movie_filter_outlined,
                        title: 'Stremio',
                        subtitle:
                            '${sl<StremioManager>().installations.length} addons',
                        tint: const Color(0xFFA78BFA),
                        onTap: () => _open(const StremioSourcesScreen()),
                      ),
                    if (sl.isRegistered<NuvioManager>())
                      row(
                        icon: Icons.bolt_rounded,
                        title: context.l10n.nuvioPlugins,
                        subtitle: context.l10n.nuvioScraperCount(
                          sl<NuvioManager>().scrapers
                              .where((s) => s.enabled)
                              .length,
                          sl<NuvioManager>().scrapers.length,
                        ),
                        tint: AppColors.accent,
                        badge: context.l10n.nuvioBetaBadge,
                        onTap: () => _open(const NuvioSourcesScreen()),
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
