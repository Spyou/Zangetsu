import 'package:flutter/material.dart';

import '../../core/mode/content_mode.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';
import 'local_books_tab.dart';
import 'local_list_ui.dart';
import 'local_videos_tab.dart';

/// The user's own files: videos on the phone, and manga and novels from a
/// folder they pick.
class LocalTab extends StatefulWidget {
  const LocalTab({super.key, this.query = ''});

  final String query;

  @override
  State<LocalTab> createState() => _LocalTabState();
}

class _LocalTabState extends State<LocalTab>
    with AutomaticKeepAliveClientMixin {
  ContentMode _mode = ContentMode.anime;

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = context.l10n;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (mode, label) in [
                        (ContentMode.anime, l10n.localVideos),
                        (ContentMode.manga, l10n.modeManga),
                        (ContentMode.novel, l10n.novels),
                      ])
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 8),
                          child: _chip(mode, label),
                        ),
                    ],
                  ),
                ),
              ),
              LocalSortButton(onChanged: () => setState(() {})),
            ],
          ),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: _mode == ContentMode.anime
                ? LocalVideosTab(query: widget.query)
                : LocalBooksTab(
                    key: ValueKey(_mode),
                    mode: _mode,
                    query: widget.query,
                  ),
          ),
        ),
      ],
    );
  }

  Widget _chip(ContentMode mode, String label) {
    final selected = mode == _mode;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _mode = mode),
      showCheckmark: selected,
      checkmarkColor: AppColors.accent,
      labelStyle: AppText.body.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: selected ? AppColors.accent : AppColors.textSecondary,
      ),
      backgroundColor: Colors.transparent,
      selectedColor: AppColors.accent.withValues(alpha: .16),
      side: BorderSide(
        color: selected ? Colors.transparent : AppColors.hairline,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    );
  }
}
