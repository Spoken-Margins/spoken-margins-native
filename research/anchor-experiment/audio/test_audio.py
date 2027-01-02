#!/usr/bin/env python3
"""The truth map and the partial-listening method on made-up episodes, and the Swift tool on the app's own fixture.
    python test_audio.py"""
import os, unittest
from pathlib import Path
from core import *
from run import TOOL, grade, swift
import sparse

class Copies(unittest.TestCase):
    def test_places_follow_inserts_and_cuts(s):
        P = cut_in([('show', 0.0, 100.0)], 40.0, [('ad', 0.0, 30.0)]); t = Timeline(remove(P, 60, 70))
        s.assertEqual(t.places(10), [10]); s.assertEqual(t.places(50), [80]); s.assertEqual(t.places(65), []); s.assertEqual(t.places(75), [95])
        s.assertEqual(t.seconds, 120)
    def test_a_moment_played_twice_has_two_places(s):
        s.assertEqual(Timeline([('show', 50.0, 10.0), ('show', 0.0, 100.0)]).places(55), [5, 65])
    def test_words_move_with_their_piece(s):
        t = Timeline(cut_in([('show', 0.0, 10.0)], 5.0, [('ad', 0.0, 3.0)]))
        s.assertEqual(t.words([(1, 'a'), (6, 'b')], {'ad': [(1, 'x')]}), [(1, 'a'), (6, 'x'), (9, 'b')])
    def test_grades(s):
        s.assertEqual([grade(None, [5]), grade(5, []), grade(6, [5]), grade(9, [5]), grade(50, [5]), grade(5, [5, 90]), grade(90, [5, 90])],
                      ['none', 'false', 'right', 'near', 'wrong', 'repeat', 'right'])
    def test_align_ignores_a_moved_phrase(s):
        a = [f'w{i}' for i in range(200)]; b = a[:100] + [f'x{i}' for i in range(40)] + a[100:]
        s.assertEqual(align(a, b), [(i, i if i < 100 else i + 40) for i in range(200)])

class Partial(unittest.TestCase):
    """600 s of made-up words, three a second. The listener's copy has 60 s in at 200 s; the sender's has 60 s in at 400 s."""
    def setUp(s):
        r = rng('words'); s.show = [(i / 3, f'{r.randrange(900)}w') for i in range(1800)]
        ad = [(i / 3, f'ad{i}') for i in range(180)]
        s.copy = Timeline([('show', 0.0, 200.0), ('ad', 0.0, 60.0), ('show', 200.0, 400.0)])
        sender = Timeline([('show', 0.0, 400.0), ('ad', 0.0, 60.0), ('show', 400.0, 200.0)])
        s.w = s.copy.words(s.show, {'ad': ad}); s.x = sparse.Transcript([(w, sender.places(t)[-1]) for t, w in s.show])
        s.hear = lambda a, n: [(t, w) for t, w in s.w if a <= t < a + n]
    def test_hearing_the_spot_is_right_everywhere(s):
        for i in range(40, 1760, 97):
            f = sparse.Listener(s.x, s.hear, 660.0).place(i); s.assertEqual(f.outcome, 'heard', i)
            s.assertAlmostEqual(f.time, s.copy.places(s.show[i][0])[-1], delta=.5)
    def test_inferring_between_equal_shifts_is_confidently_wrong_when_two_adverts_cancel(s):
        sender = Timeline([('show', 0.0, 240.0), ('ad', 0.0, 60.0), ('show', 240.0, 360.0)])
        x = sparse.Transcript([(w, sender.places(t)[-1]) for t, w in s.show]); i = 660   # show second 220: between the two adverts
        g = sparse.Listener(x, s.hear, 660.0).infer(i); s.assertEqual(g.outcome, 'inferred'); s.assertAlmostEqual(abs(g.time - 280), 60, delta=1)
        s.assertAlmostEqual(sparse.Listener(x, s.hear, 660.0).place(i).time, 280, delta=.5)
    def test_a_different_episode_places_nothing(s):
        r = rng('other'); o = [(i / 3, f'{r.randrange(900)}w') for i in range(1980)]
        for i in range(40, 1760, 197):
            s.assertEqual(sparse.Listener(s.x, lambda a, n: [(t, w) for t, w in o if a <= t < a + n], 660.0).place(i).outcome, 'not found')
    def test_a_cut_moment_is_not_found(s):
        w = [(t, x) for t, x in s.w if not 90 <= t < 120]
        s.assertEqual(sparse.Listener(s.x, lambda a, n: [(t, x) for t, x in w if a <= t < a + n], 660.0).place(315).outcome, 'not found')

class App(unittest.TestCase):
    def test_the_tool_agrees_with_the_apps_fixture(s):
        d = json.loads((Path(__file__).parents[3] / 'Contracts/fixtures/quote-link/match-cases.json').read_text())
        def window(k): w = d['heard'][k]; return {'startMs': 0, 'endMs': 1, 'ms': [x['startMs'] for x in w], 'words': [x['text'] for x in w]}
        got = swift([dict(op='quote', quote=c['quote'], windows=[window(c['heard'])]) for c in d['cases']])
        for c, g in zip(d['cases'], got):
            s.assertEqual(g['outcome'], c['expect'], c)
            if c['expect'] == 'found': s.assertAlmostEqual(g['ms'], c['startMs'], delta=c['toleranceMs'])

if __name__ == '__main__': unittest.main()
