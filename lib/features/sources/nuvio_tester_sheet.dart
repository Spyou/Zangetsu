import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/nuvio/nuvio_manager.dart';
import '../../core/nuvio/nuvio_models.dart';
import '../../core/nuvio/nuvio_provider.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_action_chip.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/tv/tv_text_field.dart';
import '../../l10n/l10n.dart';

/// Opens the In-App Nuvio Plugin Tester modal dialog.
Future<void> showNuvioTesterDialog(
  BuildContext context, {
  NuvioManager? manager,
  NuvioProvider? provider,
  NuvioScraper? initialScraper,
  String? initialDirectUrl,
}) {
  return showDialog<void>(
    context: context,
    useRootNavigator: true,
    builder: (_) => NuvioTesterSheet(
      manager: manager,
      provider: provider,
      initialScraper: initialScraper,
      initialDirectUrl: initialDirectUrl,
    ),
  );
}

enum _TesterTargetMode { installed, directUrl }

/// In-app tester dialog/sheet for executing either an installed [NuvioScraper]
/// or a standalone `.js` plugin URL and inspecting returned streams, headers,
/// timing, console logs, and runtime errors.
class NuvioTesterSheet extends StatefulWidget {
  const NuvioTesterSheet({
    super.key,
    this.manager,
    this.provider,
    this.initialScraper,
    this.initialDirectUrl,
    this.initialTmdbId = '550',
    this.initialMediaType = 'movie',
    this.initialSeason = 1,
    this.initialEpisode = 1,
  });

  final NuvioManager? manager;
  final NuvioProvider? provider;
  final NuvioScraper? initialScraper;
  final String? initialDirectUrl;
  final String initialTmdbId;
  final String initialMediaType;
  final int initialSeason;
  final int initialEpisode;

  @override
  State<NuvioTesterSheet> createState() => _NuvioTesterSheetState();
}

class _NuvioTesterSheetState extends State<NuvioTesterSheet> {
  NuvioManager get _manager => widget.manager ?? sl<NuvioManager>();
  NuvioProvider get _provider => widget.provider ?? sl<NuvioProvider>();
  bool get _isTv => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

  late _TesterTargetMode _mode;
  String? _selectedUid;
  late String _mediaType;

  late final TextEditingController _scriptUrlCtrl;
  late final TextEditingController _tmdbCtrl;
  late final TextEditingController _seasonCtrl;
  late final TextEditingController _episodeCtrl;

  CancelToken? _cancelToken;
  bool _running = false;
  NuvioTestResult? _result;

  @override
  void initState() {
    super.initState();
    final scrapers = _manager.scrapers;
    final hasDirect = (widget.initialDirectUrl ?? '').trim().isNotEmpty;
    if (hasDirect || scrapers.isEmpty) {
      _mode = hasDirect || scrapers.isEmpty
          ? _TesterTargetMode.directUrl
          : _TesterTargetMode.installed;
    } else {
      _mode = _TesterTargetMode.installed;
    }
    _selectedUid =
        widget.initialScraper?.uid ??
        (scrapers.isNotEmpty ? scrapers.first.uid : null);
    _mediaType = normalizeNuvioMediaType(widget.initialMediaType) == 'tv'
        ? 'tv'
        : 'movie';
    _scriptUrlCtrl = TextEditingController(
      text: widget.initialDirectUrl?.trim() ?? '',
    );
    _tmdbCtrl = TextEditingController(text: widget.initialTmdbId);
    _seasonCtrl = TextEditingController(text: '${widget.initialSeason}');
    _episodeCtrl = TextEditingController(text: '${widget.initialEpisode}');
  }

