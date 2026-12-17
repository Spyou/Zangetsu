import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import 'comments_models.dart';
import 'comments_subject.dart';

String timeAgo(DateTime t, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inMinutes < 1) return 'now';
  if (d.inMinutes < 60) return '${d.inMinutes}m';
  if (d.inHours < 24) return '${d.inHours}h';
  if (d.inDays < 30) return '${d.inDays}d';
  if (d.inDays < 365) return '${d.inDays ~/ 30}mo';
  return '${d.inDays ~/ 365}y';
}

/// `||hidden||` parts of a body, as (text, hidden) runs.
List<(String, bool)> spoilerRuns(String body) {
  final out = <(String, bool)>[];
  var i = 0;
  for (final m in RegExp(r'\|\|(.+?)\|\|', dotAll: true).allMatches(body)) {
    if (m.start > i) out.add((body.substring(i, m.start), false));
    out.add((m.group(1)!, true));
    i = m.end;
  }
  if (i < body.length) out.add((body.substring(i), false));
  return out;
}

class CommentTile extends StatefulWidget {
  const CommentTile({
    super.key,
    required this.comment,
    required this.onVote,
    required this.onMenu,
    this.onReply,
    this.showTag = false,
    this.indent = false,
  });

  final Comment comment;
  final void Function(int value) onVote;
  final VoidCallback onMenu;
  final VoidCallback? onReply;

  /// Show the EP / CH tag (when the list mixes episodes).
  final bool showTag;
  final bool indent;

  @override
  State<CommentTile> createState() => _CommentTileState();
}

class _CommentTileState extends State<CommentTile> {
  bool _revealed = false;
  final _runsRevealed = <int>{};

  @override
  Widget build(BuildContext context) {
    final c = widget.comment;
    final tag = widget.showTag ? CommentTarget.tag(c.subjectKey) : null;
    return Padding(
      padding: EdgeInsets.fromLTRB(widget.indent ? 52 : 16, 10, 8, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Avatar(author: c.author),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        c.author.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.caption.copyWith(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (c.badge != null) ...[
                      const SizedBox(width: 6),
                      _Chip(
                        c.badge == CommentBadge.admin ? 'Admin' : 'Mod',
                        filled: true,
                      ),
                    ],
                    if (tag != null) ...[const SizedBox(width: 6), _Chip(tag)],
                    const SizedBox(width: 8),
                    Text(
                      '${timeAgo(c.createdAt)}${c.editedAt != null ? ' · edited' : ''}',
                      style: AppText.caption.copyWith(
                        color: AppColors.textTertiary,
                        fontSize: 12,
                      ),
                    ),
                    const Spacer(),
                    if (c.pinned)
                      Icon(
                        Icons.push_pin_rounded,
                        size: 14,
                        color: AppColors.accent,
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                _body(c),
                const SizedBox(height: 2),
                Row(
                  children: [
                    _VoteButton(
                      icon: Icons.arrow_upward_rounded,
                      on: c.myVote == 1,
                      label: 'Upvote',
                      onTap: () => widget.onVote(1),
                    ),
                    Text(
                      '${c.score}',
                      style: AppText.caption.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    _VoteButton(
                      icon: Icons.arrow_downward_rounded,
                      on: c.myVote == -1,
                      label: 'Downvote',
                      onTap: () => widget.onVote(-1),
                    ),
                    if (widget.onReply != null)
                      TextButton(
                        onPressed: widget.onReply,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 40),
                          foregroundColor: AppColors.textSecondary,
                        ),
                        child: Text(
                          c.replyCount > 0
                              ? '${c.replyCount} replies'
                              : 'Reply',
                          style: AppText.caption,
                        ),
                      ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'More',
                      onPressed: widget.onMenu,
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 20,
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(Comment c) {
    final style = AppText.body.copyWith(
      color: AppColors.textPrimary,
      fontSize: 14.5,
      height: 1.35,
    );
    if (c.isSpoiler && !_revealed) {
      return GestureDetector(
        onTap: () => setState(() => _revealed = true),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.surface2,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            'Spoiler · tap to show',
            style: AppText.caption.copyWith(color: AppColors.textSecondary),
          ),
        ),
      );
    }
    final runs = spoilerRuns(c.body);
    final gif = c.gifUrl;
    final text = c.body.isEmpty ? null : _richBody(runs, style);
    if (gif == null) return text ?? const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ?text,
        Padding(
          padding: EdgeInsets.only(top: text == null ? 0 : 6),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Image.network(
              gif,
              width: 220,
              height: 150,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                width: 220,
                height: 150,
                color: AppColors.surface2,
                alignment: Alignment.center,
                child: Text(
                  "GIF couldn't load",
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _richBody(List<(String, bool)> runs, TextStyle style) {
    return Text.rich(
      TextSpan(
        children: [
          for (var i = 0; i < runs.length; i++)
            if (runs[i].$2 && !_runsRevealed.contains(i))
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: GestureDetector(
                  onTap: () => setState(() => _runsRevealed.add(i)),
                  child: Container(
                    color: AppColors.textTertiary,
                    child: Text(
                      runs[i].$1,
                      style: style.copyWith(color: Colors.transparent),
                    ),
                  ),
                ),
              )
            else
              TextSpan(text: runs[i].$1),
        ],
        style: style,
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.author});
  final CommentAuthor author;

  @override
  Widget build(BuildContext context) {
    final url = author.photoUrl;
    return CircleAvatar(
      radius: 16,
      backgroundColor: AppColors.surface2,
      foregroundImage: url == null || url.isEmpty ? null : NetworkImage(url),
      child: Text(
        author.name.isEmpty ? '?' : author.name[0].toUpperCase(),
        style: AppText.caption.copyWith(color: AppColors.textSecondary),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, {this.filled = false});
  final String text;
  final bool filled;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: filled ? AppColors.accentSoft : AppColors.surface2,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: AppText.caption.copyWith(
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
        color: filled ? AppColors.accent : AppColors.textSecondary,
      ),
    ),
  );
}

class _VoteButton extends StatelessWidget {
  const _VoteButton({
    required this.icon,
    required this.on,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final bool on;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: label,
    onPressed: onTap,
    constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
    padding: EdgeInsets.zero,
    icon: Icon(
      icon,
      size: 18,
      color: on ? AppColors.accent : AppColors.textTertiary,
    ),
  );
}
