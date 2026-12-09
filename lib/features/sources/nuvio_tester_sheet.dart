import 'dart:async';
// Adapted from PR #232 by Goutam Bohra (frmewtwo).

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/models/video_source.dart';
import '../../core/nuvio/nuvio_models.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_action_chip.dart';
import '../../core/tv/tv_text_field.dart';
import '../../core/ui/nuvio_beta_badge.dart';
import '../../l10n/l10n.dart';

class NuvioTesterSheet extends StatefulWidget {
  const NuvioTesterSheet({
    super.key,
    required this.scrapers,
    required this.run,
    this.initialTarget = nuvioSourceId,
    this.redact,
  });

  final Map<String, String> scrapers;
  final Future<List<VideoSource>> Function(String, NuvioQuery, CancelToken) run;
  final String initialTarget;
  final String Function(String)? redact;

  @override
  State<NuvioTesterSheet> createState() => _NuvioTesterSheetState();
}

class _NuvioTesterSheetState extends State<NuvioTesterSheet> {
  final _id = TextEditingController();
  final _season = TextEditingController(text: '1');
  final _episode = TextEditingController(text: '1');
  late String _target = widget.initialTarget;
  bool _tv = false;
  CancelToken? _pending;
  List<VideoSource>? _sources;
  String? _error;

  @override
  void dispose() {
    _pending?.cancel();
    _id.dispose();
    _season.dispose();
    _episode.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final id = int.tryParse(_id.text.trim());
    final season = int.tryParse(_season.text.trim());
    final episode = int.tryParse(_episode.text.trim());
    if (id == null ||
        id < 1 ||
        (_tv &&
            (season == null || season < 0 || episode == null || episode < 1))) {
      setState(() => _error = context.l10n.nuvioInvalidNumber);
      return;
    }
    final token = CancelToken();
    setState(() {
      _pending = token;
      _sources = null;
      _error = null;
    });
    try {
      final sources = await widget
          .run(
            _target,
            NuvioQuery(
              tmdbId: '$id',
              mediaType: _tv ? 'tv' : 'movie',
              season: _tv ? season : null,
              episode: _tv ? episode : null,
            ),
            token,
          )
          .timeout(const Duration(seconds: 15));
      if (mounted && identical(_pending, token)) {
        setState(() => _sources = sources);
      }
    } catch (e) {
      if (mounted && identical(_pending, token)) {
        setState(
          () => _error = e is TimeoutException
              ? context.l10n.nuvioTimedOut
              : context.l10n.nuvioActionFailed,
        );
      }
    } finally {
      if (mounted && identical(_pending, token)) {
        token.cancel();
        setState(() => _pending = null);
      }
    }
  }

  bool get _isTv => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

