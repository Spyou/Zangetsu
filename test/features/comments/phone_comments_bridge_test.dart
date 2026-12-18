import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/comments/comments_cubit.dart';
import 'package:watch_app/features/comments/comments_models.dart';
import 'package:watch_app/features/comments/phone_comments_bridge.dart';

import 'comments_cubit_test.dart' show FakeApi, make;

PhoneCommentsContext ctx({
  int? mal = 21,
  int? tmdb,
  String? imdb,
  bool movie = false,
  double? number = 5,
  bool signedIn = true,
  bool kids = false,
}) => PhoneCommentsContext(
  malId: mal,
  tmdbId: tmdb,
  imdbId: imdb,
  isMovie: movie,
  number: number,
  season: null,
  profileId: 'default',
  isKids: kids,
  signedIn: signedIn,
);

void main() {
  late FakeApi api;
  late PhoneCommentsBridge bridge;
  setUp(() {
    api = FakeApi(
      page: CommentsPage(items: [make(1, score: 2)], next: {'id': 1}),
      me_: const CommentsMe(
        verified: true,
        username: 'ren',
        rulesAccepted: true,
      ),
    );
    bridge = PhoneCommentsBridge(
      api: api,
      account: CommentsAccountCubit(api),
      imdbLookup: (id) async => id == 'tt1' ? (id: 550, isTv: false) : null,
    );
  });

  test('usernameFree tells Android whether a name is taken', () async {
    api.takenNames = {'ren2'};
    final taken = await bridge.handle({
      'op': 'usernameFree',
      'name': ' Ren2 ',
    }, ctx());
    expect(taken['ok'], true);
    expect(taken['free'], false);
    final free = await bridge.handle({
      'op': 'usernameFree',
      'name': 'ren3',
    }, ctx());
    expect(free['free'], true);
  });

  test('count gives the thread count, 0 when it has none', () async {
    final has = await bridge.handle({'op': 'count'}, ctx(mal: 1, number: 1));
    expect(has['ok'], true);
    expect(has['count'], 2);
    final none = await bridge.handle({'op': 'count'}, ctx(mal: 1, number: 9));
    expect(none['count'], 0);
    final out = await bridge.handle({
      'op': 'count',
    }, ctx(mal: 1, number: 1, signedIn: false));
    expect(out['ok'], false);
  });

  test('passes the reply cursor between Android and the server', () async {
    api.replies = [make(3, parent: 1)];
    api.replyNext = {'id': 3};
    final first = await bridge.handle({'op': 'list', 'parent': 1}, ctx());
    expect(first['next'], {'id': 3});

    api.replies = [make(4, parent: 1)];
    api.replyNext = null;
    final second = await bridge.handle({
      'op': 'list',
      'parent': 1,
      'after': first['next'],
    }, ctx());
    expect(api.lastAfter, {'id': 3});
    expect((second['items'] as List).single['id'], 4);
    expect(second['next'], isNull);
  });

  group('gifs', () {
    const gif = 'https://static.klipy.com/ii/a/b/c_sm.gif';
    late List<String> shared;
    late PhoneCommentsBridge gifBridge;
    setUp(() {
      shared = [];
      gifBridge = PhoneCommentsBridge(
        api: api,
        account: CommentsAccountCubit(api),
        gifSearch: (q) async => [
          {'slug': 'wow', 'title': 'wow', 'thumb': gif, 'url': gif},
        ],
        gifShare: (slug, q) async => shared.add('$slug:$q'),
      );
    });

    test('search returns picker rows; one letter is not a search', () async {
      final r = await gifBridge.handle({
        'op': 'gifSearch',
        'query': 'wow',
      }, ctx());
      expect(((r['gifs'] as List).single as Map)['slug'], 'wow');
      final short = await gifBridge.handle({
        'op': 'gifSearch',
        'query': 'w',
      }, ctx());
      expect(short['gifs'], isEmpty);
    });

    test('a failing GIF service says it is busy, not a crash', () async {
      final broken = PhoneCommentsBridge(
        api: api,
        account: CommentsAccountCubit(api),
        gifSearch: (q) async => throw Exception('down'),
      );
      final r = await broken.handle({'op': 'gifSearch', 'query': 'wow'}, ctx());
      expect((r['ok'], r['code']), (false, 'GIF_BUSY'));
    });

    test('kids profiles never see GIFs', () async {
      final r = await gifBridge.handle({
        'op': 'gifSearch',
        'query': 'wow',
      }, ctx(kids: true));
      expect(r['code'], 'KIDS_PROFILE');
    });

    test('posting a GIF tells KLIPY which one was picked', () async {
      final r = await gifBridge.handle({
        'op': 'post',
        'body': '',
        'gif': gif,
        'gifSlug': 'wow',
        'gifQuery': 'surprised',
      }, ctx());
      expect(r['ok'], isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(shared, ['wow:surprised']);
    });

    test(
      'a link that is not KLIPY is refused before it reaches the server',
      () async {
        for (final bad in [
          'https://evil.example/a.gif',
          'http://static.klipy.com/a.gif',
          'https://static.klipy.com.evil.example/a.gif',
        ]) {
          final r = await gifBridge.handle({
            'op': 'post',
            'body': 'x',
            'gif': bad,
          }, ctx());
          expect((r['ok'], r['code']), (false, 'BAD_GIF'), reason: bad);
        }
      },
    );
  });

  test('open names the thread and says what this account may do', () async {
    final r = await bridge.handle({'op': 'open'}, ctx());
    expect(r['ok'], isTrue);
    expect(r['subject'], 'mal:21:ep:5');
    expect(r['label'], 'EP 5');
    expect((r['me'] as Map)['verified'], isTrue);
  });

  test('a title with no id is simply not available', () async {
    final r = await bridge.handle({'op': 'open'}, ctx(mal: null));
    expect((r['ok'], r['available']), (true, false));
  });

  test('an IMDb-only film finds its TMDB thread', () async {
    final r = await bridge.handle({
      'op': 'open',
    }, ctx(mal: null, imdb: 'tt1', movie: true, number: null));
    expect(r['subject'], 'tmdb:movie:550');
  });

  test('signed out: only open works, the rest says so', () async {
    expect(
      (await bridge.handle({'op': 'open'}, ctx(signedIn: false)))['ok'],
      isTrue,
    );
    final r = await bridge.handle({'op': 'list'}, ctx(signedIn: false));
    expect((r['ok'], r['code']), (false, 'NOT_SIGNED_IN'));
  });

  test('list returns plain maps with the next-page cursor', () async {
    final r = await bridge.handle({'op': 'list', 'sort': 'new'}, ctx());
    expect((r['items'] as List).single['body'], 'comment 1');
    expect((r['next'] as Map)['id'], 1);
    expect(api.calls.last, 'list:new:-:false');
  });

  test(
    'post, vote, delete go through; refusals come back as code + sentence',
    () async {
      expect(
        (await bridge.handle({'op': 'post', 'body': 'hi'}, ctx()))['ok'],
        isTrue,
      );
      expect(
        (await bridge.handle({
          'op': 'vote',
          'id': 1,
          'value': 1,
        }, ctx()))['score'],
        1,
      );
      api.failNext = const CommentsException('RATE_LIMIT');
      final r = await bridge.handle({'op': 'post', 'body': 'again'}, ctx());
      expect((r['ok'], r['code']), (false, 'RATE_LIMIT'));
      expect(r['message'], contains('Slow down'));
    },
  );

  test('kids profiles cannot post, and unknown ops fail cleanly', () async {
    final k = await bridge.handle({'op': 'post', 'body': 'x'}, ctx(kids: true));
    expect(k['code'], 'KIDS_PROFILE');
    final u = await bridge.handle({'op': 'nope'}, ctx());
    expect(u['ok'], isFalse);
  });

  test('startLink gives a Discord url with the one-time code', () async {
    final r = await bridge.handle({
      'op': 'startLink',
      'provider': 'discord',
    }, ctx());
    expect(
      r['url'],
      allOf(contains('/comments-verify/discord/start'), contains('code=code')),
    );
    final t = await bridge.handle({
      'op': 'startLink',
      'provider': 'telegram',
    }, ctx());
    expect(t['url'], startsWith('https://t.me/'));
  });
}
