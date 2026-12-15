// Adapted from PR #232 by Goutam Bohra (frmewtwo).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

import '../../core/app_mode.dart';
import '../../core/debrid/torbox_api_client.dart';
import '../../core/debrid/torbox_instant_service.dart';
import '../../core/debrid/torbox_stream_formatter.dart';
import '../../core/ui/copy_playback_link.dart';
import '../../core/di/injector.dart';
import '../../core/models/video_source.dart';
import '../../core/nuvio/nuvio_models.dart';
import '../../core/nuvio/nuvio_stremio_query.dart';
import '../../core/stremio/stremio_link_session.dart';
import '../../core/stremio/stremio_manager.dart';
import '../../core/stremio/stremio_addon_icon.dart';
import '../../core/stremio/stremio_ref.dart';
import '../../core/stremio/stremio_stream_mapping.dart';
import '../../core/stremio/stremio_torbox.dart';
import '../../l10n/l10n.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';

import 'package:watch_app/core/ui/sized_cached_image.dart';
import 'package:watch_app/core/cache/app_image_cache.dart';

export '../../core/nuvio/nuvio_stremio_query.dart' show StremioNuvioHints;
export '../../core/nuvio/nuvio_stremio_links.dart' show nuvioLinksAvailable;

/// Stremio-owned titles bypass the normal extension resolver: Play, Resume
/// and episode taps open this grouped links sheet instead.
bool usesStremioLinks(String sourceId, {VideoSource? initialSource}) =>
    sourceId == stremioSourceId && initialSource == null;

/// Links grouped by addon, ordered by installation. Returns the exact chosen
/// source (with its headers) or null when dismissed.
Future<VideoSource?> showStremioEpisodeLinksSheet(
  BuildContext context, {
  required StremioManager manager,
  required StremioRef ref,
  required String title,
  List<StremioStream> inlineStreams = const [],
  String? bannerUrl,
  StremioNuvioHints? nuvioHints,
  Map<String, String>? bannerHeaders,
}) {
  return showModalBottomSheet<VideoSource>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (_) => _StremioLinksSheet(
      manager: manager,
      ref: ref,
      title: title,
      inlineStreams: inlineStreams,
      bannerUrl: bannerUrl,
      nuvioHints: nuvioHints,
      bannerHeaders: bannerHeaders,
    ),
  );
}

class _StremioLinksSheet extends StatefulWidget {
  const _StremioLinksSheet({
    required this.manager,
    required this.ref,
    required this.title,
    required this.inlineStreams,
    this.bannerUrl,
    this.nuvioHints,
    this.bannerHeaders,
  });

  final StremioManager manager;
  final StremioRef ref;
  final String title;
  final List<StremioStream> inlineStreams;

  /// Wide header art. Display-only; null keeps the plain text header.
  final String? bannerUrl;
  final StremioNuvioHints? nuvioHints;
  final Map<String, String>? bannerHeaders;

  @override
  State<_StremioLinksSheet> createState() => _StremioLinksSheetState();
}

