import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../tv/tv_settings_panel.dart';
import 'locale_controller.dart';

/// Trailing label for the App language settings row.
String appLanguageValueLabel(BuildContext context) {
  final l10n = context.l10n;
  final device = View.of(context).platformDispatcher.locale;
  if (LocaleController.followsSystem) {
    return l10n.appLanguageSystemSubtitle(
      LocaleController.nativeNameForDevice(device),
    );
  }
  return LocaleController.nativeNameFor(LocaleController.tag) ??
      LocaleController.tag;
}

/// Phone: bottom sheet with System (auto) + fixed locale list.
Future<void> pickAppLanguagePhone(BuildContext context) async {
  final l10n = context.l10n;
  final device = View.of(context).platformDispatcher.locale;
  final current = LocaleController.tag;

  final picked = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: AppColors.surface,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.75,
    ),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      final systemSubtitle = l10n.appLanguageSystemSubtitle(
        LocaleController.nativeNameForDevice(device),
      );
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 12, bottom: 8),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.textTertiary.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(l10n.appLanguage, style: AppText.headline),
              ),
            ),
            const Divider(color: AppColors.hairline, height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  ListTile(
                    title: Text(l10n.appLanguageSystem, style: AppText.body),
                    subtitle: Text(systemSubtitle, style: AppText.caption),
                    trailing: current == LocaleController.systemTag
                        ? Icon(Icons.check_rounded, color: AppColors.accent)
                        : null,
                    onTap: () => Navigator.pop(ctx, LocaleController.systemTag),
                  ),
                  for (final (tag, name) in LocaleController.options)
                    ListTile(
                      title: Text(name, style: AppText.body),
                      trailing: tag == current
                          ? Icon(Icons.check_rounded, color: AppColors.accent)
                          : null,
                      onTap: () => Navigator.pop(ctx, tag),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
  if (picked == null || picked == current) return;
  await LocaleController.setTag(picked);
}

/// TV: D-pad dialog with the same options as [pickAppLanguagePhone].
Future<void> pickAppLanguageTv(BuildContext context) async {
  final l10n = context.l10n;
  final device = View.of(context).platformDispatcher.locale;
  final current = LocaleController.tag;
  final systemSubtitle = l10n.appLanguageSystemSubtitle(
    LocaleController.nativeNameForDevice(device),
  );

  final picked = await pickInTvPanel<String>(
    Navigator.of(context),
    title: l10n.appLanguage,
    options: [
      (LocaleController.systemTag, l10n.appLanguageSystem),
      ...LocaleController.options,
    ],
    current: current,
    optionHelp: {LocaleController.systemTag: systemSubtitle},
  );
  if (picked == null || picked == current) return;
  await LocaleController.setTag(picked);
}
