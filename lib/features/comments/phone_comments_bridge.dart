import 'dart:async';

import '../../core/di/injector.dart';
import '../../core/environment.dart';
import '../../core/models/provider_info.dart';
import '../../core/profiles/klipy_gif_service.dart';
import '../../core/profiles/profile_avatar_reference.dart';
import '../../core/profiles/viewer_profile.dart';
import 'comment_imdb.dart';
import 'comments_api.dart';
import 'comments_cubit.dart';
import 'comments_models.dart';
import 'comments_subject.dart';
import 'moderation.dart';

/// What the native phone player knows about what is playing.
class PhoneCommentsContext {
  const PhoneCommentsContext({
    required this.malId,
    required this.tmdbId,
    required this.imdbId,
    required this.isMovie,
    required this.number,
    required this.season,
    required this.profileId,
    required this.isKids,
    required this.signedIn,
  });

  final int? malId;
  final int? tmdbId;
  final String? imdbId;
  final bool isMovie;
  final double? number;
  final int? season;
  final String profileId;
  final bool isKids;
  final bool signedIn;
}

Map<String, Object?> commentToMap(Comment c) => {
  'id': c.id,
  'parent_id': c.parentId,
  'body': c.body,
  'gif': c.gifUrl,
  'spoiler': c.isSpoiler,
  'pinned': c.pinned,
  'score': c.score,
  'replies': c.replyCount,
  'created': c.createdAt.millisecondsSinceEpoch,
  'edited': c.editedAt != null,
  'mine': c.mine,
  'vote': c.myVote,
  'name': c.author.name,
  'photo': c.author.photoUrl,
  'badge': c.badge?.name,
  'reply_to': c.replyTo == null
      ? null
      : {'id': c.replyTo!.id, 'name': c.replyTo!.name},
};

Map<String, Object?> pageToMap(CommentsPage p) => {
  'items': [for (final c in p.items) commentToMap(c)],
  'pinned': [for (final c in p.pinned) commentToMap(c)],
  'next': p.next,
  'paused': p.paused,
};

/// The main profile's photo: the one every comment of yours shows.
String? _mainPhoto() {
  try {
    final main = sl<ViewerProfileStore>().profiles.where((p) => p.isDefault);
    final url = main.isEmpty ? null : main.first.photoUrl;
    return url == null || url.isEmpty ? null : url;
  } catch (_) {
    return null; // no store yet (tests): the sheet shows the letter
  }
}

Map<String, Object?> meToMap(CommentsMe m) => {
  'photo': _mainPhoto(),
  'role': m.role,
  'verified': m.verified,
  'username': m.username,
  'rules': m.rulesAccepted,
  'banned': m.banned,
  'banned_until': m.bannedUntil?.toIso8601String(),
  'permanent': m.banPermanent,
};

/// Serves the native phone player's comments sheet. The sheet only draws; every
/// rule, limit and refusal comes from the same code the Detail tab uses.
class PhoneCommentsBridge {
  PhoneCommentsBridge({
    required this.api,
    required this.account,
    this.moderation,
    this.imdbLookup = tmdbForImdb,
    this.gifSearch = _klipySearch,
    this.gifShare = _klipyShare,
  });

  final CommentsApi api;
  final CommentsAccountCubit account;

  /// Hide / delete / ban for moderators. The server still checks the role on every call.
  final ModerationApi? moderation;
  final Future<({int id, bool isTv})?> Function(String) imdbLookup;

  /// GIF search for the picker; rows are {slug, title, thumb, url}.
  final Future<List<Map<String, Object?>>> Function(String query) gifSearch;

  /// Tells KLIPY which GIF was picked (they ask for it); never allowed to fail a post.
  final Future<void> Function(String slug, String query) gifShare;

  Future<Map<String, Object?>> handle(
    Map<String, dynamic> args,
    PhoneCommentsContext ctx,
  ) async {
    try {
      return {'ok': true, ...await _run(args, ctx)};
    } on CommentsException catch (e) {
      return {'ok': false, 'code': e.code, 'message': e.message};
    } catch (_) {
      return {
        'ok': false,
        'code': 'ERROR',
        'message': const CommentsException('ERROR').message,
      };
    }
  }

  ModerationApi _mod() =>
      moderation ?? (throw const CommentsException('NOT_ALLOWED'));

  Future<CommentTarget> _target(PhoneCommentsContext ctx) async {
    var tmdb = ctx.tmdbId;
    var film = ctx.isMovie;
    if (tmdb == null && ctx.malId == null && ctx.imdbId != null) {
      final r = await imdbLookup(ctx.imdbId!);
      if (r != null) {
        tmdb = r.id;
        film = !r.isTv;
      }
    }
    return CommentTarget(
      type: ctx.malId != null ? ProviderType.anime : ProviderType.movie,
      malId: ctx.malId,
      tmdbId: tmdb,
      isFilm: film,
    );
  }

