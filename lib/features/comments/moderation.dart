import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestClient;

import '../../core/di/injector.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/settings_widgets.dart';
import 'admin_panel.dart';
import 'comment_tile.dart';
import 'comments_api.dart';
import 'comments_cubit.dart';
import 'comments_models.dart';

/// A comment in the mods' queue, with what they need to decide.
class ModItem {
  const ModItem({
    required this.comment,
    required this.status,
    required this.reportCount,
    required this.needsReview,
    required this.accountRef,
    required this.reasons,
    this.aiCategory,
    this.aiScore,
  });

  factory ModItem.fromJson(Map<String, dynamic> j) => ModItem(
    comment: Comment.fromJson(j),
    status: j['status'] as String? ?? 'visible',
    reportCount: (j['report_count'] as num?)?.toInt() ?? 0,
    needsReview: j['needs_review'] == true,
    accountRef: j['account_ref'] as String? ?? '',
    aiCategory: (j['ai'] as Map?)?['category'] as String?,
    aiScore: ((j['ai'] as Map?)?['score'] as num?)?.toDouble(),
    reasons: {
      for (final e in Map<String, dynamic>.from(
        j['reasons'] as Map? ?? {},
      ).entries)
        e.key: (e.value as num).toInt(),
    },
  );

  final Comment comment;
  final String status;
  final int reportCount;
  final bool needsReview;
  final String accountRef;
  final Map<String, int> reasons;

  /// What the AI check found, when it flagged this comment.
  final String? aiCategory;
  final double? aiScore;

  bool get hidden => status == 'hidden';

  /// One plain line on why it is in the list ("2 reports: spam ×2 · AI: harassment, 74%").
  String get why {
    final parts = <String>[
      if (reportCount > 0)
        '$reportCount ${reportCount == 1 ? 'report' : 'reports'}'
            '${reasons.isEmpty ? '' : ': ${reasons.entries.map((e) => e.value > 1 ? '${e.key} ×${e.value}' : e.key).join(', ')}'}',
      if (aiCategory != null)
        'AI: $aiCategory${aiScore == null ? '' : ', ${(aiScore! * 100).round()}%'}'
      else if (needsReview)
        'Flagged by the word list',
    ];
    return parts.isEmpty ? (hidden ? 'Hidden' : 'Reported') : parts.join(' · ');
  }
}

/// How many are waiting in each tab (the badges).
class ModCounts {
  const ModCounts({
    this.reports = 0,
    this.review = 0,
    this.hidden = 0,
    this.banned = 0,
  });
  factory ModCounts.fromJson(Map<String, dynamic> j) => ModCounts(
    reports: (j['reports'] as num?)?.toInt() ?? 0,
    review: (j['review'] as num?)?.toInt() ?? 0,
    hidden: (j['hidden'] as num?)?.toInt() ?? 0,
    banned: (j['banned'] as num?)?.toInt() ?? 0,
  );
  final int reports;
  final int review;
  final int hidden;
  final int banned;

  int of(String kind) => switch (kind) {
    'reports' => reports,
    'review' => review,
    'hidden' => hidden,
    'banned' => banned,
    _ => 0,
  };
}

class BannedAccount {
  const BannedAccount({
    required this.ref,
    required this.permanent,
    this.until,
    this.username,
  });
  factory BannedAccount.fromJson(Map<String, dynamic> j) => BannedAccount(
    ref: j['account_ref'] as String? ?? '',
    permanent: j['permanent'] == true,
    until: DateTime.tryParse(j['until'] as String? ?? ''),
    username: j['username'] as String?,
  );
  final String ref;
  final bool permanent;
  final DateTime? until;
  final String? username;
}

typedef ModerationPage = ({List<ModItem> items, int? next});