class _StremioLinksSheetState extends State<_StremioLinksSheet> {
  StremioLinkSession? _session;
  StreamSubscription<StremioLinkGroup>? _subscription;
  List<StremioLinkGroup> _groups = const [];
  var _done = false;
  var _picked = false;
  var _dismissed = false;
  TorboxInstantService? get _torbox => sl.isRegistered<TorboxInstantService>()
      ? sl<TorboxInstantService>()
      : null;
  final _checkedHashes = <String>{};
  final _sheetAvailability = <String, TorboxAvailability>{};
  final _prepared = <TorboxStream>{};
  TorboxPreparation _preparation = TorboxPreparation();
  Timer? _checkTimer;
  bool _checking = false;
  StremioLinkChoice? _resolving;
  TorboxResolutionState? _resolutionError;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _subscription?.cancel();
    _session?.dispose();
    _stopPreparation();
    _preparation = TorboxPreparation();
    _checkedHashes.clear();
    _sheetAvailability.clear();
    _prepared.clear();
    _checking = false;
    _resolving = null;
    _resolutionError = null;
    final session = widget.manager.openLinks(
      widget.ref,
      inlineStreams: widget.inlineStreams,
      includeNuvio: true,
      nuvioHints: widget.nuvioHints,
    );
    _session = session;
    _groups = session.currentGroups;
    _done = false;
    _subscription = session.groups.listen((group) {
      if (!mounted) return;
      setState(() {
        _groups = isNuvioId(group.installation.id)
            ? session.currentGroups
            : [
                for (final current in _groups)
                  if (current.installation.id == group.installation.id)
                    group
                  else
                    current,
              ];
      });
      _queueCacheCheck();
    });
    _queueCacheCheck();
    session.done.then((_) {
      if (mounted && identical(_session, session)) setState(() => _done = true);
    });
  }

  @override
  void dispose() {
    _dismissed = true;
    _stopPreparation();
    _subscription?.cancel();
    _session?.dispose();
    super.dispose();
  }

  bool get _allowTorrent =>
      Platform.isAndroid && !(sl.isRegistered<AppMode>() && sl<AppMode>().isTv);

  void _stopPreparation() {
    _checkTimer?.cancel();
    _checkTimer = null;
    _preparation.cancel();
  }

  TorboxAvailability? _cacheState(StremioLinkChoice choice) =>
      _torbox?.isReady == true &&
          choice.stream.kind == StremioStreamKind.torrent
      ? _sheetAvailability[normalizeTorboxHash(choice.stream.infoHash)] ??
            _torbox!.availabilityFor(choice.stream.infoHash)
      : null;

  Iterable<String> _torrentHashes(StremioLinkGroup group) sync* {
    for (final choice in group.choices) {
      if (choice.stream.kind != StremioStreamKind.torrent) continue;
      final hash = normalizeTorboxHash(choice.stream.infoHash);
      if (hash != null) yield hash;
    }
  }

  bool _hasPendingTorboxCheck(StremioLinkGroup group) {
    final torbox = _torbox;
    if (torbox == null || !torbox.isReady) return false;
    return _torrentHashes(group).any(
      (hash) =>
          !_sheetAvailability.containsKey(hash) &&
          (torbox.availabilityFor(hash) == TorboxAvailability.unknown ||
              ((_checking || _checkTimer != null) &&
                  !_checkedHashes.contains(hash))),
    );
  }

  void _queueCacheCheck() {
    final torbox = _torbox;
    final session = _session;
    if (torbox == null ||
        !torbox.isReady ||
        _dismissed ||
        _checking ||
        _checkTimer != null) {
      return;
    }
    Iterable<String> uncheckedHashes() => _groups
        .expand(_torrentHashes)
        .where((hash) => !_checkedHashes.contains(hash));
    // A timer represents real work so the footer can stop loading as soon as
    // the final batch completes.
    if (uncheckedHashes().isEmpty) return;
    _checkTimer = Timer(const Duration(milliseconds: 75), () async {
      _checkTimer = null;
      if (!mounted || _dismissed || !identical(session, _session)) return;
      final pending = uncheckedHashes().toSet();
      if (pending.isEmpty) {
        setState(() {});
        return;
      }
      _checkedHashes.addAll(pending);
      setState(() => _checking = true);
      final checked = await torbox.checkAvailability(pending);
      if (!mounted || _dismissed || !identical(session, _session)) return;
      setState(() {
        _sheetAvailability.addAll(checked);
        _checking = false;
      });
      final remaining = torbox.prefs.prepareLinksLimit - _prepared.length;
      if (remaining > 0) {
        final streams = {
          for (final group in _groups)
            for (final choice in _playable(group))
              if (_cacheState(choice) == TorboxAvailability.cached)
                if (stremioTorboxStream(choice) case final TorboxStream stream)
                  if (!_prepared.contains(stream)) stream,
        }.take(remaining).toList();
        _prepared.addAll(streams);
        unawaited(torbox.prepareTopCached(streams, _preparation));
      }
      _queueCacheCheck();
    });
  }

  Future<void> _choose(StremioLinkChoice choice) async {
    if (_picked || _dismissed || _resolving != null) return;
    if (_session?.isCurrent(choice) != true) {
      setState(_start);
      return;
    }
    final torbox = _torbox;
    final torrent = choice.stream.kind == StremioStreamKind.torrent;
    String? torboxUrl;
    if (torbox != null && _cacheState(choice) == TorboxAvailability.cached) {
      final stream = stremioTorboxStream(choice);
      if (stream == null) return;
      final session = _session;
      setState(() {
        _resolving = choice;
        _resolutionError = null;
      });
      final result = await torbox.resolveStream(stream);
      if (!mounted || _dismissed || !identical(session, _session)) return;
      if (ModalRoute.of(context)?.isCurrent != true) {
        // Another route is on top; clear the spinner so taps work again.
        setState(() => _resolving = null);
        return;
      }
      setState(() {
        _resolving = null;
        _resolutionError = result.url == null ? result.state : null;
        if (result.state == TorboxResolutionState.notCached) {
          final hash = normalizeTorboxHash(stream.hash);
          if (hash != null)
            _sheetAvailability[hash] = TorboxAvailability.uncached;
        }
      });
      torboxUrl = result.url;
      if (torboxUrl == null || session?.isCurrent(choice) != true) return;
    } else if (torrent && (!_allowTorrent || torbox?.blocksP2p == true)) {
      return;
    }
    final source = stremioVideoSource(
      choice,
      streamAddonName: widget.manager.byId(choice.installationId)?.name,
      allowTorrent: _allowTorrent && torbox?.blocksP2p != true,
      torboxUrl: torboxUrl,
    );
    if (source == null) {
      return;
    }
    if (!isNuvioId(choice.installationId)) {
      widget.manager.rememberSubtitleStream(
        choice.ref,
        source.url,
        choice.stream,
      );
    }
    _picked = true;
    _stopPreparation();
    Navigator.of(context).pop(source);
  }

  int _tab = 0;

  List<StremioLinkChoice> _playable(StremioLinkGroup group) {
    final torbox = _torbox;
    final choices = group.choices.where((choice) {
      if (choice.stream.kind == StremioStreamKind.direct) return true;
      if (choice.stream.kind != StremioStreamKind.torrent) return false;
      return torbox?.allowsTorrent(
            allowP2p: _allowTorrent,
            availability: _cacheState(choice) ?? TorboxAvailability.unknown,
          ) ??
          _allowTorrent;
    });
    if (torbox == null || !torbox.isReady) return choices.toList();
    return rankTorboxStreams(
      choices,
      torbox.prefs.streamFilters,
      isCached: (choice) => _cacheState(choice) == TorboxAvailability.cached,
    );
  }

  TorboxFormattedStream? _formattedChoice(
    StremioLinkChoice choice,
    String addonName,
  ) {
    final torbox = _torbox;
    if (torbox == null || _cacheState(choice) != TorboxAvailability.cached) {
      return null;
    }
    return const TorboxStreamFormatter().formatChoice(
      choice,
      addonName: addonName,
      cached: true,
      nameTemplate: torbox.prefs.streamNameTemplate,
      descriptionTemplate: torbox.prefs.streamDescriptionTemplate,
    );
  }

  Widget? _torboxStatus(StremioLinkChoice choice) {
    final state = _cacheState(choice);
    if (state == null) return null;
    final l10n = context.l10n;
    final cached = state == TorboxAvailability.cached;
    const mint = Color(0xFF34D399);
    const emerald = Color(0xFF10B981);
    const labelColor = Color(0xFF6EE7B7);
    final neutral = AppColors.textTertiary;

    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        margin: const EdgeInsets.only(top: 6),
        padding: cached
            ? const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5)
            : const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: cached
              ? emerald.withValues(alpha: 0.14)
              : Colors.white.withValues(alpha: 0.05),
          border: Border.all(
            color: cached
                ? mint.withValues(alpha: 0.35)
                : Colors.white.withValues(alpha: 0.10),
          ),
          borderRadius: BorderRadius.circular(999),
          boxShadow: cached
              ? [
                  BoxShadow(
                    color: emerald.withValues(alpha: 0.14),
                    blurRadius: 8,
                    offset: const Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (cached)
              SizedBox.square(
                dimension: 13,
                child: Center(
                  child: identical(choice, _resolving)
                      ? const SizedBox.square(
                          dimension: 12,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: mint,
                          ),
                        )
                      : const Icon(Icons.bolt_rounded, size: 13, color: mint),
                ),
              )
            else
              Icon(
                state == TorboxAvailability.uncached
                    ? Icons.cloud_off_rounded
                    : Icons.help_outline_rounded,
                size: 12,
                color: neutral,
              ),
            const SizedBox(width: 4),
            Flexible(
              child: cached
                  ? Text.rich(
                      TextSpan(
                        text: l10n.torboxInstant,
                        children: [
                          TextSpan(
                            text: ' · ',
                            style: TextStyle(
                              color: mint.withValues(alpha: 0.55),
                            ),
                          ),
                          TextSpan(
                            text: l10n.torboxCached,
                            style: const TextStyle(
                              color: mint,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ],
                      ),
                      style: AppText.caption.copyWith(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: labelColor,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      softWrap: false,
                    )
                  : Text(
                      state == TorboxAvailability.uncached
                          ? l10n.torboxUncached
                          : l10n.torboxUnknown,
                      style: AppText.caption.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: neutral,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      softWrap: false,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final error = switch (_resolutionError) {
      TorboxResolutionState.notCached => l10n.torboxLinkNotCached,
      TorboxResolutionState.authError => l10n.torboxInvalidKey,
      TorboxResolutionState.networkError => l10n.torboxConnectionFailed,
      _ => null,
    };
    // Groups only ever resolve in place, so the tab index can't dangle —
    // clamp anyway so a removed addon can't point past the end.
    final tab = _tab.clamp(0, _groups.length);
    final visible = tab == 0 ? _groups : [_groups[tab - 1]];
    final visibleHasPending = visible.any(_hasPendingTorboxCheck);
    final torboxCheckingVisible =
        _checking || _checkTimer != null || visibleHasPending;
    final showTorboxChecking =
        _checking || (_checkTimer != null && visibleHasPending);
    // One flat row list for a single virtualized ListView: headers, cards,
    // placeholders and footers are all items, so a 300-link addon still only
    // builds what's on screen.
    final rows = <_SheetRow>[];
    final playableByGroup = {
      for (final group in visible) group: _playable(group),
    };
    final playable = playableByGroup.values
        .expand((choices) => choices)
        .toList();
    // Best match first.
    if (playable.isNotEmpty && tab == 0) {
      final first = playable.first;
      rows.add(
        _BestRow(
          choice: first,
          installationName: _groups
              .firstWhere((g) => g.installation.id == first.installationId)
              .installation
              .name,
        ),
      );
    }
    for (final group in visible) {
      final choices = playableByGroup[group]!;
      rows.add(_HeaderRow(group: group, count: choices.length));
      if (choices.isEmpty) {
        if (group.state == StremioLinkGroupState.pending ||
            _hasPendingTorboxCheck(group)) {
          rows.add(const _PendingRow());
        } else if (group.state == StremioLinkGroupState.error ||
            group.state == StremioLinkGroupState.stale) {
          rows.add(_ErrorRow(group: group));
        } else {
          rows.add(const _EmptyRow());
        }
      }
      for (final choice in choices) {
        rows.add(
          _CardRow(
            group: group,
            choice: choice,
            key: ValueKey('link:${choice.installationId}:${choice.label}'),
          ),
        );
      }
    }
    if (_done && !torboxCheckingVisible && playable.isEmpty) {
      // An error row already carries its own retry; the footer button is
      // only for the silent-empty case.
      final hasErrorRow = visible.any(
        (group) =>
            (group.state == StremioLinkGroupState.error ||
                group.state == StremioLinkGroupState.stale) &&
            playableByGroup[group]!.isEmpty,
      );
      rows.add(_DoneEmptyRow(showRetry: !hasErrorRow));
    }
    return PopScope<VideoSource>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _dismissed = true;
          _stopPreparation();
        }
      },
      child: _buildContent(
        context,
        error,
        tab,
        playable,
        rows,
        showTorboxChecking: showTorboxChecking,
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    String? error,
    int tab,
    List<StremioLinkChoice> playable,
    List<_SheetRow> rows, {
    required bool showTorboxChecking,
  }) {
    final l10n = context.l10n;
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.8,
        child: Column(
          children: [
            if (widget.bannerUrl == null || widget.bannerUrl!.isEmpty) ...[
              const SizedBox(height: 10),
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.textTertiary.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ],
            if (widget.bannerUrl != null && widget.bannerUrl!.isNotEmpty)
              _BannerHeader(
                bannerUrl: widget.bannerUrl!,
                bannerHeaders: widget.bannerHeaders,
                title: widget.title,
                subtitle: _countsLine(playable.length, _groups.length),
                onClose: () {
                  _dismissed = true;
                  _stopPreparation();
                  Navigator.of(context).pop();
                },
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 12, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.title,
                            style: AppText.headline,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _countsLine(playable.length, _groups.length),
                            style: AppText.caption.copyWith(
                              color: AppColors.textTertiary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () {
                        _dismissed = true;
                        _stopPreparation();
                        Navigator.of(context).pop();
                      },
                    ),
                  ],
                ),
              ),
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                children: [
                  _FilterChip(
                    label: 'All',
                    selected: tab == 0,
                    onTap: () => setState(() => _tab = 0),
                  ),
                  for (var i = 0; i < _groups.length; i++)
                    _FilterChip(
                      icon: StremioAddonIcon(
                        url: _groups[i].installation.logo,
                        size: 16,
                      ),
                      label: _groups[i].installation.name,
                      selected: tab == i + 1,
                      onTap: () => setState(() => _tab = i + 1),
                    ),
                ],
              ),
            ),
            if (showTorboxChecking)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Row(
                  children: [
                    const SizedBox.square(
                      dimension: 12,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(l10n.torboxChecking, style: AppText.caption),
                    ),
                  ],
                ),
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Text(error, style: AppText.caption),
              ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final row = rows[index];
                  switch (row) {
                    case _BestRow(:final choice, :final installationName):
                      return _Entrance(
                        index: 0,
                        child: _BestCard(
                          choice: choice,
                          installationName: installationName,
                          formatting: _formattedChoice(
                            choice,
                            installationName,
                          ),
                          onTap: () => _choose(choice),
                          torboxStatus: _torboxStatus(choice),
                          canCopy:
                              choice.stream.kind == StremioStreamKind.direct ||
                              (_allowTorrent &&
                                  _torbox?.blocksP2p != true &&
                                  _cacheState(choice) !=
                                      TorboxAvailability.cached),
                        ),
                      );
                    case _HeaderRow(:final group, :final count):
                      return _SectionHeader(group: group, count: count);
                    case _PendingRow():
                      return const Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [_SkeletonCard(), _SkeletonCard()],
                      );
                    case _ErrorRow(:final group):
                      return Container(
                        margin: const EdgeInsets.only(top: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: AppColors.textTertiary.withValues(
                              alpha: 0.4,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                group.error ?? 'Failed',
                                style: AppText.body,
                              ),
                            ),
                            TextButton(
                              onPressed: _start,
                              child: const Text('Retry'),
                            ),
                          ],
                        ),
                      );
                    case _CardRow(:final group, :final choice):
                      return _Entrance(
                        // Identity on the wrapper: rebuilds never replay the
                        // entrance, late answers still fade in once.
                        key: ValueKey(
                          'link:${choice.installationId}:${choice.label}',
                        ),
                        index: index,
                        child: _LinkCard(
                          choice: choice,
                          installationName: group.installation.name,
                          formatting: _formattedChoice(
                            choice,
                            group.installation.name,
                          ),
                          onTap: () => _choose(choice),
                          torboxStatus: _torboxStatus(choice),
                          canCopy:
                              choice.stream.kind == StremioStreamKind.direct ||
                              (_allowTorrent &&
                                  _torbox?.blocksP2p != true &&
                                  _cacheState(choice) !=
                                      TorboxAvailability.cached),
                        ),
                      );
                    case _EmptyRow():
                      return Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text('No links', style: AppText.caption),
                      );
                    case _DoneEmptyRow(:final showRetry):
                      return Column(
                        children: [
                          const SizedBox(height: 12),
                          Text(
                            'No playable links found',
                            style: AppText.caption,
                          ),
                          if (showRetry)
                            TextButton(
                              onPressed: _start,
                              child: const Text('Retry'),
                            ),
                        ],
                      );
                  }
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One virtualized row of the links list (headers, cards, placeholders,
/// footers) so a 300-link addon only builds what's on screen.
sealed class _SheetRow {
  const _SheetRow({this.key});
  final Key? key;
}

class _BestRow extends _SheetRow {
  const _BestRow({required this.choice, required this.installationName});
  final StremioLinkChoice choice;
  final String installationName;
}

class _HeaderRow extends _SheetRow {
  const _HeaderRow({required this.group, required this.count});
  final StremioLinkGroup group;
  final int count;
}

class _PendingRow extends _SheetRow {
  const _PendingRow();
}

class _ErrorRow extends _SheetRow {
  const _ErrorRow({required this.group});
  final StremioLinkGroup group;
}

class _CardRow extends _SheetRow {
  const _CardRow({super.key, required this.group, required this.choice});
  final StremioLinkGroup group;
  final StremioLinkChoice choice;
}

class _EmptyRow extends _SheetRow {
  const _EmptyRow();
}

class _DoneEmptyRow extends _SheetRow {
  const _DoneEmptyRow({this.showRetry = true});
  final bool showRetry;
}

/// One-shot entrance: fade + slight rise, staggered by row index.
/// Stable keys keep rebuilds from replaying it; always settles.
class _Entrance extends StatelessWidget {
  const _Entrance({super.key, required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final delay = Duration(milliseconds: (index.clamp(0, 8)) * 30);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 260),
      curve: Interval(
        delay.inMilliseconds / 500,
        1,
        curve: Curves.easeOutCubic,
      ),
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, 10 * (1 - value)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// Human-readable size with GB support, e.g. "8.4 GB" / "512 MB" / "0 B".
/// Local to this sheet: the shared cache formatter caps at MB.
String _formatStreamSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

/// One filter pill: All or a single addon with its live link count.
class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final Widget? icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final foreground = selected ? AppColors.accent : AppColors.textPrimary;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        key: ValueKey('filter-chip:$label'),
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? AppColors.accentSoft : AppColors.surface2,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? AppColors.accent : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (icon != null) ...[icon!, const SizedBox(width: 5)],
              Text(
                label,
                style: AppText.caption.copyWith(
                  fontWeight: FontWeight.w700,
                  color: foreground,
                ),
                softWrap: false,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The first playable choice, one tap to play — same pick path as its card.
class _BestCard extends StatelessWidget {
  const _BestCard({
    required this.choice,
    required this.installationName,
    required this.formatting,
    required this.onTap,
    required this.torboxStatus,
    required this.canCopy,
  });

  final StremioLinkChoice choice;
  final String installationName;
  final TorboxFormattedStream? formatting;
  final VoidCallback onTap;
  final Widget? torboxStatus;
  final bool canCopy;

  @override
  Widget build(BuildContext context) {
    final customized =
        formatting?.title != null || formatting?.description != null;
    final headline =
        formatting?.title ??
        (customized ? _addonHeadline(choice, installationName) : choice.label);
    final description = customized
        ? formatting?.description ?? choice.stream.description
        : null;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        onLongPress: canCopy
            ? () {
                final source = stremioVideoSource(choice);
                if (source != null) copyPlaybackLink(context, source.url);
              }
            : null,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.accent.withValues(alpha: 0.4)),
            color: AppColors.surface2,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'BEST MATCH',
                      style: AppText.caption.copyWith(
                        color: AppColors.accent,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      headline,
                      style: AppText.body.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _metaLine(choice, installationName),
                      style: AppText.caption.copyWith(
                        color: AppColors.textTertiary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (torboxStatus != null) torboxStatus!,
                    if (description != null &&
                        description.trim().isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        description,
                        style: AppText.body.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.accent,
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.black,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Slim addon header; cards are sibling rows so long groups stay virtualized.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.group, required this.count});

  final StremioLinkGroup group;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 2),
      child: Row(
        children: [
          StremioAddonIcon(url: group.installation.logo, size: 18),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              group.installation.name.toUpperCase(),
              style: AppText.caption.copyWith(
                fontWeight: FontWeight.w800,
                color: AppColors.textTertiary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (group.state == StremioLinkGroupState.pending && count == 0)
            const SizedBox.shrink()
          else if (group.state == StremioLinkGroupState.error ||
              group.state == StremioLinkGroupState.stale)
            // With no choices the error row below carries the message;
            // repeating it here would double it.
            if (count > 0)
              Text(
                group.error ?? 'Failed',
                style: AppText.caption.copyWith(color: AppColors.textTertiary),
              )
            else
              const SizedBox.shrink()
          else
            Text(
              '$count',
              style: AppText.caption.copyWith(color: AppColors.textTertiary),
            ),
        ],
      ),
    );
  }
}

/// Card-shaped loading skeleton: headline-width and meta-width bars echoing
/// a real link card's shape, with a shine sweep while it is visible.
class _SkeletonCard extends StatelessWidget {
  const _SkeletonCard();

  @override
  Widget build(BuildContext context) {
    final bar = AppColors.textTertiary.withValues(alpha: 0.22);
    Widget line(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        color: bar,
      ),
    );
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: AppColors.surface2,
      ),
      child: _Shine(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            line(150, 14),
            const SizedBox(height: 8),
            line(double.infinity, 11),
            const SizedBox(height: 6),
            line(200, 11),
            const SizedBox(height: 6),
            line(110, 11),
          ],
        ),
      ),
    );
  }
}

