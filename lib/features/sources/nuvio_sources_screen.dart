// Adapted from PR #232 by Goutam Bohra (frmewtwo).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_mode.dart';
import '../../core/logging/app_logger.dart';
import '../../core/di/injector.dart';
import '../../core/i18n/source_languages.dart';
import '../../core/nuvio/nuvio_manager.dart';
import '../../core/nuvio/nuvio_models.dart';
import '../../core/nuvio/nuvio_provider.dart';
import '../../core/nuvio/nuvio_runtime.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_alert_dialog.dart';
import '../../core/tv/tv_settings_panel.dart';
import '../../core/tv/tv_text_field.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/states.dart';
import '../../l10n/l10n.dart';
import '../settings/settings_controls.dart';
import '../settings/settings_route.dart';
import 'locked_sources_banner.dart';
import 'nuvio_settings_sheet.dart';
import 'nuvio_tester_sheet.dart';
import 'repo_sources_view.dart' show repoAvatar;
import 'sources_search_field.dart';
import 'sources_ui.dart';
import 'tv_source_widgets.dart';

part 'nuvio_sources_screen_phone.dart';
part 'nuvio_sources_screen_tv.dart';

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

  /// Repos being refreshed. A notifier, so a repo's own page follows it too.
  final _refreshing = ValueNotifier<Set<String>>(const {});
  final Set<String> _expandedRepoIds = {};
  String? _bannerError;

  @override
  void dispose() {
    _refreshing.dispose();
    super.dispose();
  }

  static String _message(Object e) =>
      e is NuvioManifestException ? e.message : '$e';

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

    // Not disposed on purpose: the dialog is still animating out and would
    // rebuild its field against a dead controller. With no listeners left, the
    // controller is simply collected.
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
        setState(
          () => _bannerError = context.l10n.failedToAddRepository(_message(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshRepo(NuvioRepo repo) async {
    final url = repo.manifestUrl;
    if (_refreshing.value.contains(url)) return;
    _refreshing.value = {..._refreshing.value, url};
    setState(() => _bannerError = null);
    try {
      await _manager.refresh(url);
      // A failed download doesn't throw; it is kept on the repo.
      final error = _manager.repos
          .where((r) => r.manifestUrl == url)
          .firstOrNull
          ?.error;
      if (mounted) {
        _toast(
          error == null
              ? context.l10n.nuvioRepoRefreshed
              : context.l10n.nuvioRepoRefreshFailed(error),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _bannerError = context.l10n.nuvioRepoRefreshFailed(_message(e)),
        );
      }
    } finally {
      if (mounted) {
        _refreshing.value = {..._refreshing.value}..remove(url);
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
        await _manager.removeRepo(repo.manifestUrl);
        _expandedRepoIds.remove(repo.manifestUrl);
      } catch (e) {
        AppLogger.instance.log('[nuvio] UI removeRepo failed: $e', level: 'E');
        _toast(_message(e));
      }
    }
  }

  void _closeBanner() => setState(() => _bannerError = null);

  Future<void> _toggle(NuvioScraper scraper, bool on) async {
    try {
      await _manager.setScraperEnabled(scraper.uid, on);
    } catch (e) {
      _toast(_message(e));
    }
  }

  Future<void> _openSettings(NuvioScraper scraper) async {
    final l10n = context.l10n;
    // Open the dialog at once; the plugin has to run to describe its
    // settings, which can take a moment, so show a spinner meanwhile.
    final layout = _settingsLayout(scraper);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => FutureBuilder<List<Map<String, dynamic>>>(
        future: layout,
        builder: (_, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Dialog(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Center(
                  heightFactor: 1,
                  child: CircularProgressIndicator(),
                ),
              ),
            );
          }
          final fields = snap.data ?? const <Map<String, dynamic>>[];
          if (fields.isEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!dialogContext.mounted) return;
              Navigator.pop(dialogContext);
              _toast(l10n.nuvioNoSettings);
            });
            return const SizedBox.shrink();
          }
          return NuvioSettingsSheet(
            manager: _manager,
            scraper: scraper,
            fields: fields,
          );
        },
      ),
    );
  }

  Future<List<Map<String, dynamic>>> _settingsLayout(
    NuvioScraper scraper,
  ) async {
    try {
      final code = await _manager.scriptOf(scraper.uid);
      if (code == null) return const [];
      final fields = await sl<NuvioRuntime>().settingsLayout(
        code: code,
        scraperUid: scraper.uid,
        settings: _manager.settingsOf(scraper.uid),
      );
      if (fields.isNotEmpty) {
        await _manager.recordSettingsLayout(scraper.uid, fields);
      }
      return fields;
    } catch (_) {
      return const [];
    }
  }

  bool get _canTest =>
      _manager.hasEnabledScrapers && sl.isRegistered<NuvioProvider>();

  /// Starts on [scraper], on everything in [repo], or on all plugins.
  void _openTester({NuvioScraper? scraper, NuvioRepo? repo}) {
    if (!_canTest) return;
    final provider = _provider;
    final usable = {
      for (final type in const ['movie', 'tv'])
        for (final s in _manager.enabledScrapersFor(type)) s.uid,
    };
    final targets = {
      if (repo != null) nuvioRepoSourceId(repo.manifestUrl): repo.name,
      for (final s in _manager.scrapers)
        if (usable.contains(s.uid)) nuvioScraperSourceId(s.uid): s.name,
    };
    final id = scraper != null
        ? nuvioScraperSourceId(scraper.uid)
        : repo != null
        ? nuvioRepoSourceId(repo.manifestUrl)
        : nuvioSourceId;
    final sheet = NuvioTesterSheet(
      scrapers: targets,
      initialTarget: targets.containsKey(id) ? id : nuvioSourceId,
      redact: _manager.redactTesterText,
      run: (id, query, cancel) =>
          provider.forSource(id).getLinkSheetSources(query, cancel),
    );
    unawaited(
      _isTv
          ? showDialog<void>(
              context: context,
              useRootNavigator: true,
              builder: (_) => sheet,
            )
          : showModalBottomSheet<void>(
              context: context,
              useRootNavigator: true,
              isScrollControlled: true,
              useSafeArea: true,
              backgroundColor: Colors.transparent,
              builder: (_) => sheet,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _isTv ? _NuvioTvView(host: this) : _NuvioPhoneView(host: this);
  }
}

/// What went wrong, in a tinted box; [onClose] adds a close button.
class _ErrorNote extends StatelessWidget {
  const _ErrorNote(this.message, {super.key, this.onClose});

  final String message;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.accentSoft,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: AppColors.accent.withValues(alpha: 0.45)),
    ),
    child: Row(
      children: [
        Icon(Icons.error_outline_rounded, color: AppColors.accent, size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            message,
            style: AppText.caption.copyWith(color: AppColors.textPrimary),
          ),
        ),
        if (onClose != null)
          IconButton(
            tooltip: context.l10n.close,
            onPressed: onClose,
            icon: const Icon(
              Icons.close_rounded,
              size: 18,
              color: AppColors.textSecondary,
            ),
          ),
      ],
    ),
  );
}
