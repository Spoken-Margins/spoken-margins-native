// A reload on a share link's arrival page (#5650), against the local link stub, at iPhone size in Chrome and WebKit.
// iPhone Safari reloads a tab on its own (its storage process died, or the tab sat in the background), and the page
// used to come back as an empty Library with the link gone. Now the arrival page comes back with the same link until
// the friend has started it; after that a reload opens the app. The key never returns to the address bar.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page } from '@playwright/test';
import { serveAudio, serveFixtures } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const KEY: string = vector.keyFragment;
const LINK = `${STUB}/l/vectorvoice01#${KEY}`;
const EPISODE = 'Episode 1 (example episode)';

async function friend(page: Page): Promise<void> {
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
}

const startButton = (page: Page) => page.getByTestId('arrival').getByRole('button', { name: 'Start from the beginning', exact: true });
const CUT_OFF = 'This link is cut off.';

function expectNoKeyInAddress(page: Page): void {
  expect(page.url()).not.toContain(KEY);
  expect(page.url()).not.toContain('/l/');
}

test('a reload on the arrival page keeps the link; once started, a reload opens the app', async ({ page }) => {
  await friend(page);
  await page.goto(LINK);
  await expect(startButton(page)).toBeVisible();
  expectNoKeyInAddress(page);

  // Safari reloads the tab before the friend taps anything: the same arrival page, the same link.
  await page.reload();
  await expect(startButton(page)).toBeVisible();
  expectNoKeyInAddress(page);

  await startButton(page).click();
  await expect(page.locator('.now-playing')).toBeVisible();

  // Stored: a later reload opens the app with the episode kept, not the arrival page again.
  await page.reload();
  await expect(page.locator('.tabbar')).toBeVisible();
  await expect(page.getByTestId('arrival')).toHaveCount(0);
  await expect(page.getByText(EPISODE).first()).toBeVisible();
  expectNoKeyInAddress(page);
  expect(await page.evaluate(() => JSON.stringify(window.history.state ?? null))).not.toContain(KEY);
});

test('a cut-off link opened in the same tab replaces the kept one, and a reload opens the app', async ({ page }) => {
  await friend(page);
  await page.goto(LINK);
  await expect(startButton(page)).toBeVisible();
  // A cut-off link typed into the same tab shows its own card. It can't open on a reload either, and its card has no
  // way into the app, so a reload opens the app: not that card again, and not the first link.
  await page.goto(`${STUB}/l/vectorvoice01`);
  await expect(page.getByRole('dialog', { name: CUT_OFF })).toBeVisible();
  await page.reload();
  await expect(page.locator('.tabbar')).toBeVisible();
  await expect(page.getByTestId('arrival')).toHaveCount(0);
  expect(await page.evaluate(() => JSON.stringify(window.history.state ?? null))).not.toContain(KEY);
});

test('a kept value that is not a share link is dropped', async ({ page }) => {
  await friend(page);
  await page.goto(`${STUB}/#library`);
  await page.evaluate(() => window.history.replaceState({ smArrivalLink: 'https://example.com/elsewhere' }, '', window.location.href));
  await page.reload();
  await expect(page.locator('.tabbar')).toBeVisible();
  await expect(page.getByTestId('arrival')).toHaveCount(0);
  expect(await page.evaluate(() => window.history.state)).toBeNull();
});