/// One row of the action log.
class ModLogEntry {
  const ModLogEntry({
    required this.id,
    required this.at,
    required this.action,
    required this.actor,
    this.actorAvatar,
    this.actorPhoto,
    this.commentAuthor,
    this.body,
    this.account,
    this.note,
    this.target,
  });
  factory ModLogEntry.fromJson(Map<String, dynamic> j) => ModLogEntry(
    id: (j['id'] as num).toInt(),
    at: DateTime.parse(j['at'] as String),
    action: j['action'] as String? ?? '',
    actor: j['actor'] as String? ?? 'someone',
    actorAvatar: (j['actor_avatar'] as num?)?.toInt(),
    actorPhoto: j['actor_photo'] as String?,
    commentAuthor: j['comment_author'] as String?,
    body: j['body'] as String?,
    account: j['account'] as String?,
    note: j['note'] as String?,
    target: j['target'] as String?,
  );
  final int id;
  final DateTime at;
  final String action;
  final String actor;
  final int? actorAvatar;
  final String? actorPhoto;
  final String? commentAuthor;
  final String? body;
  final String? account;
  final String? note;
  final String? target;

  String get sentence {
    final by = commentAuthor == null ? '' : ' by $commentAuthor';
    final who = account ?? 'an account';
    return switch (action) {
      'delete' => '$actor deleted a comment$by',
      'dismiss' => '$actor dismissed a report on a comment$by',
      'hide' => '$actor hid a comment$by',
      'restore' => '$actor restored a comment$by',
      'pin' => '$actor pinned a comment$by',
      'unpin' => '$actor unpinned a comment$by',
      'set_role' =>
        note == 'mod'
            ? '$actor made $who a mod'
            : '$actor removed $who as a mod',
      'ban' => '$actor banned $who',
      'unban' => '$actor unbanned $who',
      'pause' =>
        target == '*'
            ? '$actor paused all comments'
            : '$actor paused comments on $target',
      'resume' =>
        target == '*'
            ? '$actor resumed all comments'
            : '$actor resumed comments on $target',
      _ => '$actor: $action',
    };
  }

  /// A second line under the sentence: the comment, or why.
  String? get detail {
    if (body != null && body!.isNotEmpty) return '\u201c$body\u201d';
    if (const {'ban', 'hide'}.contains(action) && (note ?? '').isNotEmpty) {
      return note;
    }
    return null;
  }
}

typedef ModLogPage = ({List<ModLogEntry> items, int? next});

abstract interface class ModerationApi {
  /// [kind] is `reports`, `review` or `hidden`.
  Future<ModerationPage> queue(String kind, {int? after});
  Future<List<BannedAccount>> banned();
  Future<ModCounts> counts();

  /// The action log (admins).
  Future<ModLogPage> log({int? after});

  Future<void> hide(int id);
  Future<void> restore(int id);
  Future<void> dismiss(int id);
  Future<void> delete(int id);
  Future<void> pin(int id, bool on);

  /// [days] null = permanent.
  Future<void> ban(int id, int? days);
  Future<void> unban(String accountRef);
}

class PostgrestModerationApi implements ModerationApi {
  PostgrestModerationApi(this._client, this._token, {this.refreshToken});
  final PostgrestClient _client;
  final String? Function() _token;
  final Future<String?> Function()? refreshToken;

  Future<Object?> _rpc(String fn, [Map<String, dynamic>? p]) =>
      commentsRpc(_client, _token, fn, p, refreshToken);

  List<Map<String, dynamic>> _list(Object? v) => [
    for (final e in (v as List? ?? const []))
      Map<String, dynamic>.from(e as Map),
  ];

  @override
  Future<ModerationPage> queue(String kind, {int? after}) async {
    final r =
        await _rpc('comments_mod_queue', {
              'p_kind': kind,
              'p_limit': 50,
              'p_after': ?after,
            })
            as Map?;
    return (
      items: [for (final e in _list(r?['items'])) ModItem.fromJson(e)],
      next: (r?['next'] as num?)?.toInt(),
    );
  }

  @override
  Future<List<BannedAccount>> banned() async => [
    for (final e in _list(await _rpc('comments_mod_banned')))
      BannedAccount.fromJson(e),
  ];

  @override
  Future<ModCounts> counts() async => ModCounts.fromJson(
    Map<String, dynamic>.from(await _rpc('comments_mod_counts') as Map? ?? {}),
  );

