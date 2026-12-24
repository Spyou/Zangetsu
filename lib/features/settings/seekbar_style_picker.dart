import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/playback/playback_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/settings_search_target.dart';
import '../../core/ui/settings_widgets.dart';
import '../player/wavy_seekbar.dart';

/// Two side-by-side visual progress-bar preview cards (`Wavy` vs `Normal`)
/// rendered inside **Settings → Playback** (`Seekbar style`).
class SeekbarStylePicker extends StatelessWidget {
  const SeekbarStylePicker({
    super.key,
    required this.title,
    required this.currentStyle,
    required this.wavyLabel,
    required this.normalLabel,
    required this.onChanged,
  });

  final String title;
  final String currentStyle;
  final String wavyLabel;
  final String normalLabel;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final normalized = PlaybackPrefs.normalizeSeekbarStyle(currentStyle);
    final primary = resolveWavyPrimaryColor(context);
    final scheme = Theme.of(context).colorScheme;
    final mobile = SettingsPresentation.useMobile(context);
    final isLight = scheme.brightness == Brightness.light;

    final content = Padding(
      padding: EdgeInsets.fromLTRB(
        mobile ? 16 : 15,
        mobile ? 13 : 12,
        mobile ? 16 : 15,
        14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: mobile ? 40 : 34,
                height: mobile ? 40 : 34,
                alignment: Alignment.center,
                decoration: mobile
                    ? SettingsPresentation.badge(context)
                    : BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                      ),
                child: Icon(
                  Icons.waves_rounded,
                  color: mobile
                      ? SettingsPresentation.accent(
                          context,
                          SettingsPresentation.cardColor(context),
                        )
                      : AppColors.textSecondary,
                  size: mobile ? 21 : 19,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  title,
                  style: AppText.headline.copyWith(
                    color: mobile ? scheme.onSurface : AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 15.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _PreviewCard(
                  cardKey: const ValueKey('seekbar-style-wavy'),
                  label: wavyLabel,
                  selected: normalized == PlaybackPrefs.seekbarStyleWavy,
                  primaryColor: primary,
                  painter: WavySeekbarPainter(
                    progress: 0.50,
                    buffered: 0.72,
                    primaryColor: primary,
                    phase: 0.9,
                    ampMultiplier: 1.0,
                    horizontalPadding: 10.0,
                    trackHeight: 4.0,
                  ),
                  onTap: () => onChanged(PlaybackPrefs.seekbarStyleWavy),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _PreviewCard(
                  cardKey: const ValueKey('seekbar-style-normal'),
                  label: normalLabel,
                  selected: normalized == PlaybackPrefs.seekbarStyleNormal,
                  primaryColor: primary,
                  painter: _NormalSeekbarPreviewPainter(
                    progress: 0.50,
                    buffered: 0.72,
                    primaryColor: primary,
                    isLight: isLight,
                  ),
                  onTap: () => onChanged(PlaybackPrefs.seekbarStyleNormal),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    return SettingsSearchTarget.reveal(context, title, (_) => content);
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({
    required this.cardKey,
    required this.label,
    required this.selected,
    required this.primaryColor,
    required this.painter,
    required this.onTap,
  });

  final Key cardKey;
  final String label;
  final bool selected;
  final Color primaryColor;
  final CustomPainter painter;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final mobile = SettingsPresentation.useMobile(context);
    final scheme = Theme.of(context).colorScheme;
    final isLight = scheme.brightness == Brightness.light;
    final cardBg = SettingsPresentation.cardColor(context);
    final baseSurface = !mobile
        ? AppColors.surface2
        : isLight
        ? scheme.surfaceContainerHigh
        : Color.lerp(cardBg, Colors.white, 0.05)!;
    final fill = Color.lerp(
      baseSurface,
      primaryColor,
      selected ? (isLight ? 0.12 : 0.16) : (isLight ? 0.02 : 0.04),
    )!;
    final borderColor = selected
        ? primaryColor
        : mobile
        ? SettingsPresentation.borderColor(context)
        : AppColors.hairline;

    return Semantics(
      container: true,
      button: true,
      selected: selected,
      child: Material(
        color: fill,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: cardKey,
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          splashColor: primaryColor.withValues(alpha: 0.14),
          highlightColor: primaryColor.withValues(alpha: 0.10),
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 14, 10, 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: borderColor,
                width: selected ? 2.2 : 1.0,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 36,
                  width: double.infinity,
                  child: CustomPaint(painter: painter),
                ),
                const SizedBox(height: 6),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.headline.copyWith(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: selected
                        ? primaryColor
                        : (mobile
                              ? SettingsPresentation.subtitleColor(context)
                              : AppColors.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NormalSeekbarPreviewPainter extends CustomPainter {
  const _NormalSeekbarPreviewPainter({
    required this.progress,
    required this.buffered,
    required this.primaryColor,
    required this.isLight,
  });

  final double progress;
  final double buffered;
  final Color primaryColor;
  final bool isLight;

  @override
  void paint(Canvas canvas, Size size) {
    const horizontalPadding = 10.0;
    const trackHeight = 5.5;
    final left = horizontalPadding;
    final right = math.max(left, size.width - horizontalPadding);
    final width = right - left;
    if (width <= 0) return;

    final baseY = WavySeekbarPainter.resolveBaseY(size);
    final top = baseY - trackHeight * 0.5;
    final bottom = baseY + trackHeight * 0.5;
    const radius = Radius.circular(trackHeight * 0.5);

    final paint = Paint()..style = PaintingStyle.fill;

    // Remaining track.
    paint.color = isLight
        ? Colors.black.withValues(alpha: 0.12)
        : Colors.white24;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTRB(left, top, right, bottom), radius),
      paint,
    );

    // Buffered ahead.
    final bufferedRight = left + width * buffered.clamp(0.0, 1.0);
    paint.color = isLight
        ? Colors.black.withValues(alpha: 0.28)
        : Colors.white.withValues(alpha: 0.50);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(left, top, bufferedRight, bottom),
        radius,
      ),
      paint,
    );

    // Played segment.
    final thumbX = left + width * progress.clamp(0.0, 1.0);
    paint.color = primaryColor;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTRB(left, top, thumbX, bottom), radius),
      paint,
    );

    // Crisp thumb.
    paint.color = isLight ? primaryColor : Colors.white;
    canvas.drawCircle(Offset(thumbX, baseY), 6.5, paint);
  }

  @override
  bool shouldRepaint(covariant _NormalSeekbarPreviewPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.buffered != buffered ||
        oldDelegate.primaryColor != primaryColor ||
        oldDelegate.isLight != isLight;
  }
}
