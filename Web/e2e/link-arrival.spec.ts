// The page a share link opens (#2168, slice 4 of #3247), against the local link stub (e2e/link-stub-server.ts), which
// holds the shared test vector's key. What a friend does: tap the link, see who sent it and what it is, tap Play,
// hear the episode, see the countdown to the sender's Margin and a Skip, and hear the Margin. Run at a laptop size,
// at a Pixel (Android Chrome's user agent, touch and screen) and at an iPhone-sized window. The network log is the
// privacy evidence: the key and the Margins' words never leave the browser.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { devices, expect, test, type BrowserContext, type Page, type Request } from '@playwright/test';
import { readPacket } from '../src/packet/read.ts';
import { listZip } from '../src/packet/zip.ts';
import { ANSWER_OFFER_MS } from '../src/app/logic/answer-prompt.ts';
import { nowTab, seconds, serveAudio, serveFixtures, shot, startFromBeginning, storedRows } from './fixtures.ts';

// The arrival's suggested start says how far in the friend's Margin is (#5801).
const START_WITH_UNHEARD = /^Start (\d+ (sec|min) in, with|with (?!this)).+ Margins?$/;

const STUB = 'http://127.0.0.1:4174';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const KEY: string = vector.keyFragment;
const LINK = `${STUB}/l/vectorvoice01#${KEY}`;
const EPISODE = 'Episode 1 (example episode)';
const WRITTEN = 'A written Margin at half a minute.';

test.beforeEach(async ({}, info) => {
  test.skip(info.project.name !== 'phone', 'These journeys open their own contexts: laptop, Android and iPhone-sized.');
});

const audioTime = (page: Page) => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.currentTime);

/**
 * Waits until every write the page has already started to the Margins store has landed. IndexedDB runs read-write
 * transactions on one store in the order they were made, so an empty read-write transaction made now finishes only after
 * the earlier ones. A test that reloads to see what was kept calls this first: a reload kills a write still in flight, and
 * the page shows the pending star at once, so the screen alone can't say the second of two quick taps has been written (#4525).
 */
const settleMarginWrites = (page: Page) =>
  page.evaluate(
    () =>
      new Promise<void>((resolve, reject) => {
        const open = indexedDB.open('spoken-margins');
        open.onerror = () => reject(open.error);
        open.onsuccess = () => {
          const tx = open.result.transaction('margins', 'readwrite');
          tx.oncomplete = () => resolve();
          tx.onerror = () => reject(tx.error);
          tx.onabort = () => reject(tx.error ?? new Error('The Margins store write was aborted.'));
        };
      }),
  );

async function friendPage(context: BrowserContext): Promise<Page> {
  const page = await context.newPage();
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  return page;
}

/** Every request the page makes, with its address, method, body and headers, to check what leaves the browser. */
function networkLog(page: Page): Request[] {
  const seen: Request[] = [];
  page.on('request', (request) => seen.push(request));
  return seen;
}

function assertNothingPlainLeft(log: Request[]): void {
  const stub = log.filter((r) => r.url().startsWith(STUB));
  // The server is asked for the sealed packet and the sealed preview (for an introduction mark, #4784), by id, with a
  // plain GET; the app's own files are the rest.
  const asked = stub.filter((r) => /\/l\/[^/]+\/(packet|preview)$/.test(new URL(r.url()).pathname));
  expect(asked.map((r) => new URL(r.url()).pathname).sort()).toEqual(['/l/vectorvoice01/packet', '/l/vectorvoice01/preview']);
  for (const request of log) {
    const where = `${request.method()} ${request.url()}`;
    expect(request.method(), where).toBe('GET');
    expect(request.postData(), where).toBeNull();
    expect(request.url(), where).not.toContain(KEY);
    expect(request.url(), where).not.toContain(KEY.slice(0, 12));
    for (const [name, value] of Object.entries(request.headers())) {
      expect(`${name}: ${value}`, where).not.toContain(KEY.slice(0, 12));
      expect(`${name}: ${value}`, where).not.toContain('half a minute');
    }
  }
}

async function journey(page: Page, info: { project: { name: string } } & Parameters<typeof shot>[1], label: string): Promise<void> {
  const log = networkLog(page);
  await page.goto(LINK);

  // 1. The link opens on who sent it, what it is, and one Play. Nothing plays yet.
  const arrival = page.getByTestId('arrival');
  await expect(arrival.getByText('From Web fixture')).toBeVisible();
  await expect(arrival.getByRole('heading', { name: EPISODE })).toBeVisible();
  await expect(arrival.getByText('2 Margins', { exact: false })).toBeVisible();
  // One of the two Margins is written, so "Margin" is explained in its second version (2026-11-02 call).
  await expect(arrival.getByText('A Margin is a note Web fixture left at a moment in this episode. You’ll hear each one there.')).toBeVisible();
  // The preview lists the Margins, each with its own start, and pins the two starts at the bottom (part of #3216).
  await expect(arrival.getByTestId('mc-row')).toHaveCount(2);
  await expect(arrival.getByRole('button', { name: 'Start with this Margin' })).toHaveCount(2);
  await expect(arrival.getByRole('button', { name: START_WITH_UNHEARD })).toBeVisible();
  // One app link, to the join guide; nobody is told to ask for an invite (2026-11-09 call, #3783).
  await expect(arrival.getByRole('link', { name: 'Get Spoken Margins for iPhone' })).toHaveAttribute('href', 'https://spokenmargins.com/join');
  await expect(arrival.getByText('for an invite', { exact: false })).toHaveCount(0);
  await expect(arrival.getByRole('link', { name: 'Report this link' })).toHaveAttribute('href', new RegExp(`/l/vectorvoice01\\?report$`));
  const play = arrival.getByRole('button', { name: 'Start from the beginning' });
  const box = await play.boundingBox();
  expect(box?.height ?? 0).toBeGreaterThanOrEqual(44);
  await shot(page, info as never, `${label}-1-arrival`);
  expect(await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.paused)).toBe(true);

  // 2. One tap on Play: the episode plays from the beginning, with the countdown and Skip on screen.
  await play.click();
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing).toBeVisible();
  // A start pressed on the arrival opens Now Playing on Now, with the whole transport and the countdown card (#5801).
  await expect(playing.getByRole('tab', { name: 'Now' })).toHaveAttribute('aria-selected', 'true');
  await nowTab(page);
  await expect.poll(() => audioTime(page), { timeout: 10_000 }).toBeGreaterThan(0.3);
  expect(await audioTime(page)).toBeLessThan(10);
  const next = playing.getByTestId('next-margin');
  await expect(next).toContainText(/Next Margin in 0:\d\d/);
  await shot(page, info as never, `${label}-2-playing`);

  // 3. Next Margin lands inside the lead-in (20 s before the Margin at 0:30); the second press goes to the Margin.
  await next.click();
  await expect.poll(() => audioTime(page), { timeout: 10_000 }).toBeGreaterThanOrEqual(9.5);
  expect(await audioTime(page)).toBeLessThan(15);
  await expect(next).toContainText(/Next Margin in 0:\d\d/);
  await shot(page, info as never, `${label}-3-lead-in`);
  // Removed with the countdown card (Cole, 2026-12-04, #5801): 3b, "Start a minute earlier" (#4171).
  await next.click();

  // 4. The Margin plays in place: its card says who and which, and the words show while the voice reads them.
  const arrived = playing.getByTestId('arrived-margin');
  await expect(arrived).toContainText('Web fixture wrote this');
  await expect(arrived).toContainText('1 of 2');
  await expect(arrived).toContainText(WRITTEN);
  await shot(page, info as never, `${label}-4-margin`);
  expect(seconds((await page.getByTestId('elapsed').textContent()) ?? '0:00')).toBeGreaterThanOrEqual(29);

  // 5. The key and the words never left the browser: one plain GET for sealed bytes, and nothing else carries them.
  assertNothingPlainLeft(log);
  expect(page.url()).not.toContain(KEY);
}