  InputDecoration _decoration(String label, {String? hint}) => InputDecoration(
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

  Widget _field(
    TextEditingController controller,
    String label, {
    Key? key,
    String? hint,
  }) {
    final decoration = _decoration(label, hint: hint);
    final style = AppText.body.copyWith(color: AppColors.textPrimary);
    if (_isTv) {
      return TvTextField(
        key: key,
        controller: controller,
        decoration: decoration,
        keyboardType: TextInputType.number,
      );
    }
    return TextField(
      key: key,
      controller: controller,
      style: style,
      decoration: decoration,
      keyboardType: TextInputType.number,
    );
  }

  Widget _chip(String label, bool selected, VoidCallback? onTap, {Key? key}) {
    return ChoiceChip(
      key: key,
      label: Text(label),
      selected: selected,
      onSelected: onTap == null ? null : (_) => onTap(),
      selectedColor: AppColors.accentSoft,
      backgroundColor: AppColors.surface2,
      labelStyle: AppText.caption.copyWith(
        color: selected ? AppColors.accent : AppColors.textPrimary,
      ),
      side: BorderSide(color: selected ? AppColors.accent : AppColors.hairline),
    );
  }

  String _safe(String value) => widget.redact?.call(value) ?? value;

  Widget _result(AppLocalizations l10n) {
    final sources = _sources;
    if (_error != null) {
      return _panel(
        child: Text(
          _error!,
          style: AppText.body.copyWith(color: AppColors.accent),
        ),
      );
    }
    if (sources == null) return const SizedBox.shrink();
    if (sources.isEmpty) {
      return _panel(
        child: Text(
          l10n.nuvioNoStreams,
          style: AppText.body.copyWith(color: AppColors.textSecondary),
        ),
      );
    }
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final source in sources)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _safe(source.label ?? ''),
                    style: AppText.body.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (source.quality case final quality?)
                    Text(
                      _safe(quality),
                      style: AppText.caption.copyWith(color: AppColors.accent),
                    ),
                  Text(
                    _safe(Uri.tryParse(source.url)?.host ?? ''),
                    style: AppText.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  Text(
                    l10n.nuvioTesterHeaders(source.headers?.length ?? 0),
                    style: AppText.caption.copyWith(
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _panel({required Widget child}) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: AppColors.surface2,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: AppColors.hairline),
    ),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final running = _pending != null;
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
                        const NuvioBetaBadge(compact: true),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.close,
                    onPressed: () => Navigator.of(context).maybePop(),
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
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.viewInsetsOf(context).bottom,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        l10n.nuvioTesterLimit,
                        style: AppText.caption.copyWith(
                          color: AppColors.textTertiary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        key: const Key('nuvio_tester_scraper_dropdown'),
                        initialValue: _target,
                        isExpanded: true,
                        dropdownColor: AppColors.surface2,
                        style: AppText.body.copyWith(
                          color: AppColors.textPrimary,
                        ),
                        decoration: _decoration(l10n.nuvioSelectScraper),
                        onChanged: running
                            ? null
                            : (id) => setState(() => _target = id!),
                        items: [
                          DropdownMenuItem(
                            value: nuvioSourceId,
                            child: Text(l10n.all),
                          ),
                          for (final entry in widget.scrapers.entries)
                            DropdownMenuItem(
                              value: entry.key,
                              child: Text(
                                entry.value,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _field(
                              _id,
                              l10n.nuvioTmdbIdLabel,
                              hint: '550',
                              key: const Key('nuvio-tester-id'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          _chip(
                            l10n.movie,
                            !_tv,
                            running ? null : () => setState(() => _tv = false),
                            key: const Key('nuvio_tester_type_movie'),
                          ),
                          const SizedBox(width: 8),
                          _chip(
                            l10n.nuvioMediaTypeTv,
                            _tv,
                            running ? null : () => setState(() => _tv = true),
                            key: const Key('nuvio_tester_type_tv'),
                          ),
                        ],
                      ),
                      if (_tv) ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: _field(_season, l10n.season, hint: '1'),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _field(
                                _episode,
                                l10n.nuvioEpisodeLabel,
                                hint: '1',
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
                                    label: running
                                        ? l10n.nuvioRunningTest
                                        : l10n.nuvioRunTest,
                                    icon: Icons.play_arrow_rounded,
                                    onTap: running ? () {} : _run,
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
                                    onPressed: running ? null : _run,
                                    icon: const Icon(Icons.play_arrow_rounded),
                                    label: Text(
                                      running
                                          ? l10n.nuvioRunningTest
                                          : l10n.nuvioRunTest,
                                    ),
                                  ),
                          ),
                          if (_pending case final token?) ...[
                            const SizedBox(width: 10),
                            OutlinedButton(
                              key: const Key('nuvio_tester_cancel_btn'),
                              onPressed: () {
                                token.cancel();
                                setState(() => _pending = null);
                              },
                              child: Text(l10n.cancel),
                            ),
                          ],
                        ],
                      ),
                      if (running) ...[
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
                      const SizedBox(height: 16),
                      _result(l10n),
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
}
