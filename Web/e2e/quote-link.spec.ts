// A quote link on the web (#6376, docs/quote-links.md, Design screens 7, 8 and 10): an AI's link opens the episode
// paused at its guess with the quote card, and our server's quote route (stubbed here) says where the quote starts in
// the listener's own copy. Against the local link stub (e2e/link-stub-server.ts), whose relay origin is the stub itself,
// so `POST /api/v1/quote` is answered by a route in each test. The audio is the fixtures' generated WAV (180 s).
import { expect, test, type Page, type Route } from '@playwright/test';
import { wav } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const QUOTE_ROUTE = `${STUB}/api/v1/quote`;
const AUDIO = 'https://audio.test/grid/episode-12.mp3';
const QUOTE = 'nobody expected the batteries to carry texas that winter the grid operators had written them off';
const fragment = (episode = AUDIO) =>
  `episode=${encodeURIComponent(episode)}&at=1:00&quote=${QUOTE.replace(/ /g, '+')}` +
  '&note=The+turn+the+whole+episode+builds+to.&by=Claude&at2=2:30&note2=Where+the+guest+disagrees+with+her+own+2019+paper.+See+https://example.com/paper';
const LINK = `${STUB}/q#${fragment()}`;

test.beforeEach(async ({}, info) => {
  test.skip(info.project.name !== 'phone', 'The link stub is one server; this runs once, at a phone size.');
});

const bytes = wav(180);
/**
 * The publisher's audio, with byte ranges. `cors: false` is a show whose tracker hop sends no CORS header: the audio
 * element plays it, but the page's own `fetch` fails as a browser fails it, with a network error (a fulfilled route
 * would be read, so the fetch is aborted instead).
 */
async function serveEpisode(page: Page, cors: boolean): Promise<void> {
  await page.route('https://audio.test/**', (route) => {
    if (!cors && route.request().resourceType() === 'fetch') return route.abort('failed');
    // A copy that is gone by the time the page moves to it.
    if (route.request().url().includes('/gone/')) return route.fulfill({ status: 404, body: '' });
    const headers: Record<string, string> = { 'content-type': 'audio/wav', 'accept-ranges': 'bytes', 'access-control-allow-origin': '*' };
    const range = /bytes=(\d+)-(\d*)/.exec(route.request().headers()['range'] ?? '');
    if (!range) return route.fulfill({ status: 200, body: bytes, headers: { ...headers, 'content-length': String(bytes.length) } });
    const start = Number(range[1]);
    const end = range[2] ? Math.min(Number(range[2]), bytes.length - 1) : bytes.length - 1;
    return route.fulfill({ status: 206, body: bytes.subarray(start, end + 1), headers: { ...headers, 'content-range': `bytes ${start}-${end}/${bytes.length}` } });
  });
}

/** Answers the quote route, after `gate` resolves, and records each request's body. */
async function quoteRoute(page: Page, status: number, body: object, gate: Promise<void> = Promise.resolve()): Promise<Array<Record<string, unknown>>> {
  const asked: Array<Record<string, unknown>> = [];
  await page.route(QUOTE_ROUTE, async (route: Route) => {
    asked.push(JSON.parse(route.request().postData() ?? '{}') as Record<string, unknown>);
    await gate;
    await route.fulfill({ status, body: JSON.stringify(body), headers: { 'content-type': 'application/json' } });
  });
  return asked;
}

const audioTime = (page: Page) => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.currentTime);
const audioPaused = (page: Page) => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.paused);

