import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';

/// Hive box name for persisted Mihon repo URLs.
///
/// Deliberately separate from `kAniyomiReposBoxName` ('aniyomi_repos') so the
/// two repo lists (and the extensions installed from them) never collide.
const String kMihonReposBoxName = 'mihon_repos';

// ---------------------------------------------------------------------------
// Public add-repo dialog (structural twin of AniyomiAddRepoDialog)
// ---------------------------------------------------------------------------

/// Dialog for adding a Mihon manga extension repository.
///
/// Returns the chosen repo URL (base URL without `/index.json`) via
/// [Navigator.pop(context, url)] when the user picks a recommendation or
/// submits the URL field.  Returns null on cancel.
///
/// [alreadyAddedUrls] marks repos that have already been added so they show
/// an "Added" label instead of an context.l10n.navTabsAdd button.
///
/// Structural twin of `AniyomiAddRepoDialog`
/// (`lib/features/sources/aniyomi_repo_tab.dart`) — deliberately duplicated
/// rather than shared (spec Decision 3).
class MihonAddRepoDialog extends StatefulWidget {
  const MihonAddRepoDialog({super.key, this.alreadyAddedUrls = const {}});

  final Set<String> alreadyAddedUrls;

  @override
  State<MihonAddRepoDialog> createState() => _MihonAddRepoDialogState();
}

class _MihonAddRepoDialogState extends State<MihonAddRepoDialog> {
  final _urlCtrl = TextEditingController();

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _urlCtrl.text.trim();
    if (url.isNotEmpty) Navigator.pop(context, url);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text(context.l10n.addMihonRepo, style: AppText.headline),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _urlCtrl,
              autofocus: false,
              keyboardType: TextInputType.url,
              cursorColor: AppColors.accent,
              style: AppText.body.copyWith(color: AppColors.textPrimary),
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: context.l10n.repoBaseUrl,
                hintText: context.l10n.repoBaseUrlHint,
              ),
            ),
            const SizedBox(height: 10),
            Text(context.l10n.pasteRepoBaseUrlMihon, style: AppText.caption),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            context.l10n.cancel,
            style: AppText.body.copyWith(color: AppColors.textSecondary),
          ),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.accent,
            foregroundColor: Colors.white,
          ),
          onPressed: _submit,
          child: Text(context.l10n.navTabsAdd),
        ),
      ],
    );
  }
}
