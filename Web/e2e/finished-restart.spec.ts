// An episode the listener left in its last seconds starts again from the beginning when it is opened again
// (player.tsx: `finished ? 0 : resume`). Without that it reopens at its end: Play, a few seconds, then silence.
// Found by the 2027-01-02 test audit: no journey reopened a finished episode, so dropping the rule left every suite green.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page } from '@playwright/test';
import { serveAudio, serveFixtures, startFromBeginning } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const KEY: string = vector.keyFragment;
// vectorvoice01's packet names the 180 s the specs serve, so its last 15 s count as finished.
const EPISODE = 'Episode 1 (example episode)';

test.use({ baseURL: `${STUB}/` });

test.beforeEach(async ({ page }, info) => {
  test.skip(info.project.name !== 'phone', 'One phone-sized run is enough.');
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
});

const audioTime = (page: Page) => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.currentTime);

async function scrubTo(page: Page, to: number) {
  await page.getByRole('slider', { name: 'Position' }).evaluate((el: HTMLInputElement, v) => {
    const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!;
    set.call(el, String(v));
    el.dispatchEvent(new Event('input', { bubbles: true }));
  }, to);
}

test('an episode left in its last seconds starts again from the beginning when it is opened again', async ({ page }) => {
  await page.goto(`${STUB}/l/vectorvoice01#${KEY}`);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect.poll(() => audioTime(page), { timeout: 10_000 }).toBeGreaterThan(0.3);
  await playing.getByRole('button', { name: 'Pause' }).click();
  await scrubTo(page, 172);
  await expect.poll(() => audioTime(page)).toBeGreaterThan(170);

  await page.reload();
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Library' }).click();
  await page.getByRole('button', { name: /^(?!More for ).*Episode 1 \(example episode\)/ }).click();
  await expect(page.getByRole('dialog', { name: EPISODE })).toBeVisible();
  // It plays, and from the start: not from 2:52, where eight seconds are left.
  await expect
    .poll(() => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => !a.paused && a.currentTime > 0.3), { timeout: 15_000 })
    .toBe(true);
  expect(await audioTime(page)).toBeLessThan(60);
});