test('saving a Margin on a friend\u2019s item says what Share does with it, until the next friend Margin plays (2026-11-06)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.getByLabel(/Your Margin at/).fill('My answer.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  // The sentence is on the status line under Play now (#6682); the countdown is the lane's pill (#4092, #5801).
  const card = playing.getByTestId('now-status');
  await expect(card).toContainText('Your Margin is saved. Share sends it to Web fixture. You pick which of your Margins go.');
  // Removed with the countdown card (Cole, 2026-12-04, #5801): the countdown clock and Skip inside the card.
  await expect(playing.getByTestId('next-margin')).toContainText(/Next Margin in 0:\d\d/);
  const skipBefore = await audioTime(page);
  await playing.getByTestId('next-margin').click();
  await expect.poll(() => audioTime(page), { timeout: 10_000 }).toBeGreaterThan(skipBefore);
  // Back near the start, so the friend's Margin at 0:30 does not fire early while the rest of this test runs.
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 1; });
  // #3784: the Margin just written starts ticked, so Save is not greyed out with no reason, and saving says what to do next.
  const reply = playing.locator('.reply-back');
  await expect(reply.getByRole('checkbox', { name: /My answer\./ })).toBeChecked();
  const save = playing.getByRole('button', { name: 'Save as a file' });
  await expect(save).toBeEnabled();
  await expect(playing.getByText(/Tick at least one Margin/)).toHaveCount(0);
  await reply.getByRole('checkbox', { name: /My answer\./ }).uncheck();
  await expect(save).toBeDisabled();
  await expect(playing.getByRole('status').filter({ hasText: 'Tick at least one Margin above to send it.' })).toBeVisible();
  await expect(save).toHaveAttribute('aria-describedby', 'share-why-not');
  await reply.getByRole('checkbox', { name: /My answer\./ }).check();
  const downloading = page.waitForEvent('download');
  await save.click();
  expect((await downloading).suggestedFilename()).toMatch(/\.spokenmargins$/);
  await expect(page.getByText(/Saved 1 Margin as .*\. Send this file to Web fixture in a message\./)).toBeVisible();
  // The instruction stays on the panel after the toast is gone.
  await expect(playing.locator('#share-why-not')).toHaveText('Send this file to Web fixture in a message.');
  // Playing on to the friend's Margin (0:30) clears it. Move the clock to just before it rather than sitting through
  // half a minute of real playback, which used up the whole 45 s test budget on a slow hosted runner.
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 28; });
  await expect(playing.getByTestId('arrived-margin')).toContainText('Web fixture wrote this', { timeout: 30_000 });
  await expect(playing.getByText('Your Margin is saved.')).toHaveCount(0);
  await context.close();
});

test('the reply list has one Select all / Select none button, and none for a single row (#4093)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  const write = async (words: string) => {
    await playing.getByRole('button', { name: 'Write a Margin' }).click();
    await playing.getByLabel(/Your Margin at/).fill(words);
    await playing.getByRole('button', { name: 'Save Margin' }).click();
  };
  await write('First answer.');
  const reply = playing.locator('.reply-back');
  await expect(reply.getByRole('checkbox', { name: /First answer\./ })).toBeChecked();
  // One row is one tap either way: no button.
  await expect(reply.getByRole('button')).toHaveCount(0);
  await write('Second answer.');
  // Two rows, both ticked (made since the page opened): the button offers to untick them.
  const toggle = reply.getByRole('button', { name: 'Select none' });
  await expect(toggle).toBeVisible();
  const save = playing.getByRole('button', { name: 'Save as a file' });
  await toggle.click();
  await expect(reply.getByRole('checkbox', { checked: true })).toHaveCount(0);
  await expect(save).toBeDisabled();
  await expect(playing.getByRole('status').filter({ hasText: 'Tick at least one Margin above to send it.' })).toBeVisible();
  // Select all ticks every row again; unticking one turns the label back.
  await reply.getByRole('button', { name: 'Select all' }).click();
  await expect(reply.getByRole('checkbox', { checked: true })).toHaveCount(2);
  await expect(save).toBeEnabled();
  await reply.getByRole('checkbox', { name: /Second answer\./ }).uncheck();
  await expect(reply.getByRole('button', { name: 'Select all' })).toBeVisible();
  await context.close();
});

test('the name typed in Share goes on the file, is kept for next time, and a blank one signs nothing (#4107)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  const openShare = async () => {
    await page.goto(LINK);
    await startFromBeginning(page);
    return page.getByRole('dialog', { name: EPISODE });
  };
  const savedFile = async (playing: Page) => {
    const downloading = page.waitForEvent('download');
    await playing.getByRole('button', { name: 'Save as a file' }).click();
    return readPacket(new Uint8Array(readFileSync((await (await downloading).path()) as string)));
  };
  let playing = await openShare();
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.getByLabel(/Your Margin at/).fill('My answer.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  // The field is empty and says who it is for and where the name is kept.
  const name = playing.getByLabel('Your name (optional)');
  await expect(name).toHaveValue('');
  await expect(playing.locator('#share-name-hint')).toHaveText('So Web fixture knows who these are from. Kept in this browser.');
  await expect((await savedFile(playing)).sender).toBeUndefined();
  // Typed once, it signs the file.
  await name.fill('  Sam ');
  expect((await savedFile(playing)).sender).toBe('Sam');
  // And it is there the next time, in a fresh page of the same browser.
  await page.reload();
  playing = await openShare();
  await expect(playing.getByLabel('Your name (optional)')).toHaveValue('Sam');
  // Clearing it signs nothing again. A Margin from before this page opened starts unticked, so tick it.
  await playing.getByRole('checkbox', { name: /My answer\./ }).check();
  await playing.getByLabel('Your name (optional)').fill('');
  await playing.getByLabel('Your name (optional)').blur();
  expect((await savedFile(playing)).sender).toBeUndefined();
  await context.close();
});

test('a reply saved from a link whose show the friend does not follow names the sender’s show, not "Shared by" (#4689)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  const playing = await startFromBeginning(page).then(() => page.getByRole('dialog', { name: EPISODE }));
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.getByLabel(/Your Margin at/).fill('My answer.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  const downloading = page.waitForEvent('download');
  await playing.getByRole('button', { name: 'Save as a file' }).click();
  const saved = await readPacket(new Uint8Array(readFileSync((await (await downloading).path()) as string)));
  // The friend's page files the episode under "Shared by …"; the iPhone took that for another show beside the same guid.
  expect(saved.episode.showTitle).toBe('Example Show');
  await context.close();
});

/** The file Save as a file just wrote, read back: the Margins it carries and whether it has the reply artifact. */
async function savedPacket(page: Page, playing: Page | ReturnType<Page['getByRole']>) {
  const downloading = page.waitForEvent('download');
  await playing.getByRole('button', { name: 'Save as a file' }).click();
  const bytes = new Uint8Array(readFileSync((await (await downloading).path()) as string));
  return { read: await readPacket(bytes), paths: listZip(bytes).map((e) => e.path) };
}
const CONVERSATION = 'artifacts/margin-conversation.json';
const FRIEND_FIRST = /^packet:[0-9a-f]{64}:margin-0001$/;
const FRIEND_SECOND = /^packet:[0-9a-f]{64}:margin-0002$/;

test('a Margin written while a friend’s shows answers it: the row says so, the file carries the link, and × makes it independent (#4107, B4)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  // Nothing has played yet, so a Margin now answers nothing: no row.
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await expect(playing.locator('.reply-row')).toHaveCount(0);
  await playing.getByRole('button', { name: 'Cancel' }).click();
  // The friend's written Margin (0:30) comes up. Write a Margin while it shows.
  // The episode is playing and the countdown is up before the clock is moved, so the seek is not overwritten by the page's own resume.
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 28; });
  await expect(playing.getByTestId('arrived-margin')).toContainText('Web fixture wrote this', { timeout: 30_000 });
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  const row = playing.locator('.reply-row');
  await expect(row).toContainText(`Replying to Web fixture: “${WRITTEN}”`);
  await playing.getByLabel(/Your Margin at/).fill('Agreed, and here is why.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  // Share lists it as a reply, ticked, and nothing else is offered ticked.
  const list = playing.locator('.reply-back');
  const replyBox = list.getByRole('checkbox', { name: /Agreed, and here is why\./ });
  await expect(replyBox).toBeChecked();
  await expect(list.locator('.tag', { hasText: 'Reply' })).toHaveCount(1);
  // A second Margin made inside the window, made independent with the ×: not a reply, and not ticked beside one.
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await expect(row).toContainText('Replying to Web fixture');
  await row.getByRole('button', { name: 'Stop replying' }).click();
  await expect(row).toHaveText(/^Not a reply/);
  await expect(row.getByRole('button', { name: 'Reply to Web fixture' })).toBeVisible();
  await playing.getByLabel(/Your Margin at/).fill('A note of my own.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  await expect(list.getByRole('checkbox', { name: /A note of my own\./ })).not.toBeChecked();
  await expect(list.locator('.tag', { hasText: 'Reply' })).toHaveCount(1);
  // The file carries the one reply, linked to the friend's Margin, and the artifact that links it.
  const saved = await savedPacket(page, playing);
  expect(saved.read.margins.map((m) => m.text)).toEqual(['Agreed, and here is why.']);
  expect(saved.read.margins[0].replyToId).toMatch(FRIEND_FIRST);
  expect(saved.paths).toContain(CONVERSATION);
  // The file holds an answer, so the panel says how the listener hears that it arrived (#3902).
  await expect(playing.locator('#share-why-not')).toHaveText(
    'Send this file to Web fixture in a message. Spoken Margins can’t see when Web fixture opens it. Newer versions of the app give Web fixture a button to tell you it arrived.',
  );
  await context.close();
});

