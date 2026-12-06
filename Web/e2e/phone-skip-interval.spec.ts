// How far Back and Forward jump (#3576): the listener picks 5, 10, 15 or 30 seconds on Settings › Listening, and the
// pick applies to Now Playing's buttons (their number and their names), to the Lock Screen's seek through the Media
// Session when the browser gives no offset, and survives a reload. Runs at iPhone size in Chrome and WebKit.
import { expect, test, type Page } from '@playwright/test';
import { FEED_ORIGIN, followAndAdd, serveFixtures } from './fixtures.ts';

const FEED = `${FEED_ORIGIN}/enclosure-only-episodes.rss`;
const SHOW = 'Spoken Margins Test Show';
const TITLE = 'Episode 3: No link, GUID and audio';

test.beforeEach(async ({ page }) => {
  await serveFixtures(page);
  // Keep the app's Media Session handlers, so the test can press the Lock Screen's seek (as journey.spec.ts does).
  await page.addInitScript(() => {
    if (!('mediaSession' in navigator)) return;
    const handlers: Record<string, MediaSessionActionHandler> = {};
    (window as unknown as { __media: typeof handlers }).__media = handlers;
    const original = navigator.mediaSession.setActionHandler.bind(navigator.mediaSession);
    navigator.mediaSession.setActionHandler = (action, handler) => {
      if (handler) handlers[action] = handler;
      original(action, handler);
    };
  });
});

async function tab(page: Page, name: string) {
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name }).click();
}

const group = (page: Page) => page.getByRole('radiogroup', { name: 'Back and Forward' });
const choice = (page: Page, n: number) => group(page).getByRole('radio', { name: `${n} seconds`, exact: true });

async function choose(page: Page, n: number) {
  // The input is visually hidden; the listener taps its drawn segment.
  await group(page).locator('label', { has: page.locator(`input[value="${n}"]`) }).click();
  await expect(choice(page, n)).toBeChecked();
}

async function follow(page: Page) {
  await tab(page, 'Following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  const sheet = page.getByRole('dialog', { name: 'Find a show or episode' });
  await sheet.getByLabel('Name of a show or episode, or a feed link').fill(FEED);
  await sheet.getByRole('button', { name: 'Follow' }).click();
  await expect(page.getByRole('heading', { name: 'Following' })).toBeVisible();
  await followAndAdd(page, SHOW, [TITLE]);
}

async function openEpisode(page: Page) {
  await tab(page, 'Library');
  await page.getByRole('list', { name: 'Episodes, newest first' }).getByRole('button', { name: new RegExp(`^(?!More for ).*${TITLE}`) }).click();
  const playing = page.getByRole('dialog', { name: TITLE });
  await expect(playing).toBeVisible();
  return playing;
}

const audioTime = (page: Page) => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.currentTime);

/** Pauses (if playing) once the audio's length is known, so each jump is measured from a still place. */
async function pauseWhenLoaded(page: Page) {
  await expect.poll(() => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.duration)).toBeGreaterThan(170);
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.pause());
}

async function scrubTo(page: Page, to: number) {
  await page.getByRole('slider', { name: 'Position' }).evaluate((el: HTMLInputElement, v) => {
    const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!;
    set.call(el, String(v));
    el.dispatchEvent(new Event('input', { bubbles: true }));
  }, to);
  await expect.poll(() => audioTime(page)).toBeCloseTo(to, 0);
}

const press = (page: Page, action: string, details: Record<string, number> = {}) =>
  page.evaluate(
    ([a, d]) => (window as unknown as { __media: Record<string, (x: unknown) => void> }).__media[a as string]?.({ action: a, ...(d as object) }),
    [action, details] as const,
  );

