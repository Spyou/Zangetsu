import 'locked_sources_banner.dart';
import 'package:flutter/material.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/i18n/source_languages.dart';
import '../../core/mangayomi/mangayomi_manager.dart';
import '../../core/prefs/source_lang_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_action_chip.dart';
import '../../core/tv/tv_back_button.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/tv/tv_list_focusable.dart';
import '../../core/tv/tv_row_list_nav.dart';
import '../../core/tv/tv_text_field.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/source_icon_tile.dart';
import '../../core/ui/states.dart';
import 'package:zangetsu_source_bridge/zangetsu_source_bridge.dart';

import 'repo_sources_view.dart';
import 'source_language_sheet.dart';
import 'source_prefs_screen.dart';
import 'sources_search_field.dart';

import '../../core/models/source_pref.dart';
import '../../l10n/l10n.dart';
import 'package:watch_app/features/settings/settings_route.dart';

part 'mangayomi_sources_screen_phone.dart';
part 'mangayomi_sources_screen_tv.dart';

class MangayomiSourcesScreen extends StatelessWidget {
  const MangayomiSourcesScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      sl.isRegistered<AppMode>() && sl<AppMode>().isTv
      ? const _MangayomiTvScreen()
      : const _MangayomiPhoneScreen();
}

String _typeName(MangayomiContentType type) => switch (type) {
  MangayomiContentType.video => 'Streaming',
  MangayomiContentType.manga => 'Manga',
  MangayomiContentType.novel => 'Novel',
};

/// [_typeName] is an id on the phone screen; this is what the viewer reads.
String _typeLabel(AppLocalizations l10n, String type) => switch (type) {
  'Streaming' => l10n.modeStreaming,
  'Manga' => l10n.modeManga,
  'Novel' => l10n.modeNovel,
  _ => type,
};

