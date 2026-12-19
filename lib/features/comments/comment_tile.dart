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

/// Which pieces of the thread line one comment row draws. Columns are the vertical lines:
/// column 0 runs under the top comment's photo, column 1 under a first-level reply's photo, and so on.
class ThreadGuides {
  const ThreadGuides({
    this.pass = const [],
    this.elbow,
    this.elbowContinues = false,
    this.own,
  });

  /// Columns whose line runs the whole height of this row (an ancestor with more replies below).
  final List<int> pass;

  /// The column this row branches off with a rounded elbow into its photo.
  final int? elbow;

  /// The line in the elbow's column carries on below this row (there are later siblings).
  final bool elbowContinues;

  /// A line that starts under this row's own photo (it has replies showing below it).
  final int? own;

  static const none = ThreadGuides();

  bool get isEmpty => pass.isEmpty && elbow == null && own == null;

  @override
  bool operator ==(Object other) =>
      other is ThreadGuides &&
      other.elbow == elbow &&
      other.elbowContinues == elbowContinues &&
      other.own == own &&
      other.pass.length == pass.length &&
      Iterable.generate(pass.length).every((i) => pass[i] == other.pass[i]);

  @override
  int get hashCode => Object.hash(elbow, elbowContinues, own, pass.length);
}

/// Draws the quiet thread lines: a straight line under a comment's
/// photo, and a rounded elbow from it into each reply's photo.
class ThreadLinePainter extends CustomPainter {
  const ThreadLinePainter(this.guides, this.color, {this.topLevel = false});
  final ThreadGuides guides;
  final Color color;

  /// The row is the top comment (bigger photo, so its own line starts lower).
  final bool topLevel;

  /// Centre of the top comment's photo (16 + 34 / 2), and how far each level sits to the right.
  static const double x0 = 33;
  static const double stride = 38;
  static const double replyCentreY = 12 + 13;
  static const double radius = 11;
  static const double elbowLength = 20;
  static double colX(int col) => x0 + stride * col;

  @override
  void paint(Canvas canvas, Size size) {
    if (guides.isEmpty) return;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.butt; // butt: joints between rows stay seamless
    for (final col in guides.pass) {
      canvas.drawLine(
        Offset(colX(col), 0),
        Offset(colX(col), size.height),
        paint,
      );
    }
    final own = guides.own;
    if (own != null) {
      final top = topLevel ? 12.0 + 34 + 4 : 12.0 + 26 + 4;
      canvas.drawLine(
        Offset(colX(own), top),
        Offset(colX(own), size.height),
        paint,
      );
    }
    final col = guides.elbow;
    if (col == null) return;
    final x = colX(col);
    final elbow = Path()
      ..moveTo(x, 0)
      ..lineTo(x, replyCentreY - radius)
      ..arcToPoint(
        Offset(x + radius, replyCentreY),
        radius: const Radius.circular(radius),
        clockwise: false,
      )
      ..lineTo(x + elbowLength, replyCentreY);
    canvas.drawPath(elbow, paint);
    if (guides.elbowContinues) {
      // the line carries on past this reply; the elbow only branches off it
      canvas.drawLine(
        Offset(x, replyCentreY - radius),
        Offset(x, size.height),
        paint,
      );
    }
  }

  /// Painted area never takes a tap: the strips behind it fold a branch, the tile's own buttons keep working.
  @override
  bool? hitTest(Offset position) => false;

  @override
  bool shouldRepaint(ThreadLinePainter old) =>
      old.guides != guides || old.color != color || old.topLevel != topLevel;
}

class CommentTile extends StatefulWidget {
  const CommentTile({
    super.key,
    required this.comment,
    required this.onVote,
    required this.onMenu,
    this.onReply,
    this.onProfile,
    this.onToggleReplies,
    this.repliesOpen = false,
    this.loadingReplies = false,
    this.showTag = false,
    this.depth = 0,
    this.guides = ThreadGuides.none,
    this.foldedCount = 0,
    this.onUnfold,
    this.readOnly = false,
  });

