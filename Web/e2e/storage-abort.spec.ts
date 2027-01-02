// A write the browser gives up on after accepting it. storage.spec.ts makes `put()` throw at once; a real browser out
// of room (or closing the database) accepts the put and then aborts the transaction, with no error on any request.
// That reaches only `tx.onabort` in src/app/store/db.ts. Found by the 2027-01-02 test audit: with that handler removed
// the write never settled, nothing told the listener, and every suite stayed green.
import { expect, test, type Page } from '@playwright/test';
import { FEED_ORIGIN, seconds, serveFixtures } from './fixtures.ts';

const FEED = `${FEED_ORIGIN}/enclosure-only-episodes.rss`;
const EPISODE_3 = 'Episode 3: No link, GUID and audio';

/** Before the app loads: a put into the store `window.__abortStore` names is accepted, then its transaction is aborted. */
async function rigAbort(page: Page) {
  await page.addInitScript(() => {
    const w = window as unknown as { __abortStore?: string };
    const put = IDBObjectStore.prototype.put;
    IDBObjectStore.prototype.put = function (this: IDBObjectStore, ...args: Parameters<IDBObjectStore['put']>) {
      const request = put.apply(this, args);
      if (w.__abortStore === this.name) {
        const tx = this.transaction;
        // After the put is queued and before the transaction can commit: an abort that is no request's error.
        request.onsuccess = () => tx.abort();
      }
      return request;
    };
  });
}

test.beforeEach(async ({ page }, info) => {
  test.skip(info.project.name !== 'phone', 'One phone-sized run is enough.');
  await serveFixtures(page);
});

test('a Margin whose write the browser aborts is named as not saved, and the words stay', async ({ page }) => {
  await rigAbort(page);
  await page.goto('./#following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  await page.getByLabel('Name of a show or episode, or a feed link').fill(FEED);
  await page.getByRole('dialog', { name: 'Find a show or episode' }).getByRole('button', { name: 'Follow' }).click();
  await page.getByRole('button', { name: /Play the newest episode/ }).click();
  const nowPlaying = page.getByRole('dialog', { name: EPISODE_3 });
  await expect.poll(async () => seconds((await page.getByTestId('elapsed').textContent()) ?? '0:00'), { timeout: 10_000 }).toBeGreaterThanOrEqual(2);

  await page.evaluate(() => {
    (window as unknown as { __abortStore?: string }).__abortStore = 'margins';
  });
  await nowPlaying.getByRole('button', { name: 'Write a Margin' }).click();
  const label = (await nowPlaying.locator('label[for="margin-text"]').textContent()) ?? '';
  const at = label.replace('Your Margin at ', '');
  await nowPlaying.getByLabel(/Your Margin at/).fill('Keep this one.');
  await nowPlaying.getByRole('button', { name: 'Save Margin' }).click();

  await expect(page.getByRole('alert')).toContainText(`Your Margin at ${at} wasn’t saved.`);
  await expect(nowPlaying.getByLabel(/Your Margin at/)).toHaveValue('Keep this one.');
  await expect(page.getByText(/Margin saved at/)).toHaveCount(0);
});
