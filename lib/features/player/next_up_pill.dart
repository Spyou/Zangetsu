import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'next_up_helpers.dart';

/// The Up Next pill for the mpv player: thumbnail, "UP NEXT · 6s", the next
/// episode's name, a play-now button, a dismiss button and a shrinking line.
/// Same look as the native player's card.
class NextUpPill extends StatelessWidget {
  const NextUpPill({
    super.key,
    required this.remainingMs,
    required this.totalMs,
    required this.header,
    required this.title,
    required this.thumbUrl,
    required this.onPlay,
    required this.onDismiss,
    this.thumbHeaders,
  });

  /// Milliseconds left; only the pill rebuilds as it ticks.
  final ValueListenable<int> remainingMs;
  final int totalMs;

  /// Builds "UP NEXT · {seconds}s" for the seconds left.
  final String Function(int seconds) header;
  final String title;
  final String thumbUrl;
  final Map<String, String>? thumbHeaders;
  final VoidCallback onPlay;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = NextUpThemePalette.resolve(context);
    return Material(
      color: Colors.transparent,
      elevation: 6,
      shadowColor: Colors.black54,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onPlay,
        child: Container(
          width: 256,
          height: 60,
          decoration: ShapeDecoration(
            color: c.surfaceContainerHigh,
            shape: StadiumBorder(side: BorderSide(color: c.outlineVariant)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
                child: Row(
                  children: [
                    ClipOval(
                      child: SizedBox(
                        width: 36,
                        height: 36,
                        child: thumbUrl.isEmpty
                            ? ColoredBox(color: c.surfaceContainerHighest)
                            : CachedNetworkImage(
                                imageUrl: thumbUrl,
                                httpHeaders: thumbHeaders,
                                fit: BoxFit.cover,
                                errorWidget: (_, _, _) =>
                                    ColoredBox(color: c.surfaceContainerHighest),
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ValueListenableBuilder<int>(
                            valueListenable: remainingMs,
                            builder: (_, ms, _) => Text(
                              header((ms / 1000).ceil()),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: c.primary,
                                fontSize: 10,
                                fontWeight: FontWeight.w500,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.onSurface,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    _RoundButton(
                      size: 28,
                      fill: c.primary,
                      icon: Icons.play_arrow_rounded,
                      iconColor: Colors.white,
                      onTap: onPlay,
                    ),
                    const SizedBox(width: 6),
                    _RoundButton(
                      size: 26,
                      fill: c.surfaceContainerHighest,
                      border: c.outlineVariant,
                      icon: Icons.close_rounded,
                      iconColor: c.onSurface.withValues(alpha: 0.82),
                      onTap: onDismiss,
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ValueListenableBuilder<int>(
                  valueListenable: remainingMs,
                  builder: (_, ms, _) => Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: (ms / totalMs).clamp(0.0, 1.0),
                      child: Container(height: 2, color: c.primary),
                    ),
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

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.size,
    required this.fill,
    required this.icon,
    required this.iconColor,
    required this.onTap,
    this.border,
  });

  final double size;
  final Color fill;
  final Color? border;
  final IconData icon;
  final Color iconColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: fill,
        border: border == null ? null : Border.all(color: border!),
      ),
      child: Icon(icon, size: size * 0.66, color: iconColor),
    ),
  );
}
