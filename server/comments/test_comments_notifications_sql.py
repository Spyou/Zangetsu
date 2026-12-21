"""Reply notifications' database side (sql/027). Same setup as the other tests, migrations through sql/031."""
import unittest

from test_comments_sql import Base, q


class NotificationsTest(Base):
    def inbox(self, user, **kw):
        extra = ''.join(', p_%s => %s' % (k, v) for k, v in kw.items())
        return self.call(user, 'select sync_api.comments_notifications(%s)' % extra.lstrip(', '))

    def thread(self):
        """An author with a top comment, plus the subject it is on."""
        author, subject = self.user('ana'), self.subject()
        return author, subject, self.post(author, subject, body='first')['id']

    def test_a_reply_lands_in_the_inbox_of_the_comment_it_answers(self):
        author, subject, top = self.thread()
        replier = self.user('bo')
        self.post(replier, subject, body='nice take', parent=top)
        inbox = self.inbox(author)
        self.assertEqual(inbox['unread'], 1)
        item = inbox['items'][0]
        self.assertEqual((item['kind'], item['preview'], item['actor_name'], item['subject_key'], item['thread_id'], item['read']),
                         ('reply', 'nice take', self.names[replier], subject, top, False))
        self.assertNotIn('user_key', item)
        self.assertEqual(self.inbox(replier)['items'], [])

    def test_a_reply_to_a_reply_goes_to_that_reply_not_the_top_comment(self):
        author, subject, top = self.thread()
        bo, cy = self.user('bo'), self.user('cy')
        reply = self.post(bo, subject, body='mine', parent=top)['id']
        self.post(cy, subject, body='to bo', parent=reply)
        self.assertEqual([i['preview'] for i in self.inbox(bo)['items']], ['to bo'])
        self.assertEqual([i['preview'] for i in self.inbox(author)['items']], ['mine'])

    def test_nothing_for_your_own_reply_a_block_or_a_top_level_comment(self):
        author, subject, top = self.thread()
        self.post(author, subject, body='me again', parent=top)
        self.post(self.user('bo'), subject, body='top level')
        blocked = self.user('cy')
        self.admin("insert into comments_private.blocks values (%s, %s)" % (q(author), q(blocked)))
        self.post(blocked, subject, body='hi', parent=top)
        self.assertEqual(self.inbox(author)['items'], [])

    def test_spoilers_and_previews_off_hide_the_text_and_replies_off_sends_nothing(self):
        author, subject, top = self.thread()
        bo = self.user('bo')
        self.post(bo, subject, body='big twist', parent=top, spoiler=True)
        self.call(author, 'select sync_api.comments_notif_prefs_set(p_previews => false)')
        self.post(bo, subject, body='another', parent=top)
        self.assertEqual([i['preview'] for i in self.inbox(author)['items']], [None, None])
        self.call(author, 'select sync_api.comments_notif_prefs_set(p_replies => false)')
        self.post(bo, subject, body='third', parent=top)
        self.assertEqual(len(self.inbox(author)['items']), 2)
        self.assertEqual(self.call(author, 'select sync_api.comments_notif_prefs_get()'),
                         {'replies': False, 'votes': True, 'moderation': True, 'previews': False})

    def test_a_long_reply_keeps_300_characters_of_preview(self):
        author, subject, top = self.thread()
        self.post(self.user('bo'), subject, body='y' * 500, parent=top)
        self.assertEqual(self.inbox(author)['items'][0]['preview'], 'y' * 300)

    def test_a_deleted_reply_loses_its_text_and_is_not_pushed(self):
        author, subject, top = self.thread()
        bo = self.user('bo')
        reply = self.post(bo, subject, body='oops', parent=top)['id']
        self.admin("update comments_private.notifications set created_at = now() - interval '1 minute'")
        self.admin("update comments_private.comments set status = 'deleted' where id = %d" % reply)
        self.assertIsNone(self.inbox(author)['items'][0]['preview'])
        self.assertEqual(self.admin("select count(*) from comments_private.push_pending(500) where user_key = %s" % q(author)), '0')

    def test_read_marks_only_your_own_and_paging_works(self):
        author, subject, top = self.thread()
        bo = self.user('bo')
        for i in range(3):
            self.post(bo, subject, body='r%d' % i, parent=top)
        page = self.inbox(author, limit=2)
        self.assertEqual([i['preview'] for i in page['items']], ['r2', 'r1'])
        rest = self.inbox(author, limit=2, after=page['next'])
        self.assertEqual([i['preview'] for i in rest['items']], ['r0'])
        self.assertIsNone(rest['next'])
        self.call(bo, 'select sync_api.comments_notifications_read()')
        self.assertEqual(self.inbox(author)['unread'], 3)
        self.call(author, 'select sync_api.comments_notifications_read(%s)' % ("array[%d]::bigint[]" % page['items'][0]['id']))
        self.assertEqual(self.inbox(author)['unread'], 2)
        self.call(author, 'select sync_api.comments_notifications_read()')
        self.assertEqual(self.inbox(author)['unread'], 0)

    def test_tokens_move_between_accounts_and_only_the_owner_can_remove_one(self):
        a, b = self.user('ana'), self.user('bo')
        token = 'tok' + 'x' * 30
        self.call(a, "select sync_api.comments_register_push_token(%s, 'android')" % q(token))
        self.call(b, "select sync_api.comments_register_push_token(%s, 'android')" % q(token))
        self.assertEqual(self.admin("select user_key from comments_private.push_tokens where token = %s" % q(token)), b)
        self.call(a, "select sync_api.comments_unregister_push_token(%s)" % q(token))
        self.assertEqual(self.admin("select count(*) from comments_private.push_tokens where token = %s" % q(token)), '1')
        self.call(b, "select sync_api.comments_unregister_push_token(%s)" % q(token))
        self.assertEqual(self.admin("select count(*) from comments_private.push_tokens where token = %s" % q(token)), '0')
        self.call(a, "select sync_api.comments_register_push_token('short', 'android')", ok=False)
        self.call(a, "select sync_api.comments_register_push_token(%s, 'web')" % q(token), ok=False)

    def test_the_worker_sees_pushes_after_a_pause_with_tokens_and_marks_them_sent(self):
        author, subject, top = self.thread()
        token = 'tok' + 'y' * 30
        self.call(author, "select sync_api.comments_register_push_token(%s, 'android')" % q(token))
        self.post(self.user('bo'), subject, body='hey', parent=top)
        mine = "where user_key = %s" % q(author)
        self.assertEqual(self.admin("select count(*) from comments_private.push_pending(500) %s" % mine.replace('user_key', 'push_pending.user_key')), '0')
        self.admin("update comments_private.notifications set created_at = now() - interval '1 minute' %s" % mine)
        row = self.admin("select tokens::text || '|' || preview from comments_private.push_pending(500) where push_pending.user_key = %s" % q(author))
        self.assertEqual(row, '{%s}|hey' % token)
        self.admin("select comments_private.push_done(array(select id from comments_private.notifications %s))" % mine)
        self.assertEqual(self.admin("select count(*) from comments_private.push_pending(500) where push_pending.user_key = %s" % q(author)), '0')
        self.admin("select comments_private.push_drop_token(%s)" % q(token))
        self.assertEqual(self.admin("select count(*) from comments_private.push_tokens where token = %s" % q(token)), '0')

    def test_over_twenty_an_hour_stay_in_the_inbox_without_a_push(self):
        author, subject, top = self.thread()
        bo = self.user('bo')
        self.admin("insert into comments_private.notifications (user_key, kind, dedupe_key) "
                   "select %s, 'reply', 'fill:' || g || ':' || %s from generate_series(1, 20) g" % (q(author), q(author)))
        self.admin("update comments_private.account_roles set created_at = now() - interval '30 days' where user_key = %s" % q(bo))
        self.post(bo, subject, body='the 21st', parent=top)
        self.assertEqual(self.admin("select push::text from comments_private.notifications where user_key = %s and preview = 'the 21st'" % q(author)), 'false')

    def test_the_app_cannot_read_the_tables_or_the_worker_functions(self):
        u = self.user('ana')
        self.call(u, 'select * from comments_private.notifications', ok=False)
        self.call(u, 'select * from comments_private.push_pending(10)', ok=False)



