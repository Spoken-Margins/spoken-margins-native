import json
import re
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import lane_xcresult_attachments as attachments

TEST = 'App/JourneyTests/testImport'
URL = 'test://com.apple.xcode/Project/App/JourneyTests/testImport'
PAYLOAD = {'testNodes': [{'nodeType': 'UI test bundle', 'name': 'App', 'children': [
    {'nodeType': 'Test Case', 'nodeIdentifier': 'JourneyTests/testImport()',
     'nodeIdentifierURL': URL, 'hasMediaAttachments': False}]}]}


class AttachmentTests(unittest.TestCase):
    def export(self, groups, files=()):
        def run(args, **kwargs):
            directory = Path(args[args.index('--output-path') + 1])
            for file in files:
                (directory / file).write_bytes(b'evidence')
            (directory / 'manifest.json').write_text(json.dumps(groups))
            return subprocess.CompletedProcess(args, 0)
        return run

    def recover(self, groups, files=()):
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                attachments.subprocess, 'run', side_effect=self.export(groups, files)):
            return attachments.export_failed_attachments('retained.xcresult',
                       {TEST: {'status': 'failed'}}, PAYLOAD, Path(tmp))

    def test_thousand_attachment_report_is_bounded_and_preserves_evidence(self):
        prefix = '/mac/' + 'long-path/' * 25
        files = [prefix + f'debug-{n}.txt' for n in range(999)] + [prefix + 'recording.mp4']
        entry = {'test': TEST, 'manifest': prefix + 'manifest.json', 'files': files}
        original = json.loads(json.dumps(entry))
        text = '\n'.join(attachments.report_lines([entry]))
        self.assertLessEqual(len(text), 8192)
        self.assertIn(f'[Attachment manifest](<{entry["manifest"]}>)', text)
        self.assertIn('recording.mp4', text)
        self.assertIn('1000 files', text)
        self.assertIn('more file links omitted', text)
        self.assertEqual(entry, original)

    def test_many_test_summaries_warn_about_omitted_warning_records(self):
        entries = [{'test': f'App/JourneyTests/test{n}', 'manifest': f'/mac/{n}/manifest.json',
                    'files': [f'/mac/{n}/recording.mp4'], 'error': 'export interrupted',
                    'export_log': f'/mac/{n}/export.log'} for n in range(1000)]
        original = json.loads(json.dumps(entries))
        text = '\n'.join(attachments.report_lines(entries))
        self.assertLessEqual(len(text), 8192)
        self.assertIn('Attachment summaries omitted', text)
        self.assertIn('1000 export warning records in total', text)
        self.assertIn('verification manifest.json', text)
        self.assertEqual(entries, original)

    def test_extreme_paths_and_warning_lengths_cannot_exceed_report_budget(self):
        for entry in (
            {'test': TEST, 'files': ['/mac/' + 'x' * 10000]},
            {'test': TEST, 'files': [], 'error': 'export failed ' + 'x' * 100000,
             'export_log': '/mac/export.log'},
            {'test': 'x' * 10000, 'files': [], 'error': 'export failed', 'export_log': '/mac/export.log'},
        ):
            with self.subTest(entry=entry['test'][:30]):
                text = '\n'.join(attachments.report_lines([entry]))
                self.assertLessEqual(len(text), 8192)
                self.assertTrue('omitted' in text or 'Export warning:' in text)

    def test_no_export_for_passing_or_skipped_tests(self):
        with patch.object(attachments.subprocess, 'run') as run:
            self.assertEqual(attachments.export_failed_attachments('bundle', {
                TEST: {'status': 'passed'}, 'App/JourneyTests/testSkip': {'status': 'skipped'}},
                PAYLOAD, Path('/unused')), [])
            run.assert_not_called()

    def test_unfiltered_files_and_manifest_are_retained(self):
        result = self.recover([{'testIdentifierURL': URL, 'attachments': [
            {'exportedFileName': 'recording.mp4', 'isAssociatedWithFailure': False}]}], ['recording.mp4'])[0]
        self.assertNotIn('error', result)
        self.assertEqual(len(result['files']), 1)
        self.assertTrue(result['manifest'].endswith('/manifest.json'))

    def test_files_are_renamed_after_their_attachments_not_left_as_uuids(self):
        uuid, uuid2 = '1A2B3C4D-0000-0000-0000-000000000001', '1A2B3C4D-0000-0000-0000-000000000002'
        groups = [{'testIdentifierURL': URL, 'attachments': [
            {'exportedFileName': f'{uuid}.png', 'suggestedHumanReadableName': f'J9 step 2_0_{uuid}.png'},
            {'exportedFileName': f'{uuid2}.png', 'suggestedHumanReadableName': f'J9 step 2_1_{uuid2}.png'},
            {'exportedFileName': 'recording.mp4'}]}]
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                attachments.subprocess, 'run', side_effect=self.export(groups, [f'{uuid}.png', f'{uuid2}.png', 'recording.mp4'])):
            result = attachments.export_failed_attachments('retained.xcresult', {TEST: {'status': 'failed'}}, PAYLOAD, Path(tmp))[0]
            self.assertNotIn('error', result)
            self.assertEqual([Path(path).name for path in result['files']], ['J9 step 2.png', 'J9 step 2-2.png', 'recording.mp4'])
            self.assertTrue(all(Path(path).is_file() for path in result['files']))
            names = [a['exportedFileName'] for a in json.loads(Path(result['manifest']).read_text())[0]['attachments']]
            self.assertEqual(names, ['J9 step 2.png', 'J9 step 2-2.png', 'recording.mp4'])

    def test_names_the_artifact_upload_refuses_become_dashes(self):
        # Hosted run 41576228151: one failure snapshot named after its query lost the whole tour's evidence (#3237).
        refused = '<>|*?"\r\n'
        for human in ['Debug description for `"margins.shareItem.item-ui-podcast" Any`.txt',
                      'Debug description for `Any (First Match)`.txt', 'step: a/b\\c <1>|*?.png', 'quote"only.png']:
            name = attachments.readable_attachment_name({'exportedFileName': 'x.txt', 'suggestedHumanReadableName': human}, [])
            self.assertFalse(set(name) & set(refused + ':/\\'), name)
            self.assertTrue(name.endswith(('.log', '.png')), name)
        first = attachments.readable_attachment_name(
            {'exportedFileName': 'x.txt', 'suggestedHumanReadableName': 'a"b.txt'}, [])
        clash = attachments.readable_attachment_name(
            {'exportedFileName': 'x.txt', 'suggestedHumanReadableName': 'a|b.txt'}, [first])
        self.assertEqual((first, clash), ('a-b.log', 'a-b-2.log'))
        # APFS ignores case, so `A.TXT`, now `A.log`, must not replace an `a.log` already exported.
        self.assertEqual(attachments.readable_attachment_name(
            {'exportedFileName': 'x.txt', 'suggestedHumanReadableName': 'A.TXT'}, ['a.log']), 'A-2.log')

    def test_a_hangs_spindump_is_kept_by_the_hosted_evidence_uploads(self):
        # main-t3 run 47239505761 (#5770): XCTest took a spindump of the test that hung past its 2-minute allowance,
        # the export named it `.txt`, and the upload, which keeps only the suffixes its workflow lists, dropped it.
        uuid = 'DA621037-554D-4380-ABBF-D3420833E395'
        groups = [{'testIdentifierURL': URL, 'attachments': [
            {'exportedFileName': f'{uuid}.txt', 'isAssociatedWithFailure': True,
             'suggestedHumanReadableName': '2026-12-04 014718 +0000-Spindump_0_5011F4ED-8FFF-4DB7-86A8-10DFC3C54375.txt'},
            {'exportedFileName': 'export.txt', 'suggestedHumanReadableName': 'export.txt'}]}]
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                attachments.subprocess, 'run', side_effect=self.export(groups, [f'{uuid}.txt', 'export.txt'])):
            result = attachments.export_failed_attachments('retained.xcresult', {TEST: {'status': 'failed'}}, PAYLOAD, Path(tmp))[0]
            self.assertNotIn('error', result)
            names = [Path(path).name for path in result['files']]
            # A text attachment named like the export's own log does not overwrite it.
            self.assertEqual(names, ['2026-12-04 014718 +0000-Spindump.log', 'export-2.log'])
            self.assertTrue(all(Path(path).is_file() for path in result['files']))
        workflows = Path(__file__).resolve().parents[2] / '.github' / 'workflows'
        for workflow in ('main-t3.yml', 'branch-t3.yml'):
            text = (workflows / workflow).read_text()
            kept = set(re.findall(r'lane-evidence/\*\*/\*(\.\w+)', text))
            self.assertTrue(kept, f'{workflow} uploads no lane-evidence glob this test can read')
            for name in names:
                self.assertIn(Path(name).suffix, kept, f'{workflow} would drop {name}')

    def test_a_bad_attachment_later_in_the_list_renames_nothing(self):
        uuid = '1A2B3C4D-0000-0000-0000-000000000001'
        groups = [{'testIdentifierURL': URL, 'attachments': [
            {'exportedFileName': f'{uuid}.png', 'suggestedHumanReadableName': f'J9 step 2_0_{uuid}.png'},
            {'exportedFileName': 'missing.png'}]}]
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                attachments.subprocess, 'run', side_effect=self.export(groups, [f'{uuid}.png'])):
            result = attachments.export_failed_attachments('retained.xcresult', {TEST: {'status': 'failed'}}, PAYLOAD, Path(tmp))[0]
            self.assertIn('missing or outside', result['error'])
            folder = Path(result['manifest']).parent
            self.assertTrue((folder / f'{uuid}.png').is_file(), 'the manifest still names this file')
            self.assertFalse((folder / 'J9 step 2.png').exists())

    def test_empty_export_warns_instead_of_claiming_no_retained_media(self):
        result = self.recover([])[0]
        self.assertIn('absence of retained media is not established', result['error'])
        self.assertIn('Export warning:', '\n'.join(attachments.report_lines([result])))

    def test_different_test_manifest_is_rejected(self):
        result = self.recover([{'testIdentifierURL': URL + 'Other', 'attachments': []}])[0]
        self.assertIn('different test', result['error'])

    def test_export_cannot_link_an_unrelated_file_outside_test_directory(self):
        for name in ('../manifest.json', '/etc/hosts', 'missing.mp4'):
            with self.subTest(name=name):
                result = self.recover([{'testIdentifierURL': URL,
                                       'attachments': [{'exportedFileName': name}]}])[0]
                self.assertEqual(result['files'], [])
                self.assertIn('missing or outside', result['error'])

    def test_bad_manifest_is_a_warning(self):
        for groups in ({'attachments': []}, [None], [{'testIdentifierURL': URL, 'attachments': [None]}]):
            with self.subTest(groups=groups):
                self.assertIn('error', self.recover(groups)[0])

    def test_export_failure_is_reported_per_test(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                attachments.subprocess, 'run', side_effect=subprocess.TimeoutExpired(['xcrun'], 60)):
            result = attachments.export_failed_attachments('retained.xcresult',
                {TEST: {'status': 'failed'}}, PAYLOAD, Path(tmp))[0]
            self.assertIn('TimeoutExpired', result['error'])
            self.assertTrue(Path(result['export_log']).is_file())

    def test_total_budget_exhaustion_reports_every_unexported_failed_test(self):
        records = {TEST: {'status': 'failed'}, TEST + 'Again': {'status': 'failed'}}
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                attachments.time, 'monotonic', side_effect=[0, 181, 182]), \
                patch.object(attachments.subprocess, 'run') as run:
            results = attachments.export_failed_attachments('bundle', records, PAYLOAD, Path(tmp))
            self.assertEqual({r['test'] for r in results}, set(records))
            self.assertTrue(all('total budget exhausted' in r['error'] for r in results))
            run.assert_not_called()

    def test_log_only_failure_uses_test_id_and_a_bounded_unique_directory(self):
        records = {'App/JourneyTests/test' + 'Long' * 100: {'status': 'failed'},
                   'OtherApp/JourneyTests/test' + 'Long' * 100: {'status': 'failed'}}
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                attachments.subprocess, 'run', side_effect=self.export([])) as run:
            results = attachments.export_failed_attachments('bundle', records, None, Path(tmp))
            directories = [Path(r['manifest']).parent for r in results]
            self.assertEqual(len(set(directories)), 2)
            self.assertTrue(all(len(d.name) <= 77 for d in directories))
            self.assertTrue(all(r['selector'].startswith('JourneyTests/test') for r in results))
            self.assertTrue(all(call.kwargs['timeout'] <= 60 for call in run.call_args_list))
