import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/di/injector.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import 'comment_tile.dart';
import 'comments_api.dart';
import 'comments_cubit.dart';
import 'comments_gate.dart';
import 'comments_models.dart';
import 'comments_subject.dart';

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
    this.showChips = true,
  });

  final CommentTarget target;
  final List<CommentEpisode> episodes;
  final String profileId;
  final bool isKids;
  final bool signedIn;

  /// Episode to open first (e.g. the one being watched). Defaults to the first.
  final double? initialNumber;

  /// Off when only one episode is on offer (the player's sheet).
  final bool showChips;

  @override
  State<CommentsTab> createState() => _CommentsTabState();
}

class _CommentsTabState extends State<CommentsTab> {
  late final CommentsAccountCubit _account = sl<CommentsAccountCubit>();
  CommentsThreadCubit? _thread;
  int _index = 0;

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
    _thread = CommentsThreadCubit(sl<CommentsApi>(), s)..load();
  }

  @override
  void dispose() {
    _thread?.close();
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
    return Column(
      children: [
        if (!_single)
          SizedBox(
            height: 52,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              itemCount: widget.episodes.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final n = widget.episodes[i].number;
                final on = i == _index;
                return ChoiceChip(
                  label: Text(
                    '${reading ? 'CH' : 'EP'} ${n == null ? i + 1 : (n == n.roundToDouble() ? n.round() : n)}',
                  ),
                  selected: on,
                  onSelected: (_) => setState(() {
                    _index = i;
                    _open();
                  }),
                );
              },
            ),
          ),
        Expanded(
          child: _thread == null
              ? _note('No comments for this one.')
              : BlocProvider.value(
                  value: _thread!,
                  child: _Thread(
                    account: _account,
                    profileId: widget.profileId,
                    isKids: widget.isKids,
                    signedIn: widget.signedIn,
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
    required this.isKids,
    required this.signedIn,
  });
  final CommentsAccountCubit account;
  final String profileId;
  final bool isKids;
  final bool signedIn;

  void _toast(BuildContext c, String m) =>
      ScaffoldMessenger.maybeOf(c)?.showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<CommentsThreadCubit>();
    return BlocConsumer<CommentsThreadCubit, CommentsThreadState>(
      listenWhen: (a, b) => b.error != null && a.error != b.error,
      listener: (c, s) {
        _toast(c, s.error!.message);
        cubit.clearError();
      },
      builder: (context, s) {
        if (s.status == CommentsStatus.loading) {
          return const Center(child: CircularProgressIndicator());
        }
        if (s.status == CommentsStatus.failed) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(s.error?.message ?? 'Could not load comments.'),
                TextButton(onPressed: cubit.load, child: const Text('Retry')),
              ],
            ),
          );
        }
        final all = [...s.pinned, ...s.items];
        return ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 40),
          itemCount: all.length + 2,
          itemBuilder: (context, i) {
            if (i == 0) {
              return Column(
                children: [
                  _Composer(
                    account: account,
                    profileId: profileId,
                    isKids: isKids,
                    signedIn: signedIn,
                    paused: s.paused,
                  ),
                  _SortRow(sort: s.sort, onSort: cubit.setSort),
                  if (all.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        'No comments yet. Be the first.',
                        style: AppText.body.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                ],
              );
            }
            if (i == all.length + 1) {
              if (s.next == null) return const SizedBox.shrink();
              return TextButton(
                onPressed: s.loadingMore ? null : cubit.loadMore,
                child: Text(s.loadingMore ? 'Loading…' : 'Load more'),
              );
            }
            final c = all[i - 1];
            return _Item(
              comment: c,
              state: s,
              account: account,
              profileId: profileId,
              signedIn: signedIn,
            );
          },
        );
      },
    );
  }
}

