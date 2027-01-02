// Offline, the installed app opens at any of its own addresses, not only the bare root: the service worker answers a
// navigation it can't fetch with the cached page whatever the query (`?shared=1` is where a shared file lands).
// Found by the 2027-01-02 test audit: with the fallback changed to match the request exactly, pwa.spec.ts stayed green,
// because its one offline reload is of the bare root.
import { expect, test } from '@playwright/test';

test.use({ serviceWorkers: 'allow' });

test.beforeEach(async ({}, info) => {
  test.skip(info.project.name !== 'phone', 'One run is enough.');
});

test('offline, the app opens at an address with a query, from the cached page', async ({ page, context }) => {
  await page.goto('./');
  await page.evaluate(() => navigator.serviceWorker.ready);
  await page.reload();
  await expect.poll(() => page.evaluate(() => Boolean(navigator.serviceWorker.controller))).toBe(true);

  await context.setOffline(true);
  await page.goto('./?source=pwa');
  await expect(page.getByRole('heading', { name: 'Library' })).toBeVisible();
  await context.setOffline(false);
});