class VotesAndModerationTest(Base):
    """Phase 2 (sql/028): upvote milestones and moderation notices."""
    inbox = NotificationsTest.inbox
    thread = NotificationsTest.thread

    def mine(self, user, kind):
        return [(i['detail'], i['preview']) for i in self.inbox(user)['items'] if i['kind'] == kind]

    def upvote(self, comment, n, start=0):
        for i in range(start, start + n):
            self.call(self.user('v%d' % i), 'select sync_api.comments_vote(%d, 1)' % comment)

    def test_a_milestone_fires_once_on_the_way_up_and_downvotes_never(self):
        author, subject, top = self.thread()
        self.upvote(top, 4)
        self.assertEqual(self.mine(author, 'votes'), [])
        self.upvote(top, 1, start=4)
        self.assertEqual(self.mine(author, 'votes'), [('5', 'first')])
        voter = self.user('v0')
        self.call(voter, 'select sync_api.comments_vote(%d, -1)' % top)      # 5 -> 3
        self.call(voter, 'select sync_api.comments_vote(%d, 1)' % top)       # back to 5: same milestone, no repeat
        self.assertEqual(len(self.mine(author, 'votes')), 1)
        self.upvote(top, 5, start=5)
        self.assertEqual([d for d, _ in self.mine(author, 'votes')], ['10', '5'])

    def test_milestones_after_a_hundred_come_every_hundred_even_if_a_jump_skips_some(self):
        author, subject, top = self.thread()
        self.admin("update comments_private.comments set vote_score = 99 where id = %d" % top)     # 5, 10, 25, 50
        self.admin("update comments_private.comments set vote_score = 250 where id = %d" % top)    # 100 and 200 in one jump
        self.admin("update comments_private.comments set vote_score = 240 where id = %d" % top)    # down: nothing
        self.assertEqual(sorted(int(d) for d, _ in self.mine(author, 'votes')), [5, 10, 25, 50, 100, 200])

    def test_milestone_text_follows_the_spoiler_and_previews_rules_and_the_votes_switch(self):
        author, subject, top = self.thread()
        self.call(author, 'select sync_api.comments_notif_prefs_set(p_previews => false)')
        self.admin("update comments_private.comments set vote_score = 5 where id = %d" % top)
        self.assertEqual(self.mine(author, 'votes'), [('5', None)])
        self.call(author, 'select sync_api.comments_notif_prefs_set(p_votes => false)')
        self.admin("update comments_private.comments set vote_score = 10 where id = %d" % top)
        self.assertEqual(len(self.mine(author, 'votes')), 1)

    def test_moderation_actions_tell_the_author_with_a_fixed_sentence_and_no_text(self):
        author, subject, top = self.thread()
        mod = self.user('mod1', role='mod')
        self.call(mod, 'select sync_api.comments_mod_hide(%d)' % top)
        self.admin("select comments_private.log_action('ai', 'hide', %d::text)" % top)
        self.call(mod, 'select sync_api.comments_mod_delete(%d)' % top)
        self.assertEqual(self.mine(author, 'moderation'), [('removed', None), ('ai_hidden', None), ('hidden', None)])
        self.assertEqual(self.inbox(author)['items'][0]['subject_key'], subject)

    def test_ban_unban_and_a_new_moderator_tell_the_account_and_a_self_action_tells_no_one(self):
        author, subject, top = self.thread()
        mod, admin = self.user('mod1', role='mod'), self.user('adm', role='admin')
        self.call(mod, 'select sync_api.comments_mod_ban(%d, 3)' % top)
        self.call(mod, 'select sync_api.comments_mod_unban(%s)' % q(author))
        self.call(admin, "select sync_api.comments_admin_set_role(%s, 'mod')" % q(author))
        self.assertEqual([d for d, _ in self.mine(author, 'moderation')], ['promoted', 'unbanned', 'banned'])
        self.assertEqual(self.mine(mod, 'moderation'), [])
        own = self.post(mod, subject, body='mine')['id']
        self.call(mod, 'select sync_api.comments_mod_hide(%d)' % own)
        self.assertEqual(self.mine(mod, 'moderation'), [])

    def test_the_moderation_switch_silences_notices_and_a_notice_for_a_removed_comment_still_pushes(self):
        author, subject, top = self.thread()
        mod = self.user('mod1', role='mod')
        self.call(mod, 'select sync_api.comments_mod_delete(%d)' % top)
        self.admin("update comments_private.notifications set created_at = now() - interval '1 minute'")
        pending = self.admin("select count(*) from comments_private.push_pending(500) where user_key = %s and kind = 'moderation'" % q(author))
        self.assertEqual(pending, '1')
        self.call(author, 'select sync_api.comments_notif_prefs_set(p_moderation => false)')
        other = self.post(author, subject, body='again')['id']
        self.call(mod, 'select sync_api.comments_mod_hide(%d)' % other)
        self.assertEqual(len(self.mine(author, 'moderation')), 1)



