import '../../core/environment.dart';
import '../../core/models/provider_info.dart';
import 'comment_imdb.dart';
import 'comments_api.dart';
import 'comments_cubit.dart';
import 'comments_models.dart';
import 'comments_subject.dart';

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
};

Map<String, Object?> pageToMap(CommentsPage p) => {
  'items': [for (final c in p.items) commentToMap(c)],
  'pinned': [for (final c in p.pinned) commentToMap(c)],
  'next': p.next,
  'paused': p.paused,
};

Map<String, Object?> meToMap(CommentsMe m) => {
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
    this.imdbLookup = tmdbForImdb,
  });

  final CommentsApi api;
  final CommentsAccountCubit account;
  final Future<({int id, bool isTv})?> Function(String) imdbLookup;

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
        final c = await api.post(
          await _subject(ctx),
          '${a['body'] ?? ''}',
          profileId: ctx.profileId,
          spoiler: a['spoiler'] == true,
          parent: parent is num ? parent.toInt() : null,
        );
        return {'comment': commentToMap(c)};
      case 'vote':
        return {'score': await api.vote(_id(a), _int(a['value']))};
      case 'delete':
        await api.delete(_id(a));
        return {};
      case 'report':
        await api.report(_id(a), 'other');
        return {};
      case 'block':
        await api.block(_id(a));
        return {};
      case 'acceptRules':
        await account.acceptRules();
        return {'me': meToMap(account.state.me ?? const CommentsMe())};
      case 'setUsername':
        await account.setUsername('${a['name'] ?? ''}'.trim());
        return {'me': meToMap(account.state.me ?? const CommentsMe())};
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