class _SortRow extends StatelessWidget {
  const _SortRow({required this.sort, required this.onSort});
  final String sort;
  final void Function(String) onSort;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(
      children: [
        for (final (id, label) in const [('top', 'Top'), ('new', 'Newest')])
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: GestureDetector(
              onTap: () => onSort(id),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  label,
                  style: AppText.caption.copyWith(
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
  );
}

class _Item extends StatefulWidget {
  const _Item({
    required this.comment,
    required this.state,
    required this.account,
    required this.profileId,
    required this.signedIn,
  });
  final Comment comment;
  final CommentsThreadState state;
  final CommentsAccountCubit account;
  final String profileId;
  final bool signedIn;
  @override
  State<_Item> createState() => _ItemState();
}

class _ItemState extends State<_Item> {
  bool _open = false;
  bool _replying = false;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<CommentsThreadCubit>();
    final c = widget.comment;
    final replies = widget.state.replies[c.id] ?? const <Comment>[];
    return Column(
      children: [
        CommentTile(
          comment: c,
          onVote: (v) => _needSignIn(context) ? null : cubit.vote(c, v),
          onMenu: () => _menu(context, cubit, c),
          onReply: () {
            if (!_open && c.replyCount > 0) cubit.loadReplies(c.id);
            setState(() {
              _open = !_open;
              _replying = _open;
            });
          },
        ),
        if (_open)
          for (final r in replies)
            CommentTile(
              comment: r,
              indent: true,
              onVote: (v) => _needSignIn(context) ? null : cubit.vote(r, v),
              onMenu: () => _menu(context, cubit, r),
            ),
        if (_open && _replying)
          Padding(
            padding: const EdgeInsets.only(left: 52),
            child: _Composer(
              account: widget.account,
              profileId: widget.profileId,
              isKids: false,
              signedIn: widget.signedIn,
              paused: false,
              parent: c.id,
              hint: 'Reply…',
            ),
          ),
      ],
    );
  }

  bool _needSignIn(BuildContext context) {
    if (widget.signedIn) return false;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('Sign in to join the comments.')),
    );
    return true;
  }

  Future<void> _menu(
    BuildContext context,
    CommentsThreadCubit cubit,
    Comment c,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    Future<void> run(Future<void> Function() f, String done) async {
      try {
        await f();
        messenger?.showSnackBar(SnackBar(content: Text(done)));
      } on CommentsException catch (e) {
        messenger?.showSnackBar(SnackBar(content: Text(e.message)));
      }
    }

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
              ListTile(
                leading: const Icon(Icons.block_rounded),
                title: const Text('Block this person'),
                onTap: () => Navigator.pop(context, 'block'),
              ),
            ],
          ],
        ),
      ),
    );
    if (!context.mounted || pick == null) return;
    switch (pick) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: c.body));
        messenger?.showSnackBar(const SnackBar(content: Text('Copied')));
      case 'delete':
        await run(() => cubit.delete(c), 'Deleted');
      case 'report':
        if (_needSignIn(context)) return;
        await run(() => cubit.report(c, 'other'), 'Reported. Thank you.');
      case 'block':
        if (_needSignIn(context)) return;
        await run(() => cubit.block(c), 'Blocked');
    }
  }
}

/// The box at the top. Shows whatever the person still has to do first.
class _Composer extends StatefulWidget {
  const _Composer({
    required this.account,
    required this.profileId,
    required this.isKids,
    required this.signedIn,
    required this.paused,
    this.parent,
    this.hint = 'Add a comment…',
  });
  final CommentsAccountCubit account;
  final String profileId;
  final bool isKids;
  final bool signedIn;
  final bool paused;
  final int? parent;
  final String hint;
  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  final _c = TextEditingController();
  bool _spoiler = false;
  bool _busy = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _c.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      await context.read<CommentsThreadCubit>().post(
        text,
        profileId: widget.profileId,
        spoiler: _spoiler,
        parent: widget.parent,
      );
      _c.clear();
      if (mounted) setState(() => _spoiler = false);
    } on CommentsException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(e.message)));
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

  @override
  Widget build(BuildContext context) {
    if (widget.isKids) return _banner("Kids profiles can't comment.");
    if (!widget.signedIn) return _banner('Sign in to join the comments.');
    if (widget.paused) return _banner('Comments are paused here for now.');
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
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
          child: Column(
            children: [
              TextField(
                controller: _c,
                maxLength: 500,
                minLines: 1,
                maxLines: 4,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  hintText: widget.hint,
                  counterText: '',
                  suffixIcon: IconButton(
                    tooltip: 'Post',
                    onPressed: _busy ? null : _send,
                    icon: Icon(Icons.send_rounded, color: AppColors.accent),
                  ),
                ),
              ),
              if (widget.parent == null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => setState(() => _spoiler = !_spoiler),
                    icon: Icon(
                      _spoiler
                          ? Icons.visibility_off_rounded
                          : Icons.visibility_outlined,
                      size: 18,
                    ),
                    label: Text(_spoiler ? 'Spoiler' : 'Mark as spoiler'),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _banner(String t) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
    child: Text(
      t,
      style: AppText.caption.copyWith(color: AppColors.textSecondary),
    ),
  );

  Widget _action(String t, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
    child: OutlinedButton(onPressed: onTap, child: Text(t)),
  );
}
