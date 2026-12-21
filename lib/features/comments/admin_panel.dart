import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestClient;

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_toast.dart';
import '../settings/settings_controls.dart';
import 'comment_tile.dart' show CommentAvatar;
import 'comments_api.dart';
import 'comments_models.dart';

/// Someone with a role: shown in the staff list and in search results.
class StaffMember {
  const StaffMember({
    required this.ref,
    required this.username,
    required this.role,
    this.banned = false,
    this.avatar,
    this.photoUrl,
  });
  factory StaffMember.fromJson(Map<String, dynamic> j) => StaffMember(
    ref: j['account_ref'] as String? ?? '',
    username: j['username'] as String? ?? '',
    role: j['role'] as String? ?? 'user',
    banned: j['banned'] == true,
    avatar: (j['avatar'] as num?)?.toInt(),
    photoUrl: j['photo_url'] as String?,
  );
  final String ref;
  final String username;
  final String role;
  final bool banned;
  final int? avatar;
  final String? photoUrl;

  bool get isAdmin => role == 'admin';
  bool get isMod => role == 'mod';
}

/// Staff directory, account moderation and admin controls.
abstract interface class AdminApi {
  Future<List<StaffMember>> staff();
  Future<List<StaffMember>> find(String name);

  /// [role] is `mod` or `user`.
  Future<void> setRole(String accountRef, String role);
  Future<void> setMemberBan(String accountRef, bool on, {int? days});
  Future<List<String>> paused();
  Future<void> pause(String subject, bool on);
}

class PostgrestAdminApi implements AdminApi {
  PostgrestAdminApi(this._client, this._token, {this.refreshToken});
  final PostgrestClient _client;
  final String? Function() _token;
  final Future<String?> Function()? refreshToken;

  Future<Object?> _rpc(String fn, [Map<String, dynamic>? p]) =>
      commentsRpc(_client, _token, fn, p, refreshToken);

  List<StaffMember> _people(Object? v) => [
    for (final e in (v as List? ?? const []))
      StaffMember.fromJson(Map<String, dynamic>.from(e as Map)),
  ];

  @override
  Future<List<StaffMember>> staff() async =>
      _people(await _rpc('comments_admin_staff'));
  @override
  Future<List<StaffMember>> find(String name) async =>
      _people(await _rpc('comments_mod_find', {'p_name': name}));
  @override
  Future<void> setRole(String accountRef, String role) async => _rpc(
    'comments_admin_set_role',
    {'p_account_ref': accountRef, 'p_role': role},
  );
  @override
  Future<void> setMemberBan(String accountRef, bool on, {int? days}) async =>
      _rpc('comments_mod_set_member_ban', {
        'p_account_ref': accountRef,
        'p_on': on,
        'p_days': days,
      });
  @override
  Future<List<String>> paused() async => [
    for (final e
        in ((await _rpc('comments_admin_paused')) as List? ?? const []))
      '$e',
  ];
  @override
  Future<void> pause(String subject, bool on) async =>
      _rpc('comments_admin_pause', {'p_subject': subject, 'p_on': on});
}

class AdminState {
  const AdminState({
    this.staff = const [],
    this.results,
    this.paused = const [],
    this.loading = true,
    this.searching = false,
    this.error,
  });
  final List<StaffMember> staff;

  /// Search results; null while the search box is empty.
  final List<StaffMember>? results;
  final List<String> paused;
  final bool loading;
  final bool searching;
  final CommentsException? error;

  bool get allPaused => paused.contains('*');

  AdminState copyWith({
    List<StaffMember>? staff,
    List<StaffMember>? results,
    bool clearResults = false,
    List<String>? paused,
    bool? loading,
    bool? searching,
    CommentsException? error,
    bool clearError = false,
  }) => AdminState(
    staff: staff ?? this.staff,
    results: clearResults ? null : results ?? this.results,
    paused: paused ?? this.paused,
    loading: loading ?? this.loading,
    searching: searching ?? this.searching,
    error: clearError ? null : error ?? this.error,
  );
}

class AdminCubit extends Cubit<AdminState> {
  AdminCubit(this._api, {this.isAdmin = true}) : super(const AdminState());
  final bool isAdmin;
  final AdminApi _api;
  int _search = 0;

  Future<void> load() async {
    emit(state.copyWith(loading: true, clearError: true));
    try {
      final staff = await _api.staff();
      final paused = isAdmin ? await _api.paused() : const <String>[];
      if (isClosed) return;
      emit(state.copyWith(staff: staff, paused: paused, loading: false));
    } on CommentsException catch (e) {
      if (isClosed) return;
      emit(state.copyWith(loading: false, error: e));
    }
  }

