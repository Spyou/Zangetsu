import 'package:flutter/material.dart';

import '../../core/i18n/source_languages.dart';
import '../../core/prefs/source_lang_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_list_focusable.dart';
import '../../l10n/l10n.dart';

/// Multi-select language picker for the Mihon/Aniyomi catalogs. One row per
/// filterable language; toggling writes straight through to [prefs] so the
/// lists that listen to it re-filter live.
///
/// [present] is the set of language codes your installed sources actually use.
/// It is merged into the built-in list, because the built-in list cannot be
/// finished: 41 codes in the real Mihon catalogue are missing from it (`tl`,
/// `gl`, `mo`, `other`…), and a language with no row here is a language
/// [sourceLangVisible] refuses to filter — which is exactly why MangaDot kept
/// listing Moldovan and Guarani after you'd chosen English.
///
/// D-pad navigable, for the TV screens.
Future<void> showSourceLanguageSheetTv(
  BuildContext context,
  LangPrefs prefs, {
  Set<String> present = const {},
}) {
  final codes = _codesFor(present);
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.7),
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setSheet) {
          final enabled = prefs.enabled ?? defaultSourceLangs();
          return Center(
            child: Container(
              width: 460,
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.82,
              ),
              padding: const EdgeInsets.symmetric(vertical: 16),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
                    child: Text(context.l10n.languages, style: AppText.headline),
                  ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        for (var i = 0; i < codes.length; i++)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 3,
                              horizontal: 4,
                            ),
                            child: TvListFocusable(
                              autofocus: i == 0,
                              semanticLabel: sourceLangLabel(codes[i]),
                              onTap: () {
                                final next = {...enabled};
                                if (next.contains(codes[i])) {
                                  next.remove(codes[i]);
                                } else {
                                  next.add(codes[i]);
                                }
                                prefs.setEnabled(next);
                                setSheet(() {});
                              },
                              builder: (focused) {
                                final on = enabled.contains(codes[i]);
                                return Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 12,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.surface2,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        on
                                            ? Icons.check_box_rounded
                                            : Icons
                                                .check_box_outline_blank_rounded,
                                        color: on
                                            ? AppColors.accent
                                            : AppColors.textSecondary,
                                        size: 20,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: ExcludeSemantics(
                                          child: Text(
                                            sourceLangLabel(codes[i]),
                                            style: AppText.body,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

/// The built-in list plus anything your sources actually use, English first.
/// An unknown code has no friendly name, so [sourceLangLabel] shows the code
/// itself — better than the language being unfilterable.
List<String> _codesFor(Set<String> present) {
  final known = sortedSourceLangCodes();
  final extra = present.where((c) => !kSourceLanguages.containsKey(c)).toList()
    ..sort();
  return [...known, ...extra];
}
