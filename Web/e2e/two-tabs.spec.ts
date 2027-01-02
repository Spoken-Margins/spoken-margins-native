// A tab left open never undoes what another tab saved, and never shares from an out-of-date list without saying so
// (#7286). Two tabs of the built app on one browser's storage, as a listener has them.
import { readFileSync } from 'node:fs';
import { expect, test, type Page } from '@playwright/test';
import { readPacket } from '../src/packet/read.ts';
import { FEED_ORIGIN, followAndAdd, serveAudio, serveFixtures, shot } from './fixtures.ts';

const FEED = `${FEED_ORIGIN}/enclosure-only-episodes.rss`;
const SHOW = 'Spoken Margins Test Show';
const EPISODE = 'Episode 3: No link, GUID and audio';
const CHANGED = 'Your Margins changed in another tab, so nothing was sent. Check the list, then tap again.';

test.beforeEach(async ({ context, page }, info) => {
  test.skip(info.project.name !== 'phone', 'These journeys run at phone size (390×844).');
  context.on('page', (other) => void serve(other));
  await serve(page);
});

async function serve(page: Page) {
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/**');
}

const section = (page: Page, name: string) => page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name }).click();

async function playEpisode(page: Page) {
  await section(page, 'Library');
  await page.getByRole('button', { name: new RegExp(`^(?!More for ).*${EPISODE}`) }).click();
  await expect(page.getByRole('dialog', { name: EPISODE })).toBeVisible();
}

async function write(page: Page, words: string) {
  await page.getByRole('button', { name: 'Write a Margin' }).click();
  await page.getByLabel(/Your Margin at/).fill(words);
  await page.getByRole('button', { name: 'Save Margin' }).click();
  await expect(page.getByRole('button', { name: new RegExp(`^Play from .*${words}`) })).toBeVisible();
}

/** A first tab with a followed show and two Margins of the listener's own, its episode open. */
async function olderTab(page: Page) {
  await page.goto('./#following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  const sheet = page.getByRole('dialog', { name: 'Find a show or episode' });
  await sheet.getByLabel('Name of a show or episode, or a feed link').fill(FEED);
  await sheet.getByRole('button', { name: 'Follow' }).click();
  await followAndAdd(page, SHOW, [EPISODE]);
  await playEpisode(page);
  await write(page, 'First thought');
  await write(page, 'Second thought');
}

const marginsTab = async (page: Page) => {
  await page.goto('./#margins');
  await expect(page.getByRole('button', { name: 'Star for sharing' }).first()).toBeVisible();
};

const starOn = (page: Page, words: string) => page.getByRole('listitem').filter({ hasText: words }).getByRole('button', { name: 'Star for sharing' });

/** What the store holds, by words: a star, and how many packets the Margin went out in. */
const stored = (page: Page) =>
  page.evaluate(
    () =>
      new Promise<Record<string, { starred: boolean; shared: number }>>((resolve, reject) => {
        const open = indexedDB.open('spoken-margins');
        open.onsuccess = () => {
          const get = open.result.transaction('margins').objectStore('margins').getAll();
          get.onsuccess = () => {
            const rows = get.result as Array<{ text: string; starred?: boolean; sharedAs?: string[] }>;
            open.result.close();
            resolve(Object.fromEntries(rows.map((r) => [r.text, { starred: r.starred === true, shared: r.sharedAs?.length ?? 0 }])));
          };
          get.onerror = () => reject(get.error);
        };
      }),
  );

async function saveFile(page: Page): Promise<string[]> {
  const [download] = await Promise.all([page.waitForEvent('download'), page.getByRole('button', { name: 'Save as a file' }).click()]);
  const read = await readPacket(new Uint8Array(readFileSync((await download.path())!)), download.suggestedFilename());
  return read.margins.map((m) => m.text ?? '').sort();
}

test('a star made in another tab: the older tab says the list changed, then shares it and keeps the star', async ({ context, page }, info) => {
  await olderTab(page);
  const other = await context.newPage();
  await marginsTab(other);
  await starOn(other, 'First thought').click();
  await expect.poll(async () => (await stored(other))['First thought']).toEqual({ starred: true, shared: 0 });

  let downloads = 0;
  page.on('download', () => (downloads += 1));
  await page.getByRole('button', { name: 'Save as a file' }).click();
  await expect(page.getByRole('status').filter({ hasText: CHANGED }).first()).toBeVisible();
  await expect(page.getByRole('checkbox', { name: /First thought/ })).toBeChecked();
  await expect(page.getByRole('checkbox', { name: /Second thought/ })).not.toBeChecked();
  expect(downloads).toBe(0);
  await shot(page, info, '7286-list-changed');

  expect(await saveFile(page)).toEqual(['First thought']);
  await expect.poll(() => stored(page)).toEqual({ 'First thought': { starred: true, shared: 1 }, 'Second thought': { starred: false, shared: 0 } });

  await page.reload();
  expect((await stored(page))['First thought']).toEqual({ starred: true, shared: 1 });
});

test('the other order: a sent mark made in one tab stays when an older tab stars the Margin, and after a reload', async ({ context, page }) => {
  await olderTab(page);
  const older = await context.newPage();
  await marginsTab(older);

  expect(await saveFile(page)).toEqual(['First thought', 'Second thought']);
  await expect.poll(async () => (await stored(page))['First thought']?.shared).toBe(1);

  await starOn(older, 'First thought').click();
  await expect.poll(async () => (await stored(older))['First thought']).toEqual({ starred: true, shared: 1 });

  await older.reload();
  await expect(starOn(older, 'First thought')).toHaveAttribute('aria-pressed', 'true');
  expect((await stored(older))['First thought']).toEqual({ starred: true, shared: 1 });
});

test('a Margin made in another tab is not left out: a tap says so, and reopening the episode lists it', async ({ context, page }) => {
  await olderTab(page);
  const other = await context.newPage();
  await other.goto('./');
  await playEpisode(other);
  await write(other, 'Made elsewhere');

  await page.getByRole('button', { name: 'Save as a file' }).click();
  await expect(page.getByRole('status').filter({ hasText: CHANGED }).first()).toBeVisible();
  expect(await saveFile(page)).toEqual(['First thought', 'Made elsewhere', 'Second thought']);

  await write(other, 'One more');
  await page.getByRole('button', { name: 'Close', exact: false }).first().click();
  await page.locator('.mini-open').click();
  expect(await saveFile(page)).toEqual(['First thought', 'Made elsewhere', 'One more', 'Second thought']);
});
