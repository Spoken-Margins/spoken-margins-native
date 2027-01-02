// Keeping Margins when browser storage fails (#3012), at phone size: a write the browser refuses is named in a
// problem the listener can read, persistent storage is asked for after the first Margin (not on load), and
// "Back up all Margins" saves a file this web app and the iPhone app open.
import { readFileSync } from 'node:fs';
import { expect, test, type Page } from '@playwright/test';
import { packetsInBackup } from '../src/app/logic/backup.ts';
import { readPacket } from '../src/packet/read.ts';
import { FEED_ORIGIN, SHOTS_DIR, seconds, serveFixtures, shot } from './fixtures.ts';

const FEED = `${FEED_ORIGIN}/enclosure-only-episodes.rss`;
const EPISODE_3 = 'Episode 3: No link, GUID and audio';

/**
 * Before the app loads: a StorageManager that refuses to persist and counts the asks, and an IndexedDB whose put()
 * throws the browser's own QuotaExceededError for whichever store `window.__failStore` names.
 */
async function rigStorage(page: Page) {
  await page.addInitScript(() => {
    const w = window as unknown as { __persistCalls: number; __failStore?: string };
    w.__persistCalls = 0;
    Object.defineProperty(navigator, 'storage', {
      configurable: true,
      value: {
        persisted: async () => false,
        persist: async () => {
          w.__persistCalls += 1;
          return false;
        },
        estimate: async () => ({ usage: 0, quota: 0 }),
      },
    });
    const put = IDBObjectStore.prototype.put;
    IDBObjectStore.prototype.put = function (this: IDBObjectStore, ...args: Parameters<IDBObjectStore['put']>) {
      if (w.__failStore === this.name) throw new DOMException('The quota has been exceeded.', 'QuotaExceededError');
      return put.apply(this, args);
    };
  });
}

const failStore = (page: Page, store: string | undefined) =>
  page.evaluate((s) => {
    (window as unknown as { __failStore?: string }).__failStore = s;
  }, store);
const persistCalls = (page: Page) => page.evaluate(() => (window as unknown as { __persistCalls: number }).__persistCalls);

async function tab(page: Page, name: string) {
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name }).click();
}

