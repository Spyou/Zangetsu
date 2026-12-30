import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../core/i18n/source_languages.dart';
import '../../core/prefs/source_lang_prefs.dart';
import '../../core/tv/tv_settings_panel.dart';

/// The Languages list of a provider's TV page. One row per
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
class TvSourceLanguages extends StatelessWidget {
  const TvSourceLanguages({
    super.key,
    required this.prefs,
    this.present = const {},
  });

  final LangPrefs prefs;
  final Set<String> present;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: prefs,
    builder: (context, _) {
      final codes = _codesFor(present);
      final enabled = prefs.enabled ?? defaultSourceLangs();
      return ListView.builder(
        padding: const EdgeInsets.only(bottom: 14),
        scrollCacheExtent: const ScrollCacheExtent.pixels(400),
        itemCount: codes.length,
        itemBuilder: (context, i) {
          final code = codes[i];
          final on = enabled.contains(code);
          final label = sourceLangLabel(code);
          return TvSettingsRow(
            title: label,
            help: on
                ? 'OK to hide $label sources'
                : 'OK to show $label sources',
            semanticLabel: '$label, ${on ? 'on' : 'off'}',
            trailing: TvSettingsSwitch(value: on),
            onTap: () {
              final next = {...enabled};
              if (!next.remove(code)) next.add(code);
              prefs.setEnabled(next);
            },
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