test('× before saving: the Margin is the listener’s own, the file has no reply artifact, and "Reply to" puts the link back (#4107, B4)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  // The episode is playing and the countdown is up before the clock is moved, so the seek is not overwritten by the page's own resume.
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 28; });
  await expect(playing.getByTestId('arrived-margin')).toContainText('Web fixture wrote this', { timeout: 30_000 });
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  const row = playing.locator('.reply-row');
  await row.getByRole('button', { name: 'Stop replying' }).click();
  await playing.getByLabel(/Your Margin at/).fill('Not an answer.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  // With no reply in the list, a Margin made since the page opened still starts ticked (#3784).
  await expect(playing.locator('.reply-back').getByRole('checkbox', { name: /Not an answer\./ })).toBeChecked();
  await expect(playing.locator('.reply-back .tag')).toHaveCount(0);
  const saved = await savedPacket(page, playing);
  expect(saved.read.margins.map((m) => m.text)).toEqual(['Not an answer.']);
  expect(saved.read.margins[0].replyToId).toBeUndefined();
  expect(saved.paths).not.toContain(CONVERSATION);
  // Put the link back before saving: the Margin is a reply again.
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await row.getByRole('button', { name: 'Stop replying' }).click();
  await row.getByRole('button', { name: 'Reply to Web fixture' }).click();
  await expect(row).toContainText('Replying to Web fixture');
  await playing.getByLabel(/Your Margin at/).fill('An answer after all.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  const again = await savedPacket(page, playing);
  expect(again.read.margins.map((m) => m.text)).toEqual(['An answer after all.']);
  expect(again.read.margins[0].replyToId).toMatch(FRIEND_FIRST);
  await context.close();
});

test('Record stops the friend’s clip so the microphone does not hear it, names whom it answers, and "Write it instead" keeps the reply (#4107, B4)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  // A browser that will not give the microphone: the case where "Write it instead" is offered. (The bundled Chromium
  // records WebM, which a voice Margin cannot be saved from; the saved-voice path is phone-voice-margin's.)
  await context.addInitScript(() => {
    Object.defineProperty(navigator.mediaDevices, 'getUserMedia', {
      configurable: true,
      value: () => Promise.reject(new DOMException('Permission denied', 'NotAllowedError')),
    });
  });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  // The friend's spoken Margin (2:05) is playing: the card says so, and the episode waits for the clip.
  // The episode is playing and the countdown is up before the clock is moved, so the seek is not overwritten by the page's own resume.
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 124; });
  const arrived = playing.getByTestId('arrived-margin');
  await expect(arrived).toContainText('Web fixture is speaking', { timeout: 30_000 });
  expect(await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.paused)).toBe(true);
  await playing.getByRole('button', { name: 'Record a Margin' }).click();
  // The clip is cut so the microphone does not record it: its card is gone, as if it had ended, and the Margin is still on the list.
  await expect(arrived).toHaveCount(0);
  const row = playing.locator('.reply-row');
  await expect(row).toContainText('Replying to Web fixture: “This is a web Margin, recorded for the packet test.”');
  await expect(playing.getByRole('listitem').filter({ hasText: 'This is a web Margin' })).toHaveCount(1);
  await expect(playing.getByRole('alert')).toContainText('Recording didn’t start');
  // × in the problem view is kept through "Write it instead", and so is the reply itself.
  await row.getByRole('button', { name: 'Stop replying' }).click();
  await expect(row).toHaveText(/^Not a reply/);
  await row.getByRole('button', { name: 'Reply to Web fixture' }).click();
  await expect(row).toContainText('Replying to Web fixture');
  await playing.getByRole('button', { name: 'Write it instead' }).click();
  await expect(row).toContainText('Replying to Web fixture: “This is a web Margin, recorded for the packet test.”');
  // The episode, which the clip had paused, carries on.
  await expect.poll(() => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => !a.paused), { timeout: 10_000 }).toBe(true);
  await playing.getByLabel(/Your Margin at/).fill('Typed instead.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  const saved = await savedPacket(page, playing);
  expect(saved.read.margins.map((m) => m.text)).toEqual(['Typed instead.']);
  expect(saved.read.margins[0].replyToId).toMatch(FRIEND_SECOND);
  expect(saved.paths).toContain(CONVERSATION);
  await context.close();
});

/** Opens the link, waits for the friend's written Margin (0:30) to show, and writes `words` while it does: a saved reply. */
async function saveReply(page: Page, words: string): Promise<Page> {
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  // The episode is playing and the countdown is up before the clock is moved, so the seek is not overwritten by the page's own resume.
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 28; });
  await expect(playing.getByTestId('arrived-margin')).toContainText('Web fixture wrote this', { timeout: 30_000 });
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.getByLabel(/Your Margin at/).fill(words);
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  return playing;
}

test('a saved reply says whom it answers; "Stop replying" takes it out of the file and "Reply to" puts it back (#4107, B5)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  const playing = await saveReply(page, 'Agreed, and here is why.');
  const mine = playing.locator('li.margin').filter({ hasText: 'Agreed, and here is why.' });
  await expect(mine).toContainText('Reply to Web fixture’s Margin at 0:30');
  expect(await mine.getByRole('button').first().getAttribute('aria-label')).toContain('Reply to Web fixture’s Margin at 0:30');
  expect((await savedPacket(page, playing)).read.margins[0].replyToId).toMatch(FRIEND_FIRST);
  // While a composer is open the row's button waits, so it can't change a Margin under the composer's own copy.
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await expect(mine.getByRole('button', { name: 'Stop replying' })).toBeDisabled();
  await playing.getByRole('button', { name: 'Cancel' }).click();
  // Stop replying: the row says so, and the file carries the Margin as the listener's own, with no reply artifact.
  const stop = mine.getByRole('button', { name: 'Stop replying' });
  expect((await stop.boundingBox())?.height).toBeGreaterThanOrEqual(44);
  await stop.click();
  await expect(mine).toContainText('Not a reply');
  await expect(mine).not.toContainText('Reply to Web fixture’s Margin');
  const stopped = await savedPacket(page, playing);
  expect(stopped.read.margins.map((m) => m.text)).toEqual(['Agreed, and here is why.']);
  expect(stopped.read.margins[0].replyToId).toBeUndefined();
  expect(stopped.paths).not.toContain(CONVERSATION);
  // It stays stopped after a reload (the link is kept on the stored Margin, not in the page), and the Margins tab can put it back.
  await page.reload();
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Margins' }).click();
  const inTab = page.locator('li.margin').filter({ hasText: 'Agreed, and here is why.' });
  await expect(inTab).toContainText('Not a reply');
  await inTab.getByRole('button', { name: 'Reply to Web fixture', exact: true }).click();
  await expect(inTab).toContainText('Reply to Web fixture’s Margin at 0:30');
  await expect(inTab.getByRole('button', { name: 'Stop replying' })).toBeVisible();
  await context.close();
});

test('a Margin saved after × is "Not a reply" in its row, with a way back (#4107, B5)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 28; });
  await expect(playing.getByTestId('arrived-margin')).toContainText('Web fixture wrote this', { timeout: 30_000 });
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.locator('.reply-row').getByRole('button', { name: 'Stop replying' }).click();
  await playing.getByLabel(/Your Margin at/).fill('A note of my own.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  const mine = playing.locator('li.margin').filter({ hasText: 'A note of my own.' });
  await expect(mine).toContainText('Not a reply');
  await mine.getByRole('button', { name: 'Reply to Web fixture', exact: true }).click();
  await expect(mine).toContainText('Reply to Web fixture’s Margin at 0:30');
  expect((await savedPacket(page, playing)).read.margins[0].replyToId).toMatch(FRIEND_FIRST);
  // And the Margins tab says the same.
  await playing.getByRole('button', { name: 'Close Now Playing' }).click();
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Margins' }).click();
  await expect(page.locator('li.margin').filter({ hasText: 'A note of my own.' })).toContainText('Reply to Web fixture’s Margin at 0:30');
  await expect(page.locator('li.margin').filter({ hasText: 'A note of my own.' }).getByRole('button', { name: 'Stop replying' })).toBeVisible();
  // A friend's row there stays a list to play from: no Reply button.
  await expect(page.getByRole('button', { name: /^Reply to Web fixture’s Margin at/ })).toHaveCount(0);
  await context.close();
});

