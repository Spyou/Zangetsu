import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/di/injector.dart';
import '../../core/profiles/klipy_gif_service.dart';
import '../../core/profiles/viewer_profile.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/app_toast.dart';
import 'comment_thread_tree.dart';
import 'comment_tile.dart';
import 'comments_api.dart';
import 'comments_cubit.dart';
import 'comments_gate.dart';
import 'comment_notifications.dart';
import 'comments_models.dart';
import 'comments_subject.dart';
import 'moderation.dart';
import 'admin_panel.dart' show chooseCommentBanDuration;
import 'profile_card.dart';

/// One episode or chapter the chips can pick.
typedef CommentEpisode = ({double? number, int? season});

/// The Comments tab on the Detail page: pick an episode, read and post.
class CommentsTab extends StatefulWidget {
  const CommentsTab({
    super.key,
    required this.target,
    required this.episodes,
    required this.profileId,
    required this.isKids,
    required this.signedIn,
    this.initialNumber,
    this.focusCommentId,
    this.onFocusOpened,
    this.showChips = true,
    this.sheetTabs = false,
  });

  final CommentTarget target;
  final List<CommentEpisode> episodes;
  final String profileId;
  final bool isKids;
  final bool signedIn;

  /// Episode to open first (e.g. the one being watched). Defaults to the first.
  final double? initialNumber;

  /// A comment to open straight away (a notification's), on its own screen with its thread.
  final int? focusCommentId;

  /// Called when that screen opens, so a rebuilt tab does not open it again.
  final VoidCallback? onFocusOpened;

  /// Off when only one episode is on offer (the player's sheet).
  final bool showChips;

  /// Underlined Top / Newest tabs, like the native player's sheet.
  final bool sheetTabs;

  @override
  State<CommentsTab> createState() => _CommentsTabState();
}

class _CommentsTabState extends State<CommentsTab> {
  late final CommentsAccountCubit _account = sl<CommentsAccountCubit>();
  CommentsThreadCubit? _thread;
  Future<void>? _loaded;
  int _index = 0;

  /// The comment the box is replying to, if any.
  final _replyTo = ValueNotifier<Comment?>(null);

  bool get _single =>
      widget.target.isFilm || widget.episodes.isEmpty || !widget.showChips;

  @override
  void initState() {
    super.initState();
    final i = widget.episodes.indexWhere(
      (e) => e.number != null && e.number == widget.initialNumber,
    );
    _index = i < 0 ? 0 : i;
    if (widget.signedIn) _account.refresh();
    _open();
    final focus = widget.focusCommentId;
    if (focus != null) unawaited(_focus(focus));
  }

