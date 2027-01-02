// A file that comes from outside the app is shown first and added only after a tap, and only Restore a backup in Settings
// opens a file as the listener's own. Runs the built app and its real service worker.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page } from '@playwright/test';
import { episode, show, writtenMargins } from '../src/packet/fixtures.ts';
import { writePacket } from '../src/packet/write.ts';
import { writeZip } from '../src/packet/zip.ts';
import { serveAudio, serveFixtures, shot } from './fixtures.ts';

const fixture = (name: string) => new Uint8Array(readFileSync(fileURLToPath(new URL(`../../Contracts/fixtures/web-packets/${name}`, import.meta.url))));
/** Two written Margins on an episode, with no sender, as a backup writes the listener's own. */
const unsigned = async () => (await writePacket(episode, writtenMargins(), { show })).bytes;
const WORDS = 'A written Margin from the web, 1:05 in.';
const ELSEWHERE = 'http://elsewhere.test';

test.beforeEach(async ({ page }, info) => {
  test.skip(info.project.name !== 'phone', 'These journeys run at phone size (390×844).');
  await serveFixtures(page);
});

async function tab(page: Page, name: string) {
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name }).click();
}

/** The stored Margins' words and authors. */
const stored = (page: Page) =>
  page.evaluate(async () => {
    const names = await indexedDB.databases();
    const out: Array<{ text?: string; author?: string }> = [];
    for (const { name } of names) {
      const db = await new Promise<IDBDatabase>((resolve, reject) => {
        const request = indexedDB.open(name!);
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error);
      });
      if (db.objectStoreNames.contains('margins')) {
        const rows = await new Promise<Array<{ text?: string; author?: string }>>((resolve, reject) => {
          const request = db.transaction('margins').objectStore('margins').getAll();
          request.onsuccess = () => resolve(request.result);
          request.onerror = () => reject(request.error);
        });
        out.push(...rows.map(({ text, author }) => ({ ...(text !== undefined && { text }), ...(author !== undefined && { author }) })));
      }
      db.close();
    }
    return out;
  });

const zipped = async () => Buffer.from(await writeZip([{ path: 'Episode-1.spokenmargins', data: await unsigned(), deflate: false }]));

