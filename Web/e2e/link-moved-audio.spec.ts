// An episode whose audio address moved inside the 30 days a share link lives (#6545, Design on the issue 2026-12-22). The
// friend taps Start, the old address answers 404, and the page reads the show's feed once (the one the packet names) or
// asks Apple's lookup (a link from the iPhone app with an Apple Podcasts page): a new address plays from where it was; a
// feed read whole without the episode says "The show no longer lists this episode." with Play and the scrubber faded where
// they stand; anything else is today's "can't play here". Links come from the local stub (e2e/link-stub-server.ts).
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test, type Browser, type Page } from '@playwright/test';
import { serveAudio, serveFixtures, shot, startFromBeginning } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const KEY: string = vector.keyFragment;
// vectorfeedmv's packet names its audio at https://example.com/podcast/episode-1.mp3 and its show's feed at FEED.
const LINK = `${STUB}/l/vectorfeedmv#${KEY}`;
const APPLE_LINK = `${STUB}/l/vectorapplemv#${KEY}`;
const EPISODE = 'Episode 1 (example episode)';
const APPLE_TITLE = 'People, Parks, and Policy with RFF’s Margaret Walls';
const FEED = 'https://example.com/podcast/feed.xml';
const MOVED = 'https://media.example.com/moved/episode-1.mp3';
const CANT_PLAY = 'This episode can’t play here, but you can still hear Web fixture’s Margins.';
const NOT_LISTED = 'The show no longer lists this episode.';
const HEAR = 'Hear Web fixture’s Margins';

test.beforeEach(async ({}, info) => {
  test.skip(info.project.name !== 'phone', 'The link stub is one server; this runs once, at a phone size.');
});

const rss = (items: string, closed = true) =>
  `<?xml version="1.0"?><rss version="2.0"><channel><title>Example Show</title>${items}${closed ? '</channel></rss>' : ''}`;
const thisEpisode = (url: string) =>
  `<item><title>${EPISODE}</title><guid isPermaLink="false">example-episode-guid-1</guid><pubDate>Thu, 20 Aug 2026 12:00:00 GMT</pubDate><enclosure url="${url}" type="audio/mpeg" length="1"/></item>`;
const anotherEpisode = `<item><title>Episode 2 (example episode)</title><guid>example-episode-guid-2</guid><enclosure url="https://media.example.com/2.mp3" type="audio/mpeg" length="1"/></item>`;

type Feed = string | 'refused-by-browsers' | 'missing';

/** The old address answers 404; the show's feed answers `feed`. Records the feed reads and anything sent to our server. */
async function movedPage(page: Page, feed: Feed) {
  const asked = { feed: 0, relay: 0 };
  await serveFixtures(page);
  await page.route('https://example.com/podcast/**', (route) => route.fulfill({ status: 404, body: 'Not found', headers: { 'content-type': 'text/html' } }));
  // Registered after the 404, so it answers the feed's address.
  await page.route(FEED, (route) => {
    asked.feed++;
    if (feed === 'refused-by-browsers') return route.abort('failed');
    if (feed === 'missing') return route.fulfill({ status: 404, body: 'Not found', headers: { 'access-control-allow-origin': '*' } });
    return route.fulfill({ status: 200, body: feed, headers: { 'content-type': 'application/rss+xml', 'access-control-allow-origin': '*' } });
  });
  await page.route(`${STUB}/api/v1/relay**`, (route) => {
    asked.relay++;
    return route.fulfill({ status: 503, body: '{}' });
  });
  return asked;
}

const audio = (page: Page) => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => ({ src: a.currentSrc, time: a.currentTime, error: a.error !== null }));

/** The stored episode's audio address, read from the page's own database. */
const storedAddress = (page: Page, title: string) =>
  page.evaluate(
    (wanted) =>
      new Promise<string | undefined>((resolve, reject) => {
        const open = indexedDB.open('spoken-margins');
        open.onerror = () => reject(open.error);
        open.onsuccess = () => {
          const all = open.result.transaction('episodes').objectStore('episodes').getAll();
          all.onsuccess = () => resolve((all.result as { title: string; audioUrl?: string }[]).find((e) => e.title === wanted)?.audioUrl);
          all.onerror = () => reject(all.error);
        };
      }),
    title,
  );

