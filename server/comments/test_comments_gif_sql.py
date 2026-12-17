"""GIF comments. Same setup as test_comments_sql (needs sql 001-007 applied)."""
import os
import unittest

from test_comments_sql import Base, DB

GIF = 'https://static.klipy.com/ii/abc123/def456/hello-world_sm.gif'


@unittest.skipUnless(DB.startswith('comments_test_'), 'isolated PostgreSQL database not configured')
class CommentsGifSqlTest(Base):
    def test_a_gif_can_stand_alone_and_comes_back_in_the_list(self):
        a, b = self.user(), self.user()
        s = self.subject()
        c = self.post(a, s, body='', gif_url=GIF)
        self.assertEqual(c['gif_url'], GIF)
        self.assertEqual(c['body'], '')
        self.assertEqual(self.listing(b, s)['items'][0]['gif_url'], GIF)

    def test_a_gif_with_text(self):
        a = self.user()
        c = self.post(a, self.subject(), body='so good', gif_url=GIF)
        self.assertEqual((c['body'], c['gif_url']), ('so good', GIF))

    def test_plain_comments_have_no_gif(self):
        c = self.post(self.user(), self.subject(), body='just words')
        self.assertIsNone(c['gif_url'])

    def test_empty_text_without_a_gif_is_still_refused(self):
        self.assertIn('BODY_LENGTH', self.post(self.user(), self.subject(), body='   ', ok=False))

    def test_only_klipy_links_are_accepted(self):
        a, s = self.user(), self.subject()
        for bad in ('https://evil.example/x.gif',
                    'http://static.klipy.com/a.gif',                    # not https
                    'https://static.klipy.com.evil.example/a.gif',      # look-alike host
                    'https://static.klipy.com/a.gif?track=1',           # query string
                    'https://static3.klipy.com/a.gif',
                    'https://static.klipy.com/' + 'a' * 300,            # too long
                    'javascript:alert(1)'):
            self.assertIn('BAD_GIF', self.post(a, s, body='x', gif_url=bad, ok=False), bad)

    def test_the_same_gif_twice_in_a_day_is_a_duplicate_but_a_different_one_is_not(self):
        a, s = self.user(), self.subject()
        self.post(a, s, body='', gif_url=GIF)
        self.assertIn('DUPLICATE', self.post(a, s, body='', gif_url=GIF, ok=False))
        self.post(a, s, body='', gif_url=GIF.replace('hello-world', 'other'))

    def test_a_gif_reply(self):
        a, b = self.user(), self.user()
        s = self.subject()
        top = self.post(a, s)
        r = self.call(b, "select sync_api.comments_post(%s, '', p_parent => %d, p_gif_url => %s)"
                      % ("'%s'" % s, top['id'], "'%s'" % GIF))
        self.assertEqual(r['gif_url'], GIF)

    def test_the_table_refuses_a_bad_link_even_if_the_function_is_bypassed(self):
        a = self.user()
        s = self.subject()
        c = self.post(a, s)
        out = self.psql("update comments_private.comments set gif_url = 'https://evil.example/x.gif' where id = %d" % c['id'])
        self.assertNotEqual(out.returncode, 0)


if __name__ == '__main__':
    unittest.main()
