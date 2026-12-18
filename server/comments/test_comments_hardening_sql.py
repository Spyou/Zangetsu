"""Fixes from the pre-merge audit (sql/013). Same setup as the other tests, migrations through sql/013."""
import unittest
import uuid

from test_comments_sql import Base, q


class HardeningTest(Base):
    def post_body(self, user, body, ok=True):
        s = 'mal:%d:ep:1' % (uuid.uuid4().int % 10**9)
        return self.call(user, 'select to_json(sync_api.comments_post(%s, %s))' % (q(s), q(body)), ok)

    def test_blank_looking_bodies_are_refused(self):
        u = self.user()
        for body in ['\n\n\t', '\t', ' \n ', '\xa0\xa0', '\u3000', '\u2800\u3164', '\u2003\x0a\u2003']:
            self.assertIn('BODY_LENGTH', self.post_body(u, body, ok=False), repr(body))

    def test_real_text_is_kept_and_trimmed(self):
        u = self.user()
        self.assertEqual(self.post_body(u, '\n\t hello there \u00a0\n')['body'], 'hello there')
        self.assertEqual(self.post_body(self.user(), 'line one\n\nline two')['body'], 'line one\n\nline two')

    def test_subject_numbers_have_a_length_limit(self):
        u = self.user()
        for subject in ['mal:' + '9' * 40 + ':ep:1', 'mal:1:ep:' + '1' * 50, 'tmdb:tv:' + '9' * 30 + ':s1e1',
                        'tmdb:movie:' + '9' * 30, 'tmdb:tv:5:s12345e1']:
            self.assertIn('BAD_SUBJECT', self.call(u, 'select sync_api.comments_post(%s, %s)' % (q(subject), q('hello there')), ok=False), subject)
        for subject in ['mal:52991:ep:1156', 'mal:5:ch:12.5', 'tmdb:tv:1396:s5e16', 'tmdb:movie:603']:
            self.call(self.user(), 'select sync_api.comments_post(%s, %s)' % (q(subject), q('hello there ' + uuid.uuid4().hex[:6])))


if __name__ == '__main__':
    unittest.main()
