import 'package:flutter/material.dart';

import '../../core/models/episode.dart';
import '../../core/locale/locale_controller.dart';
import '../../core/models/episode_title.dart';
import '../../core/playback/skip_service.dart';
import '../../core/theme/app_colors.dart';
import '../../l10n/app_localizations_en.dart';
import '../../l10n/l10n.dart';

/// Colors for the native Up Next card, matching the app's active profile /
/// AMOLED / Material You theme.
class NextUpThemePalette {
  const NextUpThemePalette({
    required this.primary,
    required this.onPrimary,
    required this.surfaceContainerHigh,
    required this.surfaceContainerHighest,
    required this.outlineVariant,
    required this.onSurface,
    required this.onSurfaceVariant,
  });

  final Color primary;
  final Color onPrimary;
  final Color surfaceContainerHigh;
  final Color surfaceContainerHighest;
  final Color outlineVariant;
  final Color onSurface;
  final Color onSurfaceVariant;

  factory NextUpThemePalette.resolve(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary == AppColors.textPrimary
        ? scheme.secondary
        : scheme.primary;
    final surfaceHigh =
        scheme.surfaceContainerHigh != const Color(0xFF2B2930)
        ? scheme.surfaceContainerHigh
        : AppColors.surface2;
    final surfaceHighest =
        scheme.surfaceContainerHighest != const Color(0xFF36343B)
        ? scheme.surfaceContainerHighest
        : Color.lerp(surfaceHigh, scheme.onSurface, 0.09)!;
    final outline = surfaceHigh == AppColors.defaultSurface2
        ? const Color(0xFF2C2C36)
        : Color.lerp(surfaceHigh, scheme.onSurface, 0.07)!;
    return NextUpThemePalette(
      primary: primary,
      onPrimary: Colors.white,
      surfaceContainerHigh: surfaceHigh,
      surfaceContainerHighest: surfaceHighest,
      outlineVariant: outline,
      onSurface: scheme.onSurface,
      onSurfaceVariant: AppColors.textSecondary,
    );
  }

  factory NextUpThemePalette.defaults() {
    final surfaceHigh = AppColors.surface2;
    final outline = surfaceHigh == AppColors.defaultSurface2
        ? const Color(0xFF2C2C36)
        : Color.lerp(surfaceHigh, AppColors.textPrimary, 0.07)!;
    return NextUpThemePalette(
      primary: AppColors.accent,
      onPrimary: Colors.white,
      surfaceContainerHigh: surfaceHigh,
      surfaceContainerHighest: Color.lerp(
        surfaceHigh,
        AppColors.textPrimary,
        0.09,
      )!,
      outlineVariant: outline,
      onSurface: AppColors.textPrimary,
      onSurfaceVariant: AppColors.textSecondary,
    );
  }

  Map<String, int> toNativeMap() => <String, int>{
    'nextUpPrimaryColor': primary.toARGB32(),
    'nextUpSurfaceColor': surfaceContainerHigh.toARGB32(),
    'nextUpSurfaceHighestColor': surfaceContainerHighest.toARGB32(),
    'nextUpOutlineColor': outlineVariant.toARGB32(),
    'nextUpOnSurfaceColor': onSurface.toARGB32(),
    'nextUpOnSurfaceVariantColor': onSurfaceVariant.toARGB32(),
  };
}

/// Returns the clean deduplicated episode name (without `Ep X · ` prefix) for
/// passing episode metadata lists to native Kotlin.
String cleanNextEpisodeTitleText({
  required Episode episode,
  required int index,
  String? showTitle,
}) {
  final epNum = episodeNumberInt(episode) ?? (index + 1);
  var raw = episodeDisplayTitle(episode, number: epNum) ?? '';
  if (raw.isEmpty) return '';
  final parts = raw
      .split(RegExp(r'\s*[·|]\s*'))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.length > 1) {
    final seen = <String>{};
    final deduped = <String>[];
    for (final p in parts) {
      final norm = p.toLowerCase();
      if (norm == 'ep $epNum' || norm == 'episode $epNum') continue;
      if (seen.add(norm)) deduped.add(p);
    }
    raw = deduped.join(' · ');
  }
  final lower = raw.toLowerCase();
  final show = (showTitle ?? '').trim().toLowerCase();
  if (lower == 'episode $epNum' ||
      lower == 'ep $epNum' ||
      (show.isNotEmpty && lower == show)) {
    return '';
  }
  return raw;
}

/// The two texts the native card needs, handed over `zangetsu/phone_player`.
Map<String, String> nextUpStringsMap(AppLocalizations l10n) => <String, String>{
  'headerTemplate': l10n.nextUpHeader(999).replaceAll('999', '{seconds}'),
  'epPrefixTemplate': l10n.nextUpEpisodePrefix('__NUM__'),
};

// launchPhonePlayback can run from a State.initState (PlayerScreen), where
// reading Theme or Localizations from the context is an error in debug builds
// and used to stop the player from opening. These two resolve what the context
// offers and fall back to the app's own colours and locale.

/// [NextUpThemePalette.resolve], or the app's default palette when the context
/// can't be read yet.
NextUpThemePalette nextUpPaletteFor(BuildContext context) {
  try {
    return NextUpThemePalette.resolve(context);
  } catch (_) {
    return NextUpThemePalette.defaults();
  }
}

/// The context's translations, or the app's chosen (else the device's) locale
/// when the context can't be read yet, else English.
AppLocalizations nextUpL10nFor(BuildContext context) {
  try {
    return context.l10n;
  } catch (_) {
    try {
      return lookupAppLocalizations(
        LocaleController.locale ??
            WidgetsBinding.instance.platformDispatcher.locale,
      );
    } catch (_) {
      return AppLocalizationsEn();
    }
  }
}

/// When the Up Next card should appear, in milliseconds: the start of the
/// earliest real ending (one that starts past 45% of the episode), else the
/// last 12–34 seconds depending on the countdown. Null when there is no usable
/// duration. Matches the native player's rule.
int? nextUpTriggerMs({
  required List<SkipInterval> skips,
  required int durationMs,
  required int countdownSeconds,
}) {
  if (durationMs <= 0) return null;
  final minValid = durationMs >= 120000
      ? (durationMs * 0.45).toInt()
      : (durationMs > 30000 ? 30000 : 1);
  int? earliest;
  for (final s in skips) {
    if (!isEndingSkip(s.type)) continue;
    final start = s.start.inMilliseconds;
    if (start >= minValid && start < durationMs) {
      if (earliest == null || start < earliest) earliest = start;
    }
  }
  if (earliest != null) return earliest;
  if (durationMs <= 30000) return null;
  final lead = (countdownSeconds + 4).clamp(12, 34);
  return (durationMs - lead * 1000).clamp(1, durationMs - 1000);
}
