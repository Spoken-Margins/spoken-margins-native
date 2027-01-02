// A Margin tapped on the Margins screen opens its episode at the Margin's moment ("Play from 1:00").
// Found by the 2027-01-02 test audit: with the `at` dropped from that tap (Margins.tsx), the episode opened at 0:00
// and every suite stayed green, because no journey tapped a Margin there and then read the audio's clock.
import { expect, test, type Page } from '@playwright/test';
import { FEED_ORIGIN, serveFixtures } from './fixtures.ts';

test.beforeEach(async ({ page }, info) => {
  test.skip(info.project.name !== 'phone', 'One phone-sized run is enough.');
  await serveFixtures(page);
});

/** One written Margin at 1:00 on the first stored episode, put straight into storage. */
async function marginAtOneMinute(page: Page): Promise<void> {
  await page.evaluate(
    () =>
      new Promise<void>((resolve, reject) => {
        const open = indexedDB.open('spoken-margins');
        open.onsuccess = () => {
          const read = open.result.transaction('episodes').objectStore('episodes').getAll() as IDBRequest<Array<{ id: string; audioUrl?: string }>>;
          read.onsuccess = () => {
            const episode = read.result.find((e) => e.audioUrl);
            if (!episode) return reject(new Error('no stored episode has audio'));
            const tx = open.result.transaction('margins', 'readwrite');
            tx.objectStore('margins').put({ id: 'm-at-60', episodeId: episode.id, atSeconds: 60, createdAt: '2026-11-14T10:00:00Z', text: 'The bit at one minute' });
            tx.oncomplete = () => resolve();
            tx.onerror = () => reject(tx.error);
          };
        };
        open.onerror = () => reject(open.error);
      }),
  );
}

test('a Margin tapped on the Margins screen plays its episode from the Margin’s moment', async ({ page }) => {
  await page.goto('./#following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  await page.getByLabel('Name of a show or episode, or a feed link').fill(`${FEED_ORIGIN}/enclosure-only-episodes.rss`);
  await page.getByRole('dialog', { name: 'Find a show or episode' }).getByRole('button', { name: 'Follow' }).click();
  await expect(page.getByText(/Following .*episode/)).toBeVisible();
  await marginAtOneMinute(page);
  await page.reload();
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Margins' }).click();

  await page.getByRole('button', { name: /^Play from 1:00: The bit at one minute/ }).click();
  const audio = page.getByTestId('audio');
  await expect.poll(() => audio.evaluate((a: HTMLAudioElement) => !a.paused && a.currentTime > 60.2), { timeout: 15_000 }).toBe(true);
  expect(await audio.evaluate((a: HTMLAudioElement) => a.currentTime)).toBeLessThan(80);
});
