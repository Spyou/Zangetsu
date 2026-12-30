import 'package:flutter/material.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_text_field.dart';
import '../../l10n/l10n.dart';

/// Whether an extension/plugin row matches a search [query].
///
/// Case-insensitive substring on [name]; a query that exactly equals the
/// row's [lang] code (e.g. "en", "id") also matches. An empty/blank query
/// matches everything.
bool sourceSearchMatches(String query, String name, [String? lang]) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  if (name.toLowerCase().contains(q)) return true;
  return lang != null && lang.trim().toLowerCase() == q;
}

/// The shared search box used by the provider screens (phone + TV).
///
/// Purely presentational: the owning screen holds the [controller] and
/// rebuilds itself from [onChanged].
///
/// On TV this uses [TvTextField] so D-pad focus does **not** raise the
/// leanback IME (a bare [TextField] would steal arrows and open the
/// keyboard the moment focus lands from a source row below). OK/Select
/// opens the keyboard when the user actually wants to type.
class SourcesSearchField extends StatelessWidget {
  const SourcesSearchField({
    super.key,
    required this.controller,
    required this.onChanged,
    this.hint,
    this.onTvSubmitted,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final String? hint;

  /// Done on the TV keyboard, which otherwise leaves nothing focused.
  final VoidCallback? onTvSubmitted;

  @override
  Widget build(BuildContext context) {
    final isTv = sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
    final decoration = InputDecoration(
      hintText: hint ?? context.l10n.srcSearchExtensions,
      hintStyle: AppText.body.copyWith(color: AppColors.textSecondary),
      prefixIcon: const Icon(
        Icons.search,
        color: AppColors.textSecondary,
        size: 20,
      ),
      suffixIcon: controller.text.isEmpty
          ? null
          : Focus(
              // Clear is tap/OK-reachable via the field itself on phone;
              // on TV keep it out of D-pad traversal so arrows stay on the
              // search field ↔ tabs ↔ list path.
              canRequestFocus: false,
              skipTraversal: true,
              descendantsAreFocusable: !isTv,
              descendantsAreTraversable: !isTv,
              // The TV field is one merged semantics node, which a button
              // appearing inside it breaks.
              child: ExcludeSemantics(
                excluding: isTv,
                child: IconButton(
                  icon: const Icon(
                    Icons.close,
                    color: AppColors.textSecondary,
                    size: 18,
                  ),
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                ),
              ),
            ),
      isDense: true,
      filled: true,
      fillColor: isTv
          ? Colors.white.withValues(alpha: 0.07)
          : AppColors.surface2,
      contentPadding: isTv
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10)
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(isTv ? 12 : 28),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(isTv ? 12 : 28),
        borderSide: BorderSide(color: AppColors.accent, width: 1.5),
      ),
    );

    if (isTv) {
      return TvTextField(
        controller: controller,
        onChanged: onChanged,
        onSubmitted: (_) => onTvSubmitted?.call(),
        style: AppText.body,
        cursorColor: AppColors.accent,
        decoration: decoration,
      );
    }

    return TextField(
      controller: controller,
      onChanged: onChanged,
      style: AppText.body,
      cursorColor: AppColors.accent,
      decoration: decoration,
    );
  }
}
