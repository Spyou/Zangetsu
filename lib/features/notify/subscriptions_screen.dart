import 'dart:async';

import '../settings/settings_controls.dart';
import '../settings/settings_scaffold.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/app_toast.dart';

import '../../core/announce/announcement.dart';
import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/notify/cs_notify.dart';
import '../../core/notify/notification_router.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/notify/subscription_checker.dart';
import '../../core/notify/subscription_store.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/states.dart';
import '../announce/announcement_sheet.dart';
import '../auth/auth_cubit.dart';
import '../comments/open_comment_thread.dart';
import '../comments/comment_notifications.dart';
import '../comments/comments_models.dart' show CommentsException;
import '../detail/detail_screen.dart';
import '../sources/providers_hub_screen.dart';
import 'subscriptions_screen_tv.dart';
import '../../l10n/l10n.dart';

/// The Notifications screen: developer announcements (history) on top, then the
/// "new episode" subscriptions (the shows the bell on Detail subscribed to).
/// Opening it clears the announcement badge.
class SubscriptionsScreen extends StatefulWidget {
  const SubscriptionsScreen({super.key});

  @override
  State<SubscriptionsScreen> createState() => _SubscriptionsScreenState();
}

class _SubscriptionsScreenState extends State<SubscriptionsScreen> {
  SubscriptionStore get _store => sl<SubscriptionStore>();
  AnnouncementStore get _announcements => sl<AnnouncementStore>();

  /// Ids hidden from the list right now. A swiped Dismissible has to leave the
  /// tree on the very next frame, but the store write below is async, so the row
  /// is hidden here first.
  final Set<String> _hidden = {};

  /// Replies and other things that happened to your comments (from the server).
  List<CommentNotification> _comments = const [];
  int? _commentsNext;

  @override
  void initState() {
    super.initState();
    // Viewing the list clears the "new announcement" badge.
    _announcements.markAllSeen();
    unawaited(_loadComments());
  }

  bool get _signedIn =>
      sl.isRegistered<AuthCubit>() && sl<AuthCubit>().state.isLoggedIn;

  Future<void> _loadComments({bool more = false}) async {
    if (!_signedIn || !sl.isRegistered<CommentNotificationsApi>()) return;
    try {
      final api = sl<CommentNotificationsApi>();
      final page = await api.list(after: more ? _commentsNext : null);
      if (!mounted) return;
      setState(() {
        _comments = more ? [..._comments, ...page.items] : page.items;
        _commentsNext = page.next;
      });
      // Opening the list reads them; they stay highlighted for this visit.
      if (!more && page.unread > 0) {
        await api.markRead();
        commentUnread.value = 0;
      }
    } on CommentsException {
      // offline or signed out: the rest of the screen still works
    }
  }