test('Reply on a friend’s row opens the composer answering it with no jump back; the other Reply buttons wait (#4107, B5, #5802)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  // No microphone, so the Record composer shows its problem and offers "Write it instead", which keeps the reply.
  await context.addInitScript(() => {
    Object.defineProperty(navigator.mediaDevices, 'getUserMedia', {
      configurable: true,
      value: () => Promise.reject(new DOMException('Permission denied', 'NotAllowedError')),
    });
  });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  // Far from either Margin and not in a reply window: Record would answer nothing. The row's Reply answers the 2:05 one.
  const second = playing.getByRole('button', { name: 'Reply to Web fixture’s Margin at 2:05', exact: true });
  const first = playing.getByRole('button', { name: 'Reply to Web fixture’s Margin at 0:30', exact: true });
  await expect(first).toHaveText('Reply');
  expect((await second.boundingBox())?.height).toBeGreaterThanOrEqual(44);
  const before = await audioTime(page);
  await second.click();
  const row = playing.locator('.reply-row');
  await expect(row).toContainText('Replying to Web fixture: “This is a web Margin, recorded for the packet test.”');
  // Answering pauses where the friend is (owner, 2026-12-08): no move to 2:05, which once lost the friend's place.
  expect(await audioTime(page)).toBeLessThan(before + 3);
  expect(await audioTime(page)).toBeLessThan(100);
  // One composer at a time: the Reply buttons are greyed while it is open.
  await expect(first).toBeDisabled();
  await expect(second).toBeDisabled();
  await playing.getByRole('button', { name: 'Write it instead' }).click();
  await expect(row).toContainText('Replying to Web fixture');
  await playing.getByLabel(/Your Margin at 2:05/).fill('Answering the spoken one.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  await expect(first).toBeEnabled();
  const saved = await savedPacket(page, playing);
  expect(saved.read.margins.map((m) => m.text)).toEqual(['Answering the spoken one.']);
  expect(saved.read.margins[0].replyToId).toMatch(FRIEND_SECOND);
  expect(saved.paths).toContain(CONVERSATION);
  await context.close();
});

test('Pause while the friend’s clip is playing holds it with its card; Play carries it on, and its end clears the card (#4473, #4107)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  // The episode is playing and the countdown is up before the clock is moved, so the seek is not overwritten by the page's own resume.
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 124; });
  const arrived = playing.getByTestId('arrived-margin');
  await expect(arrived).toContainText('Web fixture is speaking', { timeout: 30_000 });
  // The friend's voice is what is sounding: the main button says Pause (#4473), and Pause holds the clip, card and all.
  const main = playing.locator('.play-button');
  await expect(main).toHaveAccessibleName('Pause');
  await main.click();
  await expect(main).toHaveAccessibleName('Play');
  await expect(arrived).toContainText('Web fixture is speaking');
  // Play carries the clip on; when it ends the card goes, so nothing is left that a later Margin could be taken to answer.
  await main.click();
  await expect(main).toHaveAccessibleName('Pause');
  await expect(arrived).toHaveCount(0, { timeout: 30_000 });
  await context.close();
});

test('a browser that refuses the share sheet: Send goes, Save as a file stays, and the listener reads the next step, not "Permission denied" (#4095)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  // Chrome on Android refuses a share that runs after the tap has gone stale; stand in for it.
  await context.addInitScript(() => {
    Object.defineProperty(navigator, 'canShare', { configurable: true, value: () => true });
    Object.defineProperty(navigator, 'share', {
      configurable: true,
      value: () => Promise.reject(Object.assign(new Error('Permission denied'), { name: 'NotAllowedError' })),
    });
  });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.getByLabel(/Your Margin at/).fill('My answer.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  await expect(playing.getByTestId('now-status')).toContainText('Your Margin is saved.');
  const send = playing.getByRole('button', { name: 'Send', exact: true });
  await expect(send).toBeEnabled();
  await send.click();
  const next = 'This browser wouldn\u2019t open its share sheet. Tap Save as a file, then send the file to Web fixture in a message.';
  await expect(playing.locator('#share-why-not')).toHaveText(next);
  await expect(page.getByText('Permission denied')).toHaveCount(0);
  await expect(page.getByText(/weren\u2019t shared/)).toHaveCount(0);
  await expect(send).toHaveCount(0);
  await expect(playing.getByRole('button', { name: 'Save as a file' })).toBeEnabled();
  await context.close();
});

// The words moved from a card on Now into the floating pill lane, and need every one of the sender's Margins heard
// (#5857): the test hears the written one at 0:30 before the spoken one at 2:05.
test('after the last Margin has been heard, the card stops saying the sender is speaking and the pill says it was the last (#3797, #5857)', async ({ browser }) => {
  test.setTimeout(90_000);
  const context = await browser.newContext({ viewport: { width: 375, height: 812 }, hasTouch: true, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.clock.install();
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  const done = playing.getByTestId('margins-done');
  // The written Margin at 0:30 is heard; its answer row comes and folds away.
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 27; });
  const answer = playing.getByRole('region', { name: 'Answer Web fixture' });
  await expect(answer).toBeVisible({ timeout: 40_000 });
  await runOutAnswerOffer(page);
  await expect(answer).toHaveCount(0);
  await expect(done).toHaveCount(0);
  // Then the spoken one at 2:05, the last.
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 124; });
  const arrived = playing.getByTestId('arrived-margin');
  await expect(arrived).toContainText('Web fixture is speaking', { timeout: 30_000 });
  await expect(arrived).toContainText('2 of 2');
  // The clip ends: nothing is speaking any more.
  await expect(arrived).toHaveCount(0, { timeout: 30_000 });
  await expect(playing.getByText('is speaking')).toHaveCount(0);
  // One ask at a time: the answer row first, then the app card, and the status waits for both.
  await expect(answer).toBeVisible();
  await expect(done).toHaveCount(0);
  await runOutAnswerOffer(page);
  await expect(answer).toHaveCount(0);
  const appCard = playing.getByRole('region', { name: APP_CARD });
  await expect(appCard).toBeVisible();
  await expect(done).toHaveCount(0);
  // Nothing on the page moves when the status arrives (#6478): the rows' buttons keep their frames.
  const rowButtons = playing.locator('.np-margins button');
  const frames = () => rowButtons.evaluateAll((els) => els.map((el) => { const r = el.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; }));
  await appCard.getByRole('button', { name: 'Not now' }).click();
  await expect(appCard).toHaveCount(0);
  const before = await frames();
  expect(before.length).toBeGreaterThan(0);
  // The status is in the pill lane, not a card on Now.
  await expect(done).toHaveText('That was Web fixture’s last Margin');
  await expect(done).toHaveAccessibleName('That was Web fixture’s last Margin. Tap to hide.');
  await expect(playing.getByTestId('now-status')).not.toContainText('last Margin');
  await expect(page.getByTestId('margins-done-said')).toHaveText('That was Web fixture’s last Margin.');
  expect(await frames()).toEqual(before);
  // A tap hides it for this episode, and focus goes to Play/Pause.
  await done.click();
  await expect(done).toHaveCount(0);
  await expect(playing.locator('.play-button')).toBeFocused();
  await expect(page.getByTestId('margins-done-said')).toHaveText('');
  await page.waitForTimeout(1500);
  await expect(done).toHaveCount(0);
  await context.close();
});

/**
 * Runs the answer offer's 8 seconds out at once (#5802). The tests below wait for the row to fold away; spent in real
 * time, those waits put the longest of them at 44.9 s of its 45 s budget on the hosted Mac, and a timed-out run with its
 * retry pushed the whole suite past its 25-minute stop (PR #6076). The page's clock is Playwright's, installed before
 * the page loads and running at real speed; only this jump moves it ahead. The audio element keeps its own time, so
 * the episode does not jump with it.
 */