  @override
  Future<ModLogPage> log({int? after}) async {
    final r =
        await _rpc('comments_mod_log', {'p_limit': 40, 'p_after': ?after})
            as Map?;
    return (
      items: [for (final e in _list(r?['items'])) ModLogEntry.fromJson(e)],
      next: (r?['next'] as num?)?.toInt(),
    );
  }

  @override
  Future<void> hide(int id) async => _rpc('comments_mod_hide', {'p_id': id});
  @override
  Future<void> restore(int id) async =>
      _rpc('comments_mod_restore', {'p_id': id});
  @override
  Future<void> dismiss(int id) async =>
      _rpc('comments_mod_dismiss', {'p_id': id});
  @override
  Future<void> delete(int id) async =>
      _rpc('comments_mod_delete', {'p_id': id});
  @override
  Future<void> pin(int id, bool on) async =>
      _rpc('comments_mod_pin', {'p_id': id, 'p_on': on});
  @override
  Future<void> ban(int id, int? days) async =>
      _rpc('comments_mod_ban', {'p_id': id, 'p_days': days});
  @override
  Future<void> unban(String accountRef) async =>
      _rpc('comments_mod_unban', {'p_account_ref': accountRef});
}

class ModerationState {
  const ModerationState({
    this.items = const [],
    this.banned = const [],
    this.log = const [],
    this.loading = true,
    this.loadingMore = false,
    this.next,
    this.error,
  });
  final List<ModItem> items;
  final List<BannedAccount> banned;
  final List<ModLogEntry> log;
  final bool loading;
  final bool loadingMore;
  final int? next;
  final CommentsException? error;
}

/// One list of the Moderation screen: a queue, or the banned accounts.
class ModerationCubit extends Cubit<ModerationState> {
  ModerationCubit(this._api, this.kind, {this.onChanged})
    : super(const ModerationState());
  final ModerationApi _api;
  final String kind;

  /// Called after a comment is acted on, so the tab badges can refresh.
  final VoidCallback? onChanged;

  int _generation = 0;

  Future<void> load() async {
    final generation = ++_generation;
    emit(const ModerationState());
    try {
      final ModerationState loaded;
      if (kind == 'banned') {
        loaded = ModerationState(banned: await _api.banned(), loading: false);
      } else if (kind == 'log') {
        final page = await _api.log();
        loaded = ModerationState(
          log: page.items,
          next: page.next,
          loading: false,
        );
      } else {
        final page = await _api.queue(kind);
        loaded = ModerationState(
          items: page.items,
          next: page.next,
          loading: false,
        );
      }
      if (!isClosed && generation == _generation) emit(loaded);
    } on CommentsException catch (e) {
      if (!isClosed && generation == _generation) {
        emit(ModerationState(loading: false, error: e));
      }
    }
  }

  Future<void> loadMore() async {
    final after = state.next;
    if (after == null || state.loadingMore) return;
    final generation = _generation;
    emit(
      ModerationState(
        items: state.items,
        log: state.log,
        next: after,
        loading: false,
        loadingMore: true,
      ),
    );
    try {
      if (kind == 'log') {
        final page = await _api.log(after: after);
        if (isClosed || generation != _generation) return;
        emit(
          ModerationState(
            log: [...state.log, ...page.items],
            next: page.next,
            loading: false,
          ),
        );
        return;
      }
      final page = await _api.queue(kind, after: after);
      if (isClosed || generation != _generation) return;
      emit(
        ModerationState(
          items: [...state.items, ...page.items],
          next: page.next,
          loading: false,
        ),
      );
    } on CommentsException {
      if (isClosed || generation != _generation) return;
      emit(
        ModerationState(
          items: state.items,
          log: state.log,
          next: after,
          loading: false,
        ),
      );
      rethrow;
    }
  }

