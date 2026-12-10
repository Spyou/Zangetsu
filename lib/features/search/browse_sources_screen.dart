import 'browse_sources_screen_tv.dart';
import '../../core/di/injector.dart';
import '../../core/app_mode.dart';
import 'package:flutter/material.dart';

import '../../core/mode/content_mode.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../l10n/l10n.dart';
import '../home/search_screen.dart';
import 'browse_source_screen.dart';
import 'browse_sources_list.dart';
import '../sources/providers_hub_screen.dart';

/// Entry point for browsing installed sources without disturbing Home's
/// active source, reached from Home's header action while Z Mode is on (see
/// `HomeBrowseSourcesAction`) — picking a source pushes the existing
/// [BrowseSourceScreen], same as it did as Search's idle state.
///
/// Kind tabs (Streaming / Manga / Novel) narrow [BrowseSourcesList] to one
/// bucket group; the field above them filters by source name within
/// whichever tab is selected. The search action in the app bar is a
/// different thing entirely — it's content search fanned out across every
/// installed source (see [SearchScreen.forceSources]), the replacement for
/// the all-sources search that left the main Search screen when Z Mode is on.
class BrowseSourcesScreen extends StatefulWidget {
  const BrowseSourcesScreen({super.key});

  @override
  State<BrowseSourcesScreen> createState() => _BrowseSourcesScreenState();
}

class _BrowseSourcesScreenState extends State<BrowseSourcesScreen>
    with SingleTickerProviderStateMixin {
  final _controller = TextEditingController();
  final ValueNotifier<double> _scrollOffset = ValueNotifier<double>(0);
  String _query = '';

  /// Phone-only. On TV this build hands off to [BrowseSourcesScreenTv], which
  /// has its own tabs — creating a second controller here just to dispose it
  /// tore down a ticker whose ancestors were already gone.
  TabController? _tabOrNull;
  TabController get _tab =>
      _tabOrNull ??= TabController(length: 3, vsync: this);

  /// [SourceListKind] and [ContentMode] both split streaming/manga/novel the
  /// same way; this just names the mapping for [SearchScreen.forceMode].
  ContentMode _modeOf(SourceListKind kind) => switch (kind) {
    SourceListKind.streaming => ContentMode.anime,
    SourceListKind.manga => ContentMode.manga,
    SourceListKind.novel => ContentMode.novel,
  };

  void _openProviders() => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const ProvidersHubScreen()));

  @override
  void dispose() {
    _controller.dispose();
    _scrollOffset.dispose();
    _tabOrNull?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // TV gets its own 10-foot layout, the same way SearchScreen hands off to
    // SearchScreenTv. The TV screen and its test came over with the TV work;
    // the hand-off itself never landed, so nothing could reach it.
    if (sl.isRegistered<AppMode>() && sl<AppMode>().isTv) {
      return const BrowseSourcesScreenTv();
    }
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Column(
        children: [
          ValueListenableBuilder<double>(
            valueListenable: _scrollOffset,
            builder: (context, offset, _) => FloatingGlassHeaderBar(
              titleContent: Text(
                context.l10n.sources,
                maxLines: 1,
                style: AppText.headline.copyWith(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                ),
              ),
              scrollProgress: (offset / 48.0).clamp(0.0, 1.0),
              actions: [
                FloatingGlassClusterAction(
                  buttonKey: const ValueKey('browse-sources-providers'),
                  icon: Icons.tune_rounded,
                  iconSize: 20,
                  tooltip: context.l10n.providers,
                  onPressed: _openProviders,
                ),
                FloatingGlassClusterAction(
                  icon: Icons.search_rounded,
                  iconSize: 21,
                  tooltip: context.l10n.search,
                  // forceMode: the tab this was opened from, so the search fans out
                  // over that tab's sources instead of Home's global content mode —
                  // see [SearchScreen.forceMode].
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SearchScreen(
                        forceSources: true,
                        forceMode: _modeOf(SourceListKind.values[_tab.index]),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(16),
              ),
              child: TabBar(
                controller: _tab,
                dividerColor: Colors.transparent,
                dividerHeight: 0,
                indicatorSize: TabBarIndicatorSize.tab,
                indicator: BoxDecoration(
                  color: AppColors.accentSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                labelColor: AppColors.accent,
                unselectedLabelColor: AppColors.textSecondary,
                labelStyle: AppText.body.copyWith(fontWeight: FontWeight.w600),
                overlayColor: WidgetStateProperty.all(Colors.transparent),
                tabs: [
                  Tab(height: 44, text: context.l10n.modeStreaming),
                  Tab(height: 44, text: context.l10n.modeManga),
                  Tab(height: 44, text: context.l10n.modeNovel),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.surface2,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.hairline),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 12),
                  const Icon(
                    Icons.search,
                    size: 20,
                    color: AppColors.textTertiary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      onChanged: (v) => setState(() => _query = v),
                      style: AppText.body.copyWith(
                        color: AppColors.textPrimary,
                      ),
                      cursorColor: AppColors.accent,
                      decoration: InputDecoration(
                        hintText: context.l10n.searchSources,
                        hintStyle: AppText.body.copyWith(
                          color: AppColors.textTertiary,
                        ),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 15,
                        ),
                      ),
                    ),
                  ),
                  if (_query.isNotEmpty)
                    IconButton(
                      icon: const Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: AppColors.textTertiary,
                      ),
                      tooltip: context.l10n.clear,
                      onPressed: () => setState(() {
                        _controller.clear();
                        _query = '';
                      }),
                    )
                  else
                    const SizedBox(width: 12),
                ],
              ),
            ),
          ),
          Expanded(
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification.metrics.axis == Axis.vertical) {
                  final next = notification.metrics.pixels.clamp(0.0, 120.0);
                  if (next != _scrollOffset.value) {
                    _scrollOffset.value = next;
                  }
                }
                return false;
              },
              child: Stack(
                children: [
                  TabBarView(
                    controller: _tab,
                    children: [
                      for (final k in SourceListKind.values)
                        BrowseSourcesList(
                          kind: k,
                          query: _query,
                          onBrowse: (id, name) => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  BrowseSourceScreen(sourceId: id, title: name),
                            ),
                          ),
                        ),
                    ],
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: ValueListenableBuilder<double>(
                      valueListenable: _scrollOffset,
                      builder: (context, offset, _) => FloatingGlassTopScrim(
                        scrollProgress: (offset / 48.0).clamp(0.0, 1.0),
                        height: 18,
                        featherOnly: true,
                        color: AppColors.bg,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
