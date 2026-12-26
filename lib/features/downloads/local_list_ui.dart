import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/download/download_prefs.dart';
import '../../core/download/natural_compare.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/settings_widgets.dart';
import '../../l10n/l10n.dart';
import '../settings/download_location_screen.dart' show folderLabelFromUri;

/// [items] in the order picked for the Local lists.
List<T> sortLocal<T>(
  Iterable<T> items, {
  required String Function(T) name,
  required int Function(T) modified,
  required int Function(T) size,
}) {
  final sort = sl<DownloadPrefs>().localSort;
  return items.toList()..sort((a, b) {
    final c = switch (sort) {
      'newest' => modified(b).compareTo(modified(a)),
      'largest' => size(b).compareTo(size(a)),
      _ => 0,
    };
    return c != 0 ? c : naturalCompare(name(a), name(b));
  });
}

class LocalSortButton extends StatelessWidget {
  const LocalSortButton({super.key, required this.onChanged});

  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current = sl<DownloadPrefs>().localSort;
    return PopupMenuButton<String>(
      tooltip: l10n.sortBy,
      icon: const Icon(Icons.sort_rounded, color: AppColors.textSecondary),
      // Fits the glass header, which gives a button 42.
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        fixedSize: const Size.square(42),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      onSelected: (sort) async {
        await sl<DownloadPrefs>().setLocalSort(sort);
        onChanged();
      },
      itemBuilder: (_) => [
        for (final (value, label) in [
          ('name', l10n.sortTitle),
          ('newest', l10n.sortNewest),
          ('largest', l10n.sortLargest),
        ])
          CheckedPopupMenuItem(
            value: value,
            checked: value == current,
            child: Text(label),
          ),
      ],
    );
  }
}

/// One row of a grouped list, in the Settings style: every row is its own
/// card, and the first and last round off the group.
class LocalPiece extends StatelessWidget {
  const LocalPiece({
    super.key,
    required this.index,
    required this.count,
    required this.title,
    this.titleLines = 2,
    this.subtitle,
    this.leading,
    this.dimmed = false,
    this.below,
    this.badge,
    required this.onTap,
    this.onMenu,
    this.onLongPress,
    this.subtitleColor,
    this.bottom,
  });

  final int index;
  final int count;
  final String title;
  final int titleLines;
  final String? subtitle;
  final Widget? leading;
  final bool dimmed;

  /// Under the text.
  final Widget? below;

  /// Before the menu button.
  final Widget? badge;
  final VoidCallback? onTap;

  /// Null leaves the menu button out.
  final VoidCallback? onMenu;

  /// Defaults to [onMenu].
  final VoidCallback? onLongPress;
  final Color? subtitleColor;

  /// Under the whole row, across the card.
  final Widget? bottom;

  @override
  Widget build(BuildContext context) {
    final secondary = SettingsPresentation.subtitleColor(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, index == 0 ? 0 : 3, 16, 0),
      child: ClipRRect(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(index == 0 ? 26 : 0),
          bottom: Radius.circular(index == count - 1 ? 26 : 0),
        ),
        child: SettingsPiece(
          child: SettingsPieceRow(
            leading: leading,
            onTap: onTap,
            onLongPress: onLongPress ?? onMenu,
            bottom: bottom,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ?badge,
                if (onMenu != null)
                  IconButton(
                    tooltip: context.l10n.more,
                    icon: Icon(Icons.more_vert_rounded, color: secondary),
                    onPressed: onMenu,
                  ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: titleLines,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.headline.copyWith(
                    color: dimmed
                        ? secondary
                        : Theme.of(context).colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                    fontSize: 15.5,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.body.copyWith(
                      color: subtitleColor ?? secondary,
                      fontSize: 13,
                      height: 1.3,
                    ),
                  ),
                ],
                ?below,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A picture made on the phone the first time it's shown.
class LocalPicture extends StatefulWidget {
  const LocalPicture({super.key, required this.load, required this.icon});

  final Future<String?> Function() load;
  final IconData icon;

  @override
  State<LocalPicture> createState() => _LocalPictureState();
}

class _LocalPictureState extends State<LocalPicture> {
  late final Future<String?> _path = widget.load();

  Widget get _blank => ColoredBox(
    color: AppColors.surface2,
    child: Icon(widget.icon, color: AppColors.textTertiary),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _path,
    builder: (context, snapshot) {
      final path = snapshot.data;
      if (path == null) return _blank;
      return Image.file(
        File(path),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _blank,
      );
    },
  );
}

/// What to call a picked folder: its own name.
String localFolderName(String folder) {
  final uri = Uri.parse(folder);
  // An iPhone gives a plain path, Android a document id.
  if (uri.scheme == 'file') {
    final name = uri.pathSegments.lastWhere(
      (s) => s.isNotEmpty,
      orElse: () => '',
    );
    // The top of a place in Files has a name only iOS itself uses.
    return switch (name) {
      'File Provider Storage' => 'On My iPhone',
      'com~apple~CloudDocs' => 'iCloud Drive',
      _ => name,
    };
  }
  return folderLabelFromUri(uri).split(' › ').last;
}

Future<bool> confirmLocalDelete(BuildContext context, String name, int files) =>
    AppDialog.confirm(
      context,
      title: context.l10n.delete,
      message: '$name\n\n${context.l10n.deleteFilesConfirm(files)}',
      cancelLabel: context.l10n.cancel,
      confirmLabel: context.l10n.delete,
      destructive: true,
    );
