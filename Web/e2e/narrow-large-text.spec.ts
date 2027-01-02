// #7160: at 320×568 with 200% text the dock's buttons broke mid-word ("Margi / n"), the Next Margin pill lost its time
// and the "Saved …" note ran off the right edge with its ✕.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page } from '@playwright/test';
import { nowTab, serveAudio, serveFixtures, shot, startFromBeginning } from './fixtures.ts';

const KEY: string = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
).keyFragment;
const LINK = `http://127.0.0.1:4174/l/vectorvoice01#${KEY}`;

/** Words of the elements' own text that are drawn on more than one line. */
const brokenWords = (page: Page, selector: string) =>
  page.evaluate((selector) => {
    const broken: string[] = [];
    for (const el of document.querySelectorAll(selector)) {
      const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        for (const word of node.textContent!.matchAll(/\S+/g)) {
          const range = document.createRange();
          range.setStart(node, word.index);
          range.setEnd(node, word.index + word[0].length);
          if (new Set([...range.getClientRects()].map((r) => Math.round(r.top))).size > 1) broken.push(word[0]);
        }
      }
    }
    return broken;
  }, selector);

/** Buttons and boxes under `selector` that leave the screen or hold more than they show. */
const cut = (page: Page, selector: string) =>
  page.evaluate(
    (selector) =>
      [...document.querySelectorAll<HTMLElement>(selector)]
        .filter((el) => {
          const r = el.getBoundingClientRect();
          return r.left < 0 || r.top < 0 || r.right > innerWidth || r.bottom > innerHeight || el.scrollWidth > el.clientWidth + 1;
        })
        .map((el) => el.textContent),
    selector,
  );

for (const [width, height] of [[320, 568], [390, 844]] as const) {
  test(`at ${width}×${height} with 200% text the dock reads in whole words and a long note fits and closes`, async ({ page }, info) => {
    test.skip(info.project.name !== 'phone', 'Sets its own size.');
    await page.setViewportSize({ width, height });
    await serveFixtures(page);
    await serveAudio(page, 'https://example.com/podcast/**');
    await page.goto(LINK);
    await page.evaluate(() => (document.documentElement.style.fontSize = '200%'));
    await startFromBeginning(page);
    await nowTab(page);
    const playing = page.getByRole('dialog', { name: 'Episode 1 (example episode)' });
    expect(await brokenWords(page, '.np-dock button')).toEqual([]);
    await expect(playing.getByTestId('next-margin')).toContainText(/Next Margin in 0:\d\d/);
    expect(await cut(page, '.np-dock button'), 'cut in the dock').toEqual([]);

    await playing.getByRole('button', { name: 'Write a Margin' }).click();
    await playing.getByLabel(/Your Margin at/).fill('My answer.');
    await playing.getByRole('button', { name: 'Save Margin' }).click();
    const download = page.waitForEvent('download');
    await playing.getByRole('button', { name: 'Save as a file' }).click();
    await download;
    const note = page.locator('.toast-info').filter({ hasText: /^.?Saved 1 Margin as / });
    await expect(note).toBeVisible();
    await note.hover(); // a mouse on the note holds it, so the checks don't race its 6 seconds
    expect(await cut(page, '.toast-info, .toast-info button'), 'cut in the note').toEqual([]);
    await shot(page, info, `7160-note-${width}x${height}`);
    await note.getByRole('button', { name: 'Close' }).click();
    await expect(note).toHaveCount(0);
  });
}


test('at 320×568 with 200% text the arrival names the audio’s host whole, and every start stays reachable (#7211)', async ({ page }, info) => {
  test.skip(info.project.name !== 'phone', 'Sets its own size.');
  await page.setViewportSize({ width: 320, height: 568 });
  await serveFixtures(page);
  await page.context().route('**/l/*/packet', async (route) => {
    const response = await route.fetch();
    await route.fulfill({ response, headers: { ...response.headers(), 'x-sm-link-opened': '1' } });
  });
  await page.goto(LINK);
  await page.evaluate(() => (document.documentElement.style.fontSize = '200%'));
  const arrival = page.getByTestId('arrival');
  await expect(arrival.locator('.arrival-host')).toHaveText('Audio from example.com, which sees each play');
  await shot(page, info, '7211-host-320-200');
  await arrival.getByRole('button', { name: /^Don’t tell/ }).click();
  await expect(arrival.getByTestId('arrival-opened').locator('p > span')).toHaveCount(2);
  await arrival.getByTestId('arrival-opened').scrollIntoViewIfNeeded();
  await shot(page, info, '7211-told-320-200');
  expect(await brokenWords(page, '.told p > span')).toEqual([]);
  expect(await cut(page, '.arrival-starts button'), 'a start control off the screen or cut').toEqual([]);
  expect(
    await page.evaluate(() => [...document.querySelectorAll<HTMLElement>('.told, .arrival-host')].filter((el) => el.scrollWidth > el.clientWidth + 1).length),
    'nothing runs off sideways',
  ).toBe(0);
});