class PruneAndGetTest(Base):
    def test_prune_drops_only_rows_older_than_the_limit_and_never_under_30_days(self):
        author, subject = self.user('ana'), self.subject()
        top = self.post(author, subject, body='first')['id']
        self.post(self.user('bo'), subject, body='old', parent=top)
        self.post(self.user('cy'), subject, body='newer', parent=top)
        self.admin("update comments_private.notifications set created_at = now() - interval '100 days' "
                   "where preview = 'old'")
        self.admin("update comments_private.notifications set created_at = now() - interval '20 days' "
                   "where preview = 'newer'")
        self.assertEqual(self.admin("select comments_private.prune_notifications(1)"), '1')   # 1 is raised to 30: only the 100 d one goes
        self.assertEqual(self.admin("select count(*) from comments_private.notifications where user_key = %s" % q(author)), '1')
        self.admin("update comments_private.notifications set created_at = now() - interval '40 days' "
                   "where user_key = %s" % q(author))
        mine = "select count(*) from comments_private.notifications where user_key = %s" % q(author)
        self.admin("select comments_private.prune_notifications(90)")
        self.assertEqual(self.admin(mine), '1')          # 40 days is inside 90
        self.admin("select comments_private.prune_notifications(30)")
        self.assertEqual(self.admin(mine), '0')

    def test_get_gives_the_comment_and_the_top_of_its_thread_and_null_when_it_is_not_shown(self):
        author, subject = self.user('ana'), self.subject()
        top = self.post(author, subject, body='first')['id']
        bo = self.user('bo')
        reply = self.post(bo, subject, body='mine', parent=top)['id']
        got = self.call(author, 'select sync_api.comments_get(%d)' % reply)
        self.assertEqual((got['comment']['id'], got['top']['id'], got['comment']['body']), (reply, top, 'mine'))
        self.assertEqual(self.call(author, 'select sync_api.comments_get(%d)' % top)['top']['id'], top)
        self.assertIsNone(self.call(author, 'select sync_api.comments_get(999999)'))
        self.admin("insert into comments_private.blocks values (%s, %s)" % (q(author), q(bo)))
        self.assertIsNone(self.call(author, 'select sync_api.comments_get(%d)' % reply))
        self.admin("delete from comments_private.blocks")
        self.admin("update comments_private.comments set status = 'hidden' where id = %d" % top)
        self.assertIsNone(self.call(author, 'select sync_api.comments_get(%d)' % reply))

    def test_the_app_cannot_run_the_prune(self):
        self.call(self.user('ana'), 'select comments_private.prune_notifications(90)', ok=False)