  /// Looks people up by username; under two letters clears the results.
  Future<void> search(String name) async {
    final q = name.trim();
    final id = ++_search;
    if (q.length < 2) {
      emit(
        state.copyWith(clearResults: true, searching: false, clearError: true),
      );
      return;
    }
    emit(state.copyWith(results: const [], searching: true, clearError: true));
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (isClosed || id != _search) return;
    try {
      final r = await _api.find(q);
      if (isClosed || id != _search) return;
      emit(state.copyWith(results: r, searching: false));
    } on CommentsException catch (e) {
      if (isClosed || id != _search) return;
      emit(state.copyWith(searching: false, error: e));
    }
  }

  /// Makes someone a mod, or takes it away. A refusal is rethrown.
  Future<void> setMod(StaffMember m, bool mod) async {
    await _api.setRole(m.ref, mod ? 'mod' : 'user');
    if (isClosed) return;
    final changed = StaffMember(
      ref: m.ref,
      username: m.username,
      role: mod ? 'mod' : 'user',
      avatar: m.avatar,
      photoUrl: m.photoUrl,
    );
    emit(
      state.copyWith(
        staff: mod
            ? [
                ...state.staff.where((s) => s.isAdmin),
                changed,
                ...state.staff.where((s) => !s.isAdmin && s.ref != m.ref),
              ]
            : [
                for (final s in state.staff)
                  if (s.ref != m.ref) s,
              ],
        results: state.results == null
            ? null
            : [
                for (final r in state.results!)
                  if (r.ref == m.ref) changed else r,
              ],
      ),
    );
  }

  Future<void> setMemberBan(StaffMember member, bool on, {int? days}) async {
    await _api.setMemberBan(member.ref, on, days: days);
    if (isClosed || state.results == null) return;
    emit(
      state.copyWith(
        results: [
          for (final result in state.results!)
            if (result.ref == member.ref)
              StaffMember(
                ref: result.ref,
                username: result.username,
                role: result.role,
                banned: on,
                avatar: result.avatar,
                photoUrl: result.photoUrl,
              )
            else
              result,
        ],
      ),
    );
  }

  Future<void> setPaused(String subject, bool on) async {
    await _api.pause(subject, on);
    if (isClosed) return;
    emit(
      state.copyWith(
        paused: on
            ? [...state.paused.where((p) => p != subject), subject]
            : [
                for (final p in state.paused)
                  if (p != subject) p,
              ],
      ),
    );
  }
}

/// The staff directory tab of the Moderation screen.
class AdminPanel extends StatefulWidget {
  const AdminPanel({super.key});

  @override
  State<AdminPanel> createState() => _AdminPanelState();
}

class _AdminPanelState extends State<AdminPanel> {
  Future<void> _run(Future<void> Function() f, String done) async {
    try {
      await f();
      if (mounted) showAppToast(context, done);
    } on CommentsException catch (e) {
      if (mounted) showAppToast(context, e.message);
    }
  }

