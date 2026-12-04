// Render every phone in a mockup page to PNG, light and dark (#3866).
//
//   node Design/mockup-kit/render.mjs <mockup.html> <out-dir>
//
// Each element with a data-shot="name" attribute becomes <out-dir>/<name>-light.png and <name>-dark.png at 2x, and
// the whole page becomes <out-dir>/board-light.png and board-dark.png. Playwright comes from wherever it is installed:
// the cloud container has it globally, and the Mac has it in Web/node_modules (npm ci in Web/ once).
import { createRequire } from 'node:module';
import { mkdirSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const [, , page, out] = process.argv;
if (!page || !out) {
  console.error('usage: node Design/mockup-kit/render.mjs <mockup.html> <out-dir>');
  process.exit(2);
}
const here = dirname(fileURLToPath(import.meta.url));
function loadPlaywright() {
  for (const base of [process.cwd() + '/', resolve(here, '../../Web') + '/', here + '/']) {
    try { return createRequire(base)('playwright'); } catch {}
    try { return createRequire(base)('@playwright/test'); } catch {}
  }
  throw new Error('Playwright not found: run npm ci in Web/, or install playwright');
}
const { chromium, webkit } = loadPlaywright();

mkdirSync(out, { recursive: true });
let browser;
try { browser = await webkit.launch(); } catch { browser = await chromium.launch(); }
const shots = [];
for (const theme of ['light', 'dark']) {
  const context = await browser.newContext({ deviceScaleFactor: 2, viewport: { width: 1400, height: 1000 },
    colorScheme: theme, reducedMotion: 'reduce' });
  const tab = await context.newPage();
  await tab.goto(pathToFileURL(resolve(page)).href);
  await tab.evaluate((t) => document.documentElement.setAttribute('data-theme', t), theme);
  await tab.evaluate(() => document.fonts.ready); // the stand-in web fonts load; animations are off under reducedMotion
  await tab.waitForTimeout(150);
  for (const el of await tab.$$('[data-shot]')) {
    const name = await el.getAttribute('data-shot');
    const file = `${out}/${name}-${theme}.png`;
    await el.screenshot({ path: file });
    shots.push(file);
  }
  await tab.screenshot({ path: `${out}/board-${theme}.png`, fullPage: true });
  shots.push(`${out}/board-${theme}.png`);
  await context.close();
}
await browser.close();
console.log(`${shots.length} images in ${out}`);
