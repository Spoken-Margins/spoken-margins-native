"""Deleting a Margin from its detail screen closes that screen (#6882).

The detail screen falls back to the row it was opened with once the Margin is gone, so only the Manage sheet's delete
can tell it to close. A missing row is no sign: a new Margin's screen can open before its row is read.
"""
import os
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SOURCES = os.path.join(ROOT, 'App', 'SpokenMarginsApp', 'Sources', 'SpokenMarginsApp')


def source(name):
    with open(os.path.join(SOURCES, name), encoding='utf-8') as handle:
        return handle.read()


class DeletedMarginClosesDetail(unittest.TestCase):
    def test_the_detail_screen_closes_after_manage_deletes(self):
        detail = source('ExperienceMarginDetailView.swift')
        self.assertIn('onDismiss: { if deletedInManagement { dismiss() } }', detail)
        self.assertIn('onDelete: { deletedInManagement = true }', detail)

    def test_manage_reports_only_a_delete_that_happened(self):
        self.assertRegex(source('Gate1RootView.swift'),
                         r'if model\.deleteInterjection\(current\) \{\s+deleted = true\s+onDelete\(\)')


if __name__ == '__main__':
    unittest.main()