test('the old address answers 404 and the show’s feed names a new one: it plays, with no failure said, and is kept', async ({ page }, info) => {
  const asked = await movedPage(page, rss(anotherEpisode + thisEpisode(MOVED)));
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect.poll(async () => (await audio(page)).time, { timeout: 15_000 }).toBeGreaterThan(0.3);
  expect((await audio(page)).src).toBe(MOVED);
  await expect(playing.getByTestId('now-status')).not.toContainText('can’t play');
  await expect(page.getByText('couldn’t be loaded')).toHaveCount(0);
  await expect(page.locator('.toast-problem')).toHaveCount(0);
  expect(asked.feed).toBe(1);
  expect(asked.relay).toBe(0);
  // Once it plays, the new address is the episode's, so a reload plays it.
  await expect.poll(() => storedAddress(page, EPISODE)).toBe(MOVED);
  await shot(page, info, 'moved-audio-plays');
});

test('an Apple Podcasts link from the app: Apple’s lookup names the new address, and it plays', async ({ page }) => {
  await serveFixtures(page);
  await page.route('https://example.com/podcast/**', (route) => route.fulfill({ status: 404, body: 'Not found' }));
  const lookups: string[] = [];
  await page.route('https://itunes.apple.com/lookup**', (route) => {
    lookups.push(route.request().url());
    return route.fulfill({
      status: 200,
      body: JSON.stringify({
        resultCount: 2,
        results: [
          { wrapperType: 'track', kind: 'podcast', collectionId: 1445582279 },
          { wrapperType: 'podcastEpisode', kind: 'podcast-episode', trackId: 1000427709574, trackName: APPLE_TITLE, episodeUrl: 'https://media.example.com/apple/new-address.mp3' },
        ],
      }),
      headers: { 'access-control-allow-origin': '*', 'content-type': 'text/javascript; charset=utf-8' },
    });
  });
  await page.goto(APPLE_LINK);
  await startFromBeginning(page);
  await expect.poll(async () => (await audio(page)).time, { timeout: 15_000 }).toBeGreaterThan(0.3);
  expect((await audio(page)).src).toBe('https://media.example.com/apple/new-address.mp3');
  expect(lookups).toEqual(['https://itunes.apple.com/lookup?id=1445582279&entity=podcastEpisode&limit=200']);
  await expect(page.locator('.toast-problem')).toHaveCount(0);
});

/** Opens the link in a fresh phone-sized page with `feed`, and waits for the status line to settle on `sentence`. */
async function failedPage(browser: Browser, size: { width: number; height: number }, feed: Feed, sentence: string) {
  const context = await browser.newContext({ viewport: size, serviceWorkers: 'block', hasTouch: true, isMobile: true });
  const page = await context.newPage();
  const asked = await movedPage(page, feed);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing.getByTestId('now-status')).toContainText(sentence, { timeout: 15_000 });
  return { context, page, playing, asked };
}

const CONTROLS = ['Play', 'Back 15 seconds', 'Forward 15 seconds'];
async function frames(playing: ReturnType<Page['getByRole']>) {
  const boxes: Record<string, unknown> = {};
  for (const name of CONTROLS) boxes[name] = await playing.locator('.transport').getByRole('button', { name, exact: true }).boundingBox();
  boxes.speed = await playing.locator('.speed-button').boundingBox();
  boxes.scrubber = await playing.getByRole('slider', { name: 'Position' }).boundingBox();
  boxes.status = await playing.getByTestId('now-status').boundingBox();
  boxes.lane = await playing.getByTestId('np-lane').getByRole('button', { name: HEAR }).boundingBox();
  return boxes;
}