async function runOutAnswerOffer(page: Page): Promise<void> {
  await page.clock.fastForward(ANSWER_OFFER_MS);
}

/** Plays the sender's spoken Margin (2:05) from just before it, and waits for its clip to end, so it is heard. */
async function hearSpokenMargin(page: Page): Promise<void> {
  const playing = page.getByRole('dialog', { name: EPISODE });
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 124; });
  const arrived = playing.getByTestId('arrived-margin');
  await expect(arrived).toContainText('Web fixture is speaking · 2 of 2', { timeout: 30_000 });
  await expect(arrived).toHaveCount(0, { timeout: 30_000 });
}

test('going back over the sender’s spoken Margin after hearing it plays it again, not just a tone (#5688)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  await hearSpokenMargin(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  // Back 15 seconds lands before 2:05 again: playing on over it sounds the sender's voice again.
  await expect.poll(() => audioTime(page), { timeout: 10_000 }).toBeGreaterThan(125.5);
  await playing.getByRole('button', { name: 'Back 15 seconds' }).click();
  expect(await audioTime(page)).toBeLessThan(125);
  // On to just before 2:05 rather than sitting through the 15 seconds again: a busy runner plays slower than the clock.
  // Still inside the stretch Back went back over, so the Margin there counts as gone back over.
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 124; });
  await expect(playing.getByTestId('arrived-margin')).toContainText('Web fixture is speaking · 2 of 2', { timeout: 30_000 });
  await context.close();
});

test('Play after the episode ended starts it again with the sender’s spoken Margin (#5688)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  await hearSpokenMargin(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  const audio = page.getByTestId('audio');
  await audio.evaluate((a: HTMLAudioElement) => { a.currentTime = 178; });
  await expect.poll(() => audio.evaluate((a: HTMLAudioElement) => a.ended), { timeout: 15_000 }).toBe(true);
  await playing.getByRole('button', { name: /^Play/ }).first().click();
  await expect.poll(() => audioTime(page), { timeout: 10_000 }).toBeLessThan(10);
  // Straight to just before 2:05 on the new listen, rather than sitting through two minutes of playback.
  await audio.evaluate((a: HTMLAudioElement) => { a.currentTime = 124; });
  await expect(playing.getByTestId('arrived-margin')).toContainText('Web fixture is speaking · 2 of 2', { timeout: 30_000 });
  await context.close();
});

test('on a laptop: the link opens on its page, Play starts the episode, Skip reaches Cole’s Margin', async ({ browser }, info) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await journey(page, info, 'laptop');
  await context.close();
});

test('on an Android phone: the same link, the same journey', async ({ browser }, info) => {
  const context = await browser.newContext({ ...devices['Pixel 7'], serviceWorkers: 'block' });
  const page = await friendPage(context);
  expect(await page.evaluate(() => navigator.userAgent)).toContain('Android');
  await journey(page, info, 'android');
  await context.close();
});

test('a link that can’t open says what happened and one thing to do, in the same words for every cause', async ({ browser }, info) => {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, hasTouch: true, serviceWorkers: 'block' });
  const page = await friendPage(context);
  const failed = page.getByTestId('arrival-failed');
  const wrongKey = `${KEY.slice(0, -2)}${KEY.endsWith('AA') ? 'BA' : 'AA'}`;
  const cases: Array<[string, string, string]> = [
    ['an expired link', `${STUB}/l/expired00001#${KEY}`, 'This link has expired.'],
    ['a link the server never made', `${STUB}/l/00000000000000000000000000000000#${KEY}`, 'This link has expired.'],
    ['links switched off', `${STUB}/l/switchedoff1#${KEY}`, 'Links are switched off for now.'],
    ['a link with its key cut off', `${STUB}/l/vectorvoice01#${KEY.slice(0, 20)}`, 'This link is cut off.'],
    ['a link with no key', `${STUB}/l/vectorvoice01`, 'This link is cut off.'],
    ['a link with the wrong key', `${STUB}/l/vectorvoice01#${wrongKey}`, 'This link is cut off.'],
    ['a file that opens under the key but is not a packet', `${STUB}/l/AbCdEf123456#${KEY}`, 'This file couldn’t be opened.'],
    ['a packet from a newer Spoken Margins', `${STUB}/l/vectornewer01#${KEY}`, 'These Margins were made by a newer Spoken Margins than this page can read.'],
  ];
  for (const [name, address, headline] of cases) {
    await page.goto(address);
    await expect(failed.getByRole('heading'), name).toContainText(headline);
    // Nothing raw, and no way to play something that didn't open.
    await expect(page.getByText(/not_found|disabled|\{"error"/), name).toHaveCount(0);
    await expect(failed.getByRole('button'), name).toHaveCount(0);
    // One tap to the friends page, at the question a link that won't open raises (#5268).
    await expect(failed.getByRole('link', { name: 'Get help' }), name).toHaveAttribute('href', /\/friends\/#wont-open$/);
  }
  // A dead link is forgotten (#5650): the card has no way into the app, so a reload must open the app instead.
  for (const id of ['expired00001', 'switchedoff1']) {
    await page.goto(`${STUB}/l/${id}#${KEY}`);
    await expect(failed, id).toBeVisible();
    // The link is no longer kept in this history entry, which is what a reload reads.
    await expect.poll(() => page.evaluate(() => history.state), { message: id }).toBeNull();
    await page.reload();
    await expect(page.getByRole('heading', { name: 'Library' }), id).toBeVisible();
    await expect(failed, id).toHaveCount(0);
  }
  // Offline: the help page can't load either, so the card offers no help link.
  await page.route(`${STUB}/l/vectorvoice01/packet`, (route) => route.abort());
  await page.goto(LINK);
  await expect(failed.getByRole('heading')).toContainText('You’re offline.');
  await expect(failed.getByRole('link', { name: 'Get help' })).toHaveCount(0);
  await page.unroute(`${STUB}/l/vectorvoice01/packet`);
  // The link page itself loads on demand, outside the offline shell (#6248): a page that can't fetch it says the same.
  await page.route('**/assets/online/Arrival-*.js', (route) => route.abort());
  await page.goto(LINK);
  await expect(failed.getByRole('heading')).toContainText('You’re offline.');
  await expect(failed).toContainText('Reconnect, then open the link again.');
  await expect(failed.getByRole('button')).toHaveCount(0);
  await page.unroute('**/assets/online/Arrival-*.js');
  // A newer packet is a version gap: sending it again gives the same result, so the page never says so (#5266).
  await page.goto(`${STUB}/l/vectornewer01#${KEY}`);
  await expect(failed).toContainText('Open your friend’s link again, so this page loads its newest version.');
  await expect(failed).toContainText('open the link in the Spoken Margins app on iPhone');
  await expect(failed).not.toContainText(/damaged|send it again|Update the app/i);
  await shot(page, info, 'link-newer-app');
  await page.goto(`${STUB}/l/switchedoff1#${KEY}`);
  await expect(failed).toContainText('Ask your friend to send the Margins as a file.');
  await expect(failed).not.toContainText('Try again');
  await shot(page, info, 'link-off');
  await context.close();
});

