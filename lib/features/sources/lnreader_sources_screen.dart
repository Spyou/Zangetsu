import 'package:flutter/material.dart';
import 'package:hive/hive.dart';

import '../../core/aniyomi/aniyomi_repo.dart';
import '../../core/di/injector.dart';
import '../../core/hive/safe_box.dart';
import '../../core/hive/source_origin_store.dart';
import '../../core/i18n/source_languages.dart';
import '../../core/lnreader/lnreader_extension_service.dart';
import '../../core/lnreader/lnreader_manager.dart';
import '../../core/lnreader/novel_lang_prefs.dart';
import '../../core/profiles/profile_sources.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/global_messenger.dart';
import '../../core/update/update_service.dart';
import '../../l10n/l10n.dart';
import 'repo_sources_view.dart';
import '../../core/tv/tv_adapt.dart';

/// Hive box name for persisted LNReader repo index URLs — the novel twin of
/// `kMihonReposBoxName` (`lib/features/sources/mihon_repo_tab.dart`).
const String kLnReaderReposBoxName = 'lnreader_repos';

/// The LNReader (novel) sources screen.
class LnReaderSourcesScreen extends StatefulWidget {
  const LnReaderSourcesScreen({super.key});

  @override
  State<LnReaderSourcesScreen> createState() => _LnReaderSourcesScreenState();
}

class _LnReaderSourcesScreenState extends State<LnReaderSourcesScreen> {
  List<String> _repoUrls = [];
  final _kind = _NovelKind();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!Hive.isBoxOpen(kLnReaderReposBoxName)) {
      await openBoxSafely<String>(kLnReaderReposBoxName);
    }
    _showRepos(Hive.box<String>(kLnReaderReposBoxName));
  }

  void _showRepos(Box<String> box) {
    if (mounted) setState(() => _repoUrls = _visibleRepos(box));
  }

  /// The repos the ACTIVE profile has added (the list in the box is shared).
  List<String> _visibleRepos(Box<String> box) =>
      sl.isRegistered<ProfileSources>()
      ? sl<ProfileSources>().ownedOf(ProfileSources.nsLnrRepo, box.values)
      : box.values.toList();

  Future<void> _addRepo(String url) async {
    if (!Hive.isBoxOpen(kLnReaderReposBoxName)) {
      await openBoxSafely<String>(kLnReaderReposBoxName);
    }
    final box = Hive.box<String>(kLnReaderReposBoxName);
    final owners = sl.isRegistered<ProfileSources>()
        ? sl<ProfileSources>()
        : null;
    if (owners != null && owners.isLocked) {
      showGlobalSnack(globalL10n.srcLocked);
      return;
    }
    final existed = box.values.contains(url);
    if (existed &&
        (owners == null || owners.isVisible(ProfileSources.nsLnrRepo, url))) {
      return;
    }
    if (!existed) await box.add(url);
    await owners?.addOwner(
      ProfileSources.nsLnrRepo,
      url,
      alreadyOnDevice: existed,
    );
    _showRepos(box);
  }

  Future<void> _removeRepo(String url) async {
    if (!Hive.isBoxOpen(kLnReaderReposBoxName)) return;
    final box = Hive.box<String>(kLnReaderReposBoxName);
    final key = box
        .toMap()
        .entries
        .where((e) => e.value == url)
        .map((e) => e.key)
        .firstOrNull;
    final owners = sl.isRegistered<ProfileSources>()
        ? sl<ProfileSources>()
        : null;
    if (owners != null && owners.isLocked) {
      showGlobalSnack(globalL10n.srcLocked);
      return;
    }
    // Only this profile's copy goes; the repo is dropped when nobody has it.
    final last =
        owners == null ||
        await owners.removeOwner(ProfileSources.nsLnrRepo, url);
    if (key != null && last) await box.delete(key);
    _showRepos(box);
  }

  Future<void> _showAddRepoDialog() async {
    final url = await showDialog<String>(
      context: context,
      builder: (_) => const LnReaderAddRepoDialog(),
    );
    if (url == null || url.isEmpty) return;
    await _addRepo(url);
  }

  @override
  Widget build(BuildContext context) => RepoSourcesView(
    kind: _kind,
    repoUrls: _repoUrls,
    onAddRepo: _showAddRepoDialog,
    onRemoveRepo: _removeRepo,
  );
}

/// The list names languages the way their speakers do. The rest of the app
/// uses English names, and the phone's language is a code.
const _novelLangCodes = {
  'English': 'en',
  'Русский': 'ru',
  'Español': 'es',
  'Français': 'fr',
  'Türkçe': 'tr',
  'Português': 'pt',
  'Bahasa Indonesia': 'id',
  'Tiếng Việt': 'vi',
  '日本語': 'ja',
  'ไทย': 'th',
  'Українська': 'uk',
  'Polski': 'pl',
  '中文, 汉语, 漢語': 'zh',
  '조선말, 한국어': 'ko',
  'العربية': 'ar',
  'বাংলা': 'bn',
};

class _NovelKind extends RepoSourcesKind {
  /// Plugins share the box of remembered repos with the other providers.
  static const _prefix = 'lnr:';
  static String _id(String pkg) => pkg.substring(_prefix.length);