test('the show’s whole feed no longer lists it: the line says so, Play and the scrubber fade where they stand, the Margins still play', async ({ browser, page }, info) => {
  const size = page.viewportSize() ?? { width: 390, height: 844 };
  // Today's failure (the feed itself can't be read) is the frame every control must keep.
  const before = await failedPage(browser, size, 'missing', CANT_PLAY);
  const unplayable = await frames(before.playing);
  await expect(before.playing.getByRole('button', { name: 'Play', exact: true })).not.toHaveAttribute('aria-disabled', 'true');
  await before.context.close();

  const after = await failedPage(browser, size, rss(anotherEpisode), NOT_LISTED);
  const { playing } = after;
  await expect(playing.getByTestId('now-status')).toHaveText(`${NOT_LISTED}Get help`);
  await expect(playing.getByTestId('now-status').getByRole('link', { name: 'Get help' })).toHaveAttribute('href', 'https://spokenmargins.com/friends/#cant-hear');
  const play = playing.locator('.transport').getByRole('button', { name: 'Play', exact: true });
  await expect(play).toHaveAttribute('aria-disabled', 'true');
  for (const name of ['Back 15 seconds', 'Forward 15 seconds']) await expect(playing.locator('.transport').getByRole('button', { name, exact: true })).toHaveAttribute('aria-disabled', 'true');
  await expect(playing.locator('.speed-button')).toHaveAttribute('aria-disabled', 'true');
  await expect(playing.getByRole('slider', { name: 'Position' })).toHaveAttribute('aria-disabled', 'true');
  await expect(playing.locator('.timeline')).toHaveCSS('opacity', '0.35');
  await expect(play).toHaveCSS('opacity', '0.35');
  expect(await frames(playing)).toEqual(unplayable);
  await expect(page.locator('.toast-problem')).toHaveCount(0);
  expect(after.asked.feed).toBe(1);
  await shot(after.page, info, 'moved-audio-not-listed');

  // A tap on the faded Play does nothing: no second read, no reload.
  const requests: string[] = [];
  after.page.on('request', (r) => requests.push(r.url()));
  // Playwright waits for an aria-disabled button to be enabled: the tap is forced, as a finger would land.
  await play.click({ force: true });
  await after.page.waitForTimeout(500);
  expect(requests.filter((u) => u.startsWith('https://example.com/'))).toEqual([]);
  await expect(playing.getByTestId('now-status')).toContainText(NOT_LISTED);

  // The Margins still play without the episode, and the sentence stays after them.
  await playing.getByTestId('np-lane').getByRole('button', { name: HEAR }).click();
  await expect(playing.getByTestId('arrived-margin')).toContainText('1 of 2');
  // While they play, Play is live again and pauses them (#6545 audit); paused mid-run, it stays live to go on with them.
  const playOrPause = playing.locator('.transport .play-button');
  await expect(playOrPause).toHaveAccessibleName('Pause');
  await expect(playOrPause).not.toHaveAttribute('aria-disabled', 'true');
  await playOrPause.click();
  await expect(playOrPause).toHaveAccessibleName('Play');
  await expect(playOrPause).not.toHaveAttribute('aria-disabled', 'true');
  await playOrPause.click();
  await expect(playOrPause).toHaveAccessibleName('Pause');
  await after.context.close();
});

test('a feed cut short, or one the browser can’t read with our server not allowed, is today’s failure; Play then asks about the server', async ({ browser, page }) => {
  const size = page.viewportSize() ?? { width: 390, height: 844 };
  const cut = await failedPage(browser, size, rss(anotherEpisode, false), CANT_PLAY);
  await expect(cut.playing.getByTestId('now-status')).not.toContainText(NOT_LISTED);
  await cut.context.close();

  const refused = await failedPage(browser, size, 'refused-by-browsers', CANT_PLAY);
  const ask = refused.page.getByRole('dialog', { name: 'Read this feed through our server?' });
  // By itself the page never asks.
  await refused.page.waitForTimeout(500);
  await expect(ask).toHaveCount(0);
  expect(refused.asked.relay).toBe(0);
  // The friend's Play looks the episode up again first (Design step 5), and the read that needs our server asks: the old
  // address is not loaded again before the answer.
  const reloads: string[] = [];
  refused.page.on('request', (r) => {
    if (r.url().startsWith('https://example.com/podcast/') && r.url() !== FEED) reloads.push(r.url());
  });
  await refused.playing.locator('.transport').getByRole('button', { name: 'Play', exact: true }).click();
  await expect(ask).toBeVisible();
  expect(reloads).toEqual([]);
  // "Not now": 4b stays as it is. The sentence and the lane's button never leave, and the old address is not asked again.
  const watch = refused.page.evaluate(
    () =>
      new Promise<boolean>((resolve) => {
        let left = false;
        const check = () => {
          const status = document.querySelector('[data-testid=now-status]')?.textContent ?? '';
          if (!status.includes('can’t play here') || !document.querySelector('[data-testid=np-lane] button')) left = true;
        };
        const observer = new MutationObserver(check);
        observer.observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true });
        setTimeout(() => {
          observer.disconnect();
          resolve(left);
        }, 1500);
      }),
  );
  await ask.getByRole('button', { name: 'Not now' }).click();
  expect(await watch).toBe(false);
  await expect(refused.playing.getByTestId('now-status')).toContainText(CANT_PLAY);
  expect(reloads).toEqual([]);
  await refused.page.waitForTimeout(500);
  await expect(refused.page.locator('.toast-problem')).toHaveCount(0);
  expect(refused.asked.relay).toBe(0);
  // The friend's next tap asks the old address again, as a tap always did (Default 6: it can work after a reconnect),
  // with no second look-up and no second pop-up.
  const feedReads = refused.asked.feed;
  await refused.playing.locator('.transport').getByRole('button', { name: 'Play', exact: true }).click();
  await expect.poll(() => reloads.length).toBeGreaterThan(0);
  expect(refused.asked.feed).toBe(feedReads);
  await expect(ask).toHaveCount(0);
  await expect(refused.playing.getByTestId('now-status')).toContainText(CANT_PLAY);
  await refused.context.close();
});

