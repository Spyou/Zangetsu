import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../l10n/l10n.dart';

enum ReaderMenuAction {
  autoScroll,
  translatePage,
  openInWebView,
  openInBrowser,
  toggleRead,
}

/// The ⋮ menu, anchored under the button at [anchor]. Only holds what has no
/// button of its own.
Future<ReaderMenuAction?> showReaderMenu(
  BuildContext context, {
  required GlobalKey anchor,
  required bool canBrowse,
  required bool markedRead,
  bool canTranslate = false,
}) async {
  final box = anchor.currentContext?.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (box == null || overlay == null) return null;
  final origin = box.localToGlobal(Offset.zero, ancestor: overlay);
  final l = context.l10n;
  PopupMenuItem<ReaderMenuAction> item(
    ReaderMenuAction action,
    IconData icon,
    String label, {
    Key? key,
  }) => PopupMenuItem(
    key: key,
    value: action,
    child: Row(
      children: [
        Icon(icon, size: 20, color: AppColors.textSecondary),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.body,
          ),
        ),
      ],
    ),
  );
  return showMenu<ReaderMenuAction>(
    context: context,
    position: RelativeRect.fromLTRB(
      origin.dx,
      origin.dy + box.size.height + 4,
      overlay.size.width - origin.dx - box.size.width,
      0,
    ),
    color: AppColors.surface,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    items: [
      item(
        ReaderMenuAction.autoScroll,
        Icons.play_circle_outline_rounded,
        l.autoScroll,
        key: const ValueKey('reader-menu-auto-scroll'),
      ),
      if (canTranslate)
        item(
          ReaderMenuAction.translatePage,
          Icons.translate_rounded,
          l.mangaPageTranslationTitle,
          key: const ValueKey('reader-menu-translate-page'),
        ),
      // Hidden rather than greyed when the source has no page for this
      // chapter — see source_actions.chapterWebUrl.
      if (canBrowse) ...[
        item(ReaderMenuAction.openInWebView, Icons.public_rounded, l.webView),
        item(
          ReaderMenuAction.openInBrowser,
          Icons.open_in_new_rounded,
          l.openInBrowser,
        ),
      ],
      item(
        ReaderMenuAction.toggleRead,
        markedRead
            ? Icons.remove_done_rounded
            : Icons.check_circle_outline_rounded,
        markedRead ? l.markAsUnread : l.markAsRead,
      ),
    ],
  );
}
