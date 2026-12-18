"""verify_service.py: the web side, with Discord and Telegram stubbed out. Needs COMMENTS_TEST_DB and a local psql (as superuser)."""
import json
import os
import threading
import unittest
import uuid
from http.server import ThreadingHTTPServer
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlsplit
from urllib.request import Request, build_opener, HTTPRedirectHandler, urlopen

import verify_service
from test_comments_sql import Base, DB


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


@unittest.skipUnless(DB.startswith('comments_test_'), 'isolated PostgreSQL database not configured')
class VerifyServiceTest(Base):
    @classmethod
    def setUpClass(cls):
        os.environ['PGDATABASE'] = DB
        cls.config = {'base': 'https://example.test/comments-verify', 'discord_id': 'cid', 'discord_secret': 's',
                      'telegram_token': 't', 'telegram_secret': 'hook-secret'}
        cls.replies = []
        cls.discord_ids = {}
        handler = verify_service.make_handler(
            cls.config, discord_id=lambda code, cfg: cls.discord_ids.get(code),
            reply=lambda chat, text, cfg: cls.replies.append((chat, text)))
        cls.httpd = ThreadingHTTPServer(('127.0.0.1', 0), handler)
        cls.url = 'http://127.0.0.1:%d' % cls.httpd.server_address[1]
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()

    def get(self, path):
        try:
            return build_opener(_NoRedirect).open(self.url + path, timeout=20)
        except HTTPError as e:
            return e

    def post_hook(self, update, secret='hook-secret'):
        req = Request(self.url + '/comments-verify/telegram/webhook', json.dumps(update).encode(),
                      {'Content-Type': 'application/json', 'X-Telegram-Bot-Api-Secret-Token': secret})
        try:
            return urlopen(req, timeout=20)
        except HTTPError as e:
            return e

    def account(self):
        return self.user(verified=False, rules=False, username=False)

    def start(self, key, provider):
        return self.call(key, "select to_json(sync_api.comments_start_link('%s'))" % provider)

    def verified(self, key):
        return self.call(key, 'select sync_api.comments_me()')['verified']

    def test_discord_flow_verifies_the_account(self):
        u = self.account()
        code = self.start(u, 'discord')
        r = self.get('/comments-verify/discord/start?code=' + code)
        self.assertEqual(r.status, 302)
        q = parse_qs(urlsplit(r.headers['Location']).query)
        self.assertEqual((q['state'][0], q['scope'][0], q['client_id'][0]), (code, 'identify', 'cid'))
        self.discord_ids['oauth-ok'] = '1' + uuid.uuid4().hex[:0] + str(uuid.uuid4().int)[:17]
        done = self.get('/comments-verify/discord/callback?code=oauth-ok&state=' + code)
        self.assertEqual(done.status, 200)
        self.assertIn(b'Verified', done.read())
        self.assertTrue(self.verified(u))

    def test_discord_bad_requests(self):
        self.assertEqual(self.get('/comments-verify/discord/start?code=nope').status, 400)
        self.assertEqual(self.get('/comments-verify/discord/callback?code=x&state=nope').status, 400)
        self.assertEqual(self.get('/comments-verify/discord/callback?error=access_denied&state=' + '0' * 32).status, 200)
        self.assertEqual(self.get('/comments-verify/discord/callback?code=unknown&state=' + '0' * 32).status, 502)
        self.discord_ids['oauth-x'] = '123456789012345678'
        self.assertIn(b'expired', self.get('/comments-verify/discord/callback?code=oauth-x&state=' + '0' * 32).read())
        self.assertEqual(self.get('/other').status, 404)

    def test_telegram_start_verifies_the_account_and_replies(self):
        u = self.account()
        code = self.start(u, 'telegram')
        r = self.post_hook({'message': {'text': '/start ' + code, 'chat': {'id': 77, 'type': 'private'},
                                        'from': {'id': 4242000 + uuid.uuid4().int % 100000, 'is_bot': False}}})
        self.assertEqual(r.status, 200)
        self.assertTrue(self.verified(u))
        self.assertIn('Verified', self.replies[-1][1])

    def test_telegram_ignores_wrong_secret_groups_bots_and_junk(self):
        u = self.account()
        code = self.start(u, 'telegram')
        msg = {'text': '/start ' + code, 'chat': {'id': 1, 'type': 'private'}, 'from': {'id': 99001, 'is_bot': False}}
        self.assertEqual(self.post_hook({'message': msg}, secret='wrong').status, 403)
        self.post_hook({'message': dict(msg, chat={'id': 1, 'type': 'group'})})
        self.post_hook({'message': dict(msg, **{'from': {'id': 99001, 'is_bot': True}})})
        self.post_hook({'message': dict(msg, text='hello')})
        self.post_hook({'message': 'not an object'})
        self.assertFalse(self.verified(u))

    def test_telegram_tells_the_person_when_the_id_is_already_used(self):
        a, b = self.account(), self.account()
        tg = 5550000 + uuid.uuid4().int % 100000
        for key in (a, b):
            code = self.start(key, 'telegram')
            self.post_hook({'message': {'text': '/start ' + code, 'chat': {'id': 1, 'type': 'private'}, 'from': {'id': tg, 'is_bot': False}}})
        self.assertTrue(self.verified(a))
        self.assertFalse(self.verified(b))
        self.assertIn('already linked', self.replies[-1][1])


    def test_discord_pages_are_rate_limited_per_address(self):
        clock = [1000.0]
        results = [verify_service.too_many('9.9.9.9', limit=3, window=60, now=lambda: clock[0]) for _ in range(5)]
        self.assertEqual(results, [False, False, False, True, True])
        clock[0] += 61
        self.assertFalse(verify_service.too_many('9.9.9.9', limit=3, window=60, now=lambda: clock[0]))
        verify_service._hits.pop('9.9.9.9', None)

    def test_a_flood_gets_429_and_never_reaches_discord(self):
        verify_service._hits.pop('7.7.7.7', None)
        calls = []
        VerifyServiceTest.discord_ids = {}
        codes = [self.get_from('7.7.7.7', '/comments-verify/discord/start?code=' + '0' * 32).status for _ in range(25)]
        self.assertEqual(codes.count(429), 5)
        verify_service._hits.pop('7.7.7.7', None)

    def get_from(self, ip, path):
        req = Request(self.url + path, headers={'X-Forwarded-For': ip})
        try:
            return build_opener(_NoRedirect).open(req, timeout=20)
        except HTTPError as e:
            return e


if __name__ == '__main__':
    unittest.main()
