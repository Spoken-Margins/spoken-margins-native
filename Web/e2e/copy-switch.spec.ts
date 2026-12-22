// A podcast plays its original address at once and moves to the publisher's final copy when the lookup answers (#6017).
// That move is the page's own: it must leave alone what the listener hears. A written Margin being read aloud carries on
// and the episode resumes after it, and a Margin start the listener tapped still plays when playback reaches it.
// The lookup is held by the test (a stand-in for `fetch` answers the one-byte Range request only when released), so the
// move lands at the moment under test. Audio is the generated fixture; the e2e build silences media and speech.
import { expect, test, type Page } from '@playwright/test';
import type { Episode, Margin } from '../src/shared/model.ts';
import { writePacket } from '../src/packet/write.ts';
import { nowTab, serveFixtures, wav } from './fixtures.ts';

const ORIGINAL = 'https://media.example.com/copy-switch/original.mp3';
const FINAL = 'https://media.example.com/copy-switch/final.mp3';
const TITLE = 'The harbour pilots';

const LONG = 'Sam wrote this so the voice takes a while to read it: the pilots board each ship outside the breakwater, ' +
  'and the tide tables decide which hour they can bring a deep-draught tanker over the bar without touching the bottom.';

function episodeWith(id: string): Episode {
  return { id, showId: 'cs-show', title: TITLE, guid: `${id}-guid`, audioUrl: ORIGINAL, audioOrigin: 'podcast-enclosure', durationSeconds: 180 };
}

async function packet(episode: Episode, margins: Margin[]): Promise<{ name: string; buffer: Buffer }> {
  const written = await writePacket(episode, margins, { sender: 'Sam' });
  return { name: written.fileName, buffer: Buffer.from(written.bytes) };
}

declare global {
  interface Window {
    __smSilent: { spoken: string[]; speechCalls: string[] };
    __csReleasePin?: () => void;
    __csPinAsked?: boolean;
  }
}

/** Holds the player's one-byte lookup of the episode until `releasePin`, then answers that it moved to FINAL. */
async function holdPin(page: Page): Promise<void> {
  const totalBytes = wav(180).length;
  await page.addInitScript(({ original, final, total }) => {
    const realFetch = window.fetch.bind(window);
    let release: () => void = () => undefined;
    const released = new Promise<void>((resolve) => { release = resolve; });
    window.__csReleasePin = () => release();
    window.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url;
      const range = new Headers(init?.headers).get('range');
      if (url === original && range === 'bytes=0-0') {
        window.__csPinAsked = true;
        await released;
        const answer = new Response(new Uint8Array(1), { status: 206, headers: { 'content-range': `bytes 0-0/${total}` } });
        Object.defineProperty(answer, 'url', { value: final });
        return answer;
      }
      return realFetch(input, init);
    };
  }, { original: ORIGINAL, final: FINAL, total: totalBytes });
}

const spoken = (page: Page) => page.evaluate(() => window.__smSilent.spoken.filter((text) => text.trim() !== ''));
const speechCalls = (page: Page) => page.evaluate(() => [...window.__smSilent.speechCalls]);
const audioState = (page: Page) => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => ({ paused: a.paused, t: a.currentTime, src: a.currentSrc || a.src }));

/**
 * The test's own clock (#6568): the episode plays at FAST_RATE, so a start's 20 s lead-in takes 5 s, not 20 s of real
 * playback, which a hosted Mac's slow media clock stretched past the ceiling. A speed change is not a seek, so it
 * leaves a tapped start as the listener left it; seeking near the Margin would drop the start, as a listener's would.
 * At 4x a `timeupdate` (about 4 a second) steps 1 s of media, inside the start's 3 s grace (PENDING_GRACE_SECONDS).
 */
const FAST_RATE = 4;
const fastForward = (page: Page) =>
  page.getByTestId('audio').evaluate((a: HTMLAudioElement, rate) => {
    a.defaultPlaybackRate = rate;
    a.playbackRate = rate;
  }, FAST_RATE);

async function openFile(page: Page, file: { name: string; buffer: Buffer }) {
  await page.goto('./');
  const choosing = page.waitForEvent('filechooser');
  await page.getByRole('button', { name: /Open a Margin file/ }).click();
  await (await choosing).setFiles(file);
  const nowPlaying = page.getByRole('dialog', { name: TITLE });
  await expect(nowPlaying).toBeVisible();
  return nowPlaying;
}

test.beforeEach(async ({ page }, info) => {
  test.skip(info.project.name !== 'phone', 'One browser is enough: the move is the page’s own, the same in every project.');
  await serveFixtures(page);
  await holdPin(page);
});