test.describe('handed over by the system', () => {
  test.use({ serviceWorkers: 'allow' });

  /** Posts a file to the app's share target with a form, as a share arrives: from outside the app. */
  async function handOver(page: Page, name: string, bytes: Uint8Array, type = 'application/octet-stream') {
    await page.goto('./');
    await page.evaluate(() => navigator.serviceWorker.ready);
    await page.reload();
    await expect.poll(() => page.evaluate(() => Boolean(navigator.serviceWorker.controller))).toBe(true);
    const action = new URL('./share-target', page.url()).href;
    await page.route(`${ELSEWHERE}/**`, (route) =>
      route.fulfill({
        contentType: 'text/html',
        body: `<form method="post" enctype="multipart/form-data" action="${action}"><input type="file" name="packet"></form>`,
      }),
    );
    await page.goto(`${ELSEWHERE}/`);
    await page.locator('input').setInputFiles({ name, mimeType: type, buffer: Buffer.from(bytes) });
    await Promise.all([page.waitForURL((url) => url.origin === new URL(action).origin), page.evaluate(() => document.forms[0]!.submit())]);
  }

  test('a shared file is shown first: nothing is stored or fetched until Add Margins, and Don’t add keeps nothing', async ({ page }, info) => {
    const outside: string[] = [];
    await serveAudio(page, 'https://example.com/**');
    page.on('request', (request) => {
      if (new URL(request.url()).hostname === 'example.com') outside.push(request.url());
    });
    await handOver(page, 'shared.spokenmargins', await unsigned());
    const card = page.getByTestId('file-arrival');
    await expect(card.getByRole('heading', { name: 'Add 2 Margins?' })).toBeFocused();
    await expect(card).toContainText('no name given');
    await expect(card.getByRole('button', { name: 'Go to Settings' })).toHaveCount(0);
    await shot(page, info, '60-file-arrival');
    expect(await stored(page)).toEqual([]);
    expect(outside).toEqual([]);

    await card.getByRole('button', { name: 'Don’t add' }).click();
    await expect(card).toHaveCount(0);
    await expect(page.getByRole('heading', { name: 'Library' })).toBeFocused();
    await page.reload();
    await expect(page.getByRole('heading', { name: 'Library' })).toBeVisible();
    await expect(card).toHaveCount(0);
    expect(await stored(page)).toEqual([]);

    await handOver(page, 'shared.spokenmargins', await unsigned());
    await card.getByRole('button', { name: 'Add Margins' }).click();
    await expect(page.getByText(/Opened 2 Margins/)).toBeVisible();
    expect((await stored(page)).map((m) => m.author)).toEqual(['Your friend', 'Your friend']);
    // The app behind the card takes taps again.
    await page.getByRole('button', { name: 'Close Now Playing' }).click();
    await tab(page, 'Margins');
    await expect(page.getByRole('button', { name: new RegExp(WORDS) })).toBeVisible();
  });

  test('a shared .zip is never taken for the listener’s own backup; the card points to Settings', async ({ page }, info) => {
    await serveAudio(page, 'https://example.com/**');
    await handOver(page, 'Spoken-Margins-backup-2026-10-30.zip', await zipped(), 'application/zip');
    const card = page.getByTestId('file-arrival');
    await expect(card).toContainText('Is this your own backup?');
    await shot(page, info, '61-zip-arrival');
    await card.getByRole('button', { name: 'Go to Settings' }).click();
    await expect(card).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Restore a backup' })).toBeVisible();
    expect(await stored(page)).toEqual([]);
    await tab(page, 'Library');

    await handOver(page, 'Spoken-Margins-backup-2026-10-30.zip', await zipped(), 'application/zip');
    await card.getByRole('button', { name: 'Add Margins' }).click();
    await expect(page.getByText(/Opened 2 Margins/)).toBeVisible();
    expect((await stored(page)).map((m) => m.author)).toEqual(['Your friend', 'Your friend']);
  });

  test('two shared files are asked about one at a time', async ({ page }) => {
    await serveAudio(page, 'https://example.com/**');
    await handOver(page, 'shared.spokenmargins', await unsigned());
    await expect(page.getByTestId('file-arrival')).toBeVisible();
    // A second and third arrive before the page next looks.
    await page.evaluate(
      async ({ one, two }) => {
        for (const bytes of [one, two]) {
          const form = new FormData();
          form.append('packet', new File([new Uint8Array(bytes)], 'next.spokenmargins'));
          await fetch('./share-target', { method: 'POST', body: form });
        }
      },
      { one: [...(await unsigned())], two: [...fixture('web-voice.spokenmargins')] },
    );
    await page.goto('./?shared=1');
    const card = page.getByTestId('file-arrival');
    await expect(card).toHaveCount(1);
    await card.getByRole('button', { name: 'Add Margins' }).click();
    await expect.poll(async () => (await stored(page)).length).toBe(2);
    await expect(card).toHaveCount(1);
    await card.getByRole('button', { name: 'Don’t add' }).click();
    await expect(card).toHaveCount(0);
    expect(await stored(page)).toHaveLength(2);
    await page.getByRole('button', { name: 'Close Now Playing' }).click();
    await tab(page, 'Settings');
    await expect(page.getByRole('button', { name: 'Restore a backup' })).toBeVisible();
  });

  test('a waiting file is kept as plain bytes, and the worker never serves it', async ({ page }) => {
    await page.goto('./');
    await page.evaluate(() => navigator.serviceWorker.ready);
    await page.reload();
    await expect.poll(() => page.evaluate(() => Boolean(navigator.serviceWorker.controller))).toBe(true);
    const seen = await page.evaluate(async () => {
      const form = new FormData();
      form.append('packet', new File(['<p>words</p>'], 'page.spokenmargins', { type: 'text/html' }));
      await fetch('./share-target', { method: 'POST', body: form });
      const cache = await caches.open('sm-shared-files');
      const [key] = await cache.keys();
      const parked = await cache.match(key!);
      const served = await (await fetch(key!.url)).text();
      return { type: parked!.headers.get('content-type'), servesIt: served.includes('<p>words</p>') };
    });
    expect(seen).toEqual({ type: 'application/octet-stream', servesIt: false });
  });
});

