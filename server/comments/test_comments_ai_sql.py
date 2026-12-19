"""The second-opinion worker's database side (sql/020). Same setup as the other tests, migrations through sql/020."""
import unittest

from test_comments_sql import Base


class AiReviewTest(Base):
    def setUp(self):
        # leftovers from other test files would fill the worker's batch of 50, so mark them as already checked
        self.admin("insert into comments_private.ai_checks (comment_id, flagged) "
                   "select id, false from comments_private.comments on conflict do nothing")

    def make(self, body='a perfectly fine comment'):
        u = self.user()
        c = self.post(u, self.subject(), body=body)
        return c['id']

    def pending_ids(self):
        out = self.admin("select coalesce(string_agg(id::text, ','), '') from comments_private.ai_pending(50)")
        return {int(x) for x in out.split(',') if x}

    def test_a_new_comment_is_pending_until_it_is_recorded(self):
        cid = self.make()
        self.assertIn(cid, self.pending_ids())
        self.admin("select comments_private.ai_record(%d, false, 'harassment', 0.02, null)" % cid)
        self.assertNotIn(cid, self.pending_ids())
        self.assertEqual(self.admin("select needs_review from comments_private.comments where id = %d" % cid), 'f')

    def test_a_flagged_comment_goes_to_the_review_queue_but_stays_visible(self):
        cid = self.make('you absolute idiot')
        self.admin("select comments_private.ai_record(%d, true, 'harassment', 0.97, null)" % cid)
        self.assertEqual(self.admin("select needs_review || ',' || status from comments_private.comments where id = %d" % cid), 'true,visible')

    def test_an_edited_comment_is_checked_again(self):
        cid = self.make()
        self.admin("select comments_private.ai_record(%d, false, 'harassment', 0.02, null)" % cid)
        self.admin("update comments_private.comments set edited_at = now() + interval '1 second' where id = %d" % cid)
        self.assertIn(cid, self.pending_ids())

    def test_an_edit_made_while_the_check_was_in_flight_is_checked_again(self):
        cid = self.make()
        seen = self.admin("select seen from comments_private.ai_pending(50) where id = %d" % cid)
        self.admin("update comments_private.comments set edited_at = now() + interval '1 second' where id = %d" % cid)
        self.admin("select comments_private.ai_record(%d, false, 'harassment', 0.0, '%s')" % (cid, seen))
        self.assertIn(cid, self.pending_ids())

    def test_recording_a_null_id_is_harmless(self):
        self.admin("select comments_private.ai_record(null, true, 'hate', 0.9, null)")

    def test_hidden_deleted_and_old_comments_are_not_sent_anywhere(self):
        hidden, old, short = self.make(), self.make(), self.make('ok')
        self.admin("update comments_private.comments set status = 'hidden' where id = %d" % hidden)
        self.admin("update comments_private.comments set created_at = now() - interval '3 days' where id = %d" % old)
        pending = self.pending_ids()
        for cid in (hidden, old, short):
            self.assertNotIn(cid, pending)

    def test_recording_a_deleted_comment_is_harmless(self):
        self.admin("select comments_private.ai_record(999999999, true, 'hate', 0.9, null)")

    def test_a_very_sure_result_hides_the_comment_and_a_moderator_can_restore_it(self):
        cid = self.make('you absolute idiot')
        self.admin("select comments_private.ai_record(%d, true, 'harassment', 0.98, null, true)" % cid)
        self.assertEqual(self.admin("select status || ',' || needs_review from comments_private.comments where id = %d" % cid), 'hidden,true')
        mod = self.user(name='mod', role='mod')
        listed = self.call(mod, "select sync_api.comments_mod_queue('hidden')")
        self.assertIn(cid, [i['id'] for i in listed['items']])
        self.call(mod, 'select sync_api.comments_mod_restore(%d)' % cid)
        self.assertEqual(self.admin("select status || ',' || needs_review from comments_private.comments where id = %d" % cid), 'visible,false')
        self.assertNotIn(cid, self.pending_ids())          # a restore is not undone by checking it again

    def test_an_ai_hide_is_logged_and_the_queue_shows_what_it_found(self):
        cid = self.make('you absolute idiot')
        self.admin("select comments_private.ai_record(%d, true, 'harassment', 0.98, null, true)" % cid)
        self.assertEqual(self.admin("select actor_key || ',' || action || ',' || note from comments_private.mod_log where target = '%d'" % cid),
                         'ai,hide,harassment 98%')
        mod = self.user(name='mod', role='mod')
        item = next(i for i in self.call(mod, "select sync_api.comments_mod_queue('hidden')")['items'] if i['id'] == cid)
        self.assertEqual(item['ai']['category'], 'harassment')
        admin = self.user(name='boss', role='admin')
        entry = next(i for i in self.call(admin, 'select sync_api.comments_mod_log()')['items'] if i['action'] == 'hide')
        self.assertEqual(entry['actor'], 'AI')
        self.admin("select comments_private.ai_record(%d, true, 'harassment', 0.98, null, true)" % cid)   # already hidden: no second row
        self.assertEqual(self.admin("select count(*) from comments_private.mod_log where target = '%d'" % cid), '1')

    def test_staff_are_never_hidden_only_flagged(self):
        admin = self.user(name='boss', role='admin')
        cid = self.post(admin, self.subject(), body='you absolute idiot')['id']
        self.admin("select comments_private.ai_record(%d, true, 'harassment', 0.99, null, true)" % cid)
        self.assertEqual(self.admin("select status || ',' || needs_review from comments_private.comments where id = %d" % cid), 'visible,true')

    def test_an_old_five_argument_call_still_only_flags(self):
        cid = self.make('you absolute idiot')
        self.admin("select comments_private.ai_record(%d, true, 'harassment', 0.7, null)" % cid)
        self.assertEqual(self.admin("select status from comments_private.comments where id = %d" % cid), 'visible')

    def test_the_worker_role_can_do_its_two_jobs_and_nothing_else(self):
        cid = self.make()
        as_worker = lambda sql: self.psql(sql, prefix='set role comments_ai; ')
        self.assertEqual(as_worker('select count(*) from comments_private.ai_pending(5)').returncode, 0)
        self.assertEqual(as_worker("select comments_private.ai_record(%d, false, 'hate', 0.0, null)" % cid).returncode, 0)
        for sql in ('select * from comments_private.comments',
                    'select * from comments_private.ai_checks',
                    "update comments_private.comments set status = 'deleted'",
                    'select * from comments_private.account_roles'):
            self.assertNotEqual(as_worker(sql).returncode, 0, sql)


if __name__ == '__main__':
    unittest.main()