class MuteThreadTest(Base):
    def inbox(self, user):
        return self.call(user, 'select sync_api.comments_notifications()')

    def mute(self, user, thread, on=True):
        self.call(user, 'select sync_api.comments_mute_thread(%d, %s)' % (thread, 'true' if on else 'false'))

    def test_a_muted_thread_makes_no_notification_until_it_is_unmuted_and_other_threads_still_do(self):
        author, subject = self.user('ana'), self.subject()
        a = self.post(author, subject, body='thread a')['id']
        b = self.post(author, subject, body='thread b')['id']
        bo = self.user('bo')
        self.mute(author, a)
        self.post(bo, subject, body='into a', parent=a)
        self.assertEqual(self.inbox(author)['items'], [])
        self.post(bo, subject, body='into b', parent=b)
        self.assertEqual([i['preview'] for i in self.inbox(author)['items']], ['into b'])
        self.mute(author, a, on=False)
        self.post(bo, subject, body='into a again', parent=a)
        self.assertEqual(len(self.inbox(author)['items']), 2)

    def test_muting_by_a_reply_id_mutes_its_thread_and_reads_what_is_waiting(self):
        author, subject = self.user('ana'), self.subject()
        top = self.post(author, subject, body='first')['id']
        bo = self.user('bo')
        reply = self.post(bo, subject, body='hi', parent=top)['id']
        self.assertEqual(self.inbox(author)['unread'], 1)
        self.mute(author, reply)
        self.assertEqual(self.inbox(author)['unread'], 0)
        self.post(bo, subject, body='again', parent=top)
        self.assertEqual(len(self.inbox(author)['items']), 1)
        listed = self.call(author, 'select sync_api.comments_muted_threads()')
        self.assertEqual([(x['thread_id'], x['subject_key'], x['preview']) for x in listed], [(top, subject, 'first')])

    def test_muting_drops_a_push_that_is_still_waiting(self):
        author, subject = self.user('ana'), self.subject()
        top = self.post(author, subject, body='first')['id']
        self.post(self.user('bo'), subject, body='hi', parent=top)
        self.admin("update comments_private.notifications set created_at = now() - interval '1 minute' where user_key = %s" % q(author))
        waiting = "select count(*) from comments_private.push_pending(500) where user_key = %s" % q(author)
        self.assertEqual(self.admin(waiting), '1')
        self.mute(author, top)
        self.assertEqual(self.admin(waiting), '0')

    def test_the_list_hides_the_text_of_a_comment_that_is_gone_and_mutes_are_private(self):
        author, subject = self.user('ana'), self.subject()
        top = self.post(author, subject, body='secret-ish')['id']
        other = self.user('cy')
        self.mute(author, top)
        self.assertEqual(self.call(other, 'select sync_api.comments_muted_threads()'), [])
        self.admin("update comments_private.comments set status = 'hidden' where id = %d" % top)
        self.assertIsNone(self.call(author, 'select sync_api.comments_muted_threads()')[0]['preview'])

    def test_a_missing_comment_is_refused_and_the_app_cannot_read_the_table(self):
        u = self.user('ana')
        self.call(u, 'select sync_api.comments_mute_thread(999999)', ok=False)
        self.call(u, 'select * from comments_private.notif_mutes', ok=False)

    def test_a_mute_does_not_silence_milestones_or_moderation(self):
        author, subject = self.user('ana'), self.subject()
        top = self.post(author, subject, body='mine')['id']
        self.mute(author, top)
        self.admin("update comments_private.comments set vote_score = 5 where id = %d" % top)
        self.assertEqual([i['kind'] for i in self.inbox(author)['items']], ['votes'])



