"""MangaBaka threads (sql/014): 'mb:ID:ch:N' behaves like the MAL ones, and nothing else slipped in."""
import unittest
import uuid

from test_comments_sql import Base, q


class MangabakaThreadTest(Base):
    def mb(self):
        return 'mb:%d' % (uuid.uuid4().int % 10**9)

    def post(self, user, subject, body=None, ok=True):
        body = body or 'hello there ' + uuid.uuid4().hex[:6]
        return self.call(user, 'select to_json(sync_api.comments_post(%s, %s))' % (q(subject), q(body)), ok)

    def test_post_list_and_count_a_chapter_thread(self):
        a, b = self.user(), self.user()
        show = self.mb()
        c = self.post(a, show + ':ch:12')
        self.post(b, show + ':ch:12.5')
        listing = self.call(b, 'select to_json(sync_api.comments_list(%s))' % q(show + ':ch:12'))
        self.assertEqual([i['id'] for i in listing['items']], [c['id']])
        self.assertEqual(self.call(a, 'select to_json(sync_api.comments_counts(%s))' % q(show)),
                         {show + ':ch:12': 1, show + ':ch:12.5': 1})

    def test_only_chapters_and_sane_numbers(self):
        u = self.user()
        show = self.mb()
        for subject in [show, show + ':ep:1', show + ':ch:', show + ':ch:-1', show + ':ch:1.2345', show + ':ch:' + '1' * 7,
                        'mb:' + '9' * 12 + ':ch:1', 'mb::ch:1', 'MB:5:ch:1', 'mb:5:ch:1 ', 'mb:5:ch:1;', 'mb:abc:ch:1']:
            self.assertIn('BAD_SUBJECT', self.post(u, subject, ok=False), subject)

    def test_counts_and_pause_accept_a_show_and_refuse_junk(self):
        admin, u = self.user(role='admin'), self.user()
        show = self.mb()
        self.call(admin, 'select sync_api.comments_admin_pause(%s, true)' % q(show))
        self.assertEqual(self.admin("select comments_private.is_paused(%s)" % q(show + ':ch:3')), 't')
        self.assertIn('PAUSED', self.post(u, show + ':ch:3', ok=False))
        self.call(admin, 'select sync_api.comments_admin_pause(%s, false)' % q(show))
        for bad in ['mb:', 'mb:x', 'mb:1:ch:1:2', 'mb:' + '9' * 12]:
            self.assertIn('BAD_SUBJECT', self.call(u, 'select sync_api.comments_counts(%s)' % q(bad), ok=False), bad)
            self.assertIn('BAD_SUBJECT', self.call(admin, 'select sync_api.comments_admin_pause(%s, true)' % q(bad), ok=False), bad)

    def test_the_old_threads_still_work(self):
        u = self.user()
        for subject in ['mal:52991:ep:1156', 'mal:5:ch:12.5', 'tmdb:tv:1396:s5e16', 'tmdb:movie:603']:
            self.post(self.user(), subject)
        self.assertIn('BAD_SUBJECT', self.post(u, 'mal:' + '9' * 12 + ':ch:1', ok=False))


if __name__ == '__main__':
    unittest.main()
