"""Unit tests for ai_review_service.py (no network, no database): python3 -m unittest test_ai_review_service"""
import io
import unittest
from urllib.error import HTTPError, URLError

import ai_review_service as ai


def result(**scores):
    return {'category_scores': scores}


class DecideTest(unittest.TestCase):
    def test_flags_an_insult_and_names_the_category(self):
        flagged, category, score = ai.decide(result(harassment=0.98, violence=0.1))
        self.assertTrue(flagged)
        self.assertEqual(category, 'harassment')
        self.assertAlmostEqual(score, 0.98)

    def test_threats_and_self_harm_count(self):
        self.assertTrue(ai.decide(result(**{'harassment/threatening': 0.7}))[0])
        self.assertTrue(ai.decide(result(**{'self-harm/intent': 0.9}))[0])

    def test_fight_talk_is_not_flagged_even_when_violent(self):
        self.assertFalse(ai.decide(result(violence=0.97, **{'violence/graphic': 0.9}))[0])

    def test_real_threats_are_caught_but_anime_fight_talk_is_not(self):
        self.assertTrue(ai.decide(result(**{'harassment/threatening': 0.40, 'harassment': 0.40}))[0])     # "I will find you and hurt you"
        self.assertFalse(ai.decide(result(**{'harassment/threatening': 0.22, 'violence': 0.94}))[0])      # a villain's line
        self.assertFalse(ai.decide(result(**{'harassment/threatening': 0.01, 'violence': 0.85}))[0])      # "Gojo is going to kill him"

    def test_a_low_score_or_an_empty_result_is_fine(self):
        self.assertFalse(ai.decide(result(harassment=0.49))[0])
        self.assertFalse(ai.decide({})[0])


class HidesTest(unittest.TestCase):
    def test_very_sure_insults_and_real_threats_hide(self):
        self.assertTrue(ai.hides(result(harassment=0.98)))                                  # "shut up you idiot"
        self.assertTrue(ai.hides(result(**{'harassment/threatening': 0.79, 'harassment': 0.81})))   # "hope you die in a fire"
        self.assertTrue(ai.hides(result(**{'sexual/minors': 0.5})))

    def test_borderline_and_fight_talk_only_flag(self):
        self.assertFalse(ai.hides(result(harassment=0.65)))
        self.assertFalse(ai.hides(result(**{'harassment/threatening': 0.40, 'harassment': 0.40})))   # "I will find you and hurt you"
        self.assertFalse(ai.hides(result(**{'harassment/threatening': 0.22, 'violence': 0.94})))     # a villain's line
        self.assertFalse(ai.hides({}))

    def test_a_hidden_one_is_logged_as_hidden_and_a_flagged_one_as_flagged(self):
        saved, logged = [], []
        rows = [{'id': 1, 'body': 'a'}, {'id': 2, 'body': 'b'}]
        ai.work_once('k', fetch=lambda: rows, ask=lambda t, k: [result(harassment=0.97), result(harassment=0.6)],
                     save=lambda *a: saved.append(a), log=logged.append)
        self.assertEqual([s[5] for s in saved], [True, False])
        self.assertTrue(logged[0].startswith('hid comment 1'))
        self.assertTrue(logged[1].startswith('flagged comment 2'))


class WorkTest(unittest.TestCase):
    def run_once(self, rows, results, ask_raises=None):
        saved, logged = [], []

        def ask(texts, key):
            self.assertEqual(key, 'k')
            if ask_raises:
                raise ask_raises
            return results

        n = ai.work_once('k', fetch=lambda: rows, ask=ask, save=lambda *a: saved.append(a), log=logged.append)
        return n, saved, logged

    def test_nothing_waiting_does_nothing(self):
        self.assertEqual(self.run_once([], [])[0], 0)

    def test_every_comment_is_recorded_and_only_flagged_ones_are_logged_without_text(self):
        rows = [{'id': 1, 'body': 'lovely episode'}, {'id': 2, 'body': 'you absolute idiot'}]
        n, saved, logged = self.run_once(rows, [result(harassment=0.01), result(harassment=0.97)])
        self.assertEqual(n, 2)
        self.assertEqual([(s[0], s[1]) for s in saved], [(1, False), (2, True)])
        self.assertEqual(len(logged), 1)
        self.assertIn('2', logged[0])
        self.assertNotIn('idiot', logged[0])

    def test_when_the_service_fails_nothing_is_recorded_so_it_is_retried(self):
        saved = []
        with self.assertRaises(URLError):
            ai.work_once('k', fetch=lambda: [{'id': 1, 'body': 'hello'}], ask=lambda t, k: (_ for _ in ()).throw(URLError('down')),
                         save=lambda *a: saved.append(a), log=print)
        self.assertEqual(saved, [])


def http(code):
    return HTTPError('https://x', code, 'x', {}, io.BytesIO(b''))


class PoisonedBatchTest(unittest.TestCase):
    ROWS = [{'id': 1, 'body': 'fine'}, {'id': 2, 'body': 'POISON'}, {'id': 3, 'body': 'also fine'}]

    def ask(self, texts, key):
        if 'POISON' in texts:
            raise http(400)
        return [result(harassment=0.0) for _ in texts]

    def test_one_refused_comment_is_marked_and_the_others_still_get_checked(self):
        saved = []
        n = ai.work_once('k', fetch=lambda: self.ROWS, ask=self.ask, save=lambda *a: saved.append(a), log=lambda m: None)
        self.assertEqual(n, 3)
        self.assertEqual([(s[0], s[2]) for s in saved], [(1, 'harassment'), (2, 'unchecked'), (3, 'harassment')])
        self.assertFalse(saved[1][1])        # and it is NOT flagged: a refusal says nothing about the comment

    def test_a_wrong_number_of_results_is_handled_the_same_way(self):
        calls = []

        def ask(texts, key):
            calls.append(len(texts))
            if len(texts) > 1:
                raise ValueError('wrong number of results')
            return [result(harassment=0.9)]

        saved = []
        ai.work_once('k', fetch=lambda: self.ROWS, ask=ask, save=lambda *a: saved.append(a), log=lambda m: None)
        self.assertEqual(calls, [3, 1, 1, 1])
        self.assertEqual([s[1] for s in saved], [True, True, True])

    def test_a_rate_limit_or_outage_is_retried_not_marked(self):
        for code in (429, 500, 503):
            saved = []
            with self.assertRaises(HTTPError):
                ai.work_once('k', fetch=lambda: self.ROWS, ask=lambda t, k: (_ for _ in ()).throw(http(code)),
                             save=lambda *a: saved.append(a), log=lambda m: None)
            self.assertEqual(saved, [], code)

    def test_a_rate_limit_hit_part_way_through_the_single_retries_is_not_marked_either(self):
        def ask(texts, key):
            if len(texts) > 1:
                raise http(400)
            raise http(429)
        saved = []
        with self.assertRaises(HTTPError):
            ai.work_once('k', fetch=lambda: self.ROWS, ask=ask, save=lambda *a: saved.append(a), log=lambda m: None)
        self.assertEqual(saved, [])


if __name__ == '__main__':
    unittest.main()