test('when the episode can’t load: one problem toast, one sentence, and a button that plays the sender’s Margins without it (#3356)', async ({ browser }, info) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await context.newPage();
  await serveFixtures(page);
  // The enclosure answers 404, as a dead or geo-blocked episode address does.
  await page.route('https://example.com/podcast/**', (route) => route.fulfill({ status: 404, body: 'Not found', headers: { 'content-type': 'text/html' } }));
  await page.goto(LINK);
  await startFromBeginning(page);

  const playing = page.getByRole('dialog', { name: EPISODE });
  // The sentence is the status line under Play, its button is in the dock's lane (#6682).
  const cue = playing.getByTestId('now-status');
  const lane = playing.getByTestId('np-lane');
  await expect(playing).toBeVisible();
  // The line is the one sentence: no toast beside it, however the audio element's error and the rejected play() arrive.
  await expect(cue).toContainText('This episode can’t play here');
  await expect(cue.getByRole('link', { name: 'Get help' })).toHaveAttribute('href', 'https://spokenmargins.com/friends/#cant-hear');
  await page.waitForTimeout(1500);
  await expect(page.locator('.toast-problem')).toHaveCount(0);
  await expect(page.getByText('couldn’t be loaded')).toHaveCount(0);
  await expect(page.getByText('This episode can’t play here', { exact: false })).toHaveCount(1);
  // The element really is failed, and the card says so in a sentence, with no countdown and no Skip.
  expect(await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.error !== null && a.currentTime === 0)).toBe(true);
  await expect(cue).toContainText('This episode can’t play here, but you can still hear Web fixture’s Margins.');
  await expect(playing.getByRole('button', { name: /Skip/ })).toHaveCount(0);
  await shot(page, info, 'episode-failed-offer');

  // One tap plays the Margins in order, with the episode's clock still at 0.
  await lane.getByRole('button', { name: 'Hear Web fixture’s Margins' }).click();
  const arrived = playing.getByTestId('arrived-margin');
  await expect(arrived).toContainText('Web fixture wrote this');
  await expect(arrived).toContainText('1 of 2');
  await expect(arrived).toContainText(WRITTEN);
  await shot(page, info, 'episode-failed-margin-1');
  await expect(arrived).toContainText('Web fixture is speaking', { timeout: 30_000 });
  await expect(arrived).toContainText('2 of 2');
  expect(await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.currentTime)).toBe(0);
  // When the last one ends, no countdown comes back.
  await expect(cue).toContainText('That was Web fixture’s last Margin', { timeout: 30_000 });
  await expect(playing.getByTestId('next-margin')).toHaveCount(0);
  expect(await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.currentTime)).toBe(0);
  await expect(page.locator('.toast-problem')).toHaveCount(0);
  await context.close();
});

test('when the episode can’t load and the browser refuses a clip that starts later, that Margin waits for a tap and the rest follow (#3356)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  // The first voice clip the page starts on its own is refused as iPhone Safari refuses one not started by a tap.
  await context.addInitScript(() => {
    const play = HTMLMediaElement.prototype.play;
    let refused = false;
    HTMLMediaElement.prototype.play = function (this: HTMLMediaElement) {
      // The moment of silence the player plays from a tap to ready its clip element (#4472) is not a clip.
      if (!refused && !this.hasAttribute('data-testid') && !this.src.startsWith('data:audio/wav')) {
        refused = true;
        return Promise.reject(new DOMException('refused', 'NotAllowedError'));
      }
      return play.call(this);
    };
  });
  const page = await context.newPage();
  await serveFixtures(page);
  await page.route('https://example.com/podcast/**', (route) => route.fulfill({ status: 404, body: 'Not found', headers: { 'content-type': 'text/html' } }));
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await playing.getByTestId('np-lane').getByRole('button', { name: 'Hear Web fixture’s Margins' }).click();
  const arrived = playing.getByTestId('arrived-margin');
  // The voice Margin (2 of 2) is not skipped: it stays, with a Play in the lane, until the listener taps (#6682).
  await expect(arrived).toContainText('2 of 2', { timeout: 30_000 });
  await expect(playing.getByTestId('now-status')).toContainText('Web fixture’s Margin is waiting');
  await playing.getByTestId('np-lane').getByRole('button', { name: /Play Web fixture’s Margin/ }).click();
  await expect(playing.getByTestId('now-status')).toContainText('That was Web fixture’s last Margin', { timeout: 30_000 });
  await context.close();
});

test('a double tap on Select all and on a star ends where the buttons say, not where a single tap would (#4319)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  for (const words of ['First note.', 'Second note.', 'Third note.']) {
    await playing.getByRole('button', { name: 'Write a Margin' }).click();
    await playing.getByLabel(/Your Margin at/).fill(words);
    await playing.getByRole('button', { name: 'Save Margin' }).click();
    await expect(playing.locator('li.margin').filter({ hasText: words })).toBeVisible();
  }
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 1; });
  const row = (words: string) => playing.locator('li.margin').filter({ hasText: words });
  // A star: two quick taps are two writes in order, so the star ends off.
  const star = row('Second note.').getByRole('button', { name: 'Star for sharing' });
  await star.dblclick();
  await expect(star).toHaveAttribute('aria-pressed', 'false');
  await star.click();
  await expect(star).toHaveAttribute('aria-pressed', 'true');
  await row('Third note.').getByRole('button', { name: 'Star for sharing' }).click();
  // Two of three ticked (the stars): "Select all". A double tap ticks all, then none, so none is ticked.
  const list = playing.locator('.reply-back');
  await expect(list.getByRole('checkbox', { checked: true })).toHaveCount(2);
  await list.getByRole('button', { name: 'Select all' }).dblclick();
  await expect(list.getByRole('checkbox', { checked: true })).toHaveCount(0);
  await expect(list.getByRole('button', { name: 'Select all' })).toBeVisible();
  // One tap ticks all and the label turns; a double tap then unticks and reticks, so all are ticked.
  await list.getByRole('button', { name: 'Select all' }).click();
  await expect(list.getByRole('checkbox', { checked: true })).toHaveCount(3);
  await list.getByRole('button', { name: 'Select none' }).dblclick();
  await expect(list.getByRole('checkbox', { checked: true })).toHaveCount(3);
  await expect(list.getByRole('button', { name: 'Select none' })).toBeVisible();
  // In the Margins tab after a reload: a star made above is kept, and a double tap on an unstarred Margin writes on then
  // off, so it is off in the store too (a second reload shows what was kept).
  await settleMarginWrites(page);
  await page.reload();
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Margins' }).click();
  const stored = (words: string) => page.locator('li.margin').filter({ hasText: words }).getByRole('button', { name: 'Star for sharing' });
  await expect(stored('Second note.')).toHaveAttribute('aria-pressed', 'true');
  await expect(stored('First note.')).toHaveAttribute('aria-pressed', 'false');
  await stored('First note.').dblclick();
  await expect(stored('First note.')).toHaveAttribute('aria-pressed', 'false');
  await settleMarginWrites(page); // the second tap's write, not only the button, before the reload (#4525)
  await page.reload();
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Margins' }).click();
  await expect(stored('First note.')).toHaveAttribute('aria-pressed', 'false');
  await expect(stored('Second note.')).toHaveAttribute('aria-pressed', 'true');
  await context.close();
});

test('star two of four Margins and Share starts only those ticked and writes only those; the stars stay after a reload (#4172)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  // Four Margins before the friend's first one at 0:30, so none answers it: the list is "others", and stars decide.
  for (const words of ['First note.', 'Second note.', 'Third note.', 'Fourth note.']) {
    await playing.getByRole('button', { name: 'Write a Margin' }).click();
    await playing.getByLabel(/Your Margin at/).fill(words);
    await playing.getByRole('button', { name: 'Save Margin' }).click();
    await expect(playing.locator('li.margin').filter({ hasText: words })).toBeVisible();
  }
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 1; });
  const row = (words: string) => playing.locator('li.margin').filter({ hasText: words });
  // The friend's own Margin has no star; every Margin of the listener's has one, the last control on the row.
  await expect(playing.getByRole('button', { name: 'Star for sharing' })).toHaveCount(4);
  const star = row('Second note.').getByRole('button', { name: 'Star for sharing' });
  expect((await star.boundingBox())?.height).toBeGreaterThanOrEqual(44);
  await expect(star).toHaveAttribute('aria-pressed', 'false');
  await star.click();
  await expect(star).toHaveAttribute('aria-pressed', 'true');
  await row('Fourth note.').getByRole('button', { name: 'Star for sharing' }).click();
  await expect(row('Second note.').getByRole('button', { name: /^Play from/ })).toHaveAccessibleName(/Starred/);
  // The reply list starts with the starred two ticked and the others not.
  const list = playing.locator('.reply-back');
  await expect(list.getByRole('checkbox', { checked: true })).toHaveCount(2);
  await expect(list.getByRole('checkbox', { name: /Second note\./ })).toBeChecked();
  await expect(list.getByRole('checkbox', { name: /Fourth note\./ })).toBeChecked();
  await expect(list.getByRole('checkbox', { name: /First note\./ })).not.toBeChecked();
  await expect(list.getByRole('checkbox', { name: /Third note\./ })).not.toBeChecked();
  const sent = await savedPacket(page, playing);
  expect(sent.read.margins.map((m) => m.text)).toEqual(['Second note.', 'Fourth note.']);
  // A star is not in the file at all.
  expect(JSON.stringify(sent.paths)).not.toContain('star');
  // Stars are kept with the Margin: a fresh page of the same browser still has them, and a tap clears one.
  await settleMarginWrites(page);
  await page.reload();
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Margins' }).click();
  const inTab = page.locator('li.margin').filter({ hasText: 'Second note.' });
  await expect(inTab.getByRole('button', { name: 'Star for sharing' })).toHaveAttribute('aria-pressed', 'true');
  await expect(inTab).toContainText('Starred');
  await inTab.getByRole('button', { name: 'Star for sharing' }).click();
  await expect(inTab.getByRole('button', { name: 'Star for sharing' })).toHaveAttribute('aria-pressed', 'false');
  await expect(inTab).not.toContainText('Starred');
  await context.close();
});

