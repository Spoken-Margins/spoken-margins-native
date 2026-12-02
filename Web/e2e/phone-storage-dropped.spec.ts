// #5648: a friend opened a share link in iPhone Safari and saw three stacked cards, "Following Shared by Cole wasn’t
// saved", "A setting wasn’t saved" and "“The Organizational AI Gap” wasn’t saved", each "This browser wouldn’t store
// it". Safari drops a page's IndexedDB connection when its storage process goes away (a crash, or iOS reclaiming it
// while Safari sat in the background): every transaction on the old connection then throws InvalidStateError ("The
// database connection is closing"), which a real WebKit shows when its storage process is killed. The app kept that
// dead connection cached, so every write failed until a reload, each with its own card.
//
// Here the connection is closed just before the arrival's first write, which puts WebKit's connection in the same
// closing state as the kill. The link must still land: nothing "wasn’t saved", the friend's episode is stored, and a
// reload still lists it. Runs in WebKit (the engine under iPhone Safari) and Chrome at iPhone size.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page } from '@playwright/test';
import { serveAudio, serveFixtures, shot } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const LINK = `${STUB}/l/vectorvoice01#${vector.keyFragment as string}`;
const EPISODE = 'Episode 1 (example episode)';

/**
 * Before the app loads: the first read-write transaction on `store` finds its connection already closing. Once
 * `window.__dropEvery` is set, every read-write transaction does, the fresh connection too, as when storage stays gone.
 */
async function dropConnectionBeforeFirstWrite(page: Page, store: string) {
  await page.addInitScript((target) => {
    const w = window as unknown as { __dropped: number; __dropEvery?: boolean };
    w.__dropped = 0;
    const transaction = IDBDatabase.prototype.transaction;
    IDBDatabase.prototype.transaction = function (this: IDBDatabase, ...args: Parameters<IDBDatabase['transaction']>) {
      const [names, mode] = args;
      const stores = typeof names === 'string' ? [names] : Array.from(names);
      if (mode === 'readwrite' && (w.__dropEvery || (w.__dropped === 0 && stores.includes(target)))) {
        w.__dropped += 1;
        this.close(); // As Safari leaves it when its storage process goes away: closing, and never usable again.
      }
      return transaction.apply(this, args);
    };
  }, store);
}

async function storedShowTitles(page: Page): Promise<string[]> {
  return page.evaluate(
    () =>
      new Promise<string[]>((resolve, reject) => {
        const open = indexedDB.open('spoken-margins');
        open.onerror = () => reject(open.error);
        open.onsuccess = () => {
          const request = open.result.transaction('shows').objectStore('shows').getAll();
          request.onsuccess = () => resolve((request.result as Array<{ title: string }>).map((s) => s.title));
          request.onerror = () => reject(request.error);
        };
      }),
  );
}

test('#5648: a share link still lands when Safari has dropped the storage connection, with no "wasn’t saved" card', async ({ page }, info) => {
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await dropConnectionBeforeFirstWrite(page, 'shows');
  await page.goto(LINK);

  const arrival = page.getByTestId('arrival');
  await expect(arrival.getByRole('heading', { name: EPISODE })).toBeVisible();
  // The friend's tap stores the episode and its Margins: the first write is the "Shared by" holder show.
  await arrival.getByRole('button', { name: 'Start from the beginning' }).click();
  // Before #5648 the tap landed on the Library under stacked "wasn’t saved" cards: the shot shows whichever came.
  await expect(page.getByRole('dialog', { name: EPISODE }).or(page.getByRole('alert'))).toBeVisible();
  await shot(page, info, '5648-after-tap');
  await expect(page.getByRole('dialog', { name: EPISODE })).toBeVisible();
  await expect.poll(() => page.evaluate(() => (window as unknown as { __dropped: number }).__dropped)).toBe(1);
  await expect.poll(() => storedShowTitles(page)).toContain('Shared by Web fixture');
  await expect(page.getByText(/wasn’t saved|wouldn’t store/)).toHaveCount(0);

  // Kept: the app opened on its own (no link) lists the friend's episode in the Library.
  await page.goto(`${STUB}/#library`);
  await expect(page.getByText(EPISODE).first()).toBeVisible();
  await expect(page.getByText(/wasn’t saved|wouldn’t store/)).toHaveCount(0);
});

test('#5648: when storage stays gone, a friend sees one card that says to reload, not a stack of cards', async ({ page }, info) => {
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await dropConnectionBeforeFirstWrite(page, 'shows');
  await page.goto(LINK);
  const arrival = page.getByTestId('arrival');
  await expect(arrival.getByRole('heading', { name: EPISODE })).toBeVisible();
  await page.evaluate(() => {
    (window as unknown as { __dropEvery: boolean }).__dropEvery = true;
  });
  await arrival.getByRole('button', { name: 'Start from the beginning' }).click();

  const alert = page.getByRole('alert');
  await expect(alert).toContainText('Following Shared by Web fixture wasn’t saved.');
  // Your place and a setting fail after it: they join the same card, which keeps naming what the friend asked for.
  await expect(alert).toContainText(/other things? (wasn|weren)’t saved either/, { timeout: 10_000 });
  await expect(alert.locator('.toast-problem')).toHaveCount(1);
  await expect(alert).toContainText('Reload the page, then try again.');
  await expect(alert, 'a friend with no Margins of their own is not told to back them up').not.toContainText('back up');
  await shot(page, info, '5648-storage-gone-one-card');
});
