"""Run against an isolated database named comments_test_* after the sync migrations
and comments/sql/*.sql:  COMMENTS_TEST_DB=comments_test_1 python3 -m unittest test_comments_sql
"""
import json
import os
import subprocess
import unittest
import uuid

DB = os.environ.get('COMMENTS_TEST_DB', '')


def q(text):
    return "'" + text.replace("'", "''") + "'"


class Base(unittest.TestCase):
    """Helpers shared with the other comments test files."""
    names = {}
    def psql(self, sql, prefix=''):
        return subprocess.run(['psql', '-X', '-qAt', '-v', 'ON_ERROR_STOP=1', '-d', DB, '-c', prefix + sql],
                              capture_output=True, text=True)

    def admin(self, sql):
        r = self.psql(sql)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def call(self, user, sql, ok=True):
        prefix = "set role authenticated; set request.jwt.claims = " + q(json.dumps({'sub': user})) + "; "
        r = self.psql(sql, prefix)
        if ok:
            self.assertEqual(r.returncode, 0, r.stderr)
            out = [l for l in r.stdout.strip().splitlines() if l and l != 'SET']
            return json.loads(out[-1]) if out else None
        self.assertNotEqual(r.returncode, 0, 'expected an error')
        # only the error line (+ detail): the CONTEXT lines quote the failing statement
        return r.stderr.split('CONTEXT:')[0]

    def user(self, name='ren', old=True, verified=True, rules=True, kids=False, role='user', username=True, identity=None):
        """A signed-in test account, set up in one database call. Returns its user key; its username is in self.names[key].
        (The real start_link / set_username paths are tested in test_comments_identity_sql.py.)"""
        key = 'u-' + uuid.uuid4().hex[:10]
        k = q(key)
        provider, pid = identity or ('telegram', 'tg' + uuid.uuid4().hex[:12])
        code = uuid.uuid4().hex
        sql = ["insert into sync_api.viewer_profiles (user_key, profile_id, name, is_kids, created_at) values (%s, 'default', 'Profile', %s, %s)"
               % (k, 'true' if kids else 'false', "now() - interval '30 days'" if old else 'now()'),
               "select comments_private.touch_account(%s)" % k]
        if old:
            sql.append("update comments_private.account_roles set created_at = now() - interval '30 days' where user_key = %s" % k)
        if verified:
            sql.append("insert into comments_private.link_codes (code_hash, user_key, provider) values (encode(sha256(convert_to(%s, 'UTF8')), 'hex'), %s, %s)" % (q(code), k, q(provider)))
            sql.append("select comments_private.link_identity(%s, %s, %s)" % (q(code), q(provider), q(pid)))
            if username:
                self.names[key] = (name + '_' + uuid.uuid4().hex[:8])[:20]
                sql.append("insert into comments_private.usernames (user_key, username) values (%s, %s)" % (k, q(self.names[key])))
        if rules:
            sql.append("update comments_private.account_roles set rules_accepted_at = now() where user_key = %s" % k)
        if role != 'user':
            sql.append("update comments_private.account_roles set role = %s where user_key = %s" % (q(role), k))
        self.admin('; '.join(sql))
        return key

    def subject(self):
        return 'mal:%d:ep:1' % (uuid.uuid4().int % 10**9)

    def post(self, user, subject, body='hello there', ok=True, **kw):
        extra = ''.join(', p_%s => %s' % (k, q(v) if isinstance(v, str) else str(v).lower()) for k, v in kw.items())
        return self.call(user, 'select sync_api.comments_post(%s, %s%s)' % (q(subject), q(body), extra), ok)

    def listing(self, user, subject, **kw):
        extra = ''.join(', p_%s => %s' % (k, q(v) if isinstance(v, str) else q(json.dumps(v)) + '::jsonb' if isinstance(v, dict) else v) for k, v in kw.items())
        return self.call(user, 'select sync_api.comments_list(%s%s)' % (q(subject), extra))



