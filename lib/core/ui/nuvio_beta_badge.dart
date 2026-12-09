import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../theme/app_colors.dart';

/// Subtle `BETA` pill shown on experimental Nuvio provider surfaces.
// Adapted from PR #232 by Goutam Bohra (frmewtwo).
class NuvioBetaBadge extends StatelessWidget {
  const NuvioBetaBadge({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 7,
        vertical: compact ? 1.5 : 2.5,
      ),
      decoration: BoxDecoration(
        color: AppColors.accentSoft,
        borderRadius: BorderRadius.circular(compact ? 5 : 6),
        border: Border.all(
          color: AppColors.accent.withValues(alpha: 0.45),
          width: compact ? 0.8 : 1,
        ),
      ),
      child: Text(
        context.l10n.nuvioBetaBadge,
        style: TextStyle(
          fontSize: compact ? 9 : 10,
          fontWeight: FontWeight.w800,
          letterSpacing: compact ? 0.6 : 0.7,
          color: AppColors.accent,
        ),
      ),
    );
  }
}