/// A shine band sweeping left to right across [child]. Runs a few sweeps
/// then parks: a looping ticker would never settle and would hang widget
/// tests on pumpAndSettle. Disposal (rows resolving) stops it sooner.
class _Shine extends StatefulWidget {
  const _Shine({required this.child});

  final Widget child;

  @override
  State<_Shine> createState() => _ShineState();
}

class _ShineState extends State<_Shine>
    with SingleTickerProviderStateMixin {
  static const _maxSweeps = 4;
  late final AnimationController _controller = AnimationController(
    duration: const Duration(milliseconds: 1000),
    vsync: this,
  );
  var _sweeps = 0;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_onStatus);
    _controller.forward();
  }

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    if (++_sweeps >= _maxSweeps) {
      _controller.stop();
      return;
    }
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => ShaderMask(
        blendMode: BlendMode.srcATop,
        shaderCallback: (rect) {
          // A soft white band sliding across a window wider than the card
          // so it enters and exits cleanly.
          final slide =
              -rect.width + _controller.value * rect.width * 3;
          return LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [
              Colors.white.withValues(alpha: 0),
              Colors.white.withValues(alpha: 0.35),
              Colors.white.withValues(alpha: 0),
            ],
            stops: const [0.0, 0.5, 1.0],
          ).createShader(
            Rect.fromLTWH(slide, 0, rect.width, rect.height),
          );
        },
        child: child,
      ),
      child: widget.child,
    );
  }
}

