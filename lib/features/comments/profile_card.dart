import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_toast.dart';
import 'comment_tile.dart';
import 'comments_cubit.dart';
import 'comments_models.dart';

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Small sheet about a commenter: photo, name, badge, join month, two counts,
/// and Report / Block (Unblock once blocked). Opened from a comment's avatar or name.
Future<void> showCommentProfile(
  BuildContext context,
  CommentsThreadCubit cubit,
  Comment comment,
) {
  final overlay = Overlay.maybeOf(context);
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
    ),
    builder: (_) =>
        _ProfileCard(cubit: cubit, comment: comment, overlay: overlay),
  );
}

class _ProfileCard extends StatefulWidget {
  const _ProfileCard({
    required this.cubit,
    required this.comment,
    required this.overlay,
  });
  final CommentsThreadCubit cubit;
  final Comment comment;
  final OverlayState? overlay;

  @override
  State<_ProfileCard> createState() => _ProfileCardState();
}

class _ProfileCardState extends State<_ProfileCard> {
  CommentProfile? _p;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await widget.cubit.profile(widget.comment);
      if (mounted) setState(() => _p = p);
    } on CommentsException {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _toast(String m) {
    final o = widget.overlay;
    if (o != null && o.mounted) showAppToastIn(o, m);
  }

  Future<void> _do(Future<void> Function() f, String done) async {
    try {
      await f();
      _toast(done);
    } on CommentsException catch (e) {
      _toast(e.message);
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        child: p == null
            ? SizedBox(
                height: 120,
                child: Center(
                  child: _failed
                      ? Text(
                          "Couldn't load this profile.",
                          style: AppText.caption,
                        )
                      : const CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : _body(p),
      ),
    );
  }

  Widget _body(CommentProfile p) {
    final joined = p.joined == null
        ? null
        : 'Joined ${_months[p.joined!.month - 1]} ${p.joined!.year}';
    final sub = p.blocked ? 'Blocked by you' : joined;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            CommentAvatar(author: p.author, size: 68),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          p.author.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.body.copyWith(
                            color: AppColors.textPrimary,
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (p.badge != null || p.mine) ...[
                        const SizedBox(width: 6),
                        _Badge(
                          p.mine
                              ? 'YOU'
                              : p.badge == CommentBadge.admin
                              ? 'ADMIN'
                              : 'MOD',
                        ),
                      ],
                    ],
                  ),
                  if (sub != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(sub, style: AppText.caption),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface2,
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              _Stat('${p.comments}', 'Comments'),
              _Stat('${p.votes}', 'Votes'),
            ],
          ),
        ),
        if (!p.mine) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _Btn(
                  Icons.flag_outlined,
                  'Report',
                  const Color(0xFFFF8F86),
                  () => _do(
                    () => widget.cubit.report(widget.comment, 'other'),
                    'Reported. Thank you.',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: p.blocked
                    ? _Btn(
                        Icons.lock_open_rounded,
                        'Unblock',
                        AppColors.accent,
                        () => _do(
                          () => widget.cubit.unblock(widget.comment),
                          'Unblocked',
                        ),
                      )
                    : _Btn(
                        Icons.block_rounded,
                        'Block',
                        AppColors.textPrimary,
                        () => _do(
                          () => widget.cubit.block(widget.comment),
                          'Blocked',
                        ),
                      ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            p.blocked
                ? 'Their comments stay hidden for you.'
                : 'Blocking hides their comments from you only.',
            style: AppText.caption,
          ),
        ],
      ],
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: AppColors.accentSoft,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: AppText.caption.copyWith(
        fontSize: 10,
        fontWeight: FontWeight.w800,
        color: AppColors.accent,
      ),
    ),
  );
}

class _Stat extends StatelessWidget {
  const _Stat(this.value, this.label);
  final String value;
  final String label;
  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      children: [
        Text(
          value,
          style: AppText.body.copyWith(
            color: AppColors.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        Text(label, style: AppText.caption.copyWith(fontSize: 11)),
      ],
    ),
  );
}

class _Btn extends StatelessWidget {
  const _Btn(this.icon, this.label, this.color, this.onTap);
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.surface2,
    borderRadius: BorderRadius.circular(24),
    child: InkWell(
      borderRadius: BorderRadius.circular(24),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 13),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 6),
            Text(
              label,
              style: AppText.body.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