class HeldAndReportedTest(Base):
    def inbox(self, user):
        return self.call(user, 'select sync_api.comments_notifications()')

    def test_a_reply_hidden_at_once_and_restored_later_is_still_pushed(self):
        author, subject = self.user('ana'), self.subject()
        top = self.post(author, subject, body='first')['id']
        reply = self.post(self.user('bo'), subject, body='held for a moment', parent=top)['id']
        self.admin("update comments_private.notifications set created_at = now() - interval '1 minute' where user_key = %s" % q(author))
        self.admin("update comments_private.comments set status = 'hidden' where id = %d" % reply)
        waiting = "select count(*) from comments_private.push_pending(500) where user_key = %s" % q(author)
        self.assertEqual(self.admin(waiting), '0')                              # hidden: nothing goes out
        self.assertIsNone(self.inbox(author)['items'][0]['preview'])            # and the inbox shows no text
        self.admin("update comments_private.comments set status = 'visible' where id = %d" % reply)
        self.assertEqual(self.admin(waiting), '1')                              # restored: it goes out
        self.assertEqual(self.inbox(author)['items'][0]['preview'], 'held for a moment')
        self.assertEqual(len(self.inbox(author)['items']), 1)                   # never a second row

    def report_until_hidden(self, subject_comment, reporters):
        for r in reporters:
            self.call(r, 'select sync_api.comments_report(%d, %s)' % (subject_comment, q('spam')))

    def test_reports_that_hide_a_comment_tell_its_author_once_and_a_restore_can_tell_again(self):
        author, subject = self.user('ana'), self.subject()
        cid = self.post(author, subject, body='reported one')['id']
        need = int(self.admin("select comments_private.setting('report_hide_at')"))
        self.report_until_hidden(cid, [self.user('r%d' % i) for i in range(need - 1)])
        self.assertEqual(self.inbox(author)['items'], [])                       # not hidden yet: no notice
        self.report_until_hidden(cid, [self.user('last')])
        items = self.inbox(author)['items']
        self.assertEqual([(i['kind'], i['detail'], i['preview']) for i in items], [('moderation', 'reported', None)])
        self.assertEqual(items[0]['comment_id'], cid)
        self.admin("update comments_private.comments set status = 'visible', restored_at = now() where id = %d" % cid)
        self.report_until_hidden(cid, [self.user('s%d' % i) for i in range(need)])
        self.assertEqual(len(self.inbox(author)['items']), 2)

    def test_the_moderation_switch_silences_a_report_hide_notice_but_the_hide_still_happens(self):
        author, subject = self.user('ana'), self.subject()
        self.call(author, 'select sync_api.comments_notif_prefs_set(p_moderation => false)')
        cid = self.post(author, subject, body='quiet one')['id']
        need = int(self.admin("select comments_private.setting('report_hide_at')"))
        self.report_until_hidden(cid, [self.user('q%d' % i) for i in range(need)])
        self.assertEqual(self.admin("select status from comments_private.comments where id = %d" % cid), 'hidden')
        self.assertEqual(self.inbox(author)['items'], [])


if __name__ == '__main__':
    unittest.main()