  Future<void> _commentSettings() async {
    final api = sl<CommentNotificationsApi>();
    NotifPrefs prefs;
    try {
      prefs = await api.prefs();
    } on CommentsException {
      return;
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      builder: (sheet) => SettingsControls(
        child: StatefulBuilder(
          builder: (sheet, setSheet) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SwitchListTile(
                  title: const Text('Replies to my comments'),
                  value: prefs.replies,
                  onChanged: (v) {
                    setSheet(() => prefs = prefs.copyWith(replies: v));
                    unawaited(api.setPrefs(replies: v));
                  },
                ),
                SwitchListTile(
                  title: const Text('Upvote milestones'),
                  subtitle: const Text(
                    'When a comment hits 5, 10, 25, 50, 100…',
                  ),
                  value: prefs.votes,
                  onChanged: (v) {
                    setSheet(() => prefs = prefs.copyWith(votes: v));
                    unawaited(api.setPrefs(votes: v));
                  },
                ),
                SwitchListTile(
                  title: const Text('Moderator actions'),
                  subtitle: const Text('A comment hidden or removed, a ban'),
                  value: prefs.moderation,
                  onChanged: (v) {
                    setSheet(() => prefs = prefs.copyWith(moderation: v));
                    unawaited(api.setPrefs(moderation: v));
                  },
                ),
                SwitchListTile(
                  title: const Text('Show the comment text'),
                  subtitle: const Text('Off: only says who replied'),
                  value: prefs.previews,
                  onChanged: (v) {
                    setSheet(() => prefs = prefs.copyWith(previews: v));
                    unawaited(api.setPrefs(previews: v));
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.volume_off_outlined),
                  title: const Text('Muted threads'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.pop(sheet);
                    unawaited(_mutedThreads());
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openDetail(Subscription s) async {
    await Navigator.of(context).push(
      DetailScreen.route(
        MediaItem(
          id: s.url,
          title: s.title,
          url: s.url,
          type: ProviderType.anime,
          sourceId: s.sourceId,
          cover: s.cover,
          coverHeaders: s.coverHeaders,
        ),
      ),
    );
    if (mounted) setState(() {}); // reflect an unsubscribe done from the detail
  }

  Future<void> _remove(Subscription s) async {
    await _store.remove(s.sourceId, s.url);
    await CsNotify.sync(_store.all()); // drop it from the native worker too
    if (mounted) setState(() {});
  }

  /// Deletes one notification for good, with Undo. It stays deleted: the feed
  /// and push code ask the store before adding anything back.
  Future<void> _deleteAnnouncement(Announcement a) async {
    final messenger = ScaffoldMessenger.of(context);
    final l10n = context.l10n;
    setState(() => _hidden.add(a.id));
    final removed = await _announcements.remove(a.id);
    if (mounted) setState(() => _hidden.remove(a.id));
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(l10n.notificationDeleted),
          action: removed == null
              ? null
              : SnackBarAction(
                  label: l10n.undo,
                  onPressed: () async {
                    await _announcements.putBack(removed);
                    if (mounted) setState(() {});
                  },
                ),
        ),
      );
  }

  Future<void> _clearAnnouncements() async {
    final ok = await AppDialog.confirm(
      context,
      title: context.l10n.clearAllNotificationsQuestion,
      message: context.l10n.clearAllNotificationsMessage,
      confirmLabel: context.l10n.clearAll,
      destructive: true,
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final l10n = context.l10n;
    setState(() => _hidden.addAll(_announcements.all().map((a) => a.id)));
    final removed = await _announcements.clearAll();
    if (mounted) setState(_hidden.clear);
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(l10n.notificationsCleared),
          action: removed.isEmpty
              ? null
              : SnackBarAction(
                  label: l10n.undo,
                  onPressed: () async {
                    for (final raw in removed) {
                      await _announcements.putBack(raw);
                    }
                    if (mounted) setState(() {});
                  },
                ),
        ),
      );
  }

  Future<void> _checkNow() async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(content: Text(context.l10n.checkingForNewEpisodes)),
    );
    await sl<SubscriptionChecker>().checkAll(); // JS sources
    await CsNotify.checkNow(); // CS sources (native worker)
    if (mounted) setState(() {});
  }

  /// What to call the source of [s]: its saved name, else something readable.
  String _sourceLabel(Subscription s) =>
      s.sourceName ??
      (s.sourceId.startsWith('cs:') ? s.sourceId.substring(3) : s.sourceId);

  /// True when the source this show belongs to isn't installed on this phone
  /// (a show restored from the account onto a fresh install, say). Its alerts
  /// can't run until the source is added.
  bool _sourceMissing(Subscription s) =>
      sl.isRegistered<CatalogueRepository>() &&
      !sl<CatalogueRepository>().hasSource(s.sourceId);

  String _installHint(Subscription s) => s.sourceName != null
      ? context.l10n.installSourceForAlerts(s.sourceName!)
      : context.l10n.installShowSourceForAlerts;

  /// Without its source the show can't be opened, so a tap goes to where
  /// sources are added; coming back re-checks.
  Future<void> _openSources() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const ProvidersHubScreen()));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (sl<AppMode>().isTv) return const SubscriptionsScreenTv();
    final subs = _store.all();
    final announcements = [
      for (final a in _announcements.all())
        if (!_hidden.contains(a.id)) a,
    ];
    final empty = subs.isEmpty && announcements.isEmpty && _comments.isEmpty;
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: context.l10n.notifications,
      floatingActions: FloatingGlassActionGroup(
        children: [
          if (_signedIn)
            FloatingGlassClusterAction(
              icon: Icons.tune_rounded,
              iconSize: 20,
              tooltip: 'Comment notifications',
              onPressed: _commentSettings,
            ),
          if (announcements.isNotEmpty)
            FloatingGlassClusterAction(
              icon: Icons.delete_sweep_rounded,
              iconSize: 20,
              tooltip: context.l10n.clearAll,
              onPressed: _clearAnnouncements,
            ),
          if (subs.isNotEmpty)
            FloatingGlassClusterAction(
              icon: Icons.refresh_rounded,
              iconSize: 20,
              tooltip: context.l10n.checkNow,
              onPressed: _checkNow,
            ),
        ],
      ),
      body: empty
          ? EmptyState(
              icon: Icons.notifications_none_rounded,
              message: context.l10n.noNotificationsYet,
            )
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                if (_comments.isNotEmpty) ...[
                  _header('Comments'),
                  for (final n in _comments) _commentTile(n),
                  if (_commentsNext != null)
                    TextButton(
                      onPressed: () => _loadComments(more: true),
                      child: const Text('Load more'),
                    ),
                  const SizedBox(height: 8),
                ],
                if (announcements.isNotEmpty) ...[
                  _header(context.l10n.announcements),
                  for (final a in announcements) _announcementTile(a),
                ],
                if (subs.isNotEmpty) ...[
                  if (announcements.isNotEmpty) const SizedBox(height: 8),
                  _header(context.l10n.subscribedShows),
                  for (final s in subs) _subscriptionTile(s),
                ],
              ],
            ),
    );
  }

  Widget _header(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
    child: Text(
      label.toUpperCase(),
      style: AppText.caption.copyWith(
        color: AppColors.textSecondary,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
      ),
    ),
  );

  Widget _commentTile(CommentNotification n) {
    final place = n.where;
    final text = n.preview == null
        ? place
        : (place == null ? n.preview : '$place · ${n.preview}');
    return ListTile(
      // a ban or a new role has no thread to go to
      onTap: n.subjectKey == null
          ? null
          : () => openCommentThread(n.subjectKey, commentId: n.commentId),
      leading: CircleAvatar(
        radius: 20,
        backgroundColor: AppColors.accent.withValues(alpha: 0.14),
        child: Icon(
          switch (n.kind) {
            'votes' => Icons.arrow_upward_rounded,
            'moderation' => Icons.shield_outlined,
            _ => Icons.reply_rounded,
          },
          color: AppColors.accent,
          size: 20,
        ),
      ),
      title: Text(
        n.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppText.body.copyWith(
          color: AppColors.textPrimary,
          fontWeight: n.read ? FontWeight.w400 : FontWeight.w700,
        ),
      ),
      subtitle: text == null
          ? null
          : Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption,
            ),
      trailing: n.isReply && n.threadId != null
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!n.read)
                  Icon(Icons.circle, size: 10, color: AppColors.accent),
                PopupMenuButton<String>(
                  tooltip: 'More',
                  icon: const Icon(Icons.more_vert_rounded, size: 20),
                  onSelected: (_) => _muteThread(n.threadId!),
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'mute',
                      child: Text('Mute this thread'),
                    ),
                  ],
                ),
              ],
            )
          : n.read
          ? null
          : Icon(Icons.circle, size: 10, color: AppColors.accent),
    );
  }

  Future<void> _muteThread(int thread) async {
    try {
      await sl<CommentNotificationsApi>().muteThread(thread);
      if (!mounted) return;
      // the server read that thread's notifications; show it here too, now
      setState(() {
        _comments = [
          for (final c in _comments)
            c.isReply && c.threadId == thread ? c.asRead() : c,
        ];
      });
      showAppToast(
        context,
        'Thread muted. Undo it in the notification settings.',
      );
    } on CommentsException catch (e) {
      if (mounted) showAppToast(context, e.message);
    }
  }

  /// The threads that are muted, each with an Unmute button.
  Future<void> _mutedThreads() async {
    final api = sl<CommentNotificationsApi>();
    List<MutedThread> list;
    try {
      list = await api.mutedThreads();
    } on CommentsException {
      return;
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setSheet) => SafeArea(
          child: list.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('No muted threads.'),
                )
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final t in list)
                      ListTile(
                        title: Text(
                          t.preview ?? 'A comment',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: commentPlace(t.subjectKey) == null
                            ? null
                            : Text(commentPlace(t.subjectKey)!),
                        trailing: TextButton(
                          onPressed: () async {
                            try {
                              await api.muteThread(t.threadId, muted: false);
                              setSheet(() => list = [...list]..remove(t));
                            } on CommentsException catch (e) {
                              if (sheet.mounted) showAppToast(sheet, e.message);
                            }
                          },
                          child: const Text('Unmute'),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _announcementTile(Announcement a) {
    final (icon, tint) = switch (a.type) {
      'warning' => (Icons.warning_amber_rounded, const Color(0xFFF2B01E)),
      'update' => (Icons.system_update_rounded, AppColors.accent),
      'episode' => (Icons.play_circle_outline_rounded, AppColors.accent),
      _ => (Icons.campaign_rounded, AppColors.accent),
    };
    final iconAvatar = CircleAvatar(
      radius: 20,
      backgroundColor: tint.withValues(alpha: 0.14),
      child: Icon(icon, color: tint, size: 20),
    );
    final hasImage = a.imageUrl != null && a.imageUrl!.isNotEmpty;
    final tile = ListTile(
      // A new-episode alert opens that show; anything else re-opens the full
      // message (with its action button) in the sheet.
      onTap: a.isEpisodeAlert
          ? () => openShowFromNotification('${a.sourceId}|${a.showUrl}')
          : () => showAnnouncementSheet(context, a),
      leading: hasImage
          ? ClipRRect(
              borderRadius: BorderRadius.circular(a.isEpisodeAlert ? 6 : 8),
              child: SizedBox(
                width: 44,
                // A show's cover is a portrait poster; a news image is square.
                height: a.isEpisodeAlert ? 62 : 44,
                child: CachedNetworkImage(
                  imageUrl: a.imageUrl!,
                  httpHeaders: a.imageHeaders,
                  fit: BoxFit.cover,
                  // 44px icon: decode small.
                  memCacheWidth: 132,
                  errorWidget: (_, _, _) => iconAvatar,
                ),
              ),
            )
          : iconAvatar,
      title: Text(
        a.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppText.body.copyWith(
          color: AppColors.textPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: a.body.isEmpty
          ? null
          : Text(
              a.body,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption,
            ),
      // The same action, for anyone who doesn't know to swipe.
      trailing: IconButton(
        icon: Icon(Icons.close_rounded, color: AppColors.textSecondary),
        tooltip: context.l10n.delete,
        onPressed: () => _deleteAnnouncement(a),
      ),
    );
    return Dismissible(
      key: ValueKey('announcement-${a.id}'),
      onDismissed: (_) => _deleteAnnouncement(a),
      background: _swipeBackground(Alignment.centerLeft),
      secondaryBackground: _swipeBackground(Alignment.centerRight),
      child: tile,
    );
  }

  Widget _swipeBackground(Alignment alignment) => Container(
    alignment: alignment,
    padding: const EdgeInsets.symmetric(horizontal: 20),
    color: Colors.red.withValues(alpha: 0.85),
    child: const Icon(Icons.delete_outline_rounded, color: Colors.white),
  );

  Widget _subscriptionTile(Subscription s) {
    final missing = _sourceMissing(s);
    return ListTile(
      onTap: missing ? _openSources : () => _openDetail(s),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 44,
          height: 62,
          child: (s.cover != null && s.cover!.isNotEmpty)
              ? CachedNetworkImage(
                  imageUrl: s.cover!,
                  httpHeaders: s.coverHeaders,
                  fit: BoxFit.cover,
                  // 44x62 thumb: decode small, not full poster.
                  memCacheWidth: 132,
                  errorWidget: (_, _, _) =>
                      ColoredBox(color: AppColors.surface2),
                )
              : ColoredBox(color: AppColors.surface2),
        ),
      ),
      title: Text(
        s.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: AppText.body.copyWith(color: AppColors.textPrimary),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_sourceLabel(s), style: AppText.caption),
          if (missing)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                _installHint(s),
                style: AppText.caption.copyWith(color: AppColors.accent),
              ),
            ),
        ],
      ),
      trailing: IconButton(
        icon: const Icon(
          Icons.notifications_off_outlined,
          color: AppColors.textSecondary,
        ),
        tooltip: context.l10n.turnOff,
        onPressed: () => _remove(s),
      ),
    );
  }
}
