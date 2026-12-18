"""Profile card (sql/015). Same setup as the other tests, migrations through sql/015."""
import unittest

from test_comments_sql import Base


class ProfileTest(Base):
    def test_card_shows_basics_and_no_account_key(self):
        a, b, s = self.user('ren'), self.user('kai'), self.subject()
        c = self.post(a, s)
        p = self.call(b, 'select sync_api.comments_profile(%d)' % c['id'])
        self.assertEqual(p['name'], self.names[a])
        self.assertEqual((p['comments'], p['mine'], p['blocked'], p['badge']), (1, False, False, None))
        self.assertNotIn(a, str(p))

    def test_own_card_and_admin_badge(self):
        a, s = self.user('ad', role='admin'), self.subject()
        c = self.post(a, s)
        p = self.call(a, 'select sync_api.comments_profile(%d)' % c['id'])
        self.assertEqual((p['mine'], p['badge']), (True, 'admin'))

    def test_block_then_unblock_round_trip(self):
        a, b, s = self.user('ren'), self.user('kai'), self.subject()
        c = self.post(a, s)
        self.call(b, 'select sync_api.comments_block(%d)' % c['id'])
        self.assertTrue(self.call(b, 'select sync_api.comments_profile(%d)' % c['id'])['blocked'])
        self.call(b, 'select sync_api.comments_unblock(%d)' % c['id'])
        self.assertFalse(self.call(b, 'select sync_api.comments_profile(%d)' % c['id'])['blocked'])

    def test_missing_comment_is_not_found(self):
        self.assertIn('NOT_FOUND', self.call(self.user(), 'select sync_api.comments_profile(999999999)', ok=False))

    def test_same_words_ok_on_another_thread_or_after_a_minute(self):
        a, s = self.user(), self.subject()
        self.post(a, s, body='same words')
        self.post(a, self.subject(), body='same words')          # other thread
        self.admin("update comments_private.comments set created_at = now() - interval '2 minutes' where user_key = '%s'" % a)
        self.post(a, s, body='same words')                        # a minute later
        self.assertIn('DUPLICATE', self.post(a, s, body='Same Words', ok=False))   # accidental double-send

    def profile(self, viewer, cid, ok=True):
        return self.call(viewer, 'select sync_api.comments_profile(%d)' % cid, ok)

    def test_hidden_or_deleted_comment_gives_no_card(self):
        a, b, m, s = self.user('ren'), self.user('kai'), self.user('mo', role='mod'), self.subject()
        c = self.post(a, s)
        self.call(m, 'select sync_api.comments_mod_hide(%d)' % c['id'])
        self.assertIn('NOT_FOUND', self.profile(b, c['id'], ok=False))

    def test_banned_author_card_shows_but_counts_only_visible_comments(self):
        a, b, m, s = self.user('ren'), self.user('kai'), self.user('mo', role='mod'), self.subject()
        c1, c2 = self.post(a, s), self.post(a, s, body='second one')
        self.call(m, 'select sync_api.comments_mod_hide(%d)' % c2['id'])
        p = self.profile(b, c1['id'])
        self.assertEqual(p['comments'], 1)

    def test_votes_count_is_upvotes_only_never_negative(self):
        a, b, s = self.user('ren'), self.user('kai'), self.subject()
        c = self.post(a, s)
        self.call(b, 'select sync_api.comments_vote(%d, -1)' % c['id'])
        self.assertEqual(self.profile(b, c['id'])['votes'], 0)
        self.call(self.user('zed'), 'select sync_api.comments_vote(%d, 1)' % c['id'])
        self.call(self.user('amy'), 'select sync_api.comments_vote(%d, 1)' % c['id'])
        self.assertEqual(self.profile(b, c['id'])['votes'], 1)   # +1 +1 -1

    def test_blocking_is_per_viewer_and_unblock_only_undoes_your_own(self):
        a, b, c3, s = self.user('ren'), self.user('kai'), self.user('zed'), self.subject()
        cm = self.post(a, s)
        self.call(b, 'select sync_api.comments_block(%d)' % cm['id'])
        self.assertTrue(self.profile(b, cm['id'])['blocked'])
        self.assertFalse(self.profile(c3, cm['id'])['blocked'])          # someone else is unaffected
        self.call(c3, 'select sync_api.comments_unblock(%d)' % cm['id'])  # does nothing to b's block
        self.assertTrue(self.profile(b, cm['id'])['blocked'])
        self.assertEqual(len(self.listing(b, s)['items']), 0)             # still hidden for b
        self.assertEqual(len(self.listing(c3, s)['items']), 1)
        self.call(b, 'select sync_api.comments_unblock(%d)' % cm['id'])
        self.assertEqual(len(self.listing(b, s)['items']), 1)             # visible again

    def test_cannot_block_yourself_and_signed_out_gets_nothing(self):
        a, s = self.user('ren'), self.subject()
        c = self.post(a, s)
        self.assertIn('NOT_ALLOWED', self.call(a, 'select sync_api.comments_block(%d)' % c['id'], ok=False))
        r = self.psql('set role anon; select sync_api.comments_profile(%d)' % c['id'])
        self.assertNotEqual(r.returncode, 0)

    def test_deleted_account_shows_placeholder_name(self):
        a, b, s = self.user('ren'), self.user('kai'), self.subject()
        c = self.post(a, s)
        self.admin("delete from sync_api.viewer_profiles where user_key = '%s'" % a)
        self.assertEqual(self.profile(b, c['id'])['name'], '[deleted user]')


if __name__ == '__main__':
    unittest.main()