async function followAndPlay(page: Page) {
  await page.goto('./#following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  await page.getByLabel('Name of a show or episode, or a feed link').fill(FEED);
  await page.getByRole('dialog', { name: 'Find a show or episode' }).getByRole('button', { name: 'Follow' }).click();
  await page.getByRole('button', { name: /Play the newest episode/ }).click();
  const nowPlaying = page.getByRole('dialog', { name: EPISODE_3 });
  await expect.poll(async () => seconds((await page.getByTestId('elapsed').textContent()) ?? '0:00'), { timeout: 10_000 }).toBeGreaterThanOrEqual(2);
  return nowPlaying;
}

test.beforeEach(async ({ page }, info) => {
  test.skip(info.project.name !== 'phone', 'The storage journeys run at phone size (390×844).');
  await serveFixtures(page);
});

test('a write the browser refuses is named, keeps the words, and is never a silent drop', async ({ page }, info) => {
  await rigStorage(page);
  const nowPlaying = await followAndPlay(page);
  expect(await persistCalls(page), 'nothing is asked on load').toBe(0);

  await failStore(page, 'margins');
  await nowPlaying.getByRole('button', { name: 'Write a Margin' }).click();
  const label = (await nowPlaying.locator('label[for="margin-text"]').textContent()) ?? '';
  const at = label.replace('Your Margin at ', '');
  await nowPlaying.getByLabel(/Your Margin at/).fill('Keep this one.');
  await nowPlaying.getByRole('button', { name: 'Save Margin' }).click();
  const problem = page.getByRole('alert');
  await expect(problem).toContainText(`Your Margin at ${at} wasn’t saved. This browser has run out of space for this site.`);
  await shot(page, info, '30-margin-not-saved');
  // The words are still there to save again, and nothing claims it was saved.
  await expect(nowPlaying.getByLabel(/Your Margin at/)).toHaveValue('Keep this one.');
  await expect(page.getByText(/Margin saved at/)).toHaveCount(0);
  expect(await persistCalls(page), 'a failed Margin is not a saved one').toBe(0);

  await failStore(page, undefined);
  await problem.getByRole('button', { name: 'Close' }).click();
  await nowPlaying.getByRole('button', { name: 'Save Margin' }).click();
  await expect(page.getByText(`Margin saved at ${at}.`)).toBeVisible();
  // Asked once, right after the first saved Margin.
  await expect.poll(() => persistCalls(page)).toBe(1);

  // Your place, saved on every pause: one problem for a run of failures, not one per pause.
  await failStore(page, 'positions');
  for (let i = 0; i < 3; i += 1) {
    await nowPlaying.getByRole('button', { name: 'Pause' }).click();
    await nowPlaying.getByRole('button', { name: 'Play', exact: true }).click();
  }
  await expect(page.getByRole('alert').getByText(`Your place in “${EPISODE_3}” wasn’t saved.`, { exact: false })).toHaveCount(1);
  await failStore(page, undefined);
  // It stays until closed, and how many lines it wraps to depends on the machine's fonts: it can cover the button below.
  await page.getByRole('alert').filter({ hasText: 'Your place in' }).getByRole('button', { name: 'Close' }).click();

  // A second Margin doesn't ask again.
  await nowPlaying.getByRole('button', { name: 'Write a Margin' }).click();
  await nowPlaying.getByLabel(/Your Margin at/).fill('Another.');
  await nowPlaying.getByRole('button', { name: 'Save Margin' }).click();
  await expect(nowPlaying.getByLabel(/Your Margin at/)).toHaveCount(0);
  expect(await persistCalls(page)).toBe(1);

  // The browser said no, so Settings says so, quietly, once.
  await nowPlaying.getByRole('button', { name: 'Close Now Playing' }).click();
  await tab(page, 'Settings');
  await expect(page.getByTestId('storage-note')).toHaveText(/hasn’t agreed to keep your Margins/);
  await shot(page, info, '31-settings-storage-note');
});

test('Back up all Margins saves one .zip that opens here and in a fresh browser, and says when', { tag: '@mac' }, async ({ page, browser, baseURL }, info) => {
  const nowPlaying = await followAndPlay(page);
  await nowPlaying.getByRole('button', { name: 'Write a Margin' }).click();
  await nowPlaying.getByLabel(/Your Margin at/).fill('Back me up.');
  await nowPlaying.getByRole('button', { name: 'Save Margin' }).click();
  await expect(page.getByRole('status').getByText(/Margin saved at/)).toBeVisible();
  // A voice Margin with no words of the listener's: it goes in the packet with its placeholder words (#3025).
  await nowPlaying.getByRole('button', { name: 'Record a Margin' }).click();
  await expect(nowPlaying.getByRole('status').filter({ hasText: 'Recording' })).toBeVisible();
  await page.waitForTimeout(1200);
  await nowPlaying.getByRole('button', { name: 'Stop and save' }).click();
  const placeholder = await nowPlaying.getByLabel(/Words to go with your voice Margin at/).inputValue();
  expect(placeholder).toMatch(/^Voice Margin at \d+:\d\d in “.+”, recorded \d{1,2} [A-Z][a-z]{2} \d{4}$/);
  await expect(nowPlaying.getByTestId('voice-saved')).toHaveText(/^Saved Voice Margin at/);
  await nowPlaying.getByRole('button', { name: 'Done' }).click();
  await nowPlaying.getByRole('button', { name: 'Close Now Playing' }).click();

  await tab(page, 'Settings');
  await expect(page.getByTestId('last-backup')).toHaveText('Not backed up yet.');
  const downloading = page.waitForEvent('download');
  await page.getByRole('button', { name: 'Back up all Margins' }).click();
  const download = await downloading;
  const fileName = download.suggestedFilename();
  // Always a .zip, even for one episode (#4226).
  expect(fileName).toMatch(/\.zip$/);
  const filePath = `${SHOTS_DIR}/storage-${fileName}`;
  await download.saveAs(filePath);
  await expect(page.getByRole('status')).toContainText(`Backed up 2 Margins from 1 episode as ${fileName}.`);
  await expect(page.getByTestId('last-backup')).toHaveText(/^Last backed up .+\.$/);
  await shot(page, info, '32-backed-up');

  // What's in it: the episode's packet, which the packet reader (the iPhone app's rules) opens, with the voice
  // Margin's audio and the placeholder words the listener saw.
  const inBackup = await packetsInBackup(new Uint8Array(readFileSync(filePath)));
  expect(inBackup).toHaveLength(1);
  const packet = await readPacket(inBackup[0]!.bytes);
  expect(packet.episode.title).toBe(EPISODE_3);
  expect(packet.margins.map((m) => m.text).sort()).toEqual(['Back me up.', placeholder].sort());
  expect(packet.margins.find((m) => m.text === placeholder)?.voice).toBeTruthy();

  // Opened again in the same browser, it adds nothing twice.
  await page.getByTestId('restore-file').setInputFiles(filePath);
  await expect(page.getByText(`Every Margin in this file is already here, on “${EPISODE_3}”.`)).toBeVisible();
  await page.getByRole('dialog', { name: EPISODE_3 }).getByRole('button', { name: 'Close Now Playing' }).click();
  await tab(page, 'Margins');
  await expect(page.getByRole('button', { name: /Back me up\./ })).toHaveCount(1);

  // A browser whose storage was cleared gets the Margin back from the backup.
  const fresh = await browser.newContext({ baseURL, viewport: { width: 390, height: 844 }, hasTouch: true, serviceWorkers: 'block' });
  const freshPage = await fresh.newPage();
  await serveFixtures(freshPage);
  await freshPage.goto('./#settings');
  await freshPage.getByTestId('restore-file').setInputFiles(filePath);
  await expect(freshPage.getByText(new RegExp(`Opened 2 Margins .*${EPISODE_3}`))).toBeVisible();
  await freshPage.getByRole('dialog', { name: EPISODE_3 }).getByRole('button', { name: 'Close Now Playing' }).click();
  await tab(freshPage, 'Margins');
  await expect(freshPage.getByRole('button', { name: /Back me up\./ })).toBeVisible();
  // The listener's own Margin, not a friend's (#4226): no "Your friend" on its row, and it has the star only the
  // listener's own Margins get.
  await tab(freshPage, 'Margins');
  const restored = freshPage.locator('li.margin').filter({ hasText: 'Back me up.' });
  await expect(restored).toHaveCount(1);
  await expect(restored).not.toContainText('Your friend');
  await expect(restored.getByRole('button', { name: 'Star for sharing' })).toBeVisible();
  await shot(freshPage, info, '33-restored');
  await fresh.close();
});

/** Writes a Margin in the open player. */
async function writeMargin(page: Page, words: string) {
  const nowPlaying = page.getByRole('dialog', { name: EPISODE_3 });
  await nowPlaying.getByRole('button', { name: 'Write a Margin' }).click();
  await nowPlaying.getByLabel(/Your Margin at/).fill(words);
  await nowPlaying.getByRole('button', { name: 'Save Margin' }).click();
  await expect(nowPlaying.getByLabel(/Your Margin at/)).toHaveCount(0);
}

// A tab reads the store once, when it loads (#7240): the backup must read it again at the tap.
for (const held of [1, 0]) {
  test(`a tab opened earlier, holding ${held}, backs up the Margins another tab made since, and then lists them`, async ({ page, context }, info) => {
    if (held) {
      await followAndPlay(page);
      await writeMargin(page, 'Made in this tab.');
    }
    await page.goto('./#settings');
    await page.reload();
    await expect(page.getByRole('button', { name: 'Back up all Margins' })).toBeVisible();
    await expect(page.getByText('No Margins yet.')).toHaveCount(held ? 0 : 1);

    const other = await context.newPage();
    await serveFixtures(other);
    if (held) {
      await other.goto('./#following');
      await other.getByRole('button', { name: /Play the newest episode/ }).click();
    } else {
      await followAndPlay(other);
    }
    for (const words of ['Newer tab, one.', 'Newer tab, two.', 'Newer tab, three.']) await writeMargin(other, words);

    await page.bringToFront();
    const downloaded = page.waitForEvent('download');
    await page.getByRole('button', { name: 'Back up all Margins' }).click();
    const download = await downloaded;
    await expect(page.getByText(`Backed up ${held + 3} Margins from 1 episode as ${download.suggestedFilename()}.`)).toBeVisible();
    await expect(page.getByTestId('last-backup')).toHaveText(/^Last backed up .+\.$/);
    const packets = await packetsInBackup(new Uint8Array(readFileSync(await download.path())));
    const read = await Promise.all(packets.map((p) => readPacket(p.bytes)));
    expect(read.flatMap((p) => p.margins.map((m) => m.text)).sort()).toEqual(
      [...(held ? ['Made in this tab.'] : []), 'Newer tab, one.', 'Newer tab, three.', 'Newer tab, two.'],
    );
    await shot(page, info, `36-backup-from-older-tab-${held}`);

    await tab(page, 'Margins');
    await expect(page.getByText('Newer tab, three.')).toBeVisible();
  });
}