test('with our server refused already (a kept "Not now"), Play’s first tap leaves 4b as it is, and the next tap reloads', async ({ browser, page }) => {
  const size = page.viewportSize() ?? { width: 390, height: 844 };
  const first = await failedPage(browser, size, 'refused-by-browsers', CANT_PLAY);
  const ask = first.page.getByRole('dialog', { name: 'Read this feed through our server?' });
  await first.playing.locator('.transport').getByRole('button', { name: 'Play', exact: true }).click();
  await ask.getByRole('button', { name: 'Not now' }).click();
  await expect(first.playing.getByTestId('now-status')).toContainText(CANT_PLAY);
  // The answer is written to the page's database before the friend comes back.
  const keptAnswer = () =>
    first.page.evaluate(
      () =>
        new Promise<unknown>((resolve, reject) => {
          const open = indexedDB.open('spoken-margins');
          open.onerror = () => reject(open.error);
          open.onsuccess = () => {
            const row = open.result.transaction('settings').objectStore('settings').get('relayAsked');
            row.onsuccess = () => resolve((row.result as { value?: unknown } | undefined)?.value);
            row.onerror = () => reject(row.error);
          };
        }),
    );
  await expect.poll(keptAnswer).toBe(true);
  // The same friend opens the link again later: the answer is kept, so the server is off with no pop-up.
  await first.page.goto(LINK);
  await startFromBeginning(first.page);
  const playing = first.page.getByRole('dialog', { name: EPISODE });
  // The old address fails again, and the look-up by itself can't use the server either.
  await expect(playing.getByTestId('now-status')).toContainText(CANT_PLAY, { timeout: 15_000 });
  const reloads: string[] = [];
  first.page.on('request', (r) => {
    if (r.url().startsWith('https://example.com/podcast/') && r.url() !== FEED) reloads.push(r.url());
  });
  const watch = first.page.evaluate(
    () =>
      new Promise<boolean>((resolve) => {
        let left = false;
        const observer = new MutationObserver(() => {
          if (!(document.querySelector('[data-testid=now-status]')?.textContent ?? '').includes('can’t play here')) left = true;
        });
        observer.observe(document.body, { subtree: true, childList: true, characterData: true });
        setTimeout(() => {
          observer.disconnect();
          resolve(left);
        }, 1500);
      }),
  );
  await playing.locator('.transport').getByRole('button', { name: 'Play', exact: true }).click();
  expect(await watch).toBe(false);
  await expect(ask).toHaveCount(0);
  expect(reloads).toEqual([]);
  // The next tap asks the old address again (Default 6).
  await playing.locator('.transport').getByRole('button', { name: 'Play', exact: true }).click();
  await expect.poll(() => reloads.length).toBeGreaterThan(0);
  await first.context.close();
});

test('a tap that reads the whole feed through our server and finds it gone: not listed, and Play’s ring stops', async ({ browser, page }) => {
  const size = page.viewportSize() ?? { width: 390, height: 844 };
  const refused = await failedPage(browser, size, 'refused-by-browsers', CANT_PLAY);
  // Our server reads the feed for the page once the friend says yes.
  await refused.page.route(`${STUB}/api/v1/relay**`, (route) =>
    route.fulfill({ status: 200, body: rss(anotherEpisode), headers: { 'content-type': 'application/rss+xml', 'access-control-allow-origin': '*' } }),
  );
  await refused.playing.locator('.transport').getByRole('button', { name: 'Play', exact: true }).click();
  const ask = refused.page.getByRole('dialog', { name: 'Read this feed through our server?' });
  await ask.getByRole('button', { name: 'Use the server' }).click();
  await expect(refused.playing.getByTestId('now-status')).toContainText(NOT_LISTED);
  const play = refused.playing.locator('.transport .play-button');
  await expect(play).toHaveAttribute('aria-disabled', 'true');
  await expect(play).not.toHaveClass(/is-loading/);
  await expect(play).not.toHaveAttribute('aria-busy', 'true');
  await refused.context.close();
});