  /// Runs [act], then drops the item from this list. A refusal is rethrown.
  Future<void> act(ModItem m, Future<void> Function(ModerationApi) act) async {
    await act(_api);
    if (isClosed) return;
    emit(
      ModerationState(
        items: [
          for (final i in state.items)
            if (i.comment.id != m.comment.id) i,
        ],
        next: state.next,
        loading: state.loading,
        loadingMore: state.loadingMore,
        error: state.error,
      ),
    );
    onChanged?.call();
  }

  Future<void> unban(BannedAccount b) async {
    await _api.unban(b.ref);
    if (isClosed) return;
    emit(
      ModerationState(
        banned: [
          for (final x in state.banned)
            if (x.ref != b.ref) x,
        ],
        loading: false,
      ),
    );
    onChanged?.call();
  }
}

class ModerationScreen extends StatelessWidget {
  const ModerationScreen({super.key});

  static Route<void> route() =>
      MaterialPageRoute(builder: (_) => const ModerationScreen());

  @override
  Widget build(BuildContext context) {
    final me = sl<CommentsAccountCubit>().state.me;
    if (me == null || !me.isStaff) {
      return const _ModerationPage(staff: false, admin: false);
    }
    return BlocProvider(
      create: (_) => AdminCubit(sl<AdminApi>(), isAdmin: me.isAdmin)..load(),
      child: _ModerationPage(staff: true, admin: me.isAdmin),
    );
  }
}

class _ModerationPage extends StatefulWidget {
  const _ModerationPage({required this.staff, required this.admin});

  final bool staff;
  final bool admin;

  @override
  State<_ModerationPage> createState() => _ModerationPageState();
}