  final Comment comment;
  final void Function(int value) onVote;
  final VoidCallback onMenu;
  final VoidCallback? onReply;

  /// Tap on the photo or name opens the profile card.
  final VoidCallback? onProfile;

  /// Shows or hides the replies under this comment (the "3 replies" link).
  final VoidCallback? onToggleReplies;
  final bool repliesOpen;
  final bool loadingReplies;

  /// Show the EP / CH tag (when the list mixes episodes).
  final bool showTag;

  /// 0 for a top comment, 1 to 3 for replies (each level sits one step to the right).
  final int depth;

  /// Which pieces of the thread lines this row draws.
  final ThreadGuides guides;

  /// Replies folded away under this one (shows a "Show N replies" link that calls [onUnfold]).
  final int foldedCount;
  final VoidCallback? onUnfold;

  /// Just the comment: no votes, reply or menu (the moderation lists put their own buttons below).
  final bool readOnly;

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
    final small = widget.depth > 0;
    final replies = c.replyCount;
    return CustomPaint(
      painter: ThreadLinePainter(
        widget.guides,
        AppColors.textSecondary.withValues(alpha: 0.3),
        topLevel: !small,
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          small ? ThreadLinePainter.colX(widget.depth - 1) + 25 : 16,
          12,
          12,
          4,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GestureDetector(
              onTap: widget.onProfile,
              child: CommentAvatar(author: c.author, size: small ? 26 : 34),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: GestureDetector(
                          onTap: widget.onProfile,
                          child: Text(
                            c.author.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.body.copyWith(
                              color: AppColors.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      if (c.badge != null) ...[
                        const SizedBox(width: 6),
                        _Chip(
                          c.badge == CommentBadge.admin ? 'ADMIN' : 'MOD',
                          filled: true,
                        ),
                      ],
                      if (tag != null) ...[
                        const SizedBox(width: 6),
                        _Chip(tag),
                      ],
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '· ${timeAgo(c.createdAt)}${c.editedAt != null ? ' · edited' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.caption.copyWith(
                            color: AppColors.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      if (c.pinned) ...[
                        const SizedBox(width: 6),
                        Icon(
                          Icons.push_pin_rounded,
                          size: 13,
                          color: AppColors.accent,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  _body(c),
                  if (!widget.readOnly) ...[
                    const SizedBox(height: 6),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Container(
                                decoration: BoxDecoration(
                                  color: AppColors.surface2,
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _VoteButton(
                                      icon: Icons.arrow_upward_rounded,
                                      on: c.myVote == 1,
                                      label: 'Upvote',
                                      onTap: () => widget.onVote(1),
                                    ),
                                    Flexible(
                                      child: Text(
                                        '${c.score}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppText.caption.copyWith(
                                          color: AppColors.textPrimary,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    _VoteButton(
                                      icon: Icons.arrow_downward_rounded,
                                      on: c.myVote == -1,
                                      label: 'Downvote',
                                      onTap: () => widget.onVote(-1),
                                    ),
                                  ],
                                ),
                              ),
                              if (widget.onReply != null)
                                _TextAction('Reply', widget.onReply!),
                              if (widget.foldedCount > 0 &&
                                  widget.onUnfold != null)
                                _TextAction(
                                  widget.foldedCount == 1
                                      ? 'Show 1 reply'
                                      : 'Show ${widget.foldedCount} replies',
                                  widget.onUnfold!,
                                  accent: true,
                                ),
                              if (!small &&
                                  replies > 0 &&
                                  widget.onToggleReplies != null)
                                _TextAction(
                                  widget.loadingReplies
                                      ? 'Loading…'
                                      : widget.repliesOpen
                                      ? 'Hide replies'
                                      : replies == 1
                                      ? '1 reply'
                                      : '$replies replies',
                                  widget.onToggleReplies!,
                                  accent: true,
                                ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'More',
                          onPressed: widget.onMenu,
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.more_horiz_rounded,
                            size: 20,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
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
          margin: const EdgeInsets.only(top: 2),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: AppColors.surface2,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            'Spoiler · tap to show',
            style: AppText.caption.copyWith(
              color: AppColors.textSecondary,
              fontSize: 13,
            ),
          ),
        ),
      );
    }
    final gif = c.gifUrl;
    final text = c.body.isEmpty ? null : _richBody(c.body, style);
    if (gif == null) return text ?? const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ?text,
        Padding(
          padding: EdgeInsets.only(top: text == null ? 2 : 6),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Image.network(
              gif,
              width: 220,
              height: 150,
              fit: BoxFit.cover,
              loadingBuilder: (_, child, progress) => progress == null
                  ? child
                  : Container(
                      width: 220,
                      height: 150,
                      color: AppColors.surface2,
                    ),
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

  /// `||spoiler||`, `**bold**` and `*italic*` parts of a comment.
  Widget _richBody(String body, TextStyle style) {
    final spans = <InlineSpan>[];
    var i = 0;
    for (final m in _marked.allMatches(body)) {
      if (m.start > i) spans.add(TextSpan(text: body.substring(i, m.start)));
      if (m.group(1) != null) {
        final key = m.start;
        spans.add(
          _runsRevealed.contains(key)
              ? TextSpan(text: m.group(1))
              : WidgetSpan(
                  alignment: PlaceholderAlignment.baseline,
                  baseline: TextBaseline.alphabetic,
                  child: GestureDetector(
                    onTap: () => setState(() => _runsRevealed.add(key)),
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppColors.textTertiary,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        m.group(1)!,
                        style: style.copyWith(color: Colors.transparent),
                      ),
                    ),
                  ),
                ),
        );
      } else if (m.group(2) != null) {
        spans.add(
          TextSpan(
            text: m.group(2),
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: m.group(3),
            style: const TextStyle(fontStyle: FontStyle.italic),
          ),
        );
      }
      i = m.end;
    }
    if (i < body.length) spans.add(TextSpan(text: body.substring(i)));
    return Text.rich(TextSpan(children: spans, style: style));
  }
}

final _marked = RegExp(r'\|\|(.+?)\|\||\*\*(.+?)\*\*|\*(.+?)\*', dotAll: true);

/// A commenter's photo, or their first letter on the accent colour.
class CommentAvatar extends StatelessWidget {
  const CommentAvatar({
    super.key,
    required this.size,
    this.author,
    this.name,
    this.photoUrl,
  });
  final double size;
  final CommentAuthor? author;
  final String? name;
  final String? photoUrl;

  @override
  Widget build(BuildContext context) {
    final who = author?.name ?? name ?? '';
    final url = author?.photoUrl ?? photoUrl;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppColors.accent,
        shape: BoxShape.circle,
      ),
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      child: url == null || url.isEmpty
          ? _letter(who)
          : Image.network(
              url,
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _letter(who),
            ),
    );
  }

  Widget _letter(String who) => Text(
    who.isEmpty ? '?' : who[0].toUpperCase(),
    style: TextStyle(
      color: const Color(0xFF14120B),
      fontSize: size * 0.42,
      fontWeight: FontWeight.w800,
    ),
  );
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
        fontSize: 10,
        fontWeight: FontWeight.w800,
        color: filled ? AppColors.accent : AppColors.textSecondary,
      ),
    ),
  );
}

class _TextAction extends StatelessWidget {
  const _TextAction(this.label, this.onTap, {this.accent = false});
  final String label;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onTap,
    style: TextButton.styleFrom(
      minimumSize: const Size(48, 36),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      foregroundColor: accent ? AppColors.accent : AppColors.textSecondary,
    ),
    child: Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppText.caption.copyWith(
        fontWeight: FontWeight.w700,
        fontSize: 12.5,
        color: accent ? AppColors.accent : AppColors.textSecondary,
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
    style: IconButton.styleFrom(
      minimumSize: const Size(40, 32),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    icon: Icon(
      icon,
      size: 18,
      color: on ? AppColors.accent : AppColors.textSecondary,
    ),
  );
}