  LnReaderManager get _manager => sl<LnReaderManager>();

  @override
  String title(AppLocalizations l10n) => l10n.lnreader;
  @override
  String addRepo(AppLocalizations l10n) => l10n.addNovelRepo;
  @override
  String noneInstalled(AppLocalizations l10n) => l10n.noSourcesInstalledYet;
  @override
  String noRepos(AppLocalizations l10n) =>
      l10n.srcNoNovelRepos(l10n.addNovelRepo);
  @override
  String searchHint(AppLocalizations l10n) => l10n.searchNovelSources;

  @override
  Listenable get changes => _manager;

  @override
  LanguageChoice? get languages {
    final prefs = sl<NovelLangPrefs>();
    return (
      changes: prefs,
      enabled: prefs.enabled,
      setEnabled: prefs.setEnabled,
    );
  }

  // Saved choices hold the list's own spelling, so that stays the key.
  @override
  String langKey(String lang) => lang == 'Multi' ? '' : lang;

  @override
  String langName(String lang) {
    if (langKey(lang).isEmpty) return 'Multi-language';
    // Arabic comes with an invisible direction mark.
    final name = lang.replaceAll('\u200e', '').trim();
    final code = _novelLangCodes[name];
    return code == null ? name : sourceLangLabel(code);
  }

  /// English and the phone's language, or everything when a repo has neither.
  @override
  Set<String> defaultLangs(Set<String> offered) {
    final phone =
        WidgetsBinding.instance.platformDispatcher.locale.languageCode;
    final langs = {
      for (final lang in offered)
        if (_novelLangCodes[lang.replaceAll('\u200e', '').trim()]
            case final code? when code == 'en' || code == phone)
          lang,
    };
    return langs.isEmpty ? offered : langs;
  }

  static List<InstalledSource> _sourcesOf(List<LnReaderPluginMeta> metas) => [
    for (final m in metas)
      InstalledSource(
        sourceId: '$_prefix${m.id}',
        pkg: '$_prefix${m.id}',
        name: m.name,
        lang: m.lang,
        version: m.version,
        icon: m.iconUrl,
      ),
  ];

  @override
  List<InstalledSource> get sources => _sourcesOf(_manager.installedMetas());
  @override
  List<InstalledSource> get onDevice =>
      _sourcesOf(_manager.service.installed());
  @override
  bool owns(String pkg) => _manager.owns(_id(pkg));

  @override
  Future<List<RepoEntry>> fetchIndex(String url) async => [
    for (final m in await sl<LnReaderExtensionService>().fetchIndex(url))
      RepoEntry(
        pkg: '$_prefix${m.id}',
        name: m.name,
        lang: m.lang,
        langs: {langKey(m.lang)},
        version: m.version,
        icon: m.iconUrl,
        raw: (url, m),
      ),
  ];

  @override
  bool isNewer(RepoEntry entry, InstalledSource than) =>
      entry.version.isNotEmpty &&
      UpdateService.compareVersions(entry.version, than.version) > 0;

  @override
  Future<bool> install(RepoEntry entry, {required bool claim}) async {
    final (url, meta) = entry.raw as (String, LnReaderPluginMeta);
    await _manager.install(meta);
    SourceOriginStore.record(entry.pkg, AniyomiRepo.normalizeBase(url));
    return true;
  }

  @override
  Future<bool> release(String pkg) async => true;

  // Takes it off this profile, and off the device when it was the last.
  @override
  Future<String?> delete(String pkg) async {
    try {
      await _manager.uninstall(_id(pkg));
      return null;
    } catch (e) {
      return '$e';
    }
  }
}

/// Dialog for adding an LNReader novel-source repository. Returns the chosen
/// index URL via [Navigator.pop(context, url)] when submitted, or null on
/// cancel.
class LnReaderAddRepoDialog extends StatefulWidget {
  const LnReaderAddRepoDialog({super.key});

  @override
  State<LnReaderAddRepoDialog> createState() => _LnReaderAddRepoDialogState();
}

class _LnReaderAddRepoDialogState extends State<LnReaderAddRepoDialog> {
  final _urlCtrl = TextEditingController();

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _urlCtrl.text.trim();
    if (url.isNotEmpty) Navigator.pop(context, url);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text(context.l10n.addNovelRepo, style: AppText.headline),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            tvTextField(
              TextField(
                controller: _urlCtrl,
                autofocus: false,
                keyboardType: TextInputType.url,
                cursorColor: AppColors.accent,
                style: AppText.body.copyWith(color: AppColors.textPrimary),
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: context.l10n.pluginIndexUrl,
                  hintText: context.l10n.pluginIndexUrlHint,
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(context.l10n.pluginIndexPasteHelp, style: AppText.caption),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            context.l10n.cancel,
            style: AppText.body.copyWith(color: AppColors.textSecondary),
          ),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.accent,
            foregroundColor: Colors.white,
          ),
          onPressed: _submit,
          child: Text(context.l10n.navTabsAdd),
        ),
      ],
    );
  }
}