/// A selectable stream with addon formatting and an optional size badge.
class _LinkCard extends StatelessWidget {
  const _LinkCard({
    required this.choice,
    required this.installationName,
    required this.formatting,
    required this.onTap,
    required this.torboxStatus,
    required this.canCopy,
  });

  final StremioLinkChoice choice;
  final String installationName;
  final TorboxFormattedStream? formatting;
  final VoidCallback onTap;
  final Widget? torboxStatus;
  final bool canCopy;

  @override
  Widget build(BuildContext context) {
    final stream = choice.stream;
    final headline =
        formatting?.title ?? _addonHeadline(choice, installationName);
    final description = formatting?.description ?? stream.description;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        onLongPress: canCopy
            ? () {
                final source = stremioVideoSource(choice);
                if (source != null) copyPlaybackLink(context, source.url);
              }
            : null,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: AppColors.surface2,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                headline,
                style: AppText.body.copyWith(fontWeight: FontWeight.w700),
              ),
              if (torboxStatus != null) torboxStatus!,
              if (description != null && description.trim().isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  description,
                  style: AppText.body.copyWith(color: AppColors.textSecondary),
                ),
              ],
              if (stream.videoSize != null && stream.videoSize! > 0) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(7),
                      color: AppColors.surface,
                    ),
                    child: Text(
                      'SIZE ${_formatStreamSize(stream.videoSize!)}',
                      style: AppText.caption.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

String _addonHeadline(StremioLinkChoice choice, String installationName) {
  final name = choice.stream.name;
  return name == null || name.trim().isEmpty ? installationName : name;
}

String _countsLine(int links, int addons) =>
    '$links link${links == 1 ? '' : 's'} · '
    '$addons addon${addons == 1 ? '' : 's'}';

/// Full-bleed header art melting into the background; title sits over
/// the fade, close floats top-right.
class _BannerHeader extends StatelessWidget {
  const _BannerHeader({
    required this.bannerUrl,
    required this.title,
    required this.subtitle,
    required this.onClose,
    this.bannerHeaders,
  });

  final String bannerUrl;
  final Map<String, String>? bannerHeaders;
  final String title;
  final String subtitle;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final surface = AppColors.surface;
    // Explicit top rounding: the banner bleeds to the sheet's top edge, so
    // it must carry the sheet's own corner radius itself.
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      child: SizedBox(
        height: 142,
        child: Stack(
          fit: StackFit.expand,
          children: [
          SizedCachedImage(
            imageUrl: bannerUrl,
            cacheManager: AppImageCache.manager,
            httpHeaders: bannerHeaders,
            fit: BoxFit.cover,
            fadeInDuration: Duration.zero,
            errorWidget: (_, _, _) =>
                ColoredBox(color: AppColors.surface2),
          ),
          // Legibility scrim up top, then a melt into the sheet background
          // along the bottom edge — no line where the image ends.
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withValues(alpha: 0.25),
                  Colors.black.withValues(alpha: 0.45),
                  surface.withValues(alpha: 0.85),
                  surface,
                ],
                stops: const [0.0, 0.55, 0.85, 1.0],
              ),
            ),
          ),
          Positioned(
            top: 10,
            right: 10,
            child: Tooltip(
              message: 'Close',
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: onClose,
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.black.withValues(alpha: 0.45),
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    color: Colors.white,
                    size: 16,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: AppText.headline.copyWith(color: Colors.white),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  subtitle,
                  style: AppText.caption.copyWith(
                    color: Colors.white.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}

String _metaLine(StremioLinkChoice choice, String installationName) {
  final size = choice.stream.videoSize;
  final subCount = choice.stream.subtitles.length;
  return [
    installationName,
    if (size != null) _formatStreamSize(size),
    if (subCount > 0) '$subCount subs',
  ].join(' · ');
}