test('found: the episode opens paused, the card says where the quote starts, and the cue moves there', async ({ page }) => {
  await serveEpisode(page, true);
  let release = () => undefined as void;
  const answered = new Promise<void>((resolve) => { release = resolve; });
  const asked = await quoteRoute(page, 200, { placed: true, startMs: 95_000 }, answered);

  await page.goto(LINK);
  const card = page.getByTestId('quote-card');
  await expect(card).toBeVisible();
  await expect(card.getByText('Says it’s from Claude')).toBeVisible();
  await expect(card.getByText(`“${QUOTE}”`)).toBeVisible();
  await expect(card.getByText('The turn the whole episode builds to.')).toBeVisible();
  // Finding, with no Keep yet, cued at the guess and silent.
  await expect(card.getByTestId('quote-state')).toHaveText('Finding these words…');
  await expect(card.getByRole('button', { name: 'Keep the link’s notes on this episode' })).toHaveCount(0);
  await expect.poll(() => audioTime(page)).toBeCloseTo(60, 0);
  // The address bar has the app's own address back: the link's # part doesn't linger.
  expect(new URL(page.url()).pathname).toBe('/');

  await expect.poll(() => asked.length).toBe(1);
  // The copy's address, the quote, the guess and the length; never a note.
  expect(asked[0]).toMatchObject({ url: AUDIO, quote: QUOTE, atMs: 60_000 });
  expect(JSON.stringify(asked[0])).not.toContain('turn the whole episode');
  release();

  await expect(card.getByTestId('quote-state')).toHaveText('Starts at 1:35');
  await expect.poll(() => audioTime(page)).toBeCloseTo(95, 0);
  expect(await audioPaused(page)).toBe(true);
  await expect(page.getByTestId('elapsed')).toHaveText('1:35');

  // Stops 2 to 5 list under "Link notes", an address in a note as plain text, and a diamond marks each on the bar.
  const notes = page.getByTestId('link-notes');
  await expect(notes.getByRole('heading', { name: 'Link notes' })).toBeVisible();
  await expect(notes.getByText('about 2:30')).toBeVisible();
  await expect(notes.getByText('Where the guest disagrees with her own 2019 paper. See https://example.com/paper')).toBeVisible();
  await expect(notes.getByRole('link')).toHaveCount(0);
  await expect(page.getByTestId('quote-diamonds').locator('.quote-diamond')).toHaveCount(2);

  // Keep: the card folds away, the notes stay on the episode in this browser, and Undo is offered.
  await card.getByRole('button', { name: 'Keep the link’s notes on this episode' }).click();
  await expect(card).toHaveCount(0);
  await expect(page.getByText('2 link notes kept')).toBeVisible();
  await expect(notes.getByText('1:35', { exact: true })).toBeVisible();
  await expect(notes.getByText('about 2:30')).toBeVisible();
});

test('busy: the server can’t listen now, so it opens about here and nothing moves', async ({ page }) => {
  await serveEpisode(page, true);
  const asked = await quoteRoute(page, 429, { placed: false, reason: 'busy' });
  await page.goto(LINK);
  const card = page.getByTestId('quote-card');
  await expect(card.getByTestId('quote-state')).toHaveText('About here. I couldn’t hear these words.');
  expect(asked).toHaveLength(1);
  await expect.poll(() => audioTime(page)).toBeCloseTo(60, 0);
  expect(await audioPaused(page)).toBe(true);
  // No relay offer: the server answered.
  await expect(card.getByRole('button', { name: 'Find the exact spot' })).toHaveCount(0);
  // ✕ drops the card and the link's notes; the episode stays.
  await card.getByRole('button', { name: 'Dismiss the link’s notes' }).click();
  await expect(card).toHaveCount(0);
  await expect(page.getByTestId('link-notes')).toHaveCount(0);
  await expect(page.getByTestId('audio')).toHaveAttribute('src', AUDIO);
});

test('Play before the answer stops the wait: about here, and the answer that comes later moves nothing', async ({ page }) => {
  await serveEpisode(page, true);
  let release = () => undefined as void;
  const answered = new Promise<void>((resolve) => { release = resolve; });
  await quoteRoute(page, 200, { placed: true, startMs: 95_000 }, answered);
  await page.goto(LINK);
  const card = page.getByTestId('quote-card');
  await expect(card.getByTestId('quote-state')).toHaveText('Finding these words…');
  await page.getByRole('button', { name: 'Play', exact: true }).click();
  await expect(card.getByTestId('quote-state')).toHaveText('About here. I couldn’t hear these words.');
  release();
  await expect.poll(() => audioTime(page)).toBeGreaterThan(60.2);
  expect(await audioTime(page)).toBeLessThan(90);
});

