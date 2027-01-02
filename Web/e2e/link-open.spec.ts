// Opening share links in the web app (#3003, phase 1 of #2168), at phone size, against a local stub link server
// (e2e/link-stub-server.ts) holding the shared test vector and a fixture packet sealed under the vector's key.
// The web app is receive-only for links (owner, 2026-11-05, #3542): the last journey here fails if the page ever sends
// a POST or PUT to /api/v1/links while it shares a file and opens a link.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page, type Request } from '@playwright/test';
import { FEED_ORIGIN, seconds, serveAudio, serveFixtures, storedRows, shot, startFromBeginning } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const KEY: string = vector.keyFragment;
const FIXTURE_EPISODE = 'Episode 1 (example episode)';
const DAMAGED = 'This link is incomplete or damaged.';
const FEED = `${FEED_ORIGIN}/enclosure-only-episodes.rss`;
const EPISODE_3 = 'Episode 3: No link, GUID and audio';

test.use({ baseURL: `${STUB}/` });

test.beforeEach(async ({ page }, info) => {
  test.skip(info.project.name !== 'phone', 'The share-link journeys run at phone size (390×844).');
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
});

async function tab(page: Page, name: string) {
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name }).click();
}

/** A toast holding `text`; with `whole`, one whose words are exactly `text` (the toast's icon aside). */
function toast(page: Page, text: string | RegExp, whole = false) {
  const escaped = typeof text === 'string' ? text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') : '';
  // Problems sit in the role="alert" region with a Close button, notes in role="status" (#2980).
  const pattern = typeof text === 'string' ? new RegExp(whole ? `^\\W?${escaped}(Close)?$` : escaped) : text;
  return page.locator('[role="status"] p, [role="alert"] p').filter({ hasText: pattern });
}

const audioTime = (page: Page) => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.currentTime);

/** Every request for a link's sealed bytes. */
function linkFetches(page: Page): Request[] {
  const seen: Request[] = [];
  page.on('request', (request) => {
    if (/\/l\/[^/]+\/(packet|preview)$/.test(new URL(request.url()).pathname)) seen.push(request);
  });
  return seen;
}

async function pasteLink(page: Page, link: string) {
  await tab(page, 'Margins');
  await page.getByRole('button', { name: 'Open a link' }).click();
  await page.getByLabel('A friend’s Spoken Margins link').fill(link);
  await page.getByRole('button', { name: 'Open', exact: true }).click();
}

test('a link opens on its arrival page; Play starts the episode at the beginning, with the episode added under its sender', async ({ page }, info) => {
  const fetches = linkFetches(page);
  await page.goto(`${STUB}/l/vectorvoice01#${KEY}`);
  const arrival = page.getByTestId('arrival');
  await expect(arrival.getByText('From Web fixture')).toBeVisible();
  await expect(arrival.getByRole('heading', { name: FIXTURE_EPISODE })).toBeVisible();
  await shot(page, info, '30-link-arrival');
  // Nothing plays and nothing is stored until the friend taps Play.
  await expect(page.locator('.now-playing')).toHaveCount(0);

  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: FIXTURE_EPISODE });
  await expect(playing).toBeVisible();
  // From the beginning, not from the first Margin (it sits at 0:30): the cue counts down to it.
  await expect.poll(() => audioTime(page), { timeout: 10_000 }).toBeGreaterThan(0.3);
  expect(await audioTime(page)).toBeLessThan(10);
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await shot(page, info, '30-link-landed');

  // Two requests, for the sealed packet and the sealed preview (its introduction mark, #4784), and the key never in
  // them. The address bar no longer holds the key.
  expect(fetches.map((r) => new URL(r.url()).pathname).sort()).toEqual(['/l/vectorvoice01/packet', '/l/vectorvoice01/preview']);
  expect(fetches[0].url()).not.toContain(KEY);
  expect(page.url()).not.toContain(KEY);

  await playing.getByRole('button', { name: 'Close Now Playing' }).click();
  await tab(page, 'Following');
  await expect(page.getByRole('button', { name: /^Open Web fixture, / })).toBeVisible();
});