@unittest.skipUnless(DB.startswith('comments_test_'), 'isolated PostgreSQL database not configured')
class CommentsSqlTest(Base):
    # ---- access ----
    def test_tables_cannot_be_read_directly(self):
        u = self.user()
        self.assertIn('permission denied', self.call(u, 'select * from comments_private.comments', ok=False))

    def test_must_be_signed_in(self):
        self.assertIn('NOT_SIGNED_IN', self.call('', "select sync_api.comments_me()", ok=False))

    # ---- who may write ----
    def test_unverified_account_cannot_post(self):
        u = self.user(verified=False)
        self.assertIn('NOT_VERIFIED', self.post(u, self.subject(), ok=False))

    def test_rules_must_be_accepted_first(self):
        u = self.user(rules=False)
        self.assertIn('RULES_NOT_ACCEPTED', self.post(u, self.subject(), ok=False))

    def test_kids_profile_and_missing_username_are_refused(self):
        self.assertIn('KIDS_PROFILE', self.post(self.user(kids=True), self.subject(), ok=False))
        self.assertIn('USERNAME_REQUIRED', self.post(self.user(username=False), self.subject(), ok=False))

    def test_banned_account_cannot_post_but_can_still_vote(self):
        author = self.user()
        s = self.subject()
        c = self.post(author, s)
        u = self.user()
        self.admin("update comments_private.account_roles set comment_banned_until = now() + interval '1 day' where user_key = %s" % q(u))
        self.assertIn('BANNED', self.post(u, s, ok=False))
        self.assertEqual(self.call(u, 'select sync_api.comments_vote(%d, 1)' % c['id'])['score'], 1)
        me = self.call(u, 'select sync_api.comments_me()')
        self.assertTrue(me['banned'])

    def test_permanent_ban_reports_permanent(self):
        u = self.user()
        self.admin("update comments_private.account_roles set comment_banned_until = 'infinity' where user_key = %s" % q(u))
        self.assertTrue(self.call(u, 'select sync_api.comments_me()')['ban_permanent'])
        self.assertIn('permanent', self.post(u, self.subject(), ok=False))

    def test_paused_thread_and_paused_show(self):
        u = self.user()
        s = self.subject()
        self.admin("insert into comments_private.comment_flags values (%s, 'test')" % q(s))
        self.assertIn('COMMENTS_PAUSED', self.post(u, s, ok=False))
        self.assertTrue(self.listing(u, s)['paused'])
        show = s.rsplit(':ep:', 1)[0]
        self.admin("delete from comments_private.comment_flags where subject_key = %s" % q(s))
        self.admin("insert into comments_private.comment_flags values (%s, 'test')" % q(show))
        self.assertIn('COMMENTS_PAUSED', self.post(u, s, ok=False))
        self.admin("delete from comments_private.comment_flags where subject_key = %s" % q(show))
        self.post(u, s)

    # ---- body rules ----
    def test_bad_subject_and_length(self):
        u = self.user()
        self.assertIn('BAD_SUBJECT', self.post(u, 'mal:abc:ep:1', ok=False))
        self.assertIn('BODY_LENGTH', self.post(u, self.subject(), body='   ', ok=False))
        self.assertIn('BODY_LENGTH', self.post(u, self.subject(), body='x' * 501, ok=False))
        self.post(u, 'tmdb:movie:550', body='one')
        self.post(u, 'tmdb:tv:1399:s1e2', body='two')
        self.post(u, 'mal:21:ch:12.5', body='three')

    def test_the_same_words_can_be_posted_again(self):
        u = self.user()
        s = self.subject()
        self.post(u, s, body='same words')
        self.post(u, s, body='same words')   # no duplicate guard any more; the rate limits still apply

    def test_mod_screen_counts_and_log(self):
        author, mod, admin = self.user(name='au'), self.user(name='mo', role='mod'), self.user(name='ad', role='admin')
        s = self.subject()
        cid = self.post(author, s, body='some rude words here')['id']
        self.call(mod, 'select sync_api.comments_mod_hide(%d)' % cid)
        counts = self.call(mod, 'select sync_api.comments_mod_counts()')
        self.assertGreaterEqual(counts['hidden'], 1)
        self.assertEqual(set(counts), {'reports', 'review', 'hidden', 'banned'})
        self.assertIn('NOT_ALLOWED', self.call(author, 'select sync_api.comments_mod_counts()', ok=False))
        # the log is admin only, and reads as a sentence: who, what, to whom, the first words
        self.assertIn('NOT_ALLOWED', self.call(mod, 'select sync_api.comments_mod_log()', ok=False))
        log = self.call(admin, 'select sync_api.comments_mod_log()')
        row = next(i for i in log['items'] if i['action'] == 'hide' and i['body'] == 'some rude words here')
        self.assertEqual(row['actor'], self.names[mod])
        self.assertEqual(row['comment_author'], self.names[author])
        self.call(admin, "select sync_api.comments_admin_set_role(%s, 'mod')" % q(author))
        log = self.call(admin, 'select sync_api.comments_mod_log()')
        role = next(i for i in log['items'] if i['action'] == 'set_role')
        self.assertEqual((role['account'], role['note']), (self.names[author], 'mod'))
        # the log can start from a date, and the staff list carries avatars
        self.assertEqual(self.call(admin, "select sync_api.comments_mod_log(p_since => now() + interval '1 day')")['items'], [])
        self.assertGreaterEqual(len(self.call(admin, "select sync_api.comments_mod_log(p_since => now() - interval '1 day')")['items']), 2)
        self.admin("update sync_api.viewer_profiles set photo_url = 'https://x.test/a.png' where user_key = %s" % q(mod))
        staff = self.call(admin, 'select sync_api.comments_admin_staff()')
        self.assertEqual(next(m for m in staff if m['account_ref'] == mod)['photo_url'], 'https://x.test/a.png')
        self.assertIn('avatar', self.call(admin, 'select sync_api.comments_mod_find(%s)' % q(self.names[author][:4]))[0])
        log = self.call(admin, 'select sync_api.comments_mod_log()')
        self.assertEqual(next(i for i in log['items'] if i['action'] == 'hide')['actor_photo'], 'https://x.test/a.png')
        page = self.call(admin, 'select sync_api.comments_mod_log(p_limit => 1)')
        self.assertEqual(len(page['items']), 1)
        self.assertIsNotNone(page['next'])

    def test_links_new_account_none_old_account_one(self):
        new, old = self.user(old=False), self.user()
        s = self.subject()
        self.assertIn('TOO_MANY_LINKS', self.post(new, s, body='see https://a.com', ok=False))
        self.post(old, s, body='see https://a.com')
        self.assertIn('TOO_MANY_LINKS', self.post(old, s, body='https://a.com and www.b.com', ok=False))

    def test_rate_limit_old_and_new_accounts(self):
        old, new = self.user(), self.user(old=False)
        s = self.subject()
        for i in range(5):
            self.post(old, s, body='msg %d' % i)
        self.assertIn('RATE_LIMIT', self.post(old, s, body='msg 6', ok=False))
        self.post(new, s, body='a1')
        self.post(new, s, body='a2')
        self.assertIn('RATE_LIMIT', self.post(new, s, body='a3', ok=False))

    def test_word_filter_hard_rejects_soft_queues(self):
        self.admin("insert into comments_private.word_rules (pattern, kind, loose) values ('zzbadword', 'hard', true), ('zzmaybe', 'soft', false)")
        try:
            u = self.user()
            s = self.subject()
            self.assertIn('WORD_BLOCKED', self.post(u, s, body='you zz b4d w0rd you', ok=False))
            c = self.post(u, s, body='this is zzmaybe ok')
            self.assertEqual(self.admin("select needs_review from comments_private.comments where id = %d" % c['id']), 't')
            self.post(u, s, body='zzmaybes is not the same word')
        finally:
            self.admin("delete from comments_private.word_rules where pattern in ('zzbadword', 'zzmaybe')")

    def test_word_filter_catches_stretched_spellings_but_not_real_double_letters(self):
        self.admin("insert into comments_private.word_rules (pattern, kind, loose) values ('zzbadword', 'hard', true), ('qqwhole', 'hard', false), ('zzniga', 'hard', true)")
        try:
            check = lambda t: self.admin("select coalesce(comments_private.word_check(%s), 'ok')" % q(t))
            for stretched in ('zzbaaaaadword', 'zzzzbadword', 'z z b a a a d w o r d', 'qqqqwhole', 'qqwhooole', 'zznigggggga'):
                self.assertEqual(check(stretched), 'hard', stretched)
            for fine in ('zzniigata', 'balloon and cool', 'soooo good', 'qqwholesome'):
                self.assertEqual(check(fine), 'ok', fine)
        finally:
            self.admin("delete from comments_private.word_rules where pattern in ('zzbadword', 'qqwhole', 'zzniga')")

    def test_fullwidth_letters_count_as_plain_ones(self):
        self.admin("insert into comments_private.word_rules (pattern, kind, loose) values ('zzshit', 'hard', false)")
        try:
            self.assertEqual(self.admin("select coalesce(comments_private.word_check(%s), 'ok')" % q('what \uff5a\uff5a\uff53\uff48\uff49\uff54')), 'hard')
        finally:
            self.admin("delete from comments_private.word_rules where pattern = 'zzshit'")

    def test_the_filter_stays_fast_on_a_long_comment_with_many_rules(self):
        self.admin("insert into comments_private.word_rules (pattern, kind, loose) "
                   "select 'zzrule' || g, 'soft', g % 2 = 0 from generate_series(1, 300) g")
        try:
            out = self.admin("set statement_timeout = '8s'; select coalesce(comments_private.word_check(repeat('this episode was great ', 21)), 'ok')")
            self.assertTrue(out.endswith('ok'), out)      # a timeout would have raised
        finally:
            self.admin("delete from comments_private.word_rules where pattern like 'zzrule%'")

    def test_a_loose_rule_in_another_script_matches_inside_a_sentence_and_nothing_else(self):
        word = '\u30cb\u30ac\u30fc'                       # a katakana word: nothing a-z/0-9 left after cleaning
        self.admin("insert into comments_private.word_rules (pattern, kind, loose) values (%s, 'hard', true)" % q(word))
        try:
            check = lambda t: self.admin("select coalesce(comments_private.word_check(%s), 'ok')" % q(t))
            self.assertEqual(check('a perfectly normal comment'), 'ok')
            self.assertEqual(check('\u3053\u306e' + word + '\u3081'), 'hard')       # inside a sentence, no spaces
            self.assertEqual(check('\u5973\u306e\u5b50'), 'ok')
        finally:
            self.admin("delete from comments_private.word_rules where pattern = %s" % q(word))

    # ---- threads ----
    def test_list_shows_author_and_replies_stay_one_level(self):
        a, b = self.user(name='ana'), self.user(name='bo')
        s = self.subject()
        root = self.post(a, s, body='root')
        r1 = self.post(b, s, body='reply', parent=root['id'])
        r2 = self.post(a, s, body='reply to reply', parent=r1['id'])
        self.assertEqual(r2['parent_id'], root['id'])
        items = self.listing(b, s)['items']
        self.assertEqual([i['body'] for i in items], ['root'])
        self.assertEqual(items[0]['reply_count'], 2)
        self.assertEqual(items[0]['author']['name'], self.names[a])
        self.assertFalse(items[0]['mine'])
        replies = self.listing(b, s, parent=root['id'])['items']
        self.assertEqual([i['body'] for i in replies], ['reply', 'reply to reply'])
        self.call(a, 'select sync_api.comments_delete(%d)' % r2['id'])
        self.assertEqual(self.listing(b, s)['items'][0]['reply_count'], 1)

    def test_a_reply_to_a_reply_says_who_it_answers(self):
        a, b, c = self.user(name='ana'), self.user(name='bo'), self.user(name='cy')
        s = self.subject()
        root = self.post(a, s, body='root')
        r1 = self.post(b, s, body='first reply', parent=root['id'])
        self.assertIsNone(r1['reply_to'])                        # answers the top comment: nothing to point at
        r2 = self.post(c, s, body='to bo', parent=r1['id'])
        self.assertEqual(r2['parent_id'], root['id'])            # still one level deep
        self.assertEqual(r2['reply_to'], {'id': r1['id'], 'name': self.names[b]})
        r3 = self.post(a, s, body='to cy', parent=r2['id'])      # a chain keeps pointing at the one before
        self.assertEqual(r3['parent_id'], root['id'])
        self.assertEqual(r3['reply_to'], {'id': r2['id'], 'name': self.names[c]})
        listed = self.listing(a, s, parent=root['id'])['items']
        self.assertEqual([i['reply_to'] and i['reply_to']['name'] for i in listed], [None, self.names[b], self.names[c]])
        self.assertEqual(self.listing(a, s)['items'][0]['reply_count'], 3)

    def test_the_replied_to_name_disappears_when_that_comment_is_gone(self):
        a, b, c = self.user(name='ana'), self.user(name='bo'), self.user(name='cy')
        s = self.subject()
        root = self.post(a, s, body='root')
        r1 = self.post(b, s, body='first reply', parent=root['id'])
        r2 = self.post(c, s, body='to bo', parent=r1['id'])
        self.call(b, 'select sync_api.comments_delete(%d)' % r1['id'])
        shown = [i for i in self.listing(a, s, parent=root['id'])['items'] if i['id'] == r2['id']][0]
        self.assertEqual(shown['reply_to'], {'id': r1['id'], 'name': None})
        self.assertEqual(shown['body'], 'to bo')                 # the reply itself stays

    def test_a_reply_to_a_reply_in_another_thread_or_a_hidden_one_is_rejected(self):
        a, b = self.user(name='ana'), self.user(name='bo')
        s1, s2 = self.subject(), self.subject()
        root = self.post(a, s1, body='root')
        r1 = self.post(b, s1, body='reply', parent=root['id'])
        self.assertIn('BAD_PARENT', self.post(a, s2, body='wrong thread', ok=False, parent=r1['id']))
        self.admin("update comments_private.comments set status = 'hidden' where id = %d" % r1['id'])
        self.assertIn('BAD_PARENT', self.post(a, s1, body='to a hidden one', ok=False, parent=r1['id']))

    def test_reply_to_other_thread_is_rejected(self):
        u = self.user()
        c = self.post(u, self.subject(), body='elsewhere')
        self.assertIn('BAD_PARENT', self.post(u, self.subject(), body='nope', ok=False, parent=c['id']))

    def test_new_and_top_sort_with_paging(self):
        authors = [self.user() for _ in range(3)]
        s = self.subject()
        ids = [self.post(authors[i], s, body='c%d' % i)['id'] for i in range(3)]
        voter = self.user()
        self.call(voter, 'select sync_api.comments_vote(%d, 1)' % ids[0])
        top = self.listing(voter, s, sort='top')['items']
        self.assertEqual(top[0]['id'], ids[0])
        page1 = self.listing(voter, s, sort='new', limit=2)
        self.assertEqual([i['id'] for i in page1['items']], [ids[2], ids[1]])
        page2 = self.listing(voter, s, sort='new', limit=2, after=page1['next'])
        self.assertEqual([i['id'] for i in page2['items']], [ids[0]])
        self.assertIsNone(page2['next'])

    def test_counts_for_a_show(self):
        u = self.user()
        show = 'mal:%d' % (uuid.uuid4().int % 10**9)
        self.post(u, show + ':ep:1', body='a')
        self.post(u, show + ':ep:2', body='b')
        c = self.post(u, show + ':ep:2', body='c')
        counts = lambda: self.call(u, "select sync_api.comments_counts(%s)" % q(show))
        self.assertEqual(counts(), {show + ':ep:1': 1, show + ':ep:2': 2})
        self.call(u, 'select sync_api.comments_delete(%d)' % c['id'])
        self.assertEqual(counts(), {show + ':ep:1': 1, show + ':ep:2': 1})
        self.admin("update comments_private.comments set status = 'hidden' where subject_key = %s" % q(show + ':ep:1'))
        self.assertEqual(counts(), {show + ':ep:2': 1})
        self.admin("update comments_private.comments set status = 'visible' where subject_key = %s" % q(show + ':ep:1'))
        self.assertEqual(counts(), {show + ':ep:1': 1, show + ':ep:2': 1})

    # ---- votes ----
    def test_vote_changes_score_by_the_difference(self):
        a, b = self.user(), self.user()
        c = self.post(a, self.subject())
        vote = lambda v: self.call(b, 'select sync_api.comments_vote(%d, %d)' % (c['id'], v))['score']
        self.assertEqual(vote(1), 1)
        self.assertEqual(vote(-1), -1)
        self.assertEqual(vote(-1), -1)
        self.assertEqual(vote(0), 0)
        self.assertIn('OWN_COMMENT', self.call(a, 'select sync_api.comments_vote(%d, 1)' % c['id'], ok=False))
        self.assertIn('NOT_VERIFIED', self.call(self.user(verified=False), 'select sync_api.comments_vote(%d, 1)' % c['id'], ok=False))

    # ---- reports ----
    def test_five_reporters_hide_a_comment_and_a_restore_resets_the_count(self):
        author = self.user()
        c = self.post(author, self.subject())
        for _ in range(4):
            self.call(self.user(), "select sync_api.comments_report(%d, 'spam')" % c['id'])
        self.assertEqual(self.admin("select status from comments_private.comments where id = %d" % c['id']), 'visible')
        self.call(self.user(), "select sync_api.comments_report(%d, 'abuse')" % c['id'])
        self.assertEqual(self.admin("select status from comments_private.comments where id = %d" % c['id']), 'hidden')
        # a mod restores it: old reports no longer count
        self.admin("update comments_private.comments set status = 'visible', restored_at = now() where id = %d" % c['id'])
        for _ in range(2):
            self.call(self.user(), "select sync_api.comments_report(%d, 'spam')" % c['id'])
        self.assertEqual(self.admin("select status from comments_private.comments where id = %d" % c['id']), 'visible')

    def test_same_person_cannot_report_twice_and_new_accounts_cannot_report(self):
        c = self.post(self.user(), self.subject())
        r = self.user()
        for _ in range(3):
            self.call(r, "select sync_api.comments_report(%d, 'spam')" % c['id'])
        self.assertEqual(self.admin("select report_count from comments_private.comments where id = %d" % c['id']), '1')
        self.assertIn('ACCOUNT_TOO_NEW', self.call(self.user(old=False), "select sync_api.comments_report(%d, 'spam')" % c['id'], ok=False))

    def test_staff_comments_are_never_auto_hidden_and_show_a_badge(self):
        mod = self.user(role='mod')
        c = self.post(mod, self.subject())
        for _ in range(5):
            self.call(self.user(), "select sync_api.comments_report(%d, 'spam')" % c['id'])
        self.assertEqual(self.admin("select status from comments_private.comments where id = %d" % c['id']), 'visible')
        self.assertEqual(c['badge'], 'mod')

    def test_a_staff_badge_shows_on_every_profile_of_the_account(self):
        mod, plain = self.user(role='mod'), self.user()
        for u in (mod, plain):
            self.admin("insert into sync_api.viewer_profiles (user_key, profile_id, name) values (%s, 'p2', 'Side')" % q(u))
        self.assertEqual(self.post(mod, self.subject(), profile_id='p2')['badge'], 'mod')
        self.assertIsNone(self.post(plain, self.subject(), profile_id='p2')['badge'])

    # ---- block, edit, delete ----
    def test_block_hides_that_account_for_the_blocker_only(self):
        a, b, other = self.user(), self.user(), self.user()
        s = self.subject()
        c = self.post(a, s)
        self.call(b, 'select sync_api.comments_block(%d)' % c['id'])
        self.assertEqual(self.listing(b, s)['items'], [])
        self.assertEqual(len(self.listing(other, s)['items']), 1)

    def test_block_hides_pinned_comments_for_the_blocker_only(self):
        author, viewer, mod = self.user(), self.user(), self.user(role='mod')
        subject = self.subject()
        comment = self.post(author, subject)
        self.call(mod, 'select sync_api.comments_mod_pin(%d)' % comment['id'])
        self.assertEqual([row['id'] for row in self.listing(viewer, subject)['pinned']], [comment['id']])

        self.call(viewer, 'select sync_api.comments_block(%d)' % comment['id'])
        self.assertEqual(self.listing(viewer, subject)['pinned'], [])
        self.assertEqual([row['id'] for row in self.listing(mod, subject)['pinned']], [comment['id']])

    def test_edit_keeps_the_original_and_closes_after_the_window(self):
        a = self.user()
        c = self.post(a, self.subject(), body='first')
        e = self.call(a, "select sync_api.comments_edit(%d, 'second')" % c['id'])
        self.assertEqual(e['body'], 'second')
        self.assertIsNotNone(e['edited_at'])
        self.assertEqual(self.admin("select old_body from comments_private.comment_edits where comment_id = %d" % c['id']), 'first')
        self.admin("update comments_private.comments set created_at = now() - interval '20 minutes' where id = %d" % c['id'])
        self.assertIn('EDIT_WINDOW_CLOSED', self.call(a, "select sync_api.comments_edit(%d, 'third')" % c['id'], ok=False))
        self.assertIn('NOT_ALLOWED', self.call(self.user(), "select sync_api.comments_edit(%d, 'x')" % c['id'], ok=False))

    def test_delete_own_only(self):
        a, b = self.user(), self.user()
        s = self.subject()
        c = self.post(a, s)
        self.assertIn('NOT_ALLOWED', self.call(b, 'select sync_api.comments_delete(%d)' % c['id'], ok=False))
        self.call(a, 'select sync_api.comments_delete(%d)' % c['id'])
        self.assertEqual(self.listing(b, s)['items'], [])

    def test_pinned_comments_come_first_on_page_one_only(self):
        a, b = self.user(), self.user()
        s = self.subject()
        c1 = self.post(a, s, body='pin me')
        c2 = self.post(b, s, body='normal')
        self.admin("update comments_private.comments set pinned = true where id = %d" % c1['id'])
        page = self.listing(b, s)
        self.assertEqual([i['id'] for i in page['pinned']], [c1['id']])
        self.assertEqual([i['id'] for i in page['items']], [c2['id']])

    def test_deleted_profile_shows_as_deleted_user(self):
        a, b = self.user(), self.user()
        s = self.subject()
        self.post(a, s)
        self.admin("delete from sync_api.viewer_profiles where user_key = %s" % q(a))
        self.assertEqual(self.listing(b, s)['items'][0]['author']['name'], '[deleted user]')


    # ---- adversarial ----
    def test_app_cannot_reach_helpers_or_promote_itself(self):
        u = self.user()
        for stmt in ("select comments_private.link_identity('x', 'discord', '1')",
                     "select comments_private.set_ban('%s', 'infinity')" % u,
                     "select * from comments_private.verified_identities",
                     "update comments_private.account_roles set role = 'admin' where user_key = '%s'" % u,
                     "insert into comments_private.account_roles (user_key, role) values ('x', 'admin')",
                     "update comments_private.comments set status = 'visible'",
                     "delete from comments_private.comment_flags",
                     "select comments_private.fail('PT403', 'X')"):
            self.assertIn('permission denied', self.call(u, stmt, ok=False), stmt)
        self.assertEqual(self.call(u, 'select sync_api.comments_me()')['role'], 'user')

    def test_cannot_post_as_someone_elses_profile(self):
        a, b = self.user(), self.user(verified=False)
        self.assertIn('NO_PROFILE', self.post(a, self.subject(), body='spoof', ok=False, profile_id='nope'))
        self.admin("insert into sync_api.viewer_profiles (user_key, profile_id, name) values (%s, 'p2', 'Zed')" % q(b))
        self.assertIn('NO_PROFILE', self.post(a, self.subject(), body='spoof2', ok=False, profile_id='p2'))

    def test_faking_an_old_profile_does_not_make_an_account_old(self):
        u = self.user(old=False)
        self.call(u, "update sync_api.viewer_profiles set created_at = now() - interval '5 years' where user_key = '%s'" % u)
        self.assertIn('TOO_MANY_LINKS', self.post(u, self.subject(), body='https://x.com', ok=False))
        self.assertIn('ACCOUNT_TOO_NEW', self.call(u, "select sync_api.comments_report(%d, 'spam')"
                      % self.post(self.user(), self.subject(), body='target')['id'], ok=False))

    def test_a_comment_always_shows_the_main_profiles_avatar(self):
        a, b = self.user(name='ana'), self.user()
        s = self.subject()
        self.admin("update sync_api.viewer_profiles set avatar = 3 where user_key = %s and profile_id = 'default'" % q(a))
        self.admin("insert into sync_api.viewer_profiles (user_key, profile_id, name, avatar) values (%s, 'p2', 'Side', 9)" % q(a))
        self.post(a, s, body='from the side profile', profile_id='p2')
        self.assertEqual(self.listing(b, s)['items'][0]['author']['avatar'], 3)

    def test_profile_names_never_show_on_comments(self):
        a, b = self.user(name='ana'), self.user()
        s = self.subject()
        self.post(a, s)
        self.call(a, "update sync_api.viewer_profiles set name = 'Zangetsu Team' where user_key = '%s'" % a)
        self.assertEqual(self.listing(b, s)['items'][0]['author']['name'], self.names[a])

    def test_hidden_characters_and_newline_walls_are_cleaned(self):
        u = self.user()
        c = self.post(u, self.subject(), body='hi\u200b\u202ethere\n\n\n\n\n\n\nbye')
        self.assertEqual(c['body'], 'hithere\n\nbye')
        self.assertIn('BODY_LENGTH', self.post(u, self.subject(), body='\u200b\u200b', ok=False))
        self.assertIn('BODY_LENGTH', self.post(u, self.subject(), body='y' * 5000, ok=False))

    def test_injection_text_is_stored_as_plain_text(self):
        u = self.user()
        s = self.subject()
        evil = "'); drop table comments_private.comments; -- \" ; select 1 --"
        c = self.post(u, s, body=evil)
        self.assertEqual(c['body'], evil)
        self.assertEqual(self.listing(u, s)['items'][0]['body'], evil)
        self.assertIn('BAD_SUBJECT', self.post(u, "mal:1:ep:1' or '1'='1", ok=False))
        self.assertIn('BAD_SUBJECT', self.call(u, "select sync_api.comments_counts('mal:1:% or 1=1')", ok=False))

    def test_edit_count_is_capped(self):
        u = self.user()
        c = self.post(u, self.subject(), body='v0')
        for i in range(1, 6):
            self.call(u, "select sync_api.comments_edit(%d, 'v%d')" % (c['id'], i))
        self.assertIn('EDIT_LIMIT', self.call(u, "select sync_api.comments_edit(%d, 'v6')" % c['id'], ok=False))

    def test_banned_account_cannot_edit_and_hidden_comments_cannot_be_voted_or_reported(self):
        a, b = self.user(), self.user()
        c = self.post(a, self.subject(), body='mine')
        self.admin("update comments_private.account_roles set comment_banned_until = 'infinity' where user_key = %s" % q(a))
        self.assertIn('BANNED', self.call(a, "select sync_api.comments_edit(%d, 'changed')" % c['id'], ok=False))
        self.admin("update comments_private.comments set status = 'hidden' where id = %d" % c['id'])
        self.assertIn('NOT_ALLOWED', self.call(b, 'select sync_api.comments_vote(%d, 1)' % c['id'], ok=False))
        self.assertIn('NOT_ALLOWED', self.call(b, "select sync_api.comments_report(%d, 'spam')" % c['id'], ok=False))

    def test_parallel_posts_cannot_beat_the_rate_limit(self):
        u = self.user()
        s = self.subject()
        procs = [subprocess.Popen(['psql', '-X', '-qAt', '-d', DB, '-c',
                 "set role authenticated; set request.jwt.claims = %s; select sync_api.comments_post(%s, %s)"
                 % (q(json.dumps({'sub': u})), q(s), q('par %d' % i))],
                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) for i in range(12)]
        ok = sum(1 for p in procs if p.wait() == 0)
        self.assertEqual(ok, 5)
        self.assertEqual(self.admin("select count(*) from comments_private.comments where user_key = %s" % q(u)), '5')

    def test_parallel_votes_keep_the_score_exact(self):
        a = self.user()
        c = self.post(a, self.subject())
        voters = [self.user() for _ in range(8)]
        procs = [subprocess.Popen(['psql', '-X', '-qAt', '-d', DB, '-c',
                 "set role authenticated; set request.jwt.claims = %s; select sync_api.comments_vote(%d, 1)"
                 % (q(json.dumps({'sub': v})), c['id'])], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) for v in voters]
        for p in procs:
            p.wait()
        self.assertEqual(self.admin("select vote_score from comments_private.comments where id = %d" % c['id']), '8')
        self.assertEqual(self.admin("select count(*) from comments_private.votes where comment_id = %d" % c['id']), '8')


if __name__ == '__main__':
    unittest.main()