  /// Opens the comment a notification pointed at: its thread on its own screen, the comment lit up.
  Future<void> _focus(int id) async {
    var cubit = _thread;
    await _loaded;
    if (cubit == null || !mounted || cubit != _thread) return;
    var got = await cubit.focus(id);
    if (got == null || !mounted || cubit != _thread) return;
    if (got.comment.subjectKey != cubit.subject) {
      // the tab opened on another episode than the comment's: switch to it, then open the comment
      final keys = [
        for (final e in widget.episodes)
          widget.target.subject(number: e.number, season: e.season),
      ];
      final at = keys.indexOf(got.comment.subjectKey);
      if (_single || at < 0) return;
      setState(() {
        _index = at;
        _replyTo.value = null;
        _open();
      });
      cubit = _thread;
      await _loaded;
      if (cubit == null || !mounted || cubit != _thread) return;
      got = await cubit.focus(id);
      if (got == null || !mounted || cubit != _thread) return;
      if (got.comment.subjectKey != cubit.subject) return;
    }
    widget.onFocusOpened?.call();
    final thread = cubit;
    final found = got;
    final top = found.top;
    final replies = thread.state.replies[top.id] ?? const <Comment>[];
    // Shown inline under the top comment when it fits; a reply that would sit behind "Continue thread"
    // starts its own screen from the reply it answers, so it is always on screen.
    var branch = top;
    if (found.comment.id != top.id &&
        !buildThreadNodes(
          replies,
        ).any((n) => n.comment.id == found.comment.id)) {
      final to = found.comment.replyTo?.id;
      branch = replies.where((r) => r.id == to).firstOrNull ?? top;
    }
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => BlocProvider.value(
            value: thread,
            child: _BranchPage(
              top: top,
              branch: branch,
              focusId: found.comment.id,
              account: _account,
              profileId: widget.profileId,
              signedIn: widget.signedIn,
              isKids: widget.isKids,
              replyTo: ValueNotifier<Comment?>(branch),
            ),
          ),
        ),
      ),
    );
  }

  String? _subject() {
    if (widget.target.isFilm || widget.episodes.isEmpty) {
      return widget.target.subject();
    }
    final e = widget.episodes[_index];
    return widget.target.subject(number: e.number, season: e.season);
  }

  void _open() {
    _thread?.close();
    final s = _subject();
    if (s == null) {
      _thread = null;
      return;
    }
    final cubit = _thread = CommentsThreadCubit(sl<CommentsApi>(), s);
    _loaded = cubit.load();
  }

  @override
  void dispose() {
    _thread?.close();
    _replyTo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reading =
        widget.target.type.name == 'manga' ||
        widget.target.type.name == 'novel';
    if (widget.target.showKey == null) {
      return _note('Comments are not available for this title yet.');
    }
    final thread = _thread;
    return Column(
      children: [
        Expanded(
          child: thread == null
              ? _note('No comments for this one.')
              : BlocProvider.value(
                  key: ValueKey(thread),
                  value: thread,
                  child: Column(
                    children: [
                      _Header(
                        sheetTabs: widget.sheetTabs,
                        episodes: _single
                            ? null
                            : [
                                for (var i = 0; i < widget.episodes.length; i++)
                                  _epLabel(
                                    reading,
                                    widget.episodes[i].number,
                                    i,
                                  ),
                              ],
                        index: _index,
                        onPick: (i) => setState(() {
                          _index = i;
                          _replyTo.value = null;
                          _open();
                        }),
                      ),
                      Expanded(
                        child: _Thread(
                          account: _account,
                          profileId: widget.profileId,
                          signedIn: widget.signedIn,
                          isKids: widget.isKids,
                          replyTo: _replyTo,
                        ),
                      ),
                      _Composer(
                        account: _account,
                        profileId: widget.profileId,
                        isKids: widget.isKids,
                        signedIn: widget.signedIn,
                        replyTo: _replyTo,
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _note(String t) => Center(
    child: Text(
      t,
      style: AppText.body.copyWith(color: AppColors.textSecondary),
    ),
  );
}

class _Thread extends StatelessWidget {
  const _Thread({
    required this.account,
    required this.profileId,
    required this.signedIn,
    this.isKids = false,
    required this.replyTo,
  });
  final CommentsAccountCubit account;
  final String profileId;
  final bool signedIn;
  final bool isKids;
  final ValueNotifier<Comment?> replyTo;

  void _openBranch(BuildContext context, Comment top, Comment branch) {
    final cubit = context.read<CommentsThreadCubit>();
    final reply = ValueNotifier<Comment?>(branch);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BlocProvider.value(
          value: cubit,
          child: _BranchPage(
            top: top,
            branch: branch,
            account: account,
            profileId: profileId,
            signedIn: signedIn,
            isKids: isKids,
            replyTo: reply,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<CommentsThreadCubit>();
    return BlocConsumer<CommentsThreadCubit, CommentsThreadState>(
      listenWhen: (a, b) => b.error != null && a.error != b.error,
      listener: (c, s) {
        showAppToast(c, s.error!.message);
        cubit.clearError();
      },
      builder: (context, s) {
        final Widget child;
        if (s.status == CommentsStatus.loading) {
          child = const _Skeleton(key: ValueKey('skeleton'));
        } else if (s.status == CommentsStatus.failed) {
          child = Center(
            key: const ValueKey('failed'),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  s.error?.message ?? 'Could not load comments.',
                  style: AppText.body.copyWith(color: AppColors.textSecondary),
                ),
                TextButton(onPressed: cubit.load, child: const Text('Retry')),
              ],
            ),
          );
        } else {
          final all = [...s.pinned, ...s.items];
          child = ListView.builder(
            key: ValueKey('list-${s.sort}'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 16),
            itemCount: all.isEmpty ? 1 : all.length + 1,
            itemBuilder: (context, i) {
              if (all.isEmpty) return const _Empty();
              if (i == all.length) {
                if (s.next == null) return const SizedBox.shrink();
                return TextButton(
                  onPressed: s.loadingMore ? null : cubit.loadMore,
                  child: Text(s.loadingMore ? 'Loading…' : 'Load more'),
                );
              }
              return _Item(
                key: ValueKey(all[i].id),
                comment: all[i],
                state: s,
                signedIn: signedIn,
                replyTo: replyTo,
                onContinue: (top, branch) => _openBranch(context, top, branch),
              );
            },
          );
        }
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          child: child,
        );
      },
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 72, 32, 32),
    child: Column(
      children: [
        Text(
          'No comments yet',
          style: AppText.body.copyWith(
            color: AppColors.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Be the first to say something about this one.',
          textAlign: TextAlign.center,
          style: AppText.body.copyWith(color: AppColors.textSecondary),
        ),
      ],
    ),
  );
}

String _epLabel(bool reading, double? n, int i) =>
    '${reading ? 'CH' : 'EP'} ${n == null ? i + 1 : (n == n.roundToDouble() ? n.round() : n)}';

/// Top / Newest as two equal tabs with an accent underline and a hairline.
class _SortTabs extends StatelessWidget {
  const _SortTabs();

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<CommentsThreadCubit>();
    return BlocSelector<CommentsThreadCubit, CommentsThreadState, String>(
      selector: (s) => s.sort,
      builder: (context, sort) => Container(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: AppColors.hairline)),
        ),
        child: Row(
          children: [
            for (final (id, label) in const [('top', 'Top'), ('new', 'Newest')])
              Expanded(
                child: InkWell(
                  onTap: () => cubit.setSort(id),
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          width: 3,
                          color: sort == id
                              ? AppColors.accent
                              : Colors.transparent,
                        ),
                      ),
                    ),
                    child: Text(
                      label,
                      style: AppText.body.copyWith(
                        fontWeight: FontWeight.w700,
                        color: sort == id
                            ? AppColors.accent
                            : AppColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Small Top / Newest chips on the left, the episode dropdown on the right.
class _Header extends StatelessWidget {
  const _Header({
    required this.episodes,
    required this.index,
    required this.onPick,
    this.sheetTabs = false,
  });
  final List<String>? episodes;
  final int index;
  final void Function(int) onPick;
  final bool sheetTabs;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<CommentsThreadCubit>();
    if (sheetTabs) return const _SortTabs();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: BlocSelector<CommentsThreadCubit, CommentsThreadState, String>(
        selector: (s) => s.sort,
        // Full width, or the pills shrink-wrap and bunch up in the middle:
        // Top/Newest sit left, the episode dropdown sits right.
        builder: (context, sort) => SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 8,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (id, label) in const [
                    ('top', 'Top'),
                    ('new', 'Newest'),
                  ])
                    _Pill(
                      label,
                      selected: sort == id,
                      onTap: () => cubit.setSort(id),
                    ),
                ],
              ),
              if (episodes != null && episodes!.isNotEmpty)
                PopupMenuButton<int>(
                  initialValue: index,
                  onSelected: onPick,
                  color: AppColors.surface2,
                  constraints: const BoxConstraints(
                    minWidth: 120,
                    maxHeight: 380,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  position: PopupMenuPosition.under,
                  itemBuilder: (_) => [
                    for (var i = 0; i < episodes!.length; i++)
                      PopupMenuItem<int>(
                        value: i,
                        height: 44,
                        child: Text(
                          episodes![i],
                          style: AppText.body.copyWith(
                            fontWeight: i == index
                                ? FontWeight.w800
                                : FontWeight.w500,
                            color: i == index
                                ? AppColors.accent
                                : AppColors.textPrimary,
                          ),
                        ),
                      ),
                  ],
                  child: _Pill(
                    episodes![index.clamp(0, episodes!.length - 1)],
                    selected: true,
                    trailing: Icons.arrow_drop_down_rounded,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.label, {required this.selected, this.onTap, this.trailing});
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? trailing;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? AppColors.accent : AppColors.textSecondary;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        height: 32,
        padding: EdgeInsets.only(left: 14, right: trailing == null ? 14 : 6),
        decoration: BoxDecoration(
          color: selected ? AppColors.accentSoft : AppColors.surface2,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
            ),
            if (trailing != null) Icon(trailing, size: 22, color: fg),
          ],
        ),
      ),
    );
  }
}

/// Grey shining placeholder rows while comments load.
class _Skeleton extends StatefulWidget {
  const _Skeleton({super.key});
  @override
  State<_Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<_Skeleton>
    with SingleTickerProviderStateMixin {
  late final _ctl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  )..repeat();

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  // A share of the row, not fixed pixels: the shimmer also shows in the
  // narrow reader sheet and on small screens, where fixed bars overflowed.
  Widget _bar(double w, double h) => FractionallySizedBox(
    widthFactor: (w / 260).clamp(0.2, 1.0),
    alignment: Alignment.centerLeft,
    child: Container(
      height: h,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(h / 2),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: AnimatedBuilder(
      animation: _ctl,
      builder: (context, child) => ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (r) => LinearGradient(
          begin: Alignment(-1.6 + 3.2 * _ctl.value, 0),
          end: Alignment(-0.6 + 3.2 * _ctl.value, 0),
          colors: [
            AppColors.surface2,
            AppColors.surface2.withValues(alpha: 0.45),
            AppColors.surface2,
          ],
        ).createShader(r),
        child: child,
      ),
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        child: Column(
          children: [
            for (var i = 0; i < 4; i++)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _bar(110, 11),
                          const SizedBox(height: 9),
                          _bar(230 - i * 18.0, 11),
                          const SizedBox(height: 7),
                          _bar(150 + i * 12.0, 11),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

class _Item extends StatefulWidget {
  const _Item({
    super.key,
    required this.comment,
    required this.state,
    required this.signedIn,
    required this.replyTo,
    this.onContinue,
    this.threadTop,
    this.startOpen = false,
    this.highlightId,
  });

  /// The comment drawn at the top (a top comment, or the reply a branch screen starts from).
  final Comment comment;
  final CommentsThreadState state;
  final bool signedIn;
  final ValueNotifier<Comment?> replyTo;

  /// "Continue thread": open a deeper branch on its own screen (top comment, branch start).
  final void Function(Comment top, Comment branch)? onContinue;

  /// On a branch screen, the real top comment of the thread (its replies hold the whole tree).
  final Comment? threadTop;

  /// Opens with its replies showing (the screen for one notification's thread).
  final bool startOpen;

  /// The comment a notification pointed at: it is scrolled into view and lit up for a moment.
  final int? highlightId;
  @override
  State<_Item> createState() => _ItemState();
}

class _ItemState extends State<_Item> {
  late bool _open = widget.threadTop != null || widget.startOpen;

  /// Replies whose own replies are folded away.
  final _folded = <int>{};

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<CommentsThreadCubit>();
    final c = widget.comment;
    final top = widget.threadTop ?? c;
    final branch = widget.threadTop != null;
    final all = widget.state.replies[top.id] ?? const <Comment>[];
    final nodes = _open
        ? buildThreadNodes(all, branch: branch ? c.id : null, folded: _folded)
        : const <ThreadNode>[];
    final loading = widget.state.loadingReplies.contains(top.id);
    final hasMore = widget.state.replyCursors[top.id] != null;
    final retry =
        !widget.state.replyCursors.containsKey(top.id) &&
        top.replyCount > 0 &&
        !loading;
    final footer = _open && (hasMore || retry);
    final showTopLine = _open && nodes.isNotEmpty;
    return Column(
      children: [
        _row(
          context,
          CommentTile(
            comment: c,
            guides: showTopLine || (_open && footer)
                ? const ThreadGuides(own: 0)
                : ThreadGuides.none,
            onVote: (v) => _needSignIn(context) ? null : cubit.vote(c, v),
            onMenu: () => _menu(context, cubit, c),
            onProfile: () => _profile(context, cubit, c),
            onReply: () {
              if (!_open && c.replyCount > 0) cubit.loadReplies(c.id);
              setState(() => _open = true);
              widget.replyTo.value = c;
            },
            repliesOpen: _open,
            loadingReplies: _open && loading && nodes.isEmpty,
            // a branch screen is already open: no "hide replies" there
            onToggleReplies: branch
                ? null
                : () {
                    if (!_open) cubit.loadReplies(c.id);
                    setState(() => _open = !_open);
                  },
          ),
          strips: showTopLine
              ? [(0, () => setState(() => _open = false), true)]
              : const [],
          id: c.id,
        ),
        for (final n in nodes) ..._nodeRows(context, cubit, n, top, footer),
        if (footer)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 48),
              child: TextButton(
                onPressed: loading
                    ? null
                    : () => cubit.loadReplies(top.id, more: hasMore),
                child: Text(
                  loading
                      ? 'Loading…'
                      : hasMore
                      ? 'Load more replies'
                      : 'Retry loading replies',
                ),
              ),
            ),
          ),
      ],
    );
  }

  List<Widget> _nodeRows(
    BuildContext context,
    CommentsThreadCubit cubit,
    ThreadNode n,
    Comment top,
    bool footer,
  ) {
    final r = n.comment;
    final col = n.depth - 1;
    final guides = ThreadGuides(
      pass: n.pass,
      elbow: col,
      elbowContinues: !n.last,
      own: n.kids > 0 ? n.depth : null,
    );
    void foldAncestor(int column) {
      // column k >= 1 belongs to the reply at depth k, which is ancestors[k - 1]
      setState(() => _folded.add(n.ancestors[column - 1]));
    }

    final tile = _row(
      context,
      CommentTile(
        comment: r,
        depth: n.depth,
        guides: guides,
        foldedCount: n.foldedCount,
        onUnfold: () => setState(() => _folded.remove(r.id)),
        onVote: (v) => _needSignIn(context) ? null : cubit.vote(r, v),
        onMenu: () => _menu(context, cubit, r),
        onProfile: () => _profile(context, cubit, r),
        // answering a reply files it under this thread; the server records who it answers
        onReply: () => widget.replyTo.value = r,
      ),
      strips: [
        for (final k in {...n.pass, col})
          (
            k,
            () => k == 0 ? setState(() => _open = false) : foldAncestor(k),
            true,
          ),
        if (n.kids > 0)
          (n.depth, () => setState(() => _folded.add(r.id)), false),
      ],
      id: r.id,
    );
    return [
      tile,
      if (n.cut > 0)
        Padding(
          padding: EdgeInsetsDirectional.only(
            start: ThreadLinePainter.colX(n.depth - 1) + 25,
            bottom: 6,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: GestureDetector(
              key: ValueKey('continue-${r.id}'),
              onTap: () => widget.onContinue?.call(top, r),
              child: Text(
                'Continue thread →',
                style: AppText.caption.copyWith(
                  color: AppColors.accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
    ];
  }

  /// A row with invisible strips over its line columns: tap a line to fold that branch.
  /// A strip sits left of every body, so it never covers a button. `(column, onTap, fromTop)`.
  Widget _row(
    BuildContext context,
    Widget tile, {
    required List<(int, VoidCallback, bool)> strips,
    int? id,
  }) {
    final row = strips.isEmpty
        ? tile
        : Stack(
            children: [
              tile,
              for (final (col, tap, fromTop) in strips)
                PositionedDirectional(
                  start: ThreadLinePainter.colX(col) - 10,
                  top: fromTop ? 0 : 12 + 26 + 6,
                  bottom: 0,
                  width: 20,
                  child: Semantics(
                    button: true,
                    label: 'Fold replies',
                    child: GestureDetector(
                      key: ValueKey('thread-line-$col'),
                      behavior: HitTestBehavior.translucent,
                      onTap: tap,
                    ),
                  ),
                ),
            ],
          );
    return id != null && id == widget.highlightId ? _Flash(child: row) : row;
  }

  bool _needSignIn(BuildContext context) {
    if (widget.signedIn) return false;
    showAppToast(context, const CommentsException('NOT_SIGNED_IN').message);
    return true;
  }

  void _profile(BuildContext context, CommentsThreadCubit cubit, Comment c) {
    if (_needSignIn(context)) return;
    showCommentProfile(context, cubit, c);
  }

  Future<bool> _confirmDelete(BuildContext context) => AppDialog.confirm(
    context,
    title: 'Delete comment?',
    message: 'This can\'t be undone.',
    confirmLabel: 'Delete',
    destructive: true,
  );

  Future<void> _menu(
    BuildContext context,
    CommentsThreadCubit cubit,
    Comment c,
  ) async {
    final overlay = Overlay.maybeOf(context);
    void toast(String message) {
      if (overlay != null && overlay.mounted) showAppToastIn(overlay, message);
    }

    Future<void> run(Future<void> Function() f, String done) async {
      try {
        await f();
        toast(done);
      } on CommentsException catch (e) {
        toast(e.message);
      }
    }

    final me = sl<CommentsAccountCubit>().state.me;
    final staff = me?.isStaff == true;
    // the server refuses to ban staff (admins can ban a mod), so don't offer what would fail
    final canBan =
        staff &&
        (c.badge == null ||
            (me?.isAdmin == true && c.badge == CommentBadge.mod));
    final pick = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('Copy'),
              onTap: () => Navigator.pop(context, 'copy'),
            ),
            if (widget.signedIn && sl.isRegistered<CommentNotificationsApi>())
              ListTile(
                leading: const Icon(Icons.notifications_off_outlined),
                title: const Text('Mute this thread'),
                onTap: () => Navigator.pop(context, 'mute'),
              ),
            if (c.mine)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded),
                title: const Text('Delete'),
                onTap: () => Navigator.pop(context, 'delete'),
              )
            else ...[
              ListTile(
                leading: const Icon(Icons.flag_outlined),
                title: const Text('Report'),
                onTap: () => Navigator.pop(context, 'report'),
              ),
              if (staff) ...[
                ListTile(
                  leading: const Icon(Icons.visibility_off_outlined),
                  title: const Text('Hide comment'),
                  onTap: () => Navigator.pop(context, 'mod_hide'),
                ),
                ListTile(
                  leading: const Icon(Icons.delete_outline_rounded),
                  title: const Text('Delete comment'),
                  onTap: () => Navigator.pop(context, 'mod_delete'),
                ),
                if (canBan)
                  ListTile(
                    leading: const Icon(Icons.gavel_rounded),
                    title: const Text('Ban this user…'),
                    onTap: () => Navigator.pop(context, 'mod_ban'),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
    if (!context.mounted || pick == null) return;
    switch (pick) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: c.body));
        toast('Copied');
      case 'mute':
        await run(
          () => sl<CommentNotificationsApi>().muteThread(c.parentId ?? c.id),
          'Thread muted. Undo it in the notification settings.',
        );
      case 'delete':
        if (!await _confirmDelete(context)) return;
        await run(() => cubit.delete(c), 'Deleted');
      case 'report':
        if (_needSignIn(context)) return;
        await run(() => cubit.report(c, 'other'), 'Reported. Thank you.');
      case 'mod_hide':
        await run(() async {
          await sl<ModerationApi>().hide(c.id);
          cubit.dropLocally(c.id);
        }, 'Hidden. Restore it from Moderation → Hidden.');
      case 'mod_delete':
        if (!await _confirmDelete(context)) return;
        await run(() async {
          await sl<ModerationApi>().delete(c.id);
          cubit.dropLocally(c.id);
        }, 'Deleted');
      case 'mod_ban':
        final days = await chooseCommentBanDuration(context);
        if (days == null) return;
        await run(
          () => sl<ModerationApi>().ban(c.id, days == 0 ? null : days),
          'Banned',
        );
    }
  }
}

/// Draws the eye to the comment a notification pointed at: scrolls it into view, then a highlight fades away.
class _Flash extends StatefulWidget {
  const _Flash({required this.child});
  final Widget child;
  @override
  State<_Flash> createState() => _FlashState();
}

class _FlashState extends State<_Flash> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        Scrollable.ensureVisible(
          context,
          alignment: 0.3,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0.25, end: 0),
    duration: const Duration(seconds: 3),
    builder: (_, v, child) => ColoredBox(
      color: AppColors.accent.withValues(alpha: v),
      child: child,
    ),
    child: widget.child,
  );
}

/// What was picked in the GIF search.
typedef _GifPick = ({String slug, String url, String thumb, String query});

/// "Continue thread": one deep branch on its own screen, starting again from the first level.
class _BranchPage extends StatelessWidget {
  const _BranchPage({
    required this.top,
    required this.branch,
    required this.account,
    required this.profileId,
    required this.signedIn,
    required this.isKids,
    required this.replyTo,
    this.focusId,
  });
  final Comment top;
  final Comment branch;

  /// The comment to scroll to and light up (the one a notification pointed at).
  final int? focusId;
  final CommentsAccountCubit account;
  final String profileId;
  final bool signedIn;
  final bool isKids;
  final ValueNotifier<Comment?> replyTo;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        title: Text("${branch.author.name}'s thread"),
      ),
      body: Column(
        children: [
          Expanded(
            child: BlocBuilder<CommentsThreadCubit, CommentsThreadState>(
              builder: (context, s) {
                // the branch comment itself, kept fresh (votes, edits) from the loaded replies
                final fresh = [
                  ...s.pinned,
                  ...s.items,
                  ...?s.replies[top.id],
                ].where((r) => r.id == branch.id).firstOrNull;
                return ListView(
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [
                    _Item(
                      comment: fresh ?? branch,
                      // the top comment itself is drawn like in the list, with its replies open
                      threadTop: branch.id == top.id ? null : top,
                      startOpen: branch.id == top.id,
                      highlightId: focusId,
                      state: s,
                      signedIn: signedIn,
                      replyTo: replyTo,
                      // a branch is always shown from its own first level, so nothing opens another one
                      onContinue: (t, b) => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => BlocProvider.value(
                            value: context.read<CommentsThreadCubit>(),
                            child: _BranchPage(
                              top: t,
                              branch: b,
                              account: account,
                              profileId: profileId,
                              signedIn: signedIn,
                              isKids: isKids,
                              replyTo: ValueNotifier<Comment?>(b),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          _Composer(
            account: account,
            profileId: profileId,
            isKids: isKids,
            signedIn: signedIn,
            replyTo: replyTo,
          ),
        ],
      ),
    );
  }
}

/// The pinned box at the bottom: your photo, the field, ☰ for formatting and
/// GIFs, and a send button. Shows whatever the person still has to do first.
class _Composer extends StatefulWidget {
  const _Composer({
    required this.account,
    required this.profileId,
    required this.isKids,
    required this.signedIn,
    required this.replyTo,
  });
  final CommentsAccountCubit account;
  final String profileId;
  final bool isKids;
  final bool signedIn;
  final ValueNotifier<Comment?> replyTo;

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  final _c = TextEditingController();
  final _focus = FocusNode();
  bool _busy = false;
  bool _tools = false;
  _GifPick? _gif;

  @override
  void initState() {
    super.initState();
    _c.addListener(() => setState(() {}));
    widget.replyTo.addListener(_replyChanged);
  }

  void _replyChanged() {
    if (widget.replyTo.value != null) _focus.requestFocus();
    setState(() {});
  }

  @override
  void dispose() {
    widget.replyTo.removeListener(_replyChanged);
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _canSend => !_busy && (_c.text.trim().isNotEmpty || _gif != null);

  /// Wraps the selection in a marker, or drops a pair with the cursor between.
  void _mark(String m) {
    final t = _c.text;
    final sel = _c.selection;
    final a = sel.isValid ? sel.start : t.length;
    final b = sel.isValid ? sel.end : t.length;
    if (b > a) {
      _c.value = TextEditingValue(
        text: '${t.substring(0, a)}$m${t.substring(a, b)}$m${t.substring(b)}',
        selection: TextSelection(
          baseOffset: a + m.length,
          extentOffset: b + m.length,
        ),
      );
    } else {
      _c.value = TextEditingValue(
        text: '${t.substring(0, a)}$m$m${t.substring(a)}',
        selection: TextSelection.collapsed(offset: a + m.length),
      );
    }
    _focus.requestFocus();
  }

  Future<void> _pickGif() async {
    FocusScope.of(context).unfocus();
    final pick = await showModalBottomSheet<_GifPick>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const _GifPicker(),
    );
    if (pick != null && mounted) setState(() => _gif = pick);
  }

  Future<void> _send() async {
    if (!_canSend) return;
    final text = _c.text.trim();
    final gif = _gif;
    final parent = widget.replyTo.value;
    setState(() => _busy = true);
    try {
      await context.read<CommentsThreadCubit>().post(
        text,
        profileId: widget.profileId,
        parent: parent?.id,
        gifUrl: gif?.url,
      );
      if (gif != null) {
        unawaited(
          KlipyGifService.shared.registerSelection(
            KlipyGif(
              slug: gif.slug,
              title: '',
              thumbnailUrl: '',
              avatarUrl: '',
            ),
            gif.query,
          ),
        );
      }
      if (!mounted) return;
      _c.clear();
      widget.replyTo.value = null;
      setState(() => _gif = null);
      FocusScope.of(context).unfocus();
    } on CommentsException catch (e) {
      if (!mounted) return;
      showAppToast(context, e.message);
      // Send the person to whatever step the server says is missing.
      switch (e.code) {
        case 'NOT_VERIFIED':
          showVerifySheet(context, widget.account);
        case 'USERNAME_REQUIRED':
          showUsernameSheet(context, widget.account);
        case 'RULES_NOT_ACCEPTED':
          showRulesSheet(context, widget.account);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _mainPhoto() {
    try {
      final main = sl<ViewerProfileStore>().profiles.where((p) => p.isDefault);
      final url = main.isEmpty ? null : main.first.photoUrl;
      return url == null || url.isEmpty ? null : url;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isKids) return _banner("Kids profiles can't comment.");
    if (!widget.signedIn) return _banner('Sign in to join the comments.');
    final paused = context.select<CommentsThreadCubit, bool>(
      (c) => c.state.paused,
    );
    if (paused) {
      return _banner('An admin has paused comments for everyone for now.');
    }
    return BlocBuilder<CommentsAccountCubit, CommentsAccountState>(
      bloc: widget.account,
      builder: (context, a) {
        final me = a.me;
        if (me != null && me.banned) {
          return _banner(
            CommentsException(
              'BANNED',
              detail: me.banPermanent
                  ? 'permanent'
                  : me.bannedUntil?.toIso8601String(),
            ).message,
          );
        }
        if (me != null && !me.verified) {
          return _action(
            'Verify with Discord or Telegram to comment',
            () => showVerifySheet(context, widget.account),
          );
        }
        if (me != null && me.username == null) {
          return _action(
            'Pick a username to comment',
            () => showUsernameSheet(context, widget.account),
          );
        }
        if (me != null && !me.rulesAccepted) {
          return _action(
            'Read and accept the comment rules',
            () => showRulesSheet(context, widget.account),
          );
        }
        return _box(me?.username ?? '');
      },
    );
  }

  Widget _box(String username) {
    final reply = widget.replyTo.value;
    final n = _c.text.length;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.hairline)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (reply != null)
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Replying to ${reply.author.name}',
                        style: AppText.caption.copyWith(
                          color: AppColors.accent,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: () => widget.replyTo.value = null,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (_gif != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.network(
                          _gif!.thumb,
                          width: 96,
                          height: 68,
                          fit: BoxFit.cover,
                        ),
                      ),
                      Positioned(
                        top: 4,
                        right: 4,
                        child: GestureDetector(
                          onTap: () => setState(() => _gif = null),
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: const BoxDecoration(
                              color: Color(0xCC000000),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.close_rounded,
                              size: 14,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                CommentAvatar(size: 44, name: username, photoUrl: _mainPhoto()),
                const SizedBox(width: 8),
                Expanded(
                  child: _NoScrollIntoView(
                    child: TextField(
                      controller: _c,
                      focusNode: _focus,
                      minLines: 1,
                      maxLines: 5,
                      maxLength: 500,
                      textCapitalization: TextCapitalization.sentences,
                      style: AppText.body.copyWith(fontSize: 14.5),
                      decoration: InputDecoration(
                        hintText: reply == null
                            ? 'Add a comment…'
                            : 'Write a reply…',
                        hintStyle: AppText.body.copyWith(
                          color: AppColors.textSecondary,
                        ),
                        counterText: '',
                        filled: true,
                        fillColor: AppColors.surface2,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 13,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 44,
                  height: 44,
                  child: IconButton(
                    tooltip: 'Formatting and GIFs',
                    onPressed: () => setState(() => _tools = !_tools),
                    icon: Icon(
                      Icons.notes_rounded,
                      color: _tools
                          ? AppColors.accent
                          : AppColors.textSecondary,
                    ),
                  ),
                ),
                GestureDetector(
                  onTap: _canSend ? _send : null,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: _canSend ? AppColors.accent : AppColors.surface2,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.send_rounded,
                      size: 20,
                      color: _canSend
                          ? const Color(0xFF14120B)
                          : AppColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            if (n > 400)
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(top: 4, right: 56),
                  child: Text(
                    '$n / 500',
                    style: AppText.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
            if (_tools)
              Padding(
                padding: const EdgeInsets.only(left: 52, top: 8),
                child: Row(
                  children: [
                    _Tool(
                      child: const Text(
                        'B',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      onTap: () => _mark('**'),
                    ),
                    _Tool(
                      child: const Text(
                        'I',
                        style: TextStyle(
                          fontSize: 16,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                      onTap: () => _mark('*'),
                    ),
                    _Tool(
                      child: const Icon(
                        Icons.visibility_off_outlined,
                        size: 20,
                      ),
                      onTap: () => _mark('||'),
                    ),
                    _Tool(
                      wide: true,
                      onTap: _pickGif,
                      child: const Text(
                        'GIF',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _banner(String t) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
    child: Text(
      t,
      style: AppText.caption.copyWith(color: AppColors.textSecondary),
    ),
  );

  Widget _action(String t, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
    child: SizedBox(
      width: double.infinity,
      child: OutlinedButton(onPressed: onTap, child: Text(t)),
    ),
  );
}

class _Tool extends StatelessWidget {
  const _Tool({required this.child, required this.onTap, this.wide = false});
  final Widget child;
  final VoidCallback onTap;
  final bool wide;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: Material(
      color: AppColors.surface2,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: SizedBox(
          width: wide ? 52 : 46,
          height: 38,
          child: DefaultTextStyle.merge(
            style: const TextStyle(color: Colors.white),
            child: IconTheme.merge(
              data: const IconThemeData(color: Colors.white),
              child: Center(child: child),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Search KLIPY and pick a GIF. Searches wait for a pause in typing.
class _GifPicker extends StatefulWidget {
  const _GifPicker();
  @override
  State<_GifPicker> createState() => _GifPickerState();
}

class _GifPickerState extends State<_GifPicker> {
  final _q = TextEditingController();
  Timer? _later;
  int _gen = 0;
  List<KlipyGif> _found = const [];
  String? _status = 'Search for a GIF';
  final _cache = <String, List<KlipyGif>>{};

  @override
  void dispose() {
    _later?.cancel();
    _q.dispose();
    super.dispose();
  }

  void _changed(String _) {
    _later?.cancel();
    _later = Timer(const Duration(milliseconds: 450), _search);
  }

  Future<void> _search() async {
    final q = _q.text.trim();
    final gen = ++_gen;
    if (q.length < 2) {
      setState(() {
        _found = const [];
        _status = 'Search for a GIF';
      });
      return;
    }
    final cached = _cache[q.toLowerCase()];
    if (cached != null) {
      setState(() {
        _found = cached;
        _status = cached.isEmpty ? 'No GIFs for “$q”' : null;
      });
      return;
    }
    setState(() => _status = 'Searching…');
    try {
      final r = await KlipyGifService.shared.search(q);
      if (!mounted || gen != _gen) return;
      _cache[q.toLowerCase()] = r;
      setState(() {
        _found = r;
        _status = r.isEmpty ? 'No GIFs for “$q”' : null;
      });
    } catch (_) {
      if (!mounted || gen != _gen) return;
      setState(
        () => _status = 'GIFs are busy right now. Try again in a minute.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: h * 0.6,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                controller: _q,
                autofocus: true,
                onChanged: _changed,
                onSubmitted: (_) => _search(),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Search KLIPY',
                  filled: true,
                  fillColor: AppColors.surface2,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 13,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            Expanded(
              child: _status != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Text(
                          _status!,
                          textAlign: TextAlign.center,
                          style: AppText.body.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    )
                  : GridView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 13),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            mainAxisSpacing: 6,
                            crossAxisSpacing: 6,
                            childAspectRatio: 1.45,
                          ),
                      itemCount: _found.length,
                      itemBuilder: (_, i) {
                        final g = _found[i];
                        return GestureDetector(
                          onTap: () => Navigator.pop<_GifPick>(context, (
                            slug: g.slug,
                            url: g.avatarUrl,
                            thumb: g.thumbnailUrl,
                            query: _q.text.trim(),
                          )),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.network(
                              g.thumbnailUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) =>
                                  ColoredBox(color: AppColors.surface2),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

/// A focused TextField asks every scrollable above it to bring the caret on screen, which
/// dragged the whole detail page up on each keystroke. The keyboard already resizes the
/// layout, so the composer stays put and the page stays where it is.
class _NoScrollIntoView extends SingleChildRenderObjectWidget {
  const _NoScrollIntoView({required Widget child}) : super(child: child);
  @override
  RenderObject createRenderObject(BuildContext context) => _RenderNoScroll();
}

class _RenderNoScroll extends RenderProxyBox {
  @override
  void showOnScreen({
    RenderObject? descendant,
    Rect? rect,
    Duration duration = Duration.zero,
    Curve curve = Curves.ease,
  }) {}
}