  @override
  void dispose() {
    _cancelToken?.cancel('disposed');
    _scriptUrlCtrl.dispose();
    _tmdbCtrl.dispose();
    _seasonCtrl.dispose();
    _episodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _runTest() async {
    if (_running) return;
    final token = CancelToken();
    setState(() {
      _running = true;
      _cancelToken = token;
      _result = null;
    });

    NuvioScraper? scraper;
    if (_mode == _TesterTargetMode.installed && _selectedUid != null) {
      scraper = _manager.scraperByUid(_selectedUid!);
    }

    final season = int.tryParse(_seasonCtrl.text.trim()) ?? 1;
    final episode = int.tryParse(_episodeCtrl.text.trim()) ?? 1;

    final result = await _provider.testScraper(
      scraper: _mode == _TesterTargetMode.installed ? scraper : null,
      directScriptUrl: _mode == _TesterTargetMode.directUrl
          ? _scriptUrlCtrl.text.trim()
          : null,
      tmdbId: _tmdbCtrl.text.trim(),
      mediaType: _mediaType,
      season: _mediaType == 'tv' ? season : null,
      episode: _mediaType == 'tv' ? episode : null,
      cancelToken: token,
    );

    if (!mounted) return;
    setState(() {
      _running = false;
      _cancelToken = null;
      _result = result;
    });
  }

  void _cancelRun() {
    _cancelToken?.cancel('user_cancelled');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scrapers = _manager.scrapers;

    return Dialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: AppColors.hairline),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 720),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.accentSoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Icons.science_outlined,
                      color: AppColors.accent,
                      size: 19,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            l10n.nuvioTesterTitle,
                            style: AppText.headline.copyWith(
                              color: AppColors.textPrimary,
                              fontSize: 19,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.accentSoft,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: AppColors.accent.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Text(
                            l10n.nuvioBetaBadge,
                            style: AppText.overline.copyWith(
                              color: AppColors.accent,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.close,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Divider(height: 1, color: AppColors.hairline),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _modeChip(
                            label: l10n.nuvioSourceModeInstalled,
                            selected: _mode == _TesterTargetMode.installed,
                            enabled: scrapers.isNotEmpty && !_running,
                            key: const Key('nuvio_tester_mode_installed'),
                            onTap: () => setState(
                              () => _mode = _TesterTargetMode.installed,
                            ),
                          ),
                          _modeChip(
                            label: l10n.nuvioSourceModeDirectUrl,
                            selected: _mode == _TesterTargetMode.directUrl,
                            enabled: !_running,
                            key: const Key('nuvio_tester_mode_direct'),
                            onTap: () => setState(
                              () => _mode = _TesterTargetMode.directUrl,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (_mode == _TesterTargetMode.installed &&
                          scrapers.isNotEmpty)
                        DropdownButtonFormField<String>(
                          key: const Key('nuvio_tester_scraper_dropdown'),
                          initialValue: _selectedUid,
                          dropdownColor: AppColors.surface2,
                          style: AppText.body.copyWith(
                            color: AppColors.textPrimary,
                          ),
                          decoration: _fieldDecoration(l10n.nuvioSelectScraper),
                          items: [
                            for (final s in scrapers)
                              DropdownMenuItem<String>(
                                value: s.uid,
                                child: Text(
                                  s.version.isNotEmpty
                                      ? '${s.name} (v${s.version})'
                                      : s.name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: _running
                              ? null
                              : (v) => setState(() => _selectedUid = v),
                        )
                      else
                        _inputField(
                          fieldKey: const Key('nuvio_tester_url_field'),
                          controller: _scriptUrlCtrl,
                          label: l10n.nuvioScriptUrlLabel,
                          hint: 'https://example.com/provider.js',
                          enabled: !_running,
                          keyboardType: TextInputType.url,
                        ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _inputField(
                              fieldKey: const Key('nuvio_tester_tmdb_field'),
                              controller: _tmdbCtrl,
                              label: l10n.nuvioTmdbIdLabel,
                              hint: '550',
                              enabled: !_running,
                              keyboardType: TextInputType.number,
                            ),
                          ),
                          const SizedBox(width: 12),
                          _modeChip(
                            label: l10n.movie,
                            selected: _mediaType == 'movie',
                            enabled: !_running,
                            key: const Key('nuvio_tester_type_movie'),
                            onTap: () => setState(() => _mediaType = 'movie'),
                          ),
                          const SizedBox(width: 8),
                          _modeChip(
                            label: l10n.nuvioMediaTypeTv,
                            selected: _mediaType == 'tv',
                            enabled: !_running,
                            key: const Key('nuvio_tester_type_tv'),
                            onTap: () => setState(() => _mediaType = 'tv'),
                          ),
                        ],
                      ),
                      if (_mediaType == 'tv') ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: _inputField(
                                fieldKey: const Key(
                                  'nuvio_tester_season_field',
                                ),
                                controller: _seasonCtrl,
                                label: l10n.season,
                                hint: '1',
                                enabled: !_running,
                                keyboardType: TextInputType.number,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _inputField(
                                fieldKey: const Key(
                                  'nuvio_tester_episode_field',
                                ),
                                controller: _episodeCtrl,
                                label: l10n.nuvioEpisodeLabel,
                                hint: '1',
                                enabled: !_running,
                                keyboardType: TextInputType.number,
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: _isTv
                                ? TvActionChip(
                                    key: const Key('nuvio_tester_run_btn'),
                                    label: _running
                                        ? l10n.nuvioRunningTest
                                        : l10n.nuvioRunTest,
                                    icon: Icons.play_arrow_rounded,
                                    onTap: _running ? () {} : _runTest,
                                  )
                                : ElevatedButton.icon(
                                    key: const Key('nuvio_tester_run_btn'),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppColors.accent,
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 12,
                                        horizontal: 16,
                                      ),
                                    ),
                                    onPressed: _running ? null : _runTest,
                                    icon: const Icon(Icons.play_arrow_rounded),
                                    label: Text(
                                      _running
                                          ? l10n.nuvioRunningTest
                                          : l10n.nuvioRunTest,
                                    ),
                                  ),
                          ),
                          if (_running) ...[
                            const SizedBox(width: 10),
                            OutlinedButton(
                              key: const Key('nuvio_tester_cancel_btn'),
                              onPressed: _cancelRun,
                              child: Text(l10n.cancel),
                            ),
                          ],
                        ],
                      ),
                      if (_running) ...[
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              l10n.testing,
                              style: AppText.body.copyWith(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ],
                      if (_result != null) ...[
                        const SizedBox(height: 16),
                        _ResultPanel(result: _result!),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  InputDecoration _fieldDecoration(String label, {String? hint}) =>
      InputDecoration(
        labelText: label,
        hintText: hint,
        labelStyle: const TextStyle(color: AppColors.textSecondary),
        hintStyle: const TextStyle(color: AppColors.textTertiary),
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
      );

  Widget _inputField({
    required Key fieldKey,
    required TextEditingController controller,
    required String label,
    String? hint,
    required bool enabled,
    TextInputType? keyboardType,
  }) {
    if (_isTv) {
      return TvTextField(
        key: fieldKey,
        controller: controller,
        enabled: enabled,
        keyboardType: keyboardType,
        style: AppText.body.copyWith(color: AppColors.textPrimary),
        decoration: _fieldDecoration(label, hint: hint),
      );
    }
    return TextField(
      key: fieldKey,
      controller: controller,
      enabled: enabled,
      keyboardType: keyboardType,
      style: AppText.body.copyWith(color: AppColors.textPrimary),
      decoration: _fieldDecoration(label, hint: hint),
    );
  }

  Widget _modeChip({
    required Key key,
    required String label,
    required bool selected,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    final child = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: selected ? AppColors.accentSoft : AppColors.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: selected ? AppColors.accent : AppColors.hairline,
        ),
      ),
      child: Text(
        label,
        style: AppText.caption.copyWith(
          color: selected
              ? AppColors.accent
              : (enabled ? AppColors.textPrimary : AppColors.textTertiary),
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
    );
    if (_isTv) {
      return TvFocusable(
        key: key,
        onTap: enabled ? onTap : () {},
        variant: TvFocusVariant.float,
        scale: 1.02,
        borderRadius: 10,
        child: child,
      );
    }
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(10),
      onTap: enabled ? onTap : null,
      child: child,
    );
  }
}

class _ResultPanel extends StatelessWidget {
  const _ResultPanel({required this.result});

  final NuvioTestResult result;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (result.error != null)
          Container(
            key: const Key('nuvio_tester_error'),
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.accentSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: AppColors.accent.withValues(alpha: 0.5),
              ),
            ),
            child: Text(
              result.timedOut
                  ? '${l10n.nuvioTimedOut}: ${result.error!}'
                  : result.error!,
              style: AppText.caption.copyWith(color: AppColors.textPrimary),
            ),
          ),
        Container(
          key: const Key('nuvio_tester_summary'),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.surface2,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Text(
            l10n.nuvioStreamsSummary(
              result.streams.length,
              result.elapsed.inMilliseconds,
            ),
            style: AppText.body.copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 10),
        if (result.streams.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              l10n.nuvioNoStreamsReturned,
              style: AppText.caption.copyWith(color: AppColors.textSecondary),
            ),
          )
        else
          for (final s in result.streams)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.settingsCard,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.hairline),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.title.isNotEmpty
                              ? (s.name.isNotEmpty
                                    ? '${s.name} · ${s.title}'
                                    : s.title)
                              : (s.name.isNotEmpty ? s.name : s.url),
                          style: AppText.body.copyWith(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.accentSoft,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          s.quality ?? l10n.nuvioQualityUnknown,
                          style: AppText.caption.copyWith(
                            color: AppColors.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    s.url,
                    style: AppText.caption.copyWith(
                      color: AppColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  if (s.headers != null && s.headers!.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      l10n.nuvioHeadersLabel(
                        s.headers!.entries
                            .map((e) => '${e.key}: ${e.value}')
                            .join(', '),
                      ),
                      style: AppText.caption.copyWith(
                        color: AppColors.textTertiary,
                        fontSize: 11,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
        const SizedBox(height: 8),
        Container(
          key: const Key('nuvio_tester_logs'),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.surface2,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.nuvioConsoleLogs(result.logs.length),
                style: AppText.caption.copyWith(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              if (result.logs.isEmpty)
                Text(
                  l10n.nuvioNoConsoleLogs,
                  style: AppText.caption.copyWith(
                    color: AppColors.textTertiary,
                  ),
                )
              else
                for (final log in result.logs)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(
                      '[${log.level.toUpperCase()}] ${log.message}',
                      style: AppText.caption.copyWith(
                        color: log.level == 'error'
                            ? Colors.redAccent.shade100
                            : AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }
}
