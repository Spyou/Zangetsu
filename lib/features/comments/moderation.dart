import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestClient;

import '../../core/di/injector.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/settings_widgets.dart';
import 'admin_panel.dart';
import 'comment_tile.dart';
import 'comments_api.dart';
import 'comments_cubit.dart';
import 'comments_models.dart';
import 'comments_subject.dart';

/// A comment in the mods' queue, with what they need to decide.
class ModItem {
  const ModItem({
    required this.comment,
    required this.status,
    required this.reportCount,
    required this.needsReview,
    required this.accountRef,
    required this.reasons,
  });

  factory ModItem.fromJson(Map<String, dynamic> j) => ModItem(
    comment: Comment.fromJson(j),
    status: j['status'] as String? ?? 'visible',
    reportCount: (j['report_count'] as num?)?.toInt() ?? 0,
    needsReview: j['needs_review'] == true,
    accountRef: j['account_ref'] as String? ?? '',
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

  bool get hidden => status == 'hidden';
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

abstract interface class ModerationApi {
  /// [kind] is `reports`, `review` or `hidden`.
  Future<ModerationPage> queue(String kind, {int? after});
  Future<List<BannedAccount>> banned();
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
    this.loading = true,
    this.loadingMore = false,
    this.next,
    this.error,
  });
  final List<ModItem> items;
  final List<BannedAccount> banned;
  final bool loading;
  final bool loadingMore;
  final int? next;
  final CommentsException? error;
}

/// One list of the Moderation screen: a queue, or the banned accounts.
class ModerationCubit extends Cubit<ModerationState> {
  ModerationCubit(this._api, this.kind) : super(const ModerationState());
  final ModerationApi _api;

  /// `reports`, `review`, `hidden` or `banned`.
  final String kind;

  int _generation = 0;

  Future<void> load() async {
    final generation = ++_generation;
    emit(const ModerationState());
    try {
      final ModerationState loaded;
      if (kind == 'banned') {
        loaded = ModerationState(banned: await _api.banned(), loading: false);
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
        next: after,
        loading: false,
        loadingMore: true,
      ),
    );
    try {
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
      emit(ModerationState(items: state.items, next: after, loading: false));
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
  }
}

class ModerationScreen extends StatelessWidget {
  const ModerationScreen({super.key});

  static Route<void> route() =>
      MaterialPageRoute(builder: (_) => const ModerationScreen());

  @override
  Widget build(BuildContext context) {
    final account = sl<CommentsAccountCubit>().state.me;
    if (account?.isStaff != true) return const _ModerationPage(staff: false);
    return BlocProvider(
      create: (_) =>
          AdminCubit(sl<AdminApi>(), isAdmin: account!.isAdmin)..load(),
      child: const _ModerationPage(staff: true),
    );
  }
}

class _ModerationPage extends StatefulWidget {
  const _ModerationPage({required this.staff});

  final bool staff;

  @override
  State<_ModerationPage> createState() => _ModerationPageState();
}

class _ModerationPageState extends State<_ModerationPage>
    with SingleTickerProviderStateMixin {
  static const _tabs = [
    ('reports', 'Reports'),
    ('review', 'Review'),
    ('hidden', 'Hidden'),
    ('banned', 'Banned'),
  ];

  late final _tabsController = TabController(
    length: _tabs.length + (widget.staff ? 1 : 0),
    vsync: this,
  )..addListener(_onTabChanged);
  bool _searchOpen = false;

  bool get _staffSelected =>
      widget.staff && _tabsController.index == _tabs.length;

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
              for (final t in _tabs) Tab(text: t.$2),
              if (widget.staff) const Tab(text: 'Zangetsu Staff'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabsController,
              children: [
                for (final t in _tabs)
                  BlocProvider(
                    create: (_) =>
                        ModerationCubit(sl<ModerationApi>(), t.$1)..load(),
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
        final count = isBanned ? s.banned.length : s.items.length;
        final hasMore = s.next != null;
        return RefreshIndicator(
          onRefresh: cubit.load,
          child: ListView.builder(
            itemCount: count + (hasMore || count == 0 ? 1 : 0),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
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
              if (isBanned) {
                final b = s.banned[index];
                return Card(
                  color: AppColors.surface,
                  child: ListTile(
                    title: Text(b.username ?? 'No username'),
                    subtitle: Text(
                      b.permanent
                          ? 'Permanent ban'
                          : 'Until ${b.until?.toLocal().toString().split(' ').first}',
                    ),
                    trailing: OutlinedButton(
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
}

Future<void> _run(BuildContext context, Future<void> Function() f) async {
  final m = ScaffoldMessenger.maybeOf(context);
  try {
    await f();
  } on CommentsException catch (e) {
    m?.showSnackBar(SnackBar(content: Text(e.message)));
  }
}

class _ModCard extends StatelessWidget {
  const _ModCard({required this.item});
  final ModItem item;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<ModerationCubit>();
    final tag = CommentTarget.tag(item.comment.subjectKey);
    Widget btn(String label, Future<void> Function(ModerationApi) f) =>
        TextButton(
          onPressed: () => _run(context, () => cubit.act(item, f)),
          child: Text(label),
        );
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: AppColors.surface,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CommentTile(
              comment: item.comment,
              showTag: true,
              onVote: (_) {},
              onMenu: () {},
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                [
                  ?tag,
                  '${item.reportCount} reports',
                  if (item.needsReview) 'needs review',
                  for (final e in item.reasons.entries) '${e.key} ×${e.value}',
                ].join(' · '),
                style: AppText.caption.copyWith(color: AppColors.textSecondary),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Wrap(
                children: [
                  if (item.hidden)
                    btn('Restore', (a) => a.restore(item.comment.id))
                  else
                    btn('Hide', (a) => a.hide(item.comment.id)),
                  btn('Dismiss', (a) => a.dismiss(item.comment.id)),
                  btn('Delete', (a) => a.delete(item.comment.id)),
                  btn('Pin', (a) => a.pin(item.comment.id, true)),
                  TextButton(
                    onPressed: () => _ban(context, cubit),
                    child: const Text('Ban…'),
                  ),
                ],
              ),
            ),
          ],
        ),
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