/** Opens a show whose hop the browser can't read, and says yes to the relay's consent on "Find the exact spot". */
async function findThroughTheServer(page: Page, answer: object): Promise<Array<Record<string, unknown>>> {
  await serveEpisode(page, false);
  const asked = await quoteRoute(page, 200, answer);
  await page.goto(LINK);
  const card = page.getByTestId('quote-card');
  await expect(card.getByTestId('quote-state')).toHaveText('About here. I couldn’t hear these words.');
  expect(asked).toHaveLength(0);
  await expect(page.getByRole('link', { name: 'Open in the Spoken Margins app ›' })).toHaveAttribute('href', `https://spokenmargins.com/q#${fragment()}`);
  await card.getByRole('button', { name: 'Find the exact spot' }).click();
  const consent = page.getByRole('dialog', { name: 'Read this feed through our server?' });
  await consent.getByRole('button', { name: 'Use the server' }).click();
  await expect.poll(() => asked.length).toBe(1);
  expect(asked[0]).toMatchObject({ url: AUDIO, quote: QUOTE });
  return asked;
}

// The server follows the tracker to its own copy, whose dynamic ads may differ from the browser's: the time holds only
// in that copy, so the player moves to it before the card says "Starts at".
test('a show whose hop the browser can’t read offers the relay’s consent, then moves to the server’s copy and finds the spot', async ({ page }) => {
  const final = 'https://audio.test/cdn/episode-12-final.mp3';
  await findThroughTheServer(page, { placed: true, startMs: 95_000, audioUrl: final });
  const card = page.getByTestId('quote-card');
  await expect(card.getByTestId('quote-state')).toHaveText('Starts at 1:35');
  await expect(page.getByTestId('audio')).toHaveAttribute('src', final);
  await expect.poll(() => audioTime(page)).toBeCloseTo(95, 0);
  expect(await audioPaused(page)).toBe(true);
});

test('a server time with no copy named is about here: the player’s copy may have other ads', async ({ page }) => {
  await findThroughTheServer(page, { placed: true, startMs: 95_000 });
  const card = page.getByTestId('quote-card');
  await expect(card.getByTestId('quote-state')).toHaveText('About here. I couldn’t hear these words.');
  await expect(page.getByTestId('audio')).toHaveAttribute('src', AUDIO);
  await expect.poll(() => audioTime(page)).toBeCloseTo(60, 0);
  expect(await audioPaused(page)).toBe(true);
});

test('a server copy that won’t load is about here, back on the original copy, still paused', async ({ page }) => {
  await findThroughTheServer(page, { placed: true, startMs: 95_000, audioUrl: 'https://audio.test/gone/episode-12.mp3' });
  const card = page.getByTestId('quote-card');
  await expect(card.getByTestId('quote-state')).toHaveText('About here. I couldn’t hear these words.');
  await expect(page.getByTestId('audio')).toHaveAttribute('src', AUDIO);
  await expect.poll(() => audioTime(page)).toBeCloseTo(60, 0);
  expect(await audioPaused(page)).toBe(true);
});

test('a refused link opens nothing and says why', async ({ page }) => {
  let asked = 0;
  await page.route(QUOTE_ROUTE, (route) => {
    asked += 1;
    return route.abort();
  });
  await page.goto(`${STUB}/q#at=10&note=hi&by=Claude`);
  const sheet = page.getByRole('dialog', { name: 'Couldn’t open this link' });
  await expect(sheet.getByText('This link doesn’t say which episode to open.')).toBeVisible();
  await sheet.getByRole('button', { name: 'OK' }).click();
  await expect(sheet).toHaveCount(0);
  await expect(page.getByTestId('quote-card')).toHaveCount(0);
  expect(asked).toBe(0);
});