test('moving to the final copy while a written Margin is read aloud lets the reading finish and the episode carry on', async ({ page }) => {
  const episode = episodeWith('cs-reading');
  const nowPlaying = await openFile(page, await packet(episode, [{ id: 'w', episodeId: episode.id, atSeconds: 3, createdAt: '2026-12-18T10:00:00Z', text: LONG }]));
  await nowTab(page);
  const offer = nowPlaying.getByRole('button', { name: /Play from the first Margin/ });
  const started = nowPlaying.getByRole('button', { name: 'Pause' }).or(nowPlaying.getByTestId('arrived-margin'));
  await expect(offer.or(started).first()).toBeVisible({ timeout: 15_000 });
  if (await offer.isVisible()) await offer.click();
  await expect.poll(() => page.evaluate(() => window.__csPinAsked === true)).toBe(true);

  // The voice reads Sam's Margin with the episode held; then the publisher's answer lands.
  const speakingOverHeld = () => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => window.speechSynthesis.speaking && a.paused);
  await expect.poll(speakingOverHeld, { timeout: 15_000 }).toBe(true);
  const callsBefore = (await speechCalls(page)).length;
  await page.evaluate(() => window.__csReleasePin?.());
  await expect.poll(async () => (await audioState(page)).src, { timeout: 5_000 }).toBe(FINAL);

  // The reading was not cut off, and after it the episode plays on, from the final copy.
  expect((await speechCalls(page)).slice(callsBefore)).not.toContain('cancel');
  await expect.poll(async () => (await audioState(page)).paused, { timeout: 10_000 }).toBe(false);
  expect((await speechCalls(page)).slice(callsBefore)).not.toContain('cancel');
  expect((await audioState(page)).src).toBe(FINAL);
});

test('a Margin start tapped before the final copy arrives still plays when playback reaches it, with Autoplay off', async ({ page }) => {
  test.setTimeout(150_000);
  const episode = episodeWith('cs-start');
  const file = await packet(episode, [{ id: 'm', episodeId: episode.id, atSeconds: 26, createdAt: '2026-12-18T10:00:00Z', text: 'Sam asked for this one: the bar is shallowest at low water springs.' }]);
  // First visit: Autoplay off, so the Margin plays only because the listener asks for it. The player gives up on a
  // lookup after 10 s (PIN_TIMEOUT_MS), so the start itself is tapped on a second visit, with a fresh lookup held.
  let nowPlaying = await openFile(page, file);
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.pause());
  await nowPlaying.getByRole('tab', { name: /Margins/ }).click();
  await nowPlaying.getByRole('button', { name: /^Autoplay:/ }).click();
  await nowPlaying.getByRole('menu', { name: 'Play Margins by themselves' }).getByRole('menuitemradio', { name: 'Off' }).click();
  await expect(nowPlaying.getByRole('button', { name: /^Autoplay: Off/ })).toBeVisible();

  nowPlaying = await openFile(page, file);
  await expect.poll(() => page.evaluate(() => window.__csPinAsked === true), { timeout: 5_000 }).toBe(true);
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.pause());
  const margins = nowPlaying.getByRole('tab', { name: /Margins/ });
  if ((await margins.getAttribute('aria-selected')) !== 'true') await margins.click();
  await expect(nowPlaying.getByRole('button', { name: /^Autoplay: Off/ })).toBeVisible();
  const readings = async () => (await spoken(page)).filter((text) => text.includes('low water springs')).length;
  const before = await readings();

  // The row's start lands in its lead-in (0:06) and plays on; a second later (past the start's 0.5 s landing slack) the
  // final copy arrives. The ceiling stays inside the player's 10 s lookup limit, counted from the open.
  await nowPlaying.locator('.mc-start').first().click();
  await fastForward(page);
  await expect.poll(async () => (await audioState(page)).t, { timeout: 8_000 }).toBeGreaterThan(7);
  expect((await audioState(page)).t).toBeLessThan(20);
  await page.evaluate(() => window.__csReleasePin?.());
  await expect.poll(async () => (await audioState(page)).src, { timeout: 5_000 }).toBe(FINAL);
  // The move set the listener's speed again (swapSource). The faster clock never let playback reach the Margin first.
  await fastForward(page);
  expect(await readings()).toBe(before);

  // Playback reaches 0:26 and the Margin the listener started is read, not just a tone. The 20 s lead-in plays at
  // FAST_RATE, and the wait is on the media clock, not the wall clock: a hosted Mac's media clock has run at 0.38x
  // (#6568), so the ceilings below are only ceilings.
  await expect.poll(async () => (await audioState(page)).t, { timeout: 90_000 }).toBeGreaterThan(25.5);
  await expect.poll(readings, { timeout: 15_000 }).toBe(before + 1);
});