test('pick 10 seconds: the buttons say 10 and jump 10, the Lock Screen seeks 10, and it survives a reload', async ({ page }, info) => {
  await page.goto('./');
  await tab(page, 'Settings');
  // Listening comes first on Settings, with 15 chosen on a fresh browser.
  await expect(page.locator('.settings-section h2').first()).toHaveText('Listening');
  await expect(choice(page, 15)).toBeChecked();
  await expect(page.locator('.skip-preview')).toHaveAttribute('data-seconds', '15');
  await choose(page, 10);
  await expect(page.locator('.skip-preview')).toHaveAttribute('data-seconds', '10');

  await follow(page);
  const playing = await openEpisode(page);
  const back = playing.getByRole('button', { name: 'Back 10 seconds' });
  const forward = playing.getByRole('button', { name: 'Forward 10 seconds' });
  await expect(back).toBeVisible();
  await expect(forward).toBeVisible();
  await expect(forward.locator('text')).toHaveText('10');
  await expect(playing.getByRole('button', { name: /15 seconds/ })).toHaveCount(0);
  await pauseWhenLoaded(page);

  // Forward from 0:00 lands at 0:10; Back from 0:03 stops at 0:00.
  await scrubTo(page, 0);
  await forward.click();
  await expect.poll(() => audioTime(page)).toBeCloseTo(10, 0);
  await scrubTo(page, 3);
  await back.click();
  await expect.poll(() => audioTime(page)).toBeLessThanOrEqual(0.5);

  // The Lock Screen's seek: the chosen 10 when the browser gives no offset, the browser's own when it does. Checked in
  // Chrome: Playwright's WebKit never calls the replaced setActionHandler, so no handler can be pressed there.
  if (info.project.name !== 'phone-webkit') {
    await scrubTo(page, 40);
    await press(page, 'seekforward');
    await expect.poll(() => audioTime(page)).toBeCloseTo(50, 0);
    await press(page, 'seekbackward');
    await expect.poll(() => audioTime(page)).toBeCloseTo(40, 0);
    await press(page, 'seekforward', { seekOffset: 20 });
    await expect.poll(() => audioTime(page)).toBeCloseTo(60, 0);
  }

  // A reload keeps the pick, on Settings and on the buttons.
  await page.reload();
  await tab(page, 'Settings');
  await expect(choice(page, 10)).toBeChecked();
  const again = await openEpisode(page);
  await expect(again.getByRole('button', { name: 'Back 10 seconds' })).toBeVisible();
  await expect(again.getByRole('button', { name: 'Forward 10 seconds' })).toBeVisible();

  // 30 seconds near the end lands at the end, not past it.
  await page.getByRole('button', { name: 'Close Now Playing' }).click();
  await tab(page, 'Settings');
  await choose(page, 30);
  const last = await openEpisode(page);
  await pauseWhenLoaded(page);
  await scrubTo(page, 170);
  await last.getByRole('button', { name: 'Forward 30 seconds' }).click();
  const end = await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.duration);
  await expect.poll(() => audioTime(page)).toBeCloseTo(end, 0);
});

test('two quick picks: the last one is the one kept after a reload', async ({ page }) => {
  await page.goto('./');
  await tab(page, 'Settings');
  await expect(choice(page, 15)).toBeChecked();
  const segment = (n: number) => group(page).locator('label', { has: page.locator(`input[value="${n}"]`) });
  await segment(5).click();
  await segment(30).click();
  await expect(choice(page, 30)).toBeChecked();
  await page.reload();
  await tab(page, 'Settings');
  await expect(choice(page, 30)).toBeChecked();
  await expect(choice(page, 5)).not.toBeChecked();
});

test('a length already stored shows on Now Playing with no tap', async ({ page }) => {
  await page.goto('./');
  await follow(page);
  // Store 10 straight into the app's settings, as an earlier visit would have, then load the app afresh.
  await page.evaluate(
    () =>
      new Promise<void>((resolve, reject) => {
        const open = indexedDB.open('spoken-margins');
        open.onerror = () => reject(open.error);
        open.onsuccess = () => {
          const tx = open.result.transaction('settings', 'readwrite');
          tx.objectStore('settings').put({ key: 'skipSeconds', value: 10 });
          tx.oncomplete = () => {
            open.result.close();
            resolve();
          };
          tx.onerror = () => reject(tx.error);
        };
      }),
  );
  await page.reload();
  const playing = await openEpisode(page);
  await expect(playing.getByRole('button', { name: 'Back 10 seconds' })).toBeVisible();
  await expect(playing.getByRole('button', { name: 'Forward 10 seconds' })).toBeVisible();
});
