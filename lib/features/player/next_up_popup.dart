import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/models/episode.dart';
import '../../l10n/l10n.dart';
import 'next_up_helpers.dart';

/// Pre-buffering readiness states surfaced on the Next Episode pill.
enum NextUpPreloadStatus { finding, buffering, ready }

class NextUpPreloadState {
  const NextUpPreloadState({
    required this.targetIndex,
    required this.status,
    this.sourceLabel = '',
  });

  final int targetIndex;
  final NextUpPreloadStatus status;
  final String sourceLabel;
}

/// Dock-sized Material 3 Full-Pill Next Episode countdown card.
///
/// Solid matte [NextUpThemePalette.surfaceContainerHigh], `1dp` `outlineVariant`
/// border, `999dp` pill radius, `2dp` bottom countdown progress line, `28dp`
/// circular thumbnail, 3-line deduplicated metadata stack, and `24dp` Play +
/// `22dp` tonal Cancel buttons. Strictly no blur and no background poster art.
class NextUpPopup extends StatelessWidget {
  const NextUpPopup({
    super.key,
    required this.episode,
    required this.episodeIndex,
    required this.secondsLeft,
    required this.progress,
    required this.preloadState,
    required this.onPlayNow,
    required this.onDismiss,
    this.showTitle,
    this.coverFallback,
    this.coverHeaders,
    this.maxWidth = 212,
  });

  final Episode? episode;
  final int episodeIndex;
  final int secondsLeft;
  final double progress;
  final NextUpPreloadState? preloadState;
  final VoidCallback onPlayNow;
  final VoidCallback onDismiss;
  final String? showTitle;
  final String? coverFallback;
  final Map<String, String>? coverHeaders;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = NextUpThemePalette.resolve(context);
    final width = math.min(212.0, math.max(168.0, maxWidth));
    final thumbUrl = (episode?.thumbnail?.trim().isNotEmpty ?? false)
        ? episode!.thumbnail!.trim()
        : (coverFallback?.trim() ?? '');
    final titleText = formatDeduplicatedNextEpisodeTitle(
      episode: episode,
      index: episodeIndex,
      epPrefix: l10n.nextUpEpisodePrefix,
      showTitle: showTitle,
    );
    final statusText = _statusText(context, preloadState);

    return Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
        width: width,
        height: 52,
        child: Material(
          color: palette.surfaceContainerHigh,
          elevation: 6,
          shadowColor: Colors.black54,
          shape: StadiumBorder(
            side: BorderSide(color: palette.outlineVariant, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPlayNow,
            customBorder: const StadiumBorder(),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 5, 8, 7),
                  child: Row(
                    children: [
                      ClipOval(
                        child: Container(
                          width: 28,
                          height: 28,
                          color: palette.surfaceContainerHighest,
                          child: thumbUrl.isNotEmpty
                              ? CachedNetworkImage(
                                  imageUrl: thumbUrl,
                                  httpHeaders: coverHeaders,
                                  fit: BoxFit.cover,
                                  errorWidget: (_, _, _) => const SizedBox(),
                                )
                              : const SizedBox(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              l10n.nextUpHeader(secondsLeft),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: palette.primary,
                                height: 1.15,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            const SizedBox(height: 0.5),
                            Text(
                              titleText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: palette.onSurface,
                                height: 1.15,
                              ),
                            ),
                            const SizedBox(height: 0.5),
                            Text(
                              statusText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w400,
                                color: palette.onSurfaceVariant,
                                height: 1.15,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Semantics(
                        button: true,
                        label: l10n.play,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: onPlayNow,
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: palette.primary,
                              shape: BoxShape.circle,
                            ),
                            alignment: Alignment.center,
                            child: const Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 16,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Semantics(
                        button: true,
                        label: l10n.dismiss,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: onDismiss,
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: palette.surfaceContainerHighest,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: palette.outlineVariant,
                                width: 1,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.close_rounded,
                              color: palette.onSurface.withValues(alpha: 0.82),
                              size: 13,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 2,
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: progress.clamp(0.0, 1.0),
                    child: ColoredBox(color: palette.primary),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _statusText(BuildContext context, NextUpPreloadState? state) {
    final l10n = context.l10n;
    if (state == null || state.status == NextUpPreloadStatus.finding) {
      return '● ${l10n.nextUpFindingLink}';
    }
    final src = state.sourceLabel.trim();
    return switch (state.status) {
      NextUpPreloadStatus.finding => '● ${l10n.nextUpFindingLink}',
      NextUpPreloadStatus.buffering =>
        '● ${src.isNotEmpty ? l10n.nextUpBufferingSource(src) : l10n.nextUpBuffering}',
      NextUpPreloadStatus.ready =>
        '● ${src.isNotEmpty ? l10n.nextUpReadySource(src) : l10n.nextUpReady}',
    };
  }
}
