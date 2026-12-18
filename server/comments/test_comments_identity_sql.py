"""Identity link (Discord/Telegram) and usernames. Same setup as the other tests, with migrations through sql/012."""
from concurrent.futures import ThreadPoolExecutor
import unittest
import uuid

from test_comments_sql import Base, DB, q


@unittest.skipUnless(DB.startswith('comments_test_'), 'isolated PostgreSQL database not configured')
class IdentityTest(Base):
    def fresh(self):
        """A signed-in account with no verification, no username."""
        return self.user(verified=False, rules=False)

    def code(self, key, provider='telegram'):
        return self.call(key, "select to_json(sync_api.comments_start_link(%s))" % q(provider))

    def link(self, code, provider, pid, ok=True):
        r = self.psql("select comments_private.link_identity(%s, %s, %s)" % (q(code), q(provider), q(pid)))
        if ok:
            self.assertEqual(r.returncode, 0, r.stderr)
        else:
            self.assertNotEqual(r.returncode, 0)
        return r.stderr.split('CONTEXT:')[0]

    def pid(self):
        return 'x' + uuid.uuid4().hex[:14]

    # ---- link codes ----
    def test_linking_verifies_the_account(self):
        u = self.fresh()
        self.assertFalse(self.call(u, 'select sync_api.comments_me()')['verified'])
        self.link(self.code(u), 'telegram', self.pid())
        self.assertTrue(self.call(u, 'select sync_api.comments_me()')['verified'])

    def test_a_code_works_once_for_its_own_provider_and_expires(self):
        u = self.fresh()
        c = self.code(u, 'discord')
        self.assertIn('LINK_CODE_INVALID', self.link(c, 'telegram', self.pid(), ok=False))      # wrong provider
        self.link(c, 'discord', self.pid())
        self.assertIn('LINK_CODE_INVALID', self.link(c, 'discord', self.pid(), ok=False))       # already used
        self.assertIn('LINK_CODE_INVALID', self.link('0' * 32, 'discord', self.pid(), ok=False))
        old = self.code(u, 'telegram')
        self.admin("update comments_private.link_codes set created_at = now() - interval '11 minutes' where user_key = %s and used_at is null" % q(u))
        self.assertIn('LINK_CODE_INVALID', self.link(old, 'telegram', self.pid(), ok=False))

    def test_codes_are_stored_hashed_and_limited_to_five_an_hour(self):
        u = self.fresh()
        codes = [self.code(u) for _ in range(5)]
        self.assertEqual(self.admin("select count(*) from comments_private.link_codes where code_hash = %s" % q(codes[0])), '0')
        self.assertIn('RATE_LIMIT', self.call(u, "select sync_api.comments_start_link('telegram')", ok=False))
        self.assertIn('BAD_VALUE', self.call(self.fresh(), "select sync_api.comments_start_link('google')", ok=False))

    def test_one_identity_verifies_one_live_account_only(self):
        a, b = self.fresh(), self.fresh()
        pid = self.pid()
        self.link(self.code(a), 'telegram', pid)
        self.assertIn('IDENTITY_TAKEN', self.link(self.code(b), 'telegram', pid, ok=False))
        self.assertFalse(self.call(b, 'select sync_api.comments_me()')['verified'])
        self.link(self.code(b, 'discord'), 'discord', pid)          # same id on another provider is a different identity

    def test_concurrent_verification_keeps_one_owner(self):
        users = [self.fresh(), self.fresh()]
        codes = [self.code(user) for user in users]
        pid = self.pid()

        def verify(code):
            return self.psql("select comments_private.link_identity(%s, 'telegram', %s)" % (q(code), q(pid)))

        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(verify, codes))
        verified = [self.call(user, 'select sync_api.comments_me()')['verified'] for user in users]
        self.assertEqual(sum(verified), 1)
        for success, result in zip(verified, results):
            if success:
                self.assertEqual(result.returncode, 0, result.stderr)
            else:
                self.assertIn('IDENTITY_TAKEN', result.stderr)

    def test_an_identity_of_a_deleted_account_can_be_used_again(self):
        a, b = self.fresh(), self.fresh()
        pid = self.pid()
        self.link(self.code(a), 'telegram', pid)
        self.admin("delete from sync_api.viewer_profiles where user_key = %s" % q(a))
        self.link(self.code(b), 'telegram', pid)
        self.assertTrue(self.call(b, 'select sync_api.comments_me()')['verified'])

    def test_bad_ids_are_refused(self):
        u = self.fresh()
        for bad in ('', "x'; drop table comments_private.comments;--", 'a' * 65):
            self.assertIn('BAD_VALUE', self.link(self.code(u), 'telegram', bad, ok=False))

    def test_the_app_cannot_call_the_link_function_but_the_service_role_can(self):
        u = self.fresh()
        self.assertIn('permission denied', self.call(u, "select comments_private.link_identity('x', 'discord', '1')", ok=False))
        r = self.psql("set role comments_verifier; select comments_private.link_identity('0', 'discord', '12345')")
        self.assertIn('LINK_CODE_INVALID', r.stderr)        # it was allowed to run, the code just isn't real
        for stmt in ("select * from comments_private.comments", "select * from comments_private.account_roles",
                     "update comments_private.account_roles set role = 'admin'",
                     "select comments_private.set_ban('x', 'infinity')"):
            self.assertIn('permission denied', self.psql("set role comments_verifier; " + stmt).stderr, stmt)

    # ---- usernames ----
    def set_name(self, key, name, ok=True):
        return self.call(key, "select sync_api.comments_set_username(%s)" % q(name), ok)

    def test_username_needs_a_verified_account(self):
        self.assertIn('NOT_VERIFIED', self.set_name(self.fresh(), 'nobody_here', ok=False))

    def test_username_rules(self):
        u = self.user(username=False)
        for bad in ('ab', 'a' * 21, '_start', 'end_', 'has space', 'né', 'two..dots', 'a__b'):
            self.assertIn('USERNAME_INVALID', self.set_name(u, bad, ok=False), bad)
        for bad in ('admin', 'xxAdminxx', 'ZangetsuTeam', 'support_guy', 'captain', 'moderator1'):
            self.assertIn('USERNAME_NOT_ALLOWED', self.set_name(u, bad, ok=False), bad)
        n = 'modest.' + uuid.uuid4().hex[:8]
        self.assertEqual(self.set_name(u, n)['username'], n)      # 'mod' only blocks the exact name

    def test_username_goes_through_the_word_filter(self):
        self.admin("insert into comments_private.word_rules (pattern, kind, loose) values ('zzbadname', 'soft', true)")
        try:
            self.assertIn('USERNAME_NOT_ALLOWED', self.set_name(self.user(username=False), 'zz_b4d_name', ok=False))
        finally:
            self.admin("delete from comments_private.word_rules where pattern = 'zzbadname'")

    def test_staff_may_take_reserved_names(self):
        mod = self.user(username=False, role='mod')
        n = 'staff' + uuid.uuid4().hex[:6]
        self.assertEqual(self.set_name(mod, n)['username'], n)

    def test_usernames_are_unique_ignoring_case_and_free_when_the_account_is_gone(self):
        a, b = self.user(username=False), self.user(username=False)
        n = 'Uniq' + uuid.uuid4().hex[:8]
        self.set_name(a, n)
        self.assertIn('USERNAME_TAKEN', self.set_name(b, n.upper(), ok=False))
        self.assertFalse(self.call(b, "select to_json(sync_api.comments_username_free(%s))" % q(n.lower())))
        self.admin("delete from sync_api.viewer_profiles where user_key = %s" % q(a))
        self.assertTrue(self.call(b, "select to_json(sync_api.comments_username_free(%s))" % q(n.lower())))
        self.assertEqual(self.set_name(b, n.lower())['username'], n.lower())

    def test_three_immediate_renames_then_one_every_fourteen_days(self):
        user = self.user(username=False)
        prefix = 'Moon' + uuid.uuid4().hex[:8]
        self.set_name(user, prefix)
        me = self.call(user, 'select sync_api.comments_me()')
        self.assertEqual(me['username_changes_remaining'], 3)
        self.assertIsNone(me['username_change_available_at'])

        for number in range(1, 4):
            name = prefix + str(number)
            self.set_name(user, name)
            self.set_name(user, name)
            me = self.call(user, 'select sync_api.comments_me()')
            self.assertEqual(me['username_changes_remaining'], 3 - number)
        self.assertIsNotNone(me['username_change_available_at'])
        self.assertIn('USERNAME_CHANGE_LOCKED', self.set_name(user, prefix + '4', ok=False))

        reset_age = "update comments_private.usernames set changed_at = now() - interval '%s days' where user_key = %s"
        self.admin(reset_age % (13, q(user)))
        self.assertIn('USERNAME_CHANGE_LOCKED', self.set_name(user, prefix + '4', ok=False))
        self.admin(reset_age % (14, q(user)))
        self.assertEqual(self.set_name(user, prefix + '4')['username'], prefix + '4')
        self.assertIn('USERNAME_CHANGE_LOCKED', self.set_name(user, prefix + '5', ok=False))

    def test_comments_show_the_username_and_posting_needs_one(self):
        u = self.user(username=False)
        s = self.subject()
        self.assertIn('USERNAME_REQUIRED', self.post(u, s, ok=False))
        name = 'poster' + uuid.uuid4().hex[:6]
        self.set_name(u, name)
        c = self.post(u, s)
        self.assertEqual(c['author']['name'], name)
        self.assertEqual(self.call(u, 'select sync_api.comments_me()')['username'], name)
        self.admin("select comments_private.set_ban(%s, 'infinity')" % q(u))
        changed = 'renamed' + uuid.uuid4().hex[:6]
        self.set_name(u, changed)
        self.assertEqual(self.listing(self.user(), s)['items'][0]['author']['name'], changed)
        self.assertTrue(self.call(u, 'select sync_api.comments_me()')['banned'])

    def test_underscore_cannot_hide_a_word_from_a_plain_word_rule(self):
        self.admin("insert into comments_private.word_rules (pattern, kind, loose) values ('zzprobeword', 'hard', false)")
        try:
            for bad in ('zzprobeword_x', 'x_zzprobeword', 'a.zzprobeword.b'):
                self.assertIn('USERNAME_NOT_ALLOWED', self.set_name(self.user(username=False), bad, ok=False), bad)
        finally:
            self.admin("delete from comments_private.word_rules where pattern = 'zzprobeword'")

    def test_look_alike_usernames_cannot_sit_next_to_an_existing_one(self):
        base = 'kiraa' + uuid.uuid4().hex[:6]
        staff = self.user(username=False, role='mod')
        self.set_name(staff, base)
        for twin in (base.upper(), base[:2] + '.' + base[2:], base[:2] + '_' + base[2:], base.replace('i', '1')):
            self.assertIn('USERNAME_TAKEN', self.set_name(self.user(username=False), twin, ok=False), twin)

    def test_a_banned_account_carries_its_ban_to_a_second_identity(self):
        a = self.user(identity=('discord', self.pid()))
        self.admin("select comments_private.set_ban(%s, 'infinity')" % q(a))
        second = ('telegram', self.pid())
        self.link(self.code(a, 'telegram'), *second)
        self.admin("delete from sync_api.viewer_profiles where user_key = %s" % q(a))     # the person leaves and comes back
        again = self.user(identity=second, username=False)
        self.assertTrue(self.call(again, 'select sync_api.comments_me()')['banned'])


if __name__ == '__main__':
    unittest.main()
