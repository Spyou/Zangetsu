import 'package:flutter/material.dart';

import '../../core/playback/playback_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/settings_search_target.dart';
import '../player/wavy_seekbar.dart' show resolveWavyPrimaryColor;

class PlayerUiStylePicker extends StatelessWidget {
  const PlayerUiStylePicker({
    super.key,
    required this.title,
    required this.currentStyle,
    required this.classicLabel,
    required this.glassLabel,
    required this.onChanged,
  });

  final String title;
  final String currentStyle;
  final String classicLabel;
  final String glassLabel;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final active = PlaybackPrefs.normalizePlayerUiStyle(currentStyle);
    final accent = resolveWavyPrimaryColor(context);
    return SettingsSearchTarget.reveal(
      context,
      title,
      (_) => Padding(
        padding: const EdgeInsets.fromLTRB(15, 12, 15, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: AppText.headline),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: _card(PlaybackPrefs.playerUiClassic, classicLabel, active, accent)),
              const SizedBox(width: 12),
              Expanded(child: _card(PlaybackPrefs.playerUiGlassDock, glassLabel, active, accent)),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _card(String style, String label, String active, Color accent) {
    final selected = style == active;
    final radius = BorderRadius.circular(18);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: Color.lerp(AppColors.surface2, accent, selected ? .14 : .04),
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('player-ui-style-$style'),
          onTap: () => onChanged(style),
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 14, 10, 12),
            decoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(
                color: selected ? accent : AppColors.hairline,
                width: selected ? 2.2 : 1,
              ),
            ),
            child: Column(
              children: [
                AspectRatio(
                  aspectRatio: 2,
                  child: CustomPaint(
                    painter: _PlayerPreview(
                      glass: style == PlaybackPrefs.playerUiGlassDock,
                      accent: accent,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (selected) ...[
                      Icon(Icons.check, size: 14, color: accent),
                      const SizedBox(width: 4),
                    ],
                    Flexible(child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.headline.copyWith(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: selected ? accent : AppColors.textSecondary,
                      ),
                    )),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayerPreview extends CustomPainter {
  const _PlayerPreview({required this.glass, required this.accent});

  final bool glass;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 120, size.height / 60);
    final paint = Paint()..color = const Color(0xFF151E2A);
    final frame = RRect.fromLTRBR(0, 0, 120, 60, const Radius.circular(6));
    canvas.drawRRect(frame, paint);
    canvas.clipRRect(frame);

    void pill(double x, double y, double w, double h, {bool frost = true}) {
      final rounded = RRect.fromLTRBR(x, y, x + w, y + h, Radius.circular(h / 2));
      paint
        ..color = frost ? const Color(0x63445366) : const Color(0xFFCED8E4)
        ..style = PaintingStyle.fill;
      canvas.drawRRect(rounded, paint);
      if (frost) {
        paint
          ..color = const Color(0x66FFFFFF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = .65;
        canvas.drawRRect(rounded, paint);
      }
    }

    if (glass) {
      pill(78, 5, 27, 8);
      pill(108, 5, 8, 8);
      pill(37, 22, 10, 10);
      pill(53, 20, 14, 14);
      pill(73, 22, 10, 10);
      pill(6, 36, 26, 3, frost: false);
      pill(6, 41, 20, 1.5, frost: false);
      pill(6, 51, 37, 6);
      pill(96, 51, 18, 6);
    } else {
      pill(5, 6, 7, 7, frost: false);
      pill(16, 8, 30, 2, frost: false);
      pill(108, 8, 7, 2, frost: false);
      pill(53, 20, 14, 14);
      pill(18, 51, 22, 6);
      pill(47, 51, 26, 6);
      pill(80, 51, 22, 6);
    }
    final play = Path()
      ..moveTo(58, 24)
      ..lineTo(63, 27)
      ..lineTo(58, 30)
      ..close();
    paint
      ..style = PaintingStyle.fill
      ..color = Colors.white;
    canvas.drawPath(play, paint);
    paint.color = const Color(0xFF718093);
    canvas.drawRect(const Rect.fromLTWH(6, 46, 108, 1.5), paint);
    paint.color = accent;
    canvas.drawRect(const Rect.fromLTWH(6, 46, 25, 1.5), paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PlayerPreview oldDelegate) =>
      glass != oldDelegate.glass || accent != oldDelegate.accent;
}