test('a Margin tapped while the episode is looked up plays on its own, and the new address waits at its place', async ({ page }) => {
  await movedPage(page, 'missing');
  let release: () => void = () => {};
  const held = new Promise<void>((resolve) => (release = resolve));
  let feedAsked = false;
  await page.route(FEED, async (route) => {
    feedAsked = true;
    await held;
    return route.fulfill({ status: 200, body: rss(anotherEpisode + thisEpisode(MOVED)), headers: { 'content-type': 'application/rss+xml', 'access-control-allow-origin': '*' } });
  });
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect.poll(() => feedAsked).toBe(true);
  // The look-up is under way: the friend taps the Next Margin pill, and the Margin is heard now, not dropped.
  await playing.getByTestId('next-margin').click();
  await expect(playing.getByTestId('arrived-margin')).toContainText('1 of', { timeout: 10_000 });
  release();
  // The new address comes in and waits where the Margin is, without playing over it.
  await expect.poll(async () => (await audio(page)).src, { timeout: 15_000 }).toBe(MOVED);
  await expect(playing.getByTestId('now-status')).not.toContainText(CANT_PLAY);
});

test('after the switch, Pause during a Margin read aloud on its own pauses the voice and never starts the episode under it', async ({ page }) => {
  await movedPage(page, 'missing');
  let release: () => void = () => {};
  const held = new Promise<void>((resolve) => (release = resolve));
  await page.route(FEED, async (route) => {
    await held;
    return route.fulfill({ status: 200, body: rss(anotherEpisode + thisEpisode(MOVED)), headers: { 'content-type': 'application/rss+xml', 'access-control-allow-origin': '*' } });
  });
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await playing.getByTestId('next-margin').click();
  // The voice is reading (the Margin's spoken lead-in, or a written Margin) while the episode is held.
  const speakingOverHeld = () => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => window.speechSynthesis.speaking && a.paused);
  await expect.poll(speakingOverHeld, { timeout: 10_000 }).toBe(true);
  release();
  await expect.poll(async () => (await audio(page)).src, { timeout: 15_000 }).toBe(MOVED);
  expect(await speakingOverHeld()).toBe(true);
  const playOrPause = playing.locator('.transport .play-button');
  await expect(playOrPause).toHaveAccessibleName('Pause');
  await playOrPause.click();
  await expect(playOrPause).toHaveAccessibleName('Play');
  await page.waitForTimeout(300);
  expect(await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.paused)).toBe(true);
});

test('the kept copy fails part-way: the publisher’s own address carries on from the same place (#6017, #7266)', async ({ page }) => {
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await serveAudio(page, 'https://media.example.com/copy/**');
  const original = 'https://example.com/podcast/episode-1.mp3';
  const copy = 'https://media.example.com/copy/episode-1.mp3';
  // The publisher's address redirects to a copy, as an ad-inserting host does. A fulfilled route can't redirect a
  // fetch, so the page's own `fetch` is answered as a browser answers a followed redirect: 206, at the final address.
  await page.addInitScript(
    ({ original, copy }) => {
      const real = window.fetch;
      window.fetch = (input, init) => {
        if (String(input) !== original) return real(input, init);
        const response = new Response(new Uint8Array([0]), { status: 206, headers: { 'content-range': `bytes 0-0/${44 + 8000 * 180}` } });
        Object.defineProperty(response, 'url', { value: copy });
        return Promise.resolve(response);
      };
    },
    { original, copy },
  );
  await page.goto(LINK);
  await startFromBeginning(page);
  await expect.poll(async () => (await audio(page)).src, { timeout: 15_000 }).toBe(copy);
  await expect.poll(async () => (await audio(page)).time, { timeout: 15_000 }).toBeGreaterThan(0.3);
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => {
    a.currentTime = 60;
  });
  await expect.poll(async () => (await audio(page)).time).toBeGreaterThan(60.3);
  // The copy fails: the element's own error event, which is all the page is told.
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.dispatchEvent(new Event('error')));
  await expect.poll(async () => (await audio(page)).src).toBe(original);
  await expect.poll(async () => (await audio(page)).time, { timeout: 10_000 }).toBeGreaterThanOrEqual(60);
});