/// Opens [sourceId]'s settings, or a page saying it has none.
Future<void> _openMangayomiSettings(
  BuildContext context,
  String sourceId,
  String name,
) async {
  final manager = sl<MangayomiManager>();
  List<SourcePref> prefs;
  try {
    prefs = await manager.sourcePreferences(sourceId);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.srcSettingsLoadFailed)),
      );
    }
    return;
  }
  if (!context.mounted) return;
  final isTv = sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
  await Navigator.push(
    context,
    SettingsContainerExpandRoute<void>(
      builder: (sheetContext) => prefs.isEmpty && isTv
          // TV: a D-pad Back button in place of the app bar's.
          ? Scaffold(
              backgroundColor: AppColors.bg,
              body: SafeArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TvBackHeader(title: name),
                    Expanded(
                      child: EmptyState(
                        icon: Icons.tune,
                        message: sheetContext.l10n.thisSourceHasNoSettings,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : prefs.isEmpty
          // Same shape as the other providers' settings screen: open the
          // screen, with "no settings" as its body — never a snackbar that
          // looks like a load failure.
          ? Scaffold(
              backgroundColor: AppColors.bg,
              appBar: floatingGlassPageAppBar(
                AppBar(
                  backgroundColor: AppColors.bg,
                  title: Text(name, style: AppText.headline),
                ),
              ),
              body: EmptyState(
                icon: Icons.tune,
                message: sheetContext.l10n.thisSourceHasNoSettings,
              ),
            )
          : SourcePrefsScreen(
              title: name,
              prefs: prefs,
              write: (key, value) =>
                  manager.setSourcePreference(sourceId, key, value),
            ),
    ),
  );
}

/// The TV screen's data and actions; [_MangayomiTvView] lays them out.
class _MangayomiTvScreen extends StatefulWidget {
  const _MangayomiTvScreen();

  @override
  State<_MangayomiTvScreen> createState() => _MangayomiSourcesScreenState();
}

class _MangayomiSourcesScreenState extends State<_MangayomiTvScreen> {
  final _manager = sl<MangayomiManager>();
  final MangayomiLangPrefs? _langPrefs = sl.isRegistered<MangayomiLangPrefs>()
      ? sl<MangayomiLangPrefs>()
      : null;
  final _search = TextEditingController();
  final Set<String> _loading = {};
  final Map<Uri, Object> _errors = {};
  String _query = '';
  bool _refreshing = false;
  int _lastUpdateNotifyCount = -1;
  final Set<Uri> _collapsedInstalledRepositories = {};
  final Set<Uri> _collapsedRepositories = {};

  @override
  void initState() {
    super.initState();
    _manager.addListener(_changed);
    _langPrefs?.addListener(_changed);
    _refreshRepositories();
  }

  @override
  void dispose() {
    _manager.removeListener(_changed);
    _langPrefs?.removeListener(_changed);
    _search.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _onSearch(String value) {
    final query = value.trim().toLowerCase();
    if (_query == query) return;
    setState(() => _query = query);
  }

  /// TV only lists video extensions.
  static const _typeFilter = MangayomiContentType.video;

  Set<String> _presentLangs() => presentLangCodes([
    for (final item in _manager.installed) item.source,
    for (final repository in _manager.repositories)
      ..._manager.catalogueFor(repository),
  ], (source) => source.language);

  bool _sourceVisible(MangayomiSource source, Set<String> offered) {
    if (source.contentType != _typeFilter) return false;
    final enabled = _langPrefs == null
        ? null
        : (_langPrefs.enabled ?? defaultSourceLangs());
    if (enabled == null) return true;
    return sourceLangVisible(source.language, enabled, offered: offered);
  }

  /// Whether [source] passes the type and language filters and the search.
  bool _sourceMatches(MangayomiSource source, Set<String> offered) =>
      _sourceVisible(source, offered) &&
      sourceSearchMatches(_query, source.name, source.language);

  /// Installed sources that match the search, enabled languages and type
  /// filter, in the manager's order.
  List<InstalledMangayomiSource> _visibleInstalled() {
    var installed = _manager.installed
        .where(
          (item) => sourceSearchMatches(
            _query,
            item.source.name,
            item.source.language,
          ),
        )
        .toList();
    if (_langPrefs != null) {
      installed = visibleInstalledSources(
        installed,
        _langPrefs.enabled ?? defaultSourceLangs(),
        pkgOf: (item) => item.source.name,
        langOf: (item) => item.source.language,
      );
    }
    return installed
        .where((item) => item.source.contentType == _typeFilter)
        .toList();
  }

  /// Repositories to list: every one that failed to load, plus (when a
  /// filter or search is on) only those holding a matching source.
  List<Uri> _visibleRepositories(Set<String> offered) {
    return _manager.repositories.where((repository) {
      if (_errors.containsKey(repository)) return true;
      // Only repos that actually hold matching sources — a Streaming-only
      // repo otherwise leaks into the Manga/Novel tabs (and the other way
      // around) with nothing but a "no sources here" card.
      return _manager
          .catalogueFor(repository)
          .any((source) => _sourceMatches(source, offered));
    }).toList();
  }

  /// The line under a repository's name: its extension count and types, or
  /// a load failure.
  String _repositorySummary(Object? error, List<MangayomiSource> allSources) {
    if (error != null) return 'Failed to load';
    final sourceTypes = allSources
        .map((source) => _typeName(source.contentType))
        .toSet();
    return '${allSources.length} extensions'
        '${sourceTypes.isEmpty ? '' : ' · ${sourceTypes.join(', ')}'}';
  }

  void _pickLanguages() {
    final prefs = _langPrefs;
    if (prefs == null) return;
    showSourceLanguageSheetTv(context, prefs, present: _presentLangs());
  }

  Future<void> _refreshRepositories({Uri? repository}) async {
    if (!mounted || _refreshing) return;
    setState(() => _refreshing = true);
    if (repository == null) {
      _errors.clear();
    } else {
      _errors.remove(repository);
    }
    await Future.wait([
      for (final url
          in repository == null ? _manager.repositories : [repository])
        _manager.refreshRepository(url).catchError((Object error) {
          _errors[url] = error;
          return const <MangayomiSource>[];
        }),
    ]);
    if (!mounted) return;
    setState(() => _refreshing = false);
    final count = _manager.updateCount;
    // Notify once per new update count, so repeated refreshes don't spam.
    if (count > 0 && count != _lastUpdateNotifyCount) {
      _lastUpdateNotifyCount = count;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Mangayomi extension updates available')),
      );
    }
  }

  Future<void> _addRepository() async {
    final value = await showDialog<String>(
      context: context,
      builder: (_) => const _MangayomiTvAddRepoDialog(),
    );
    if (value == null || value.isEmpty) return;
    try {
      final repository = Uri.parse(value);
      // TV only takes anime repositories.
      if (repository.pathSegments.lastOrNull != 'anime_index.json') {
        throw const FormatException('Paste the anime_index.json link');
      }
      final sources = await _manager.addRepository(repository);
      if (mounted) {
        _search.clear();
        setState(() {
          _query = '';
          _errors.remove(repository);
          _collapsedRepositories.remove(repository);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${sources.length} sources added')),
        );
      }
    } catch (error) {
      if (mounted) _error('Could not add repository: $error');
    }
  }

  Future<void> _removeRepository(Uri url) async {
    final remove = await AppDialog.confirm(
      context,
      title: 'Remove repository?',
      message:
          'Installed sources stay on this device. Only this repository entry is removed.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (remove != true) return;
    try {
      await _manager.removeRepository(url);
    } catch (error) {
      if (mounted) _error('Could not remove repository: $error');
    }
  }

  Future<void> _install(String key, Future<void> Function() action) async {
    setState(() => _loading.add(key));
    try {
      await action();
    } catch (error) {
      if (mounted) _error('Source action failed: $error');
    } finally {
      if (mounted) setState(() => _loading.remove(key));
    }
  }

  Future<void> _openSettings(MangayomiSource source) =>
      _openMangayomiSettings(context, source.key, source.name);

  Future<void> _uninstall(String key) async {
    final remove = await AppDialog.confirm(
      context,
      title: 'Uninstall source?',
      message:
          'This removes its downloaded extension code. Saved list and history entries stay.',
      confirmLabel: 'Uninstall',
      destructive: true,
    );
    if (remove != true) return;
    await _install(key, () => _manager.uninstall(key));
  }

  void _error(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  // Not const, so every setState here (manager changes, installs, search)
  // reaches it.
  @override
  Widget build(BuildContext context) => _MangayomiTvView(host: this);

  /// One source's icon, name (with an NSFW badge), type and language, with
  /// [trailing] actions at the end. The TV page passes a larger [iconSize].
  Widget _sourceTile(
    MangayomiSource source, {
    required Widget trailing,
    double iconSize = 30,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 12),
            child: SourceIconTile(
              size: iconSize,
              name: source.name,
              icon: source.iconUrl?.toString(),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        source.name,
                        style: AppText.headline.copyWith(fontSize: 15),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (source.isNsfw) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.accent.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: AppColors.accent.withValues(alpha: 0.5),
                          ),
                        ),
                        child: Text(
                          context.l10n.nsfw,
                          style: AppText.overline.copyWith(
                            color: AppColors.accent,
                            fontWeight: FontWeight.w700,
                            fontSize: 9,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${_typeName(source.contentType)} · ${source.language}',
                  style: AppText.caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          trailing,
        ],
      ),
    );
  }

  static String _repositoryName(Uri repository) =>
      repository.host == 'raw.githubusercontent.com' &&
          repository.pathSegments.length >= 2
      ? '${repository.pathSegments[0]}/${repository.pathSegments[1]}'
      : repository.host;
}
