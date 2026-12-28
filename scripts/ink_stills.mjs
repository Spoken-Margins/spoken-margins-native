#!/usr/bin/env node
// #6008: run after any change to the app's drawing, App/SpokenMarginsApp/Resources/InkJourneys/index.html.
//   node scripts/ink_stills.mjs
// Makes the last moment of each of the four drawings, upright (480x700) and wide (900x480), light and dark, into the
// app's asset catalog; and writes scripts/ink_stills.json, which scripts/tests/test_ink_stills.py checks. Needs Playwright
// with Chromium.
//
// The app's drawing is its own file, not Design/ink-journeys/index.html (the web listener's): the web's server allows
// that one's script by its hash, so changing it breaks "See what it does" until the server's rules are updated.
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const { chromium } = createRequire(import.meta.url)('playwright');
const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const source = join(root, 'App/SpokenMarginsApp/Resources/InkJourneys/index.html');
const manifest = join(root, 'scripts/ink_stills.json');
const catalog = 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/Assets.xcassets/InkStills';

const paths = ['notes', 'essay', 'feedback', 'touch']; // FirstRunPath's order, which is the drawings'
const shapes = [
  { name: 'upright', tall: true, width: 480, height: 700, scale: 1 },
  { name: 'wide', tall: false, width: 900, height: 480, scale: 1.2 }, // the full-width band is about 1080 px at 3x
];
const info = { author: 'xcode', version: 1 };
const json = (value) => `${JSON.stringify(value, null, 2)}\n`;
const sha = (file) => createHash('sha256').update(readFileSync(file)).digest('hex');

rmSync(join(root, catalog), { recursive: true, force: true });
mkdirSync(join(root, catalog), { recursive: true });
writeFileSync(join(root, catalog, 'Contents.json'), json({ info }));

const images = [];
const browser = await chromium.launch();
try {
  for (const shape of shapes) {
    for (const scheme of ['light', 'dark']) {
      const page = await browser.newPage({
        viewport: { width: shape.width, height: shape.height }, deviceScaleFactor: shape.scale, colorScheme: scheme,
      });
      const errors = [];
      page.on('pageerror', (error) => errors.push(error.message));
      await page.goto(`${pathToFileURL(source)}#tile`);
      for (const [index, path] of paths.entries()) {
        await page.evaluate(([i, tall]) => window.still(i, tall), [index, shape.tall]);
        const name = `InkStill-${path}-${shape.name}`;
        const set = `${catalog}/${name}.imageset`;
        mkdirSync(join(root, set), { recursive: true });
        const file = `${set}/${name}-${scheme}.png`;
        await page.screenshot({ path: join(root, file), omitBackground: true });
        images.push(file);
        if (scheme === 'dark') {
          writeFileSync(join(root, set, 'Contents.json'), json({
            images: [
              { filename: `${name}-light.png`, idiom: 'universal' },
              { appearances: [{ appearance: 'luminosity', value: 'dark' }], filename: `${name}-dark.png`, idiom: 'universal' },
            ],
            info,
          }));
        }
      }
      if (errors.length) throw new Error(errors.join('\n'));
      await page.close();
    }
  }
} finally {
  await browser.close();
}
writeFileSync(manifest, json({ indexSha256: sha(source), images: images.sort() }));
console.log(`${images.length} stills, ${manifest.slice(root.length + 1)}`);