class _ModerationPageState extends State<_ModerationPage>
    with SingleTickerProviderStateMixin {
  static const _queues = [
    ('reports', 'Reports'),
    ('review', 'Review'),
    ('hidden', 'Hidden'),
    ('banned', 'Banned'),
  ];

  /// The tabs that are lists of moderation work, then the admin Log, then the staff directory.
  late final _lists = [..._queues, if (widget.admin) ('log', 'Log')];

  late final _tabsController = TabController(
    length: _lists.length + (widget.staff ? 1 : 0),
    vsync: this,
  );
  ModCounts _counts = const ModCounts();
  bool _searchOpen = false;

  bool get _staffSelected =>
      widget.staff && _tabsController.index == _lists.length;

  @override
  void initState() {
    super.initState();
    _tabsController.addListener(_onTabChanged);
    unawaited(_loadCounts());
  }

  @override
  void dispose() {
    _tabsController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (_searchOpen && !_staffSelected) {
      _closeSearch();
      return;
    }
    setState(() {});
  }

  void _closeSearch() {
    FocusScope.of(context).unfocus();
    unawaited(context.read<AdminCubit>().search(''));
    setState(() => _searchOpen = false);
  }

  Future<void> _loadCounts() async {
    try {
      final c = await sl<ModerationApi>().counts();
      if (mounted) setState(() => _counts = c);
    } on CommentsException {
      // the badges are a nicety; the lists still work without them
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_searchOpen,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _searchOpen) _closeSearch();
    },
    child: Scaffold(
      backgroundColor: AppColors.bg,
      appBar: settingsAppBar(
        'Moderation',
        titleContent: _searchOpen
            ? TextField(
                autofocus: true,
                onChanged: context.read<AdminCubit>().search,
                style: AppText.body.copyWith(color: AppColors.textPrimary),
                cursorColor: AppColors.accent,
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: 'Search members',
                  isDense: true,
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.symmetric(vertical: 10),
                ),
              )
            : null,
        actions: [
          if (_staffSelected)
            IconButton(
              tooltip: _searchOpen ? 'Close search' : 'Search members',
              icon: Icon(
                _searchOpen ? Icons.close_rounded : Icons.search_rounded,
              ),
              onPressed: _searchOpen
                  ? _closeSearch
                  : () => setState(() => _searchOpen = true),
            ),
        ],
      ),
      body: Column(
        children: [
          TabBar(
            controller: _tabsController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelColor: AppColors.accent,
            unselectedLabelColor: AppColors.textSecondary,
            indicatorColor: AppColors.accent,
            dividerColor: AppColors.hairline,
            tabs: [
              for (final t in _lists)
                Tab(
                  child: Badge(
                    label: Text('${_counts.of(t.$1)}'),
                    isLabelVisible:
                        t.$1 != 'banned' &&
                        t.$1 != 'log' &&
                        _counts.of(t.$1) > 0,
                    offset: const Offset(10, -6),
                    child: Text(t.$2),
                  ),
                ),
              if (widget.staff) const Tab(text: 'Zangetsu Staff'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabsController,
              children: [
                for (final t in _lists)
                  BlocProvider(
                    create: (_) => ModerationCubit(
                      sl<ModerationApi>(),
                      t.$1,
                      onChanged: _loadCounts,
                    )..load(),
                    child: const _ModList(),
                  ),
                if (widget.staff) const AdminPanel(),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _ModList extends StatelessWidget {
  const _ModList();

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<ModerationCubit>();
    return BlocBuilder<ModerationCubit, ModerationState>(
      builder: (context, s) {
        if (s.loading) return const Center(child: CircularProgressIndicator());
        if (s.error != null) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(s.error!.message),
                TextButton(onPressed: cubit.load, child: const Text('Retry')),
              ],
            ),
          );
        }
        final isBanned = cubit.kind == 'banned';
        final isLog = cubit.kind == 'log';
        final rows = isLog ? _logRows(s.log) : const <Object>[];
        final count = isBanned
            ? s.banned.length
            : isLog
            ? rows.length
            : s.items.length;
        final hasMore = s.next != null;
        return RefreshIndicator(
          onRefresh: cubit.load,
          child: ListView.builder(
            itemCount: count + (hasMore || count == 0 ? 1 : 0),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            itemBuilder: (context, index) {
              if (hasMore && index == count) {
                return Center(
                  child: TextButton(
                    onPressed: s.loadingMore
                        ? null
                        : () => _run(context, cubit.loadMore),
                    child: Text(s.loadingMore ? 'Loading…' : 'Load more'),
                  ),
                );
              }
              if (count == 0) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 64),
                  child: Column(
                    children: [
                      Icon(
                        Icons.check_circle_outline,
                        size: 36,
                        color: AppColors.accent,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        switch (cubit.kind) {
                          'reports' => 'No reported comments',
                          'review' => 'No comments awaiting review',
                          'hidden' => 'No hidden comments',
                          'log' => 'Nothing has been logged yet',
                          _ => 'No banned accounts',
                        },
                        textAlign: TextAlign.center,
                        style: AppText.body.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                );
              }
              if (isLog) return _logRow(rows[index]);
              if (isBanned) {
                final b = s.banned[index];
                return _ModCardShell(
                  child: ListTile(
                    title: Text(b.username ?? 'No username'),
                    subtitle: Text(
                      b.permanent
                          ? 'Permanent ban'
                          : 'Until ${b.until?.toLocal().toString().split(' ').first}',
                    ),
                    trailing: FilledButton.tonal(
                      onPressed: () => _run(context, () => cubit.unban(b)),
                      child: const Text('Unban'),
                    ),
                  ),
                );
              }
              return _ModCard(item: s.items[index]);
            },
          ),
        );
      },
    );
  }

  /// The log with a small day heading above the first entry of each day.
  static List<Object> _logRows(List<ModLogEntry> log) {
    final out = <Object>[];
    DateTime? day;
    for (final e in log) {
      final t = e.at.toLocal();
      final d = DateTime(t.year, t.month, t.day);
      if (day != d) {
        out.add(_dayLabel(d));
        day = d;
      }
      out.add(e);
    }
    return out;
  }

  static String _dayLabel(DateTime d) {
    final n = DateTime.now();
    final diff = DateTime(n.year, n.month, n.day).difference(d).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const months = [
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
    return '${months[d.month - 1]} ${d.day}';
  }

  Widget _logRow(Object row) {
    if (row is String) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
        child: Text(
          row,
          style: AppText.body.copyWith(
            color: AppColors.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    final e = row as ModLogEntry;
    return ListTile(
      key: ValueKey('log-${e.id}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: e.actor == 'AI'
          ? CircleAvatar(
              backgroundColor: AppColors.accentSoft,
              foregroundColor: AppColors.accent,
              child: const Icon(Icons.auto_awesome_rounded, size: 20),
            )
          : CommentAvatar(
              size: 40,
              author: CommentAuthor(
                name: e.actor,
                avatar: e.actorAvatar,
                photoUrl: e.actorPhoto,
              ),
            ),
      title: Text(
        e.sentence,
        style: AppText.body.copyWith(color: AppColors.textPrimary),
      ),
      subtitle: e.detail == null
          ? null
          : Text(e.detail!, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Text(
        timeAgo(e.at),
        style: AppText.caption.copyWith(color: AppColors.textSecondary),
      ),
    );
  }
}

Future<void> _run(BuildContext context, Future<void> Function() f) async {
  try {
    await f();
  } on CommentsException catch (e) {
    if (context.mounted) showAppToast(context, e.message);
  }
}

Future<void> _confirmThenDelete(
  BuildContext context,
  Future<void> Function(Future<void> Function(ModerationApi)) act,
  int id,
) async {
  final ok = await AppDialog.confirm(
    context,
    title: 'Delete comment?',
    message: 'This can\'t be undone.',
    confirmLabel: 'Delete',
    destructive: true,
  );
  if (ok) await act((a) => a.delete(id));
}

/// The plain outlined card every moderation list uses.
class _ModCardShell extends StatelessWidget {
  const _ModCardShell({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    elevation: 0,
    margin: const EdgeInsets.only(bottom: 12),
    color: AppColors.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: AppColors.hairline),
    ),
    child: child,
  );
}

class _ModCard extends StatelessWidget {
  const _ModCard({required this.item});
  final ModItem item;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<ModerationCubit>();
    final id = item.comment.id;
    Future<void> act(Future<void> Function(ModerationApi) f) =>
        _run(context, () => cubit.act(item, f));
    return _ModCardShell(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CommentTile(
            comment: item.comment,
            showTag: true,
            readOnly: true,
            onVote: (_) {},
            onMenu: () {},
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            child: Text(
              item.why,
              style: AppText.caption.copyWith(color: AppColors.textSecondary),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 16, 12),
            child: Row(
              children: [
                PopupMenuButton<String>(
                  tooltip: 'More',
                  icon: Icon(
                    Icons.more_vert_rounded,
                    color: AppColors.textSecondary,
                  ),
                  onSelected: (v) {
                    switch (v) {
                      case 'delete':
                        _confirmThenDelete(context, act, id);
                      case 'dismiss':
                        act((a) => a.dismiss(id));
                      case 'pin':
                        act((a) => a.pin(id, true));
                      case 'ban':
                        _ban(context, cubit);
                    }
                  },
                  itemBuilder: (_) => [
                    if (item.hidden)
                      const PopupMenuItem(
                        value: 'dismiss',
                        child: Text('Dismiss'),
                      ),
                    if (!item.hidden) ...const [
                      PopupMenuItem(value: 'delete', child: Text('Delete')),
                      PopupMenuItem(value: 'pin', child: Text('Pin')),
                    ],
                    const PopupMenuItem(value: 'ban', child: Text('Ban…')),
                  ],
                ),
                const Spacer(),
                if (item.hidden) ...[
                  FilledButton.tonal(
                    onPressed: () => _confirmThenDelete(context, act, id),
                    child: const Text('Delete'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => act((a) => a.restore(id)),
                    child: const Text('Restore'),
                  ),
                ] else ...[
                  FilledButton.tonal(
                    onPressed: () => act((a) => a.dismiss(id)),
                    child: const Text('Dismiss'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => act((a) => a.hide(id)),
                    child: const Text('Hide'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _ban(BuildContext context, ModerationCubit cubit) async {
    final days = await chooseCommentBanDuration(context);
    if (days == null || !context.mounted) return;
    await _run(
      context,
      () => cubit.act(
        item,
        (a) => a.ban(item.comment.id, days == 0 ? null : days),
      ),
    );
  }
}
