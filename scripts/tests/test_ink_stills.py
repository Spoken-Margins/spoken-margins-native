"""The first screen's stills and bundled drawing follow Design/ink-journeys/index.html (#6008).

After changing the drawing, run `node scripts/ink_stills.mjs` and commit what it writes."""
import hashlib
import json
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'Design/ink-journeys/index.html'
MANIFEST = ROOT / 'Design/ink-journeys/stills.json'
BUNDLED = ROOT / 'App/SpokenMarginsApp/Resources/InkJourneys/index.html'
CATALOG = ROOT / 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/Assets.xcassets/InkStills'
RUN = 'run `node scripts/ink_stills.mjs` and commit what it writes'


class InkStills(unittest.TestCase):
    def test_the_stills_were_made_from_this_drawing(self):
        made_from = json.loads(MANIFEST.read_text())['indexSha256']
        self.assertEqual(hashlib.sha256(SOURCE.read_bytes()).hexdigest(), made_from, f'the drawing changed: {RUN}')

    def test_the_app_bundles_this_drawing(self):
        self.assertEqual(BUNDLED.read_bytes(), SOURCE.read_bytes(), f'the app holds another drawing: {RUN}')

    def test_every_still_is_there_in_light_and_dark(self):
        listed = set(json.loads(MANIFEST.read_text())['images'])
        for path in ('notes', 'essay', 'feedback', 'touch'):
            for shape in ('upright', 'wide'):
                name = f'InkStill-{path}-{shape}'
                folder = CATALOG / f'{name}.imageset'
                entries = json.loads((folder / 'Contents.json').read_text())['images']
                files = [entry['filename'] for entry in entries]
                self.assertEqual(files, [f'{name}-light.png', f'{name}-dark.png'])
                for file in files:
                    image = folder / file
                    self.assertTrue(image.is_file(), f'{image.relative_to(ROOT)} is missing: {RUN}')
                    self.assertEqual(image.read_bytes()[:8], b'\x89PNG\r\n\x1a\n', str(image))
                    self.assertIn(str(image.relative_to(ROOT)), listed)


if __name__ == '__main__':
    unittest.main()