  Future<bool> _confirm(String title, String body, String yes) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(yes)),
        ],
      ),
    );
    return ok == true;
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<AdminCubit>();
    return BlocBuilder<AdminCubit, AdminState>(
      builder: (context, s) {
        if (s.loading) return const Center(child: CircularProgressIndicator());
        final searching = s.results != null || s.searching;
        final admins = [
          for (final m in s.staff)
            if (m.isAdmin) m,
        ];
        final mods = [
          for (final m in s.staff)
            if (m.isMod) m,
        ];
        return RefreshIndicator(
          onRefresh: cubit.load,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              if (s.error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    s.error!.message,
                    style: AppText.caption.copyWith(color: AppColors.accent),
                  ),
                ),
              if (s.searching)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (searching) ...[
                _header('Search results'),
                if ((s.results ?? const []).isEmpty && s.error == null)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Nobody matches that name.',
                      textAlign: TextAlign.center,
                      style: AppText.body.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                for (final m in s.results ?? const <StaffMember>[])
                  _memberTile(cubit, m, showRole: true),
              ] else ...[
                if (admins.isNotEmpty) _header('Admins'),
                for (final m in admins) _memberTile(cubit, m),
                if (mods.isNotEmpty) _header('Moderators'),
                for (final m in mods) _memberTile(cubit, m),
                if (admins.isEmpty && mods.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No staff members yet.',
                      textAlign: TextAlign.center,
                      style: AppText.body.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
              ],
              if (cubit.isAdmin) ...[
                _header('Comment controls (admin only)'),
                SettingsControls(
                  child: SwitchListTile(
                    value: s.allPaused,
                    title: const Text('Pause all comments'),
                    subtitle: const Text(
                      'Nobody can post until you turn it off.',
                    ),
                    onChanged: (on) async {
                      if (on &&
                          !await _confirm(
                            'Pause all comments?',
                            'Posting stops everywhere. Reading still works.',
                            'Pause',
                          )) {
                        return;
                      }
                      await _run(
                        () => cubit.setPaused('*', on),
                        on ? 'Comments paused' : 'Comments are back on',
                      );
                    },
                  ),
                ),
                for (final p in s.paused.where((p) => p != '*'))
                  ListTile(
                    dense: true,
                    title: Text(p),
                    subtitle: const Text('Paused'),
                    trailing: TextButton(
                      onPressed: () =>
                          _run(() => cubit.setPaused(p, false), 'Resumed'),
                      child: const Text('Resume'),
                    ),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// One person: avatar, name, and a menu with what you may do to them (admins have none).
  Widget _memberTile(
    AdminCubit cubit,
    StaffMember member, {
    bool showRole = false,
  }) {
    final regular = !member.isAdmin && !member.isMod;
    final canRemoveMod = cubit.isAdmin && member.isMod;
    final canMakeMod = cubit.isAdmin && regular && !member.banned;
    return ListTile(
      key: ValueKey('member-${member.ref}'),
      leading: CommentAvatar(
        size: 40,
        author: CommentAuthor(
          name: member.username,
          avatar: member.avatar,
          photoUrl: member.photoUrl,
        ),
      ),
      title: Text(member.username),
      subtitle: showRole
          ? Text(
              member.isAdmin
                  ? 'Admin'
                  : member.isMod
                  ? 'Moderator'
                  : member.banned
                  ? 'Banned member'
                  : 'Member',
            )
          : null,
      trailing: !(regular || canRemoveMod)
          ? null
          : PopupMenuButton<String>(
              tooltip: 'More',
              onSelected: (v) {
                switch (v) {
                  case 'mod':
                    _changeRole(cubit, member);
                  case 'ban':
                    _banMember(cubit, member);
                }
              },
              itemBuilder: (_) => [
                if (canRemoveMod)
                  const PopupMenuItem(
                    value: 'mod',
                    child: Text('Remove moderator'),
                  ),
                if (canMakeMod)
                  const PopupMenuItem(
                    value: 'mod',
                    child: Text('Make moderator'),
                  ),
                if (regular)
                  PopupMenuItem(
                    value: 'ban',
                    child: Text(member.banned ? 'Unban' : 'Ban…'),
                  ),
              ],
            ),
    );
  }

  Future<void> _changeRole(AdminCubit cubit, StaffMember member) async {
    final makeMod = !member.isMod;
    final confirmed = await _confirm(
      makeMod
          ? 'Make ${member.username} a mod?'
          : 'Remove ${member.username} as a mod?',
      makeMod
          ? 'They can review reports, moderate comments and ban members.'
          : 'They become a regular member again.',
      makeMod ? 'Make mod' : 'Remove mod',
    );
    if (!confirmed || !mounted) return;
    await _run(
      () => cubit.setMod(member, makeMod),
      makeMod ? '${member.username} is now a mod' : 'Moderator access removed',
    );
  }

  Future<void> _banMember(AdminCubit cubit, StaffMember member) async {
    if (member.banned) {
      final confirmed = await _confirm(
        'Unban ${member.username}?',
        'They can post comments again.',
        'Unban',
      );
      if (!confirmed || !mounted) return;
      await _run(
        () => cubit.setMemberBan(member, false),
        '${member.username} was unbanned',
      );
      return;
    }
    final days = await chooseCommentBanDuration(context);
    if (days == null || !mounted) return;
    await _run(
      () => cubit.setMemberBan(member, true, days: days == 0 ? null : days),
      '${member.username} was banned',
    );
  }

  Widget _header(String t) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(
      t,
      style: AppText.body.copyWith(
        color: AppColors.accent,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

Future<int?> chooseCommentBanDuration(BuildContext context) =>
    showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppColors.surface,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (d, l) in const [
              (1, '1 day'),
              (7, '7 days'),
              (30, '30 days'),
              (0, 'Permanent'),
            ])
              ListTile(
                title: Text(l),
                onTap: () => Navigator.pop(sheetContext, d),
              ),
          ],
        ),
      ),
    );