test('a picked .zip is shown first; Restore a backup in Settings opens it as the listener’s own', async ({ page }, info) => {
  await serveAudio(page, 'https://example.com/**');
  const file = { name: 'Spoken-Margins-backup-2026-10-30.zip', mimeType: 'application/zip', buffer: await zipped() };
  await page.goto('./#margins');
  await page.getByTestId('margin-file').setInputFiles(file);
  const card = page.getByTestId('file-arrival');
  await expect(card).toContainText('Is this your own backup?');
  await page.keyboard.press('Escape');
  await expect(card).toHaveCount(0);
  expect(await stored(page)).toEqual([]);

  await tab(page, 'Settings');
  await page.getByRole('button', { name: 'Restore a backup' }).scrollIntoViewIfNeeded();
  await shot(page, info, '62-restore-a-backup');
  await page.getByTestId('restore-file').setInputFiles(file);
  await expect(page.getByText(/Opened 2 Margins/)).toBeVisible();
  expect((await stored(page)).map((m) => m.author)).toEqual([undefined, undefined]);
  // Opened again, and as the bare packet older one-episode backups were, it adds nothing twice and stays theirs.
  await page.getByRole('button', { name: 'Close Now Playing' }).click();
  await page.getByTestId('restore-file').setInputFiles({ name: 'Episode-1.spokenmargins', mimeType: 'application/octet-stream', buffer: Buffer.from(await unsigned()) });
  await expect(page.getByText(/Every Margin in this file is already here/)).toBeVisible();
  expect((await stored(page)).map((m) => m.author)).toEqual([undefined, undefined]);
});

test('files dropped together wait for the card, and the page behind takes taps after Go to Settings', async ({ page }) => {
  await serveAudio(page, 'https://example.com/**');
  const zip = [...(await zipped())];
  const drop = (files: Array<{ name: string; bytes: number[] }>) =>
    page.evaluate((all) => {
      const data = new DataTransfer();
      for (const { name, bytes } of all) data.items.add(new File([new Uint8Array(bytes)], name));
      document.querySelector('.app')!.dispatchEvent(new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: data }));
    }, files);
  await page.goto('./#margins');
  const card = page.getByTestId('file-arrival');

  // The second file isn't opened under the first one's card.
  await drop([{ name: 'backup.zip', bytes: zip }, { name: 'voice.spokenmargins', bytes: [...fixture('web-voice.spokenmargins')] }]);
  await expect(card).toBeVisible();
  await expect(page.locator('.now-playing')).toHaveCount(0);
  expect(await stored(page)).toEqual([]);
  await card.getByRole('button', { name: 'Don’t add' }).click();
  const close = page.getByRole('button', { name: 'Close Now Playing' });
  await expect(close).toBeVisible();
  // Now Playing keeps the page behind it out of reach.
  await expect(page.locator('main.content')).toHaveJSProperty('inert', true);

  // Two cards over Now Playing: Settings from the first, then the second closes onto a page that works.
  await drop([{ name: 'one.zip', bytes: zip }, { name: 'two.zip', bytes: zip }]);
  await card.getByRole('button', { name: 'Go to Settings' }).click();
  await expect(close).toHaveCount(0);
  await card.getByRole('button', { name: 'Don’t add' }).click();
  await expect(card).toHaveCount(0);
  await expect(page.locator('main.content')).toHaveJSProperty('inert', false);
  await page.getByRole('button', { name: 'Restore a backup' }).click({ trial: true });
  await tab(page, 'Library');
});
