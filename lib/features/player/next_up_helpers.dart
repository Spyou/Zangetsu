import 'package:flutter/material.dart';

import '../../core/models/episode.dart';
import '../../core/locale/locale_controller.dart';
import '../../core/models/episode_title.dart';
import '../../core/theme/app_colors.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/app_localizations_en.dart';
import '../../l10n/l10n.dart';

/// Material 3 color palette for the dock-sized Next Episode pill, matching
/// Zangetsu's active profile / AMOLED / Material You theme.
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

/// Builds the deduplicated `Ep X · <Title>` line for the Next Episode pill.
/// Strips redundant episode markers (`Ep X`, `Episode X`, `S1 E2`), duplicate
/// `·` segments, and exact show-title repeats so an episode title never
/// appears twice.
String formatDeduplicatedNextEpisodeTitle({
  required Episode? episode,
  required int index,
  required String Function(String number) epPrefix,
  String? showTitle,
}) {
  final epNum = episode != null
      ? (episodeNumberInt(episode) ?? (index + 1))
      : (index + 1);
  final prefix = epPrefix('$epNum');
  if (episode == null) return prefix;

  var raw = episodeDisplayTitle(episode, number: epNum) ?? '';
  if (raw.isEmpty) return prefix;

  // Collapse repeated `·` or `-` separated duplicate tokens (e.g. "Foo · Foo").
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
      if (norm == prefix.toLowerCase() || norm == 'episode $epNum') continue;
      if (seen.add(norm)) deduped.add(p);
    }
    raw = deduped.join(' · ');
  }

  final lower = raw.toLowerCase();
  final show = (showTitle ?? '').trim().toLowerCase();
  if (raw.isEmpty ||
      lower == prefix.toLowerCase() ||
      lower == 'episode $epNum' ||
      lower == 'ep $epNum' ||
      (show.isNotEmpty && lower == show)) {
    return prefix;
  }
  return '$prefix · $raw';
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

/// Builds the localized string bundle handed Dart→Kotlin over `zangetsu/phone_player`.
Map<String, String> nextUpStringsMap(AppLocalizations l10n) => <String, String>{
  'headerTemplate': l10n.nextUpHeader(999).replaceAll('999', '{seconds}'),
  'headerWaiting': l10n.nextUpHeaderWaiting,
  'finding': l10n.nextUpFindingLink,
  'bufferingTemplate': l10n.nextUpBufferingSource('__SRC__'),
  'buffering': l10n.nextUpBuffering,
  'stillBufferingTemplate': l10n.nextUpStillBufferingSource('__SRC__'),
  'stillBuffering': l10n.nextUpStillBuffering,
  'readyTemplate': l10n.nextUpReadySource('__SRC__'),
  'ready': l10n.nextUpReady,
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