test('after the first reply leaves, the page offers the app once, and not again after Not now (#4671, #5802)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  const openShare = async () => {
    await page.goto(LINK);
    await startFromBeginning(page);
    return page.getByRole('dialog', { name: EPISODE });
  };
  const saveFile = async (playing: Page) => {
    const downloading = page.waitForEvent('download');
    await playing.getByRole('button', { name: 'Save as a file' }).click();
    await downloading;
  };
  let playing = await openShare();
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.getByLabel(/Your Margin at/).fill('My answer.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  const invite = playing.getByRole('region', { name: APP_CARD });
  // Not before the reply has left.
  await expect(invite).toHaveCount(0);
  await saveFile(playing);
  await expect(invite).toBeVisible();
  await expect(invite.getByRole('link', { name: 'Get the app' })).toHaveAttribute('href', 'https://spokenmargins.com/join');
  await expect(invite.getByRole('button', { name: 'See what it does' })).toBeVisible();
  await invite.getByRole('button', { name: 'Not now' }).click();
  await expect(invite).toHaveCount(0);
  // A second reply, and a fresh page of the same browser, show nothing.
  await saveFile(playing);
  await expect(page.getByText(/Saved 1 Margin as /)).toBeVisible();
  await expect(invite).toHaveCount(0);
  await page.reload();
  playing = await openShare();
  await playing.getByRole('checkbox', { name: /My answer\./ }).check();
  await saveFile(playing);
  await expect(playing.getByRole('region', { name: APP_CARD })).toHaveCount(0);
  await context.close();
});

const APP_CARD = 'Leave Margins on your own podcasts and articles';

test('Get the app on the app card opens the join page and closes the card: it stays only until × or a button (#5802)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  await context.route('https://spokenmargins.com/join', (route) => route.fulfill({ contentType: 'text/html', body: '<title>Join</title>' }));
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.getByLabel(/Your Margin at/).fill('My answer.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  const downloading = page.waitForEvent('download');
  await playing.getByRole('button', { name: 'Save as a file' }).click();
  await downloading;
  const offer = playing.getByRole('region', { name: APP_CARD });
  await expect(offer).toBeVisible();
  const joining = context.waitForEvent('page');
  await offer.getByRole('link', { name: 'Get the app' }).click();
  expect((await joining).url()).toBe('https://spokenmargins.com/join');
  await expect(offer).toHaveCount(0);
  await context.close();
});

test('closing See what it does with Escape puts focus back on the episode’s Play or Pause, not the page (#6582)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.getByLabel(/Your Margin at/).fill('My answer.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  const downloading = page.waitForEvent('download');
  await playing.getByRole('button', { name: 'Save as a file' }).click();
  await downloading;
  const offer = playing.getByRole('region', { name: APP_CARD });
  await expect(offer).toBeVisible();
  // A press within half a second of the card arriving does nothing (#6682), so the test waits that out.
  await expect(playing.locator('.np-dock-swap[data-settling]')).toHaveCount(0);
  await offer.getByRole('button', { name: 'See what it does' }).focus();
  await page.keyboard.press('Enter');
  const pitch = page.getByRole('dialog', { name: 'What Spoken Margins does' });
  await expect(pitch.getByRole('button', { name: 'Close' })).toBeFocused();
  // The app card that opened it hid in the same tap, so there is no opener to go back to.
  await expect(offer).toHaveCount(0);
  await page.keyboard.press('Escape');
  await expect(pitch).toHaveCount(0);
  // Escape closed the layer, not Now Playing under it.
  await expect(playing).toBeVisible();
  await expect(page.locator(':focus')).toHaveAttribute('aria-label', /^(Play|Pause)$/);
  await context.close();
});

test('the sender’s Margin ending offers Answer <sender> in their card for 8 s while the episode plays on; then the app card reaches a friend who never replied (#5802)', async ({ browser }) => {
  // Seconds of real playback: a hosted Mac's media clock has run at 0.38x (#6568).
  test.setTimeout(90_000);
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.clock.install();
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await hearSpokenMargin(page);
  const card = playing.getByRole('region', { name: 'Answer Web fixture' });
  await expect(card).toBeVisible();
  await expect(card.getByRole('button', { name: 'Answer Web fixture out loud' })).toBeVisible();
  await expect(card.getByRole('button', { name: 'Type an answer to Web fixture' })).toBeVisible();
  // The old after-last line that pointed at the dock is gone; the offer is the answer's way in.
  await expect(playing.getByText(/add a Margin of your own/)).toHaveCount(0);
  // Playback goes on under the offer, and the app card waits for it (one ask at a time).
  const at = await audioTime(page);
  await expect.poll(() => audioTime(page), { timeout: 15_000 }).toBeGreaterThan(at + 1);
  await expect(playing.getByRole('region', { name: APP_CARD })).toHaveCount(0);
  // Ignored, it folds away; the friend never answered, and the app card comes once.
  await runOutAnswerOffer(page);
  await expect(card).toHaveCount(0);
  const offer = playing.getByRole('region', { name: APP_CARD });
  await expect(offer).toBeVisible();
  await expect(offer.getByRole('link', { name: 'Get the app' })).toHaveAttribute('href', 'https://spokenmargins.com/join');
  // See what it does: the four ink animations, full screen, with Get the app pinned; × comes back to the episode.
  await offer.getByRole('button', { name: 'See what it does' }).click();
  const pitch = page.getByRole('dialog', { name: 'What Spoken Margins does' });
  await expect(pitch).toBeVisible();
  await expect(pitch.locator('iframe[title="Four stories of Spoken Margins"]')).toBeAttached();
  await expect(pitch.getByRole('link', { name: 'Get the app' })).toBeVisible();
  await expect(pitch).toContainText('After installing, open Web fixture’s link again.');
  await pitch.getByRole('button', { name: 'Close' }).click();
  await expect(pitch).toHaveCount(0);
  await expect(playing).toBeVisible();
  // The app card that opened it is gone, so focus lands on the episode's Play or Pause, not the page (#6582).
  await expect(page.locator(':focus')).toHaveAttribute('aria-label', /^(Play|Pause)$/);
  // Once per browser: hearing the Margin again brings the offer (two per browser) but not the app card.
  await page.reload();
  await page.goto(LINK);
  await startFromBeginning(page);
  await hearSpokenMargin(page);
  const again = page.getByRole('dialog', { name: EPISODE });
  await expect(again.getByRole('region', { name: 'Answer Web fixture' })).toBeVisible();
  await runOutAnswerOffer(page);
  await expect(again.getByRole('region', { name: 'Answer Web fixture' })).toHaveCount(0);
  await expect(again.getByRole('region', { name: APP_CARD })).toHaveCount(0);
  await context.close();
});

test('#6490: a friend’s episode heard to its end, every Margin heard, offers “A good part next” at the end of the Now page, and not before', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.clock.install();
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  const tasters = playing.getByRole('region', { name: 'A good part next' });
  await expect(tasters).toHaveCount(0);
  // The written Margin at 0:30, heard; its answer row runs out.
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 28; });
  await expect(playing.getByRole('region', { name: 'Answer Web fixture' })).toBeVisible({ timeout: 40_000 });
  await runOutAnswerOffer(page);
  // The spoken one at 2:05 still unheard: the end offers no tasters yet (the friend's Margins come first).
  await hearSpokenMargin(page);
  await runOutAnswerOffer(page);
  await expect(playing.getByRole('region', { name: 'Answer Web fixture' })).toHaveCount(0);
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = Math.max(0, a.duration - 0.3); });
  await expect(tasters).toBeVisible({ timeout: 15_000 });
  await expect(tasters.getByRole('listitem')).toHaveCount(2);
  await expect(tasters.getByRole('link').first()).toHaveAttribute('href', /#:~:text=/);
  // Some pages open at the top even with the fragment (Safari on iOS, Substack, #6514): each card names the passage's
  // opening words so the friend can find it.
  await expect(tasters.getByText(/^It starts: “.+”$/)).toHaveCount(2);
  if (process.env.SM_CAPTURE_TASTERS) await tasters.screenshot({ path: process.env.SM_CAPTURE_TASTERS });
  await context.close();
});

