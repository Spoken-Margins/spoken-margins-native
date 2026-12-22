"""Every change to a saved Margin's words refreshes the open player too (#6749).

The Margins list (`marginRows`) and the open player (`selectedItem.interjections`, read by Now's recent Margins and the
Timeline) are two copies of an item's Margins. Fix the words and the Tidy card's taps refreshed only the list, so the
open player kept the old words until a relaunch. `Gate1AppModel.marginWordsChanged(itemId:)` refreshes both. This scan
fails when an app file calls one of the engine's word-changing functions and never calls it, so the next word edit
can't refresh one copy and forget the other.
"""
import os
import re
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SOURCES = os.path.join(ROOT, 'App', 'SpokenMarginsApp', 'Sources', 'SpokenMarginsApp')
WORD_EDITS = ('useTidy', 'keepOriginal', 'useOriginalWords', 'fixMarginWords', 'removeEndTail', 'putBackEndTail')
CALL = re.compile(r'\bengine\.(' + '|'.join(WORD_EDITS) + r')\(')


def offenders():
    found = []
    for name in sorted(os.listdir(SOURCES)):
        if not name.endswith('.swift'):
            continue
        with open(os.path.join(SOURCES, name), encoding='utf-8') as handle:
            text = handle.read()
        calls = sorted(set(CALL.findall(text)))
        if calls and 'marginWordsChanged(itemId:' not in text:
            found.append((name, calls))
    return found


class MarginWordsReachOpenPlayer(unittest.TestCase):
    def test_every_word_edit_file_refreshes_the_open_player(self):
        self.assertEqual(offenders(), [], 'call marginWordsChanged(itemId:) after the word change (#6749)')

    def test_the_scan_sees_the_known_word_edits(self):
        # A rename that hides every call from the regex would make the scan pass on nothing.
        seen = set()
        for name in os.listdir(SOURCES):
            if name.endswith('.swift'):
                with open(os.path.join(SOURCES, name), encoding='utf-8') as handle:
                    seen.update(CALL.findall(handle.read()))
        self.assertTrue({'useTidy', 'fixMarginWords', 'removeEndTail'} <= seen, seen)


if __name__ == '__main__':
    unittest.main()