  Future<Map<String, Object?>> _run(
    Map<String, dynamic> a,
    PhoneCommentsContext ctx,
  ) async {
    final op = a['op'];
    if (!ctx.signedIn && op != 'open') {
      throw const CommentsException('NOT_SIGNED_IN');
    }
    switch (op) {
      case 'open':
        final subject = (await _target(
          ctx,
        )).subject(number: ctx.number, season: ctx.season);
        final me = ctx.signedIn ? await account.refresh() : null;
        return {
          'label': ctx.number == null
              ? 'Film'
              : 'EP ${ctx.number == ctx.number!.roundToDouble() ? ctx.number!.toInt() : ctx.number}',
          'available': subject != null,
          'subject': subject,
          'signedIn': ctx.signedIn,
          'kids': ctx.isKids,
          'me': me == null ? null : meToMap(me),
        };
      case 'count':
        final target = await _target(ctx);
        final subject = await _subject(ctx);
        final show = target.showKey;
        if (show == null) return {'count': 0};
        return {'count': (await api.counts(show))[subject] ?? 0};
      case 'me':
        final me = await account.refresh();
        return {'me': me == null ? null : meToMap(me)};
      case 'list':
        final subject = await _subject(ctx);
        final after = a['after'];
        final parent = a['parent'];
        final page = await api.list(
          subject,
          sort: a['sort'] == 'new' ? 'new' : 'top',
          parent: parent is num ? parent.toInt() : null,
          limit: parent is num ? 50 : 20,
          after: after is Map ? Map<String, dynamic>.from(after) : null,
        );
        return pageToMap(page);
      case 'post':
        if (ctx.isKids) throw const CommentsException('KIDS_PROFILE');
        final parent = a['parent'];
        final gif = a['gif'];
        if (gif != null && !(gif is String && isKlipyAvatarMediaUrl(gif))) {
          throw const CommentsException('BAD_GIF');
        }
        final c = await api.post(
          await _subject(ctx),
          '${a['body'] ?? ''}',
          profileId: ctx.profileId,
          spoiler: a['spoiler'] == true,
          parent: parent is num ? parent.toInt() : null,
          gifUrl: gif as String?,
        );
        final slug = a['gifSlug'];
        if (gif != null && slug is String) {
          unawaited(gifShare(slug, '${a['gifQuery'] ?? ''}'));
        }
        return {'comment': commentToMap(c)};
      case 'gifSearch':
        if (ctx.isKids) throw const CommentsException('KIDS_PROFILE');
        final q = '${a['query'] ?? ''}'.trim();
        if (q.length < 2) return {'gifs': <Object?>[]};
        try {
          return {'gifs': await gifSearch(q)};
        } catch (_) {
          throw const CommentsException('GIF_BUSY');
        }
      case 'vote':
        return {'score': await api.vote(_id(a), _int(a['value']))};
      case 'delete':
        await api.delete(_id(a));
        return {};
      case 'report':
        await api.report(_id(a), 'other');
        return {};
      case 'modHide':
        await _mod().hide(_id(a));
        return {};
      case 'modDelete':
        await _mod().delete(_id(a));
        return {};
      case 'modBan':
        final days = a['days'] == null ? null : _int(a['days']);
        await _mod().ban(_id(a), days == 0 ? null : days);
        return {};
      case 'block':
        await api.block(_id(a));
        return {};
      case 'unblock':
        await api.unblock(_id(a));
        return {};
      case 'profile':
        final p = await api.profile(_id(a));
        return {
          'name': p.author.name,
          'photo': p.author.photoUrl,
          'badge': p.badge?.name,
          'joined': p.joined?.toUtc().toIso8601String(),
          'comments': p.comments,
          'votes': p.votes,
          'mine': p.mine,
          'blocked': p.blocked,
        };
      case 'acceptRules':
        await account.acceptRules();
        return {'me': meToMap(account.state.me ?? const CommentsMe())};
      case 'setUsername':
        await account.setUsername('${a['name'] ?? ''}'.trim());
        return {'me': meToMap(account.state.me ?? const CommentsMe())};
      case 'usernameFree':
        return {
          'free': await account.usernameFree('${a['name'] ?? ''}'.trim()),
        };
      case 'startLink':
        final provider = a['provider'] == 'telegram' ? 'telegram' : 'discord';
        final code = await account.startLink(provider);
        return {
          'url': provider == 'discord'
              ? '${Environment.vpsSyncUrl}/comments-verify/discord/start?code=$code'
              : 'https://t.me/$kCommentsTelegramBotName?start=$code',
        };
      default:
        throw const CommentsException('ERROR');
    }
  }

  Future<String> _subject(PhoneCommentsContext ctx) async {
    final s = (await _target(
      ctx,
    )).subject(number: ctx.number, season: ctx.season);
    if (s == null) throw const CommentsException('ERROR');
    return s;
  }

  int _id(Map<String, dynamic> a) => _int(a['id']);
  int _int(Object? v) => v is num ? v.toInt() : 0;
}

/// The Telegram bot people tap to verify. Set when the bot is created.
const kCommentsTelegramBotName = 'ZangetsuVerifyBot';

final _gifSearches = <String, (DateTime, List<Map<String, Object?>>)>{};

Future<List<Map<String, Object?>>> _klipySearch(String query) async {
  // same search within 5 minutes: answer from memory, no request at all
  final key = query.trim().toLowerCase();
  final hit = _gifSearches[key];
  if (hit != null && DateTime.now().difference(hit.$1).inMinutes < 5) {
    return hit.$2;
  }
  final rows = await _klipyFetch(query);
  if (_gifSearches.length > 40) _gifSearches.clear();
  _gifSearches[key] = (DateTime.now(), rows);
  return rows;
}

Future<List<Map<String, Object?>>> _klipyFetch(String query) async {
  final found = await KlipyGifService.shared.search(query);
  return [
    for (final g in found)
      {
        'slug': g.slug,
        'title': g.title,
        'thumb': g.thumbnailUrl,
        'url': g.avatarUrl,
      },
  ];
}

Future<void> _klipyShare(String slug, String query) =>
    KlipyGifService.shared.registerSelection(
      KlipyGif(slug: slug, title: '', thumbnailUrl: '', avatarUrl: ''),
      query,
    );