test('#6490: at a friend’s episode’s end with one of their Margins still unheard, no tasters: the Margins come first', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = Math.max(0, a.duration - 0.3); });
  await expect.poll(() => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.ended || a.duration - a.currentTime < 1)).toBe(true);
  await expect(playing.getByTestId('elapsed')).not.toHaveText('0:00');
  await expect(playing.getByRole('region', { name: 'A good part next' })).toHaveCount(0);
  await context.close();
});

test('the Next Margin pill hides while Answer <sender> shows and comes back when the row leaves: one ask at a time (#5802)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.clock.install();
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  const pill = playing.getByTestId('margins-pill');
  await expect(pill).toContainText('Next Margin in');
  // The written Margin at 0:30 ends with the spoken one at 2:05 still ahead, so the pill has something to offer.
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 28; });
  const card = playing.getByRole('region', { name: 'Answer Web fixture' });
  await expect(card).toBeVisible({ timeout: 40_000 });
  await expect(pill).toHaveCount(0);
  await runOutAnswerOffer(page);
  await expect(card).toHaveCount(0);
  await expect(pill).toContainText('Next Margin in');
  await context.close();
});

test('the answer offer’s mic pauses the episode where it is, with no jump back, and Cancel carries it on (#5802)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await hearSpokenMargin(page);
  const card = playing.getByRole('region', { name: 'Answer Web fixture' });
  await card.getByRole('button', { name: 'Answer Web fixture out loud' }).click();
  await expect(card).toHaveCount(0);
  await expect(playing.locator('.reply-row')).toContainText('Replying to Web fixture');
  // The answered Margin stays in view above the panel, read-only: no Hear, no Reply.
  const answered = playing.getByTestId('answered-card');
  await expect(answered).toContainText('This is a web Margin, recorded for the packet test.');
  await expect(answered).toBeInViewport();
  await expect(answered.getByRole('button')).toHaveCount(0);
  const at = await audioTime(page);
  // Paused past the Margin's moment (2:05), not moved back to it.
  expect(at).toBeGreaterThan(125);
  await expect(playing.getByRole('button', { name: 'Stop and save' })).toBeEnabled({ timeout: 15_000 });
  expect(await audioTime(page)).toBeLessThan(at + 0.5);
  // The level wave moves with the microphone (Chromium's fake one plays a tone): some bar stands above the flat 2 px.
  const wave = playing.getByTestId('level-wave');
  await expect(wave).toBeVisible();
  await expect
    .poll(() => wave.locator('.level-bar').evaluateAll((bars) => Math.max(...bars.map((b) => (b as HTMLElement).offsetHeight))), { timeout: 5_000 })
    .toBeGreaterThan(4);
  // The composer is in the dock: the tabs wait until it closes.
  await expect(playing.locator('.np-dock .np-composer')).toBeVisible();
  await expect(playing.getByRole('tab', { name: 'Now' })).toHaveCount(0);
  await playing.getByRole('button', { name: 'Cancel' }).click();
  await expect(playing.getByRole('tab', { name: 'Now' })).toBeVisible();
  await expect.poll(() => audioTime(page), { timeout: 15_000 }).toBeGreaterThan(at + 1);
  await context.close();
});

// #4614: a podcast with dynamic ads is a different file on each request, and a Margin carries only the sender's clock
// time, so a copy of a different length may put a Margin off its words. The player says so, with the size of the
// length difference. The specs serve 180 s of audio: `vectorvoice01` names that length (no note), `vectorvoice33` names
// 213 s, 33 s more (about 15% of the longer copy: "about 35 seconds", not "may not line up").
const NOTE_SHORTER = 'Margins may be off by about 35 seconds';

test('a copy 33 seconds shorter than the sender\u2019s says so on the countdown and under the Margin, in its last place (#4614)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(`${STUB}/l/vectorvoice33#${KEY}`);
  await page.getByTestId('arrival').getByRole('button', { name: 'Start from the beginning' }).click();
  const playing = page.getByRole('dialog', { name: EPISODE });
  // A friend's unheard Margins open Now Playing on its Margins tab; the countdown card is on Now.
  await nowTab(page);
  // The countdown is the lane's pill (Cole, 2026-12-04, #5801); the note is the status line under Play (#6682).
  const line = playing.getByTestId('now-status');
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  // The note arrives once the audio reports its length.
  await expect(line).toHaveText(NOTE_SHORTER);
  await expect(line).toHaveAttribute('data-kind', 'length');
  // The Margin at 0:30 plays: its words take the line, and the note comes back once it ends; it stays out of the status region.
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 28; });
  const arrived = playing.getByTestId('arrived-margin');
  await expect(arrived).toContainText('Web fixture wrote this', { timeout: 30_000 });
  await expect(line).toHaveAttribute('data-kind', 'playing');
  await expect(arrived).not.toContainText('may be off');
  await expect(line).toHaveText(NOTE_SHORTER, { timeout: 30_000 });
  await context.close();
});

test('a copy of the sender\u2019s own length shows no note on the countdown or under the Margin (#4614)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(LINK);
  await page.getByTestId('arrival').getByRole('button', { name: 'Start from the beginning' }).click();
  const playing = page.getByRole('dialog', { name: EPISODE });
  // A friend's unheard Margins open Now Playing on its Margins tab; the countdown card is on Now.
  await nowTab(page);
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  // Wait for the audio to report its length, so "no note" is not just "no length yet".
  await expect.poll(() => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.duration)).toBeGreaterThan(100);
  await expect(playing.getByTestId('now-status')).not.toContainText('Margins may');
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 28; });
  await expect(playing.getByTestId('arrived-margin')).toContainText('Web fixture wrote this', { timeout: 30_000 });
  await expect(playing.getByTestId('now-status')).not.toContainText('Margins may');
  await context.close();
});

test('the whole length note fits the one line under Play on a small phone (#4614)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 375, height: 667 }, serviceWorkers: 'block' });
  const page = await friendPage(context);
  await page.goto(`${STUB}/l/vectorvoice33#${KEY}`);
  await page.getByTestId('arrival').getByRole('button', { name: 'Start from the beginning' }).click();
  const playing = page.getByRole('dialog', { name: EPISODE });
  await nowTab(page);
  const line = playing.getByTestId('now-status');
  await expect(line).toHaveText(NOTE_SHORTER);
  // Cut off, the words end in "…" and are wider than their box.
  const hidden = await line.locator('.now-status-words').evaluate((el) => el.scrollWidth - el.clientWidth);
  expect(hidden).toBeLessThanOrEqual(0);
  await context.close();
});

test('a written Margin on a podcast keeps its landmark clips, so a friend’s copy can be lined up by sound (#6017, #7266)', async ({ browser }) => {
  const context = await browser.newContext({ serviceWorkers: 'block' });
  const page = await friendPage(context);
  // A constant-bitrate MP3 (the only kind clips are cut from), about 40 s, with byte ranges as a podcast host answers.
  const mp3 = readFileSync(fileURLToPath(new URL('../../Contracts/fixtures/audio/evidence-length-48k-stereo.mp3', import.meta.url)));
  await page.route('https://example.com/podcast/**', (route) => {
    const headers = { 'content-type': 'audio/mpeg', 'accept-ranges': 'bytes', 'access-control-allow-origin': '*', 'access-control-expose-headers': 'content-range, content-length' };
    const range = /bytes=(\d+)-(\d*)/.exec(route.request().headers()['range'] ?? '');
    if (!range) return route.fulfill({ status: 200, body: mp3, headers });
    const start = Number(range[1]);
    const end = range[2] ? Math.min(Number(range[2]), mp3.length - 1) : mp3.length - 1;
    return route.fulfill({ status: 206, body: mp3.subarray(start, end + 1), headers: { ...headers, 'content-range': `bytes ${start}-${end}/${mp3.length}` } });
  });
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect.poll(() => audioTime(page), { timeout: 10_000 }).toBeGreaterThan(0.3);
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => {
    a.pause();
    a.currentTime = 20;
  });
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.getByLabel(/Your Margin at/).fill('Lined up by sound.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  await expect
    .poll(async () => (await storedRows<{ text?: string; landmark?: { clip?: unknown } }>(page, 'margins')).find((m) => m.text === 'Lined up by sound.')?.landmark?.clip ?? null, { timeout: 20_000 })
    .not.toBeNull();
  await context.close();
});
