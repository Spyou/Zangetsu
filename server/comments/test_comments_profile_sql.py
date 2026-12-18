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


if __name__ == '__main__':
    unittest.main()