test('a friend is a person on Following: never checked like a feed, their Margin on their screen, back after Unfollow (#6546)', async ({ page }, info) => {
  // The refresh that took the holder for a feed read its empty address, which is the page itself.
  const selfFetches: string[] = [];
  const feedFetches: string[] = [];
  page.on('request', (request) => {
    if (request.resourceType() !== 'fetch') return;
    const url = new URL(request.url());
    if (url.origin === STUB && url.pathname === '/') selfFetches.push(request.url());
    if (url.origin === FEED_ORIGIN) feedFetches.push(request.url());
  });
  await page.goto(`${STUB}/l/vectorvoice01#${KEY}`);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: FIXTURE_EPISODE });
  await expect(playing.locator('.row-kicker').first()).toHaveText(/^From Web fixture/);
  await playing.getByRole('button', { name: 'Close Now Playing' }).click();

  await page.goto(`${STUB}/#following`);
  await page.reload();
  const row = page.getByRole('button', { name: /^Open Web fixture, .*new Margin/ });
  await expect(row).toBeVisible();
  await expect(page.getByRole('button', { name: 'Play the latest episode from Web fixture that can play' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Check for new episodes' })).toHaveCount(0);
  await expect(page.getByTestId('refresh-status')).toHaveCount(0);
  await shot(page, info, '6546-following-friend');

  await row.click();
  await expect(page.getByRole('heading', { name: 'Web fixture', level: 1 })).toBeVisible();
  await expect(page.getByText(/^\d+ Margins? on 1 episode$/)).toBeVisible();
  await expect(page.getByRole('list', { name: 'Episodes from Web fixture' })).toBeVisible();
  await expect(page.getByRole('button', { name: new RegExp(`^Play ${FIXTURE_EPISODE.replace(/[()]/g, '\\$&')}\\. Web fixture’s Margin: `) })).toBeVisible();
  await shot(page, info, '6546-friend-screen');
  await page.evaluate(() => { document.documentElement.style.fontSize = '34px'; });
  await shot(page, info, '6546-friend-screen-large');
  await page.evaluate(() => { document.documentElement.style.fontSize = ''; });

  await page.getByRole('button', { name: 'Unfollow' }).click();
  await expect(toast(page, 'Unfollowed Web fixture. What they shared stays in your Library.')).toBeVisible();
  await expect(row).toHaveCount(0);
  await pasteLink(page, `${STUB}/l/vectorvoice01#${KEY}`);
  await expect(playing).toBeVisible();
  await playing.getByRole('button', { name: 'Close Now Playing' }).click();
  await tab(page, 'Following');
  await expect(row).toHaveCount(1);
  expect(selfFetches).toEqual([]);

  // Beside a followed show the refresh button is back, and it reads that feed only.
  await page.getByRole('button', { name: 'Follow a show' }).click();
  await page.getByLabel('Name of a show or episode, or a feed link').fill(FEED);
  await page.getByRole('button', { name: 'Follow', exact: true }).click();
  await expect(page.getByRole('list', { name: 'Shows and friends you follow, newest first' }).getByRole('listitem')).toHaveCount(2);
  const before = feedFetches.length;
  await page.getByRole('button', { name: 'Check for new episodes' }).click();
  await expect.poll(() => feedFetches.length).toBeGreaterThan(before);
  await expect(page.getByTestId('refresh-status')).toHaveText('Checked just now');
  // A read of the friend's empty address would have failed and been counted here.
  await expect(page.getByText(/couldn’t be checked/)).toHaveCount(0);
  expect(selfFetches).toEqual([]);
});

test('a pasted link opens the same way, and other text is refused plainly', async ({ page }) => {
  await page.goto('./#margins');
  await pasteLink(page, 'https://example.com/podcast/episode-1');
  await expect(page.getByText('That isn’t a Spoken Margins link.', { exact: false })).toBeVisible();
  await pasteLink(page, `  ${STUB}/l/vectorvoice01#${KEY}  `);
  await expect(page.getByRole('dialog', { name: FIXTURE_EPISODE })).toBeVisible();
  await expect.poll(() => audioTime(page), { timeout: 10_000 }).toBeGreaterThanOrEqual(29.5);
});

test('Margins from a pasted introduction link are kept as from the intro (#4784, #7266)', async ({ page }) => {
  await page.goto('./#margins');
  await pasteLink(page, `${STUB}/l/introvoice01#${KEY}`);
  await expect(page.getByRole('dialog', { name: FIXTURE_EPISODE })).toBeVisible();
  await expect.poll(async () => (await storedRows<{ fromIntro?: boolean }>(page, 'margins')).map((m) => m.fromIntro === true)).toEqual([true, true]);
});

test('a pasted link that is damaged or expired says so, and a link with no key asks the server for nothing', async ({ page }, info) => {
  const fetches = linkFetches(page);
  await page.goto('./#margins');
  // The vector's own link opens under its key (byte-for-byte, as the unit tests show) but its packet is filler.
  await pasteLink(page, `${STUB}/l/AbCdEf123456#${KEY}`);
  await expect(toast(page, DAMAGED)).toBeVisible();
  await shot(page, info, '31-link-damaged');

  const wrongKey = `${KEY.slice(0, -2)}${KEY.endsWith('AA') ? 'BA' : 'AA'}`;
  await pasteLink(page, `${STUB}/l/vectorvoice01#${wrongKey}`);
  await expect(toast(page, DAMAGED, true)).toHaveCount(1);
  expect(fetches.map((r) => new URL(r.url()).pathname).sort()).toEqual([
    '/l/AbCdEf123456/packet', '/l/AbCdEf123456/preview', '/l/vectorvoice01/packet', '/l/vectorvoice01/preview',
  ]);

  await pasteLink(page, `${STUB}/l/vectorvoice01#${KEY.slice(0, 20)}`);
  await expect(toast(page, DAMAGED, true)).toHaveCount(2);
  await pasteLink(page, `${STUB}/l/vectorvoice01`);
  await expect(toast(page, DAMAGED, true)).toHaveCount(3);
  expect(fetches).toHaveLength(4); // nothing more than the two links above asked for

  await pasteLink(page, `${STUB}/l/expired00001#${KEY}`);
  await expect(page.getByText('This link has expired. Ask your friend to share it again.')).toBeVisible();
  await expect(page.getByRole('dialog')).toHaveCount(0);
});

test('the page never sends a POST or PUT to /api/v1/links, however a listener shares or opens', async ({ page }) => {
  // Every request the page makes, from any origin, with its method; a link is only ever read (GET /l/<id>/packet).
  const sent: string[] = [];
  page.on('request', (request) => sent.push(`${request.method()} ${new URL(request.url()).pathname}`));

  await page.goto('./#following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  await page.getByLabel('Name of a show or episode, or a feed link').fill(FEED);
  await page.getByRole('dialog', { name: 'Find a show or episode' }).getByRole('button', { name: 'Follow' }).click();
  await page.getByRole('button', { name: /Play the newest episode/ }).click();
  const nowPlaying = page.getByRole('dialog', { name: EPISODE_3 });
  await nowPlaying.getByRole('button', { name: 'Write a Margin' }).click();
  await nowPlaying.getByLabel(/Your Margin at/).fill('A Margin to share.');
  await nowPlaying.getByRole('button', { name: 'Save Margin' }).click();

  // The Share panel: a file is saved, and no way to make a link is offered.
  await expect(nowPlaying.getByRole('button', { name: 'Save as a file' })).toBeVisible();
  await expect(nowPlaying.getByRole('button', { name: /link/i })).toHaveCount(0);
  const download = page.waitForEvent('download');
  await nowPlaying.getByRole('button', { name: 'Save as a file' }).click();
  expect((await download).suggestedFilename()).toMatch(/\.spokenmargins$/);
  await expect(page.getByText(/Saved 1 Margin as /)).toBeVisible();

  // Opening a link, pasted: it is read, never written.
  await nowPlaying.getByRole('button', { name: 'Close Now Playing' }).click();
  await pasteLink(page, `${STUB}/l/vectorvoice01#${KEY}`);
  await expect(page.getByRole('dialog', { name: FIXTURE_EPISODE })).toBeVisible();

  expect(sent).toContain('GET /l/vectorvoice01/packet');
  const writes = sent.filter((entry) => !entry.startsWith('GET ') && !entry.startsWith('HEAD '));
  expect(writes.filter((entry) => /\/api\/v1\/links/.test(entry))).toEqual([]);
  expect(sent.filter((entry) => /\/api\/v1\/links/.test(entry))).toEqual([]);
});

test('a pasted link on a host that isn’t ours is not a Spoken Margins link, and nothing is asked of that host', async ({ page }) => {
  const asked: string[] = [];
  await page.route('https://elsewhere.test/**', (route) => {
    asked.push(route.request().url());
    return route.fulfill({ status: 404, headers: { 'access-control-allow-origin': '*' } });
  });
  await page.goto('./');
  await pasteLink(page, `https://elsewhere.test/l/0123456789abcdef0123456789abcdef#${KEY}`);
  await expect(toast(page, 'That isn’t a Spoken Margins link.')).toBeVisible();
  expect(asked).toEqual([]);
});
