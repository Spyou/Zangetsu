import unittest

import push_service as ps


def row(i, who='bo', preview='hey', tokens=('t1',), thread=7, user='u1'):
    return {'id': i, 'user_key': user, 'kind': 'reply', 'subject_key': 'mal:1:ep:1', 'thread_id': thread,
            'comment_id': 100 + i, 'actor_name': who, 'preview': preview, 'tokens': list(tokens)}


class PushServiceTest(unittest.TestCase):
    def run_once(self, rows, send):
        done, dropped = [], []
        try:
            n = ps.work_once(send, fetch=lambda: rows, done=done.extend, drop=dropped.append, log=lambda m: None)
        except Exception as e:
            n = e
        return n, done, dropped

    def test_one_reply_is_one_push_with_where_to_open_and_no_account_key(self):
        sent = []
        n, done, _ = self.run_once([row(1)], lambda m: sent.append(m) or 'ok')
        self.assertEqual((n, done), (1, [1]))
        m = sent[0]
        self.assertEqual((m['notification']['title'], m['notification']['body']), ('bo replied to you', 'hey'))
        self.assertEqual(m['data'], {'kind': 'reply', 'subject_key': 'mal:1:ep:1', 'thread_id': '7', 'comment_id': '101', 'notification_id': '1'})
        self.assertNotIn('u1', str(m))

    def test_a_burst_in_one_thread_is_one_push_but_another_thread_is_separate(self):
        sent = []
        rows = [row(1, 'bo'), row(2, 'cy'), row(3, 'bo'), row(4, 'di', thread=9)]
        n, done, _ = self.run_once(rows, lambda m: sent.append(m) or 'ok')
        self.assertEqual(sorted(done), [1, 2, 3, 4])
        titles = sorted(m['notification']['title'] for m in sent)
        self.assertEqual(titles, ['3 new replies', 'di replied to you'])
        burst = next(m for m in sent if m['notification']['title'] == '3 new replies')
        self.assertEqual(burst['notification']['body'], 'From bo, cy')

    def test_no_preview_says_tap_to_read_and_no_device_is_just_marked_sent(self):
        sent = []
        _, done, _ = self.run_once([row(1, preview=None), row(2, user='u2', thread=8, tokens=())], lambda m: sent.append(m) or 'ok')
        self.assertEqual(sent[0]['notification']['body'], 'Tap to read it')
        self.assertEqual(len(sent), 1)
        self.assertEqual(sorted(done), [1, 2])

    def test_a_dead_token_is_dropped_and_a_temporary_failure_leaves_the_push_waiting(self):
        _, done, dropped = self.run_once([row(1, tokens=('dead', 'live'))], lambda m: 'gone' if m['token'] == 'dead' else 'ok')
        self.assertEqual((done, dropped), ([1], ['dead']))

        def boom(m):
            raise RuntimeError('503')
        n, done, _ = self.run_once([row(1), row(2, user='u2', thread=8)], lambda m: boom(m) if m['token'] == 't1' and m['data']['comment_id'] == '101' else 'ok')
        self.assertIsInstance(n, RuntimeError)
        self.assertEqual(done, [2])          # the failed one stays waiting, the other still went out

    def test_a_permanently_rejected_push_is_finished_not_retried_and_keeps_the_token(self):
        _, done, dropped = self.run_once([row(1)], lambda m: 'rejected')
        self.assertEqual((done, dropped), ([1], []))

    def test_a_milestone_and_each_moderation_notice_are_their_own_push_with_fixed_text(self):
        sent = []
        mile = dict(row(1), kind='votes', detail='25', preview='nice')
        gone = dict(row(2), kind='moderation', detail='removed', preview=None, subject_key='mal:1:ep:1')
        ban = dict(row(3), kind='moderation', detail='banned', preview=None, subject_key=None, thread_id=None)
        n, done, _ = self.run_once([mile, gone, ban], lambda m: sent.append(m) or 'ok')
        self.assertEqual(sorted(done), [1, 2, 3])
        text = [(m['notification']['title'], m['notification']['body']) for m in sent]
        self.assertEqual(text[0], ('Your comment reached 25 upvotes', 'nice'))
        self.assertEqual(text[1], ('A moderator removed your comment', 'It broke the comment rules.'))
        self.assertEqual(text[2][0], 'Commenting is turned off for you')
        self.assertEqual([m['data']['kind'] for m in sent], ['votes', 'moderation', 'moderation'])
        self.assertNotIn('user_key', str(sent))

    def test_a_report_hide_notice_says_enough_people_reported_it(self):
        sent = []
        self.run_once([dict(row(1), kind='moderation', detail='reported', preview=None)], lambda m: sent.append(m) or 'ok')
        self.assertEqual((sent[0]['notification']['title'], sent[0]['notification']['body']),
                         ('Your comment is hidden', 'Enough people reported it. A moderator will review it.'))

    def test_milestone_without_a_preview_says_tap_to_see_it(self):
        sent = []
        self.run_once([dict(row(1), kind='votes', detail='5', preview=None)], lambda m: sent.append(m) or 'ok')
        self.assertEqual(sent[0]['notification']['body'], 'Tap to see it')

    def test_nothing_waiting_does_nothing(self):
        self.assertEqual(self.run_once([], lambda m: 'ok')[0], 0)


if __name__ == '__main__':
    unittest.main()
