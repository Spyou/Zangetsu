import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';

/// The app's own scheme is a bare dark one and its sheets are transparent, so
/// the listening controls bring a full Material 3 scheme built from the accent.
ColorScheme ttsScheme() => ColorScheme.fromSeed(
  seedColor: AppColors.accent,
  brightness: Brightness.dark,
);
