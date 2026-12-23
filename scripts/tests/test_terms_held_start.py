"""A tap that starts an item and then goes to a place in it goes through `startItemOrHoldForTerms` (#6762).

On a fresh install the first James or Lily listen brings up the Terms sheet, and nothing has started while it is up. A
caller that did `startItem(id:)` and then `guard snapshot.itemId == ...` returned there, so the place it was going to (a
friend's Margin, a review, a reply, a stop) was lost and the item opened at 0% after the answer. The Test Desk saw it
with "Start with unheard Margins" (PR #6758, comment 7938767895).

The scan: a bare `startItem(id:` call followed within a few lines by a check of `snapshot.itemId` is such a caller, and
must use `startItemOrHoldForTerms`, which keeps the rest of the tap until the sheet is answered. A caller that truly goes
nowhere after the start is listed in ALLOWED with its reason. The table below is the scan's neighbouring cases.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / 'App' / 'SpokenMarginsApp' / 'Sources' / 'SpokenMarginsApp'
TERMS_GATE = APP / 'Gate1AppModel+TermsGate.swift'
WINDOW = 4  # lines after the start that a follow-up check is looked for in

# (file name, text on the start's line) -> why that one start followed by a snapshot check needs no hold.
ALLOWED = {
    # The queue advances after an item ends; a refused start tries the next item. Its `snapshot.itemId` check only
    # records the outcome, and an advance into a text item comes after a listen, so the sheet is rare there. Holding
    # it would change the advance's own retry rules (#5736); left as it was.
    ('Gate1AppModel+PlayQueue.swift', 'trigger: .queueAdvance'): 'queue advance outcome (tryQueueAdvanceStart)',
}

BARE_START = re.compile(r'(?<!\w)startItem\(id:')  # any receiver: self., self?., model., app.
FOLLOW_UP = re.compile(r'snapshot\.itemId\s*[!=]=')


def unheld_starts(source: str):
    """Line numbers (1-based) of bare `startItem(id:` calls that a `snapshot.itemId` check follows."""
    lines = source.splitlines()
    found = []
    for index, line in enumerate(lines):
        code = line.split('//', 1)[0]
        if not BARE_START.search(code) or 'func startItem(' in code:
            continue
        window = [l.split('//', 1)[0] for l in lines[index:index + WINDOW + 1]]
        # A `return` on its own line ends the start's branch: a check below it belongs to another path.
        ends = next((i for i, l in enumerate(window) if i and l.strip().startswith('return')), len(window))
        after = '\n'.join(window[:ends])
        if FOLLOW_UP.search(after.split('startItem(id:', 1)[1]):
            found.append(index + 1)
    return found


class WhatTheScanCatches(unittest.TestCase):
    def test_a_start_then_a_guard_is_caught(self):
        self.assertEqual(unheld_starts('startItem(id: x)\nguard snapshot.itemId == x else { return }'), [1])

    def test_a_start_inside_an_if_then_a_guard_is_caught(self):
        source = 'if snapshot.itemId != x || !hasActiveSession { startItem(id: x) }\nguard snapshot.itemId == x else { return }'
        self.assertEqual(unheld_starts(source), [1])

    def test_an_optional_self_receiver_is_caught(self):
        self.assertEqual(unheld_starts('self?.startItem(id: x)\nguard self?.snapshot.itemId == x else { return }'), [1])

    def test_a_not_equal_check_and_a_model_receiver_are_caught(self):
        self.assertEqual(unheld_starts('model.startItem(id: x)\nif model.snapshot.itemId != x { return }'), [1])

    def test_a_check_a_few_lines_on_is_caught(self):
        self.assertEqual(unheld_starts('startItem(id: x)\na()\nb()\nif snapshot.itemId == x {}'), [1])

    def test_a_switch_on_the_start_then_a_check_is_caught(self):
        self.assertEqual(unheld_starts('switch startItem(id: x, catchUp: true) {\ncase .resume?:\n guard snapshot.itemId == x'), [1])

    def test_the_held_start_is_not_caught(self):
        source = 'if startItemOrHoldForTerms(id: x, thenAtPlace: { _, _ in }).heldForTerms { return }\nguard snapshot.itemId == x'
        self.assertEqual(unheld_starts(source), [])

    def test_a_check_before_the_start_is_not_caught(self):
        self.assertEqual(unheld_starts('guard snapshot.itemId != x else { return }\nstartItem(id: x)\nreturn'), [])

    def test_a_start_with_nothing_after_it_is_not_caught(self):
        self.assertEqual(unheld_starts('startItem(id: x)\nreturn\n}\n\nfunc other() {}'), [])

    def test_a_check_far_below_is_not_caught(self):
        self.assertEqual(unheld_starts('startItem(id: x)\n' + 'a()\n' * WINDOW + 'if snapshot.itemId == x {}'), [])

    def test_a_check_after_the_branch_returned_is_not_caught(self):
        self.assertEqual(unheld_starts('guard ok else {\n startItem(id: x)\n return\n}\nguard snapshot.itemId == x'), [])

    def test_a_commented_start_is_not_caught(self):
        self.assertEqual(unheld_starts('// startItem(id: x)\nguard snapshot.itemId == x'), [])

    def test_the_declaration_is_not_caught(self):
        self.assertEqual(unheld_starts('func startItem(id: String) {\n guard snapshot.itemId == id'), [])


class EveryPlaceTapHoldsForTerms(unittest.TestCase):
    def test_no_caller_checks_the_item_after_a_bare_start(self):
        offenders = []
        for path in sorted(APP.rglob('*.swift')):
            lines = path.read_text(encoding='utf-8').splitlines()
            for line in unheld_starts('\n'.join(lines)):
                if any(path.name == name and text in lines[line - 1] for name, text in ALLOWED):
                    continue
                offenders.append(f'{path.relative_to(ROOT)}:{line}')
        self.assertEqual(offenders, [], 'A tap that starts an item and then goes to a place in it loses that place behind '
                         'the Terms sheet (#6762). Use startItemOrHoldForTerms(id:thenAtPlace:), or add the file to ALLOWED '
                         'with the reason it goes nowhere after the start.')

    def test_every_allowed_file_still_has_such_a_start(self):
        for name, text in ALLOWED:
            with self.subTest(name):
                lines = (APP / name).read_text(encoding='utf-8').splitlines()
                self.assertTrue([n for n in unheld_starts('\n'.join(lines)) if text in lines[n - 1]],
                                f'{name} ({text}) no longer needs ALLOWED')

    def test_the_answer_runs_the_held_tap_and_a_new_sheet_drops_it(self):
        gate = TERMS_GATE.read_text(encoding='utf-8')
        model = (APP / 'Gate1AppModel.swift').read_text(encoding='utf-8')
        # The tap runs only after the waiting start, into the item it was for, once that item is the open session.
        self.assertRegex(gate, r'thenAtPlace\(self\)')
        self.assertRegex(gate, r'snapshot\.itemId == itemId, hasActiveSession')
        # Any change of the waiting start (answered, or a new sheet) drops the held tap, so it never comes back later.
        self.assertRegex(model, r'var pendingPlaybackAfterTerms: PendingPlaybackAfterTerms\? \{ didSet \{ termsHeldStart = nil \} \}')
        # Both answers go through the same take, which hands the tap on before it is cleared.
        self.assertEqual(model.count('takePendingPlaybackAfterTerms()'), 2)


if __name__ == '__main__':
    unittest.main()
