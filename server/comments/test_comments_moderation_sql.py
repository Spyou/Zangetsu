"""Moderation, roles and the kill switch. Same setup as test_comments_sql.py, with migrations through sql/011."""
import unittest
import uuid

from test_comments_sql import Base, DB, q


@unittest.skipUnless(DB.startswith('comments_test_'), 'isolated PostgreSQL database not configured')
class ModerationSqlTest(Base):
    def setUp(self):
        self.mod = self.user(name='Kira', role='mod')
        self.admin_user = self.user(name='Boss', role='admin')

    def hide_status(self, cid):
        return self.admin("select status from comments_private.comments where id = %d" % cid)

    def queue_ids(self, kind):
        return [i['id'] for i in self.call(self.mod, "select sync_api.comments_mod_queue('%s', 100)" % kind)['items']]

    def new_comment(self, body='a comment'):
        author = self.user()
        return author, self.post(author, self.subject(), body=body)

    # ---- only staff ----
    def test_normal_users_cannot_use_any_mod_or_admin_call(self):
        u = self.user()
        _, c = self.new_comment()
        for stmt in ("select sync_api.comments_mod_queue()", "select sync_api.comments_mod_hide(%d)" % c['id'],
                     "select sync_api.comments_mod_restore(%d)" % c['id'], "select sync_api.comments_mod_dismiss(%d)" % c['id'],
                     "select sync_api.comments_mod_delete(%d)" % c['id'], "select sync_api.comments_mod_pin(%d)" % c['id'],
                     "select sync_api.comments_mod_ban(%d, 1)" % c['id'], "select sync_api.comments_mod_unban('x')",
                     "select sync_api.comments_mod_banned()", "select sync_api.comments_mod_account(%d)" % c['id'],
                     "select sync_api.comments_mod_edits(%d)" % c['id'], "select sync_api.comments_admin_find('ab')",
                     "select sync_api.comments_admin_set_role('x', 'mod')", "select sync_api.comments_admin_pause('*')",
                     "select sync_api.comments_admin_paused()"):
            self.assertIn('NOT_ALLOWED', self.call(u, stmt, ok=False), stmt)
        self.assertEqual(self.hide_status(c['id']), 'visible')

    def test_mods_cannot_use_admin_calls(self):
        for stmt in ("select sync_api.comments_admin_find('ab')", "select sync_api.comments_admin_set_role('x', 'mod')",
                     "select sync_api.comments_admin_pause('*')", "select sync_api.comments_admin_paused()"):
            self.assertIn('NOT_ALLOWED', self.call(self.mod, stmt, ok=False), stmt)

    # ---- hide / restore / dismiss / delete ----
    def test_three_reports_queue_visible_comment_and_five_hide_it(self):
        _, c = self.new_comment()
        report = "select sync_api.comments_report(%d, 'spam')" % c['id']
        first_reporter = self.user()
        self.call(first_reporter, report)
        self.call(first_reporter, report)
        self.assertNotIn(c['id'], self.queue_ids('reports'))
        self.call(self.user(), report)
        self.assertNotIn(c['id'], self.queue_ids('reports'))

        self.call(self.user(), report)
        mine = [i for i in self.call(self.mod, "select sync_api.comments_mod_queue('reports', 100)")['items'] if i['id'] == c['id']][0]
        self.assertEqual(mine['reasons'], {'spam': 3})
        self.assertEqual(mine['status'], 'visible')

        self.call(self.user(), report)
        self.assertEqual(self.hide_status(c['id']), 'visible')
        self.call(self.user(), report)
        self.assertEqual(self.hide_status(c['id']), 'hidden')
        self.assertIn(c['id'], self.queue_ids('reports'))
        self.assertIn(c['id'], self.queue_ids('hidden'))

        self.call(self.mod, "select sync_api.comments_mod_restore(%d)" % c['id'])
        self.assertEqual(self.hide_status(c['id']), 'visible')
        self.assertNotIn(c['id'], self.queue_ids('reports'))
        for _ in range(2):
            self.call(self.user(), report)
        self.assertEqual(self.hide_status(c['id']), 'visible')
        self.assertNotIn(c['id'], self.queue_ids('reports'))

    def test_mod_can_hide_dismiss_and_delete(self):
        _, c = self.new_comment()
        self.call(self.mod, "select sync_api.comments_mod_hide(%d, 'rude')" % c['id'])
        self.assertEqual(self.hide_status(c['id']), 'hidden')
        self.assertIn(c['id'], self.queue_ids('hidden'))
        self.call(self.mod, "select sync_api.comments_mod_delete(%d)" % c['id'])
        self.assertEqual(self.hide_status(c['id']), 'deleted')
        # a deleted comment cannot be brought back or hidden again
        self.assertIn('NOT_ALLOWED', self.call(self.mod, "select sync_api.comments_mod_restore(%d)" % c['id'], ok=False))
        self.assertIn('NOT_ALLOWED', self.call(self.mod, "select sync_api.comments_mod_hide(%d)" % c['id'], ok=False))
        _, d = self.new_comment()
        for _ in range(3):
            self.call(self.user(), "select sync_api.comments_report(%d, 'other')" % d['id'])
        self.assertIn(d['id'], self.queue_ids('reports'))
        self.call(self.mod, "select sync_api.comments_mod_dismiss(%d)" % d['id'])
        self.assertNotIn(d['id'], self.queue_ids('reports'))

    def test_soft_word_matches_wait_in_the_review_queue(self):
        self.admin("insert into comments_private.word_rules (pattern, kind) values ('zqsoftword', 'soft')")
        try:
            _, c = self.new_comment(body='that is zqsoftword really')
            ids = [i['id'] for i in self.call(self.mod, "select sync_api.comments_mod_queue('review')")['items']]
            self.assertIn(c['id'], ids)
            self.call(self.mod, "select sync_api.comments_mod_dismiss(%d)" % c['id'])
            ids = [i['id'] for i in self.call(self.mod, "select sync_api.comments_mod_queue('review')")['items']]
            self.assertNotIn(c['id'], ids)
        finally:
            self.admin("delete from comments_private.word_rules where pattern = 'zqsoftword'")

    def test_queue_pages_by_id(self):
        s = self.subject()
        ids = []
        for i in range(3):
            c = self.post(self.user(), s, body='q%d' % i)
            ids.append(c['id'])
            self.call(self.mod, "select sync_api.comments_mod_hide(%d)" % c['id'])
        p1 = self.call(self.mod, "select sync_api.comments_mod_queue('hidden', 2)")
        self.assertEqual([i['id'] for i in p1['items']], [ids[2], ids[1]])
        p2 = self.call(self.mod, "select sync_api.comments_mod_queue('hidden', 2, %d)" % p1['next'])
        self.assertEqual(p2['items'][0]['id'], ids[0])

    # ---- pin ----
    def test_pin_keeps_one_per_thread_and_only_roots(self):
        s = self.subject()
        a, b = self.user(), self.user()
        c1, c2 = self.post(a, s, body='one'), self.post(b, s, body='two')
        reply = self.post(a, s, body='three', parent=c1['id'])
        self.call(self.mod, "select sync_api.comments_mod_pin(%d)" % c1['id'])
        self.call(self.mod, "select sync_api.comments_mod_pin(%d)" % c2['id'])
        page = self.listing(a, s)
        self.assertEqual([i['id'] for i in page['pinned']], [c2['id']])
        self.assertIn('NOT_ALLOWED', self.call(self.mod, "select sync_api.comments_mod_pin(%d)" % reply['id'], ok=False))
        self.call(self.mod, "select sync_api.comments_mod_pin(%d, false)" % c2['id'])
        self.assertEqual(self.listing(a, s)['pinned'], [])

    # ---- bans ----
    def test_ban_blocks_posting_and_unban_restores_it(self):
        author, c = self.new_comment()
        s = self.subject()
        self.call(self.mod, "select sync_api.comments_mod_ban(%d, 7, 'spam')" % c['id'])
        self.assertIn('BANNED', self.post(author, s, ok=False))
        acct = self.call(self.mod, "select sync_api.comments_mod_account(%d)" % c['id'])
        self.assertTrue(acct['banned'])
        self.assertEqual(acct['profiles'][0]['id'], 'default')
        banned = self.call(self.mod, "select sync_api.comments_mod_banned()")
        self.assertIn(acct['account_ref'], [b['account_ref'] for b in banned])
        self.call(self.mod, "select sync_api.comments_mod_unban('%s')" % acct['account_ref'])
        self.post(author, s, body='back again')

    def test_permanent_ban_and_bad_lengths(self):
        author, c = self.new_comment()
        self.assertIn('BAD_VALUE', self.call(self.mod, "select sync_api.comments_mod_ban(%d, 0)" % c['id'], ok=False))
        self.assertIn('BAD_VALUE', self.call(self.mod, "select sync_api.comments_mod_ban(%d, 99999)" % c['id'], ok=False))
        self.call(self.mod, "select sync_api.comments_mod_ban(%d)" % c['id'])
        self.assertTrue(self.call(author, 'select sync_api.comments_me()')['ban_permanent'])

    def test_mods_cannot_ban_staff_or_themselves_and_nobody_bans_an_admin(self):
        other_mod = self.user(role='mod')
        on_mod = self.post(other_mod, self.subject(), body='from a mod')
        on_admin = self.post(self.admin_user, self.subject(), body='from the admin')
        on_self = self.post(self.mod, self.subject(), body='mine')
        self.assertIn('NOT_ALLOWED', self.call(self.mod, "select sync_api.comments_mod_ban(%d, 1)" % on_mod['id'], ok=False))
        self.assertIn('NOT_ALLOWED', self.call(self.mod, "select sync_api.comments_mod_ban(%d, 1)" % on_admin['id'], ok=False))
        self.assertIn('NOT_ALLOWED', self.call(self.mod, "select sync_api.comments_mod_ban(%d, 1)" % on_self['id'], ok=False))
        self.assertIn('NOT_ALLOWED', self.call(self.admin_user, "select sync_api.comments_mod_ban(%d, 1)" % on_admin['id'], ok=False))
        self.call(self.admin_user, "select sync_api.comments_mod_ban(%d, 1)" % on_mod['id'])      # an admin may ban a mod

    def test_mod_sees_original_of_an_edited_comment(self):
        a, c = self.new_comment(body='before')
        self.call(a, "select sync_api.comments_edit(%d, 'after')" % c['id'])
        self.assertEqual(self.call(self.mod, "select sync_api.comments_mod_edits(%d)" % c['id'])[0]['body'], 'before')

    # ---- admin ----
    def test_admin_makes_and_removes_mods_but_never_admins(self):
        name = 'Zq' + uuid.uuid4().hex[:10]
        u = self.user(name=name)
        found = self.call(self.admin_user, "select sync_api.comments_admin_find('%s')" % self.names[u].lower())
        self.assertEqual(found[0]['role'], 'user')
        ref = found[0]['account_ref']
        self.call(self.admin_user, "select sync_api.comments_admin_set_role('%s', 'mod')" % ref)
        self.assertEqual(self.call(u, 'select sync_api.comments_me()')['role'], 'mod')
        self.call(self.admin_user, "select sync_api.comments_admin_set_role('%s', 'user')" % ref)
        self.assertEqual(self.call(u, 'select sync_api.comments_me()')['role'], 'user')
        self.assertIn('BAD_VALUE', self.call(self.admin_user, "select sync_api.comments_admin_set_role('%s', 'admin')" % ref, ok=False))
        admin_ref = self.admin("select user_key from comments_private.account_roles where role = 'admin' limit 1")
        self.assertIn('NOT_ALLOWED', self.call(self.admin_user, "select sync_api.comments_admin_set_role('%s', 'user')" % admin_ref, ok=False))
        self.assertIn('BAD_VALUE', self.call(self.admin_user, "select sync_api.comments_admin_find('a')", ok=False))

    def test_kill_switch_for_a_thread_a_show_and_everything(self):
        u = self.user()
        s = self.subject()
        show = s.rsplit(':ep:', 1)[0]
        self.call(self.admin_user, "select sync_api.comments_admin_pause('%s')" % s)
        self.assertIn('COMMENTS_PAUSED', self.post(u, s, ok=False))
        self.assertIn(s, self.call(self.admin_user, 'select sync_api.comments_admin_paused()'))
        self.call(self.admin_user, "select sync_api.comments_admin_pause('%s', false)" % s)
        self.post(u, s, body='open again')
        self.call(self.admin_user, "select sync_api.comments_admin_pause('%s')" % show)
        self.assertIn('COMMENTS_PAUSED', self.post(u, s, ok=False, ))
        self.call(self.admin_user, "select sync_api.comments_admin_pause('%s', false)" % show)
        self.call(self.admin_user, "select sync_api.comments_admin_pause('*')")
        try:
            self.assertIn('COMMENTS_PAUSED', self.post(u, self.subject(), body='nope', ok=False))
        finally:
            self.call(self.admin_user, "select sync_api.comments_admin_pause('*', false)")
        self.assertIn('BAD_SUBJECT', self.call(self.admin_user, "select sync_api.comments_admin_pause('junk')", ok=False))

    def test_every_staff_action_is_logged(self):
        _, c = self.new_comment()
        self.call(self.mod, "select sync_api.comments_mod_hide(%d, 'why')" % c['id'])
        self.call(self.mod, "select sync_api.comments_mod_restore(%d)" % c['id'])
        rows = self.admin("select string_agg(action, ',' order by id) from comments_private.mod_log where target = '%d'" % c['id'])
        self.assertEqual(rows, 'hide,restore')


    # ---- ban memory by identity ----
    def test_ban_comes_back_when_the_same_discord_signs_up_again(self):
        ident = ('discord', 'd' + uuid.uuid4().hex[:15])
        old = self.user(identity=ident)
        c = self.post(old, self.subject(), body='trouble')
        self.call(self.mod, "select sync_api.comments_mod_ban(%d, 30)" % c['id'])
        # the person deletes their account: every profile goes away
        self.admin("delete from sync_api.viewer_profiles where user_key = %s" % q(old))
        again = self.user(identity=ident, username=False)           # a brand-new account, same Discord
        self.assertTrue(self.call(again, 'select sync_api.comments_me()')['banned'])
        other = self.user()
        self.post(other, self.subject(), body='fine')

    def test_unban_clears_the_memory(self):
        ident = ('telegram', 't' + uuid.uuid4().hex[:12])
        a = self.user(identity=ident)
        c = self.post(a, self.subject(), body='x')
        self.call(self.mod, "select sync_api.comments_mod_ban(%d)" % c['id'])
        ref = self.call(self.mod, "select sync_api.comments_mod_account(%d)" % c['id'])['account_ref']
        h = "comments_private.identity_hash('%s', '%s')" % ident
        self.assertEqual(self.admin("select count(*) from comments_private.ban_records where comment_banned_until = 'infinity' and identity_hash = " + h), '1')
        self.call(self.mod, "select sync_api.comments_mod_unban('%s')" % ref)
        self.assertEqual(self.admin("select count(*) from comments_private.ban_records where identity_hash = " + h), '0')
        self.admin("delete from sync_api.viewer_profiles where user_key = %s" % q(a))
        back = self.user(identity=ident, username=False)
        self.assertFalse(self.call(back, 'select sync_api.comments_me()')['banned'])

if __name__ == '__main__':
    unittest.main()
