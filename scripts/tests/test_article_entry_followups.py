"""Every way an article enters the Library, and what each one does about the publisher's voiceover (#2363).

Build 35 played a Substack post clipped from Safari with the on-device voice, although the page lists Substack's own
voice: the clip path never ran the voiceover lookup, only the shared-link paths did (#810, #2024). The same class can
return whenever a new caller of the article import is written. This test fails when a source file gains an article
import that this inventory doesn't list, so the author has to decide, in the open, whether the new path runs the
lookup or leans on the open-time retry (`retryVoiceoverLookupIfNeeded`, which runs when an item is opened).

It reads Swift source as text, like the main-thread read scanner (#2257).
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / 'App' / 'SpokenMarginsApp' / 'Sources' / 'SpokenMarginsApp'

# A call that puts article text into the Library.
IMPORT_CALL = re.compile(r'\b(?:importBrowserTextItem|importBrowserTextInBackground|importBrowserTextInBackgroundWithOutcome|importBrowserTextInBackgroundOffMain|importBrowserTextInBackgroundOffMainWithOutcome|importBrowserTextInBackgroundReloadingOffMain|importClippedPage)\(')
# A call that looks for the publisher's own voice for the item just imported.
LOOKUP_CALL = re.compile(r'\b(?:rememberSharedLinkVoiceover|lookUpVoiceover|importClippedPage|publisherAudioLookup)\(')

# file -> (import call sites, status, why). Status:
#   lookup     the file runs the voiceover lookup itself, after the import.
#   open-time  no lookup at import; the article is looked up the first time the listener opens it (a gap if it is
#              played without being opened, which is what #2363 asks to close).
#   not-web    not a web article (PDF, file, edition): there is no post page to look up.
INVENTORY = {
    'Gate1AppModel+FollowedSources.swift': (2, 'lookup', 'Following: publisherAudioLookup on a tap; a refresh defers it to opening (#2368)'),
    'Gate1AppModel+ImportInbox.swift': (2, 'open-time', 'share-sheet text payloads drained at launch (open-time), and a clip link open, which runs importClippedPage and so the lookup (#810)'),
    'Gate1AppModel+PublisherAudio.swift': (2, 'lookup', 'importClippedPage: Safari clip, lookup after the import (#810); importClippedPageForArrival, the same clip held for the first-run pick (#5626)'),
    'Gate1AppModel+RemotePDF.swift': (5, 'not-web', 'PDF imports, and the engine calls inside importBrowserTextInBackgroundReloadingOffMain and importBrowserTextInBackgroundWithOutcome, twins of the import funnel whose callers are listed in their own files (#2256, #5876)'),
    'Gate1AppModel+SharedItemAcquisition.swift': (1, 'open-time', 'a shared item whose article is fetched later'),
    'Gate1AppModel+SourceLinkBackground.swift': (1, 'lookup', 'link imported in the background (#810)'),
    'Gate1AppModel+SourceLinkForeground.swift': (1, 'lookup', 'link imported with the app in front (#810)'),
    'Gate1AppModel.swift': (6, 'open-time', 'Safari clip entry points (these call importClippedPage), the import funnel itself, and Readwise read-later'),
}


def calls(text, pattern):
    count = 0
    for line in text.splitlines():
        code = line.split('//', 1)[0]
        code = re.sub(r'\bfunc\s+\w+\(', 'func declared(', code)  # a declaration is not a call
        count += len(pattern.findall(code))
    return count


class ArticleEntryFollowUpTests(unittest.TestCase):
    def test_every_article_import_is_listed(self):
        found = {}
        for path in sorted(SOURCES.glob('*.swift')):
            count = calls(path.read_text(encoding='utf-8'), IMPORT_CALL)
            if count:
                found[path.name] = count
        problems = []
        for name, count in found.items():
            if name not in INVENTORY:
                problems.append(f'{name} imports an article ({count} call(s)) but is not in INVENTORY')
            elif count != INVENTORY[name][0]:
                problems.append(f'{name} has {count} article imports, the inventory lists {INVENTORY[name][0]}')
        for name in INVENTORY:
            if name not in found:
                problems.append(f'{name} is in INVENTORY but no longer imports an article: remove it')
        self.assertEqual(problems, [], 'Decide whether each new article import runs the publisher voiceover lookup '
                         '(see this file), then record it in INVENTORY.')

    def test_files_marked_lookup_really_run_it(self):
        for name, (_, status, why) in INVENTORY.items():
            if status != 'lookup':
                continue
            text = (SOURCES / name).read_text(encoding='utf-8')
            self.assertGreater(calls(text, LOOKUP_CALL), 0, f'{name} is marked lookup ({why}) but no longer calls it')

    def test_opening_an_item_runs_the_open_time_lookup(self):
        navigation = (SOURCES / 'Gate1AppModel+Navigation.swift').read_text(encoding='utf-8')
        self.assertIn('retryVoiceoverLookupIfNeeded', navigation,
                      'the open-time retry is what the open-time files in INVENTORY rely on')

    def test_the_article_feed_route_runs_only_on_open_or_play(self):
        """#4640: an article's own feed is asked for its audio only on the listener's open or play, never at import."""
        navigation = (SOURCES / 'Gate1AppModel+Navigation.swift').read_text(encoding='utf-8')
        self.assertIn('retryVoiceoverLookupIfNeeded(itemId: id, trigger: .open)', navigation)
        publisher = (SOURCES / 'Gate1AppModel+PublisherAudio.swift').read_text(encoding='utf-8')
        self.assertIn('func listenerStartedItem(itemId: String, trigger: VoiceoverLookupDecision.Trigger = .play)', publisher)
        self.assertIn('retryVoiceoverLookupIfNeeded(itemId: itemId, trigger: trigger)', publisher)
        # The play queue moving on by itself is no listener action, so it may not take the route (the 2026-10-21 rule).
        queue = (SOURCES / 'Gate1AppModel+PlayQueue.swift').read_text(encoding='utf-8')
        self.assertIn('startItem(id: next, trigger: .queueAdvance)', queue)
        for name in ('Gate1AppModel+SourceLinkForeground.swift', 'Gate1AppModel+SourceLinkBackground.swift'):
            text = (SOURCES / name).read_text(encoding='utf-8')
            for line in text.splitlines():
                if 'rememberSharedLinkVoiceover(' in line and 'func ' not in line:
                    self.assertNotIn('articleFeed', line, f'{name}: an import must not take the article feed route')
        for path in sorted(SOURCES.glob('*.swift')):
            text = path.read_text(encoding='utf-8')
            for match in re.finditer(r'retryVoiceoverLookupIfNeeded\(itemId: [^,]+, trigger: \.(\w+)\)', text):
                self.assertIn(match.group(1), ('open', 'play'), f'{path.name}: only open and play trigger the lookup')
            for match in re.finditer(r'(?:listenerStartedItem|prepareToStartItem|startItem)\((?:itemId|id): [^,()]+, trigger: \.(\w+)\)', text):
                self.assertIn(match.group(1), ('open', 'play', 'queueAdvance'), f'{path.name}: a start names a listener action or the queue')

    def test_the_article_feed_audio_call_stays_in_listener_gated_files(self):
        allowed = {
            'FollowedSourceCoordinator.swift', 'SharedPostVoiceoverLookup.swift',
            'Gate1AppModel+SourceLinkBackground.swift',
        }
        found = set()
        for folder in ('App', 'Packages'):
            for path in (ROOT / folder).rglob('*.swift'):
                parts = path.relative_to(ROOT).parts
                if '.build' in parts or any(part.endswith('Tests') for part in parts):
                    continue
                if 'articleFeedAudio(' in path.read_text(errors='replace'):
                    found.add(path.name)
        self.assertEqual(found, allowed, 'a new file calls the article feed route outside the listener-gated path')


if __name__ == '__main__':
    unittest.main()
