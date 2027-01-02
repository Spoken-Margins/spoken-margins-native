// The listen-here card (#5265): a link whose Margins sit on something a browser can't play (an article on an ordinary
// site, a PDF, a book, a pasted text, an episode with no audio) lists the sender's Margins with their words, plays them
// here on one tap (the source's words first, then each Margin), and offers the iPhone app as the one next step. Links
// come from the local stub (e2e/link-stub-server.ts). Speech is the test builds' silent stub, which records each line.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page } from '@playwright/test';
import { readPacket } from '../src/packet/read.ts';
import { withLayer } from '../src/packet/resign.ts';
import { serveFixtures, serveAudio, shot, storedRows } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const KEY: string = vector.keyFragment;
const link = (id: string) => `${STUB}/l/${id}#${KEY}`;
const HEAR = 'Hear Web fixture’s Margins';

declare global {
  interface Window {
    __smSilent: { spoken: string[] };
  }
}
const spoken = (page: Page) => page.evaluate(() => window.__smSilent.spoken.filter((text) => text.trim() !== ''));

test.beforeEach(async ({ page }, info) => {
  test.skip(info.project.name !== 'phone', 'One phone-sized run covers the card; the Play card keeps its own journeys.');
  await serveFixtures(page);
});

async function open(page: Page, id: string) {
  await page.goto(link(id));
  const card = page.getByTestId('arrival-listen');
  await expect(card).toBeVisible();
  return card;
}

/** Plays the whole card and waits for the finished line. */
async function hearAll(page: Page) {
  const card = page.getByTestId('arrival-listen');
  await card.getByRole('button', { name: HEAR }).click();
  await expect(card.getByTestId('listen-status')).toContainText('1 of 2');
  await expect(card.getByTestId('listen-status')).toContainText('That was Web fixture’s last Margin.', { timeout: 40_000 });
}

const kinds = [
  { name: 'an article on an ordinary site', id: 'vectorarticle1', title: 'An essay on an ordinary site', source: 'Open the article', words: ['A written Margin from the web, 1:05 in.', 'Another at ten minutes.'], quote: 'A sentence in the essay.' },
  { name: 'a PDF', id: 'vectorpdf001', title: 'A paper as a PDF', source: undefined, words: ['A written Margin at half a minute.', 'This is a web Margin'], quote: 'The first quoted sentence of the source.' },
  { name: 'a book', id: 'vectorbook01', title: 'A book as an EPUB', source: undefined, words: ['A written Margin from the web, 1:05 in.', 'Another at ten minutes.'], quote: 'The first quoted sentence of the source.' },
  { name: 'an episode with no audio', id: 'vectornoaud1', title: 'An episode with no public audio', source: 'Open the episode’s page', words: ['A written Margin at half a minute.', 'This is a web Margin'], quote: undefined },
];

for (const kind of kinds) {
  test(`${kind.name}: who, how many, each Margin's words, one next step, and Hear plays them all`, async ({ page }, info) => {
    const card = await open(page, kind.id);
    await expect(card.getByRole('heading', { name: kind.title })).toBeVisible();
    await expect(card).toContainText('From Web fixture');
    await expect(card).toContainText('2 Margins ·');
    await expect(card.getByTestId('listen-row')).toHaveCount(2);
    for (const words of kind.words) await expect(card.getByTestId('listen-row').filter({ hasText: words })).toHaveCount(1);
    if (kind.quote) await expect(card.getByText(`“${kind.quote}”`).first()).toBeVisible();
    if (kind.source) await expect(card.getByRole('link', { name: kind.source })).toBeVisible();
    else await expect(card.getByRole('link', { name: /^Open the/ })).toHaveCount(0);
    await expect(card.getByRole('link', { name: 'Get Spoken Margins for iPhone' })).toHaveAttribute('href', 'https://spokenmargins.com/join');
    await expect(card).toContainText('After installing, tap your friend’s link again to open it in the app.');
    await expect(card.getByRole('link', { name: 'Get help' })).toHaveAttribute('href', 'https://spokenmargins.com/friends/#cant-hear');
    // Nothing on the card says what the browser can't do.
    await expect(card.getByText(/can’t|can't/)).toHaveCount(0);
    await shot(page, info, `cannot-play-${kind.id}-ready`);

    await hearAll(page);
    // This link has no reply box, so the card offers no answer row (#6054) and its last line still says how to answer.
    await expect(card.getByTestId('answer-row')).toHaveCount(0);
    await expect(card.getByTestId('listen-status')).toContainText('To answer Web fixture, add a Margin of your own in Spoken Margins on iPhone.');
    await expect(card.getByRole('button', { name: 'Hear them again' })).toBeVisible();
    // The whole run heard: the one app card follows, with a look at what the app does (#5802).
    await expect(card.getByRole('region', { name: 'Leave Margins on your own podcasts and articles' })).toBeVisible();
    await expect(card.getByText(/can’t|can't/)).toHaveCount(0);
    // Heard is kept on the stored copies, not only tagged on this card. Only the episode's Margins are stored at all.
    await expect.poll(async () => (await storedRows<{ heard?: boolean }>(page, 'margins')).map((m) => m.heard === true)).toEqual(
      kind.id === 'vectornoaud1' ? [true, true] : [],
    );
    await shot(page, info, `cannot-play-${kind.id}-finished`);
  });
}

test('#6490: once every Margin is heard and nothing is asked, “A good part next” offers two free articles, each opening the writer’s page at its passage', async ({ page }, info) => {
  const card = await open(page, 'vectorarticle1');
  const tasters = card.getByRole('region', { name: 'A good part next' });
  await expect(tasters).toHaveCount(0);
  await hearAll(page);
  await expect(tasters).toBeVisible();
  const items = tasters.getByRole('listitem');
  await expect(items).toHaveCount(2);
  for (const link of await tasters.getByRole('link').all()) {
    await expect(link).toHaveAttribute('href', /^https:\/\/[^#]+#:~:text=.+/);
    await expect(link).toHaveAttribute('target', '_blank');
    await expect(link).toHaveAccessibleName(/^Read from that part: /);
  }
  // It is last on the page, under every other button, so its arrival moves none of them; the app card, which comes at the
  // same moment, floats above the pinned buttons (#7203).
  const offer = card.getByRole('region', { name: 'Leave Margins on your own podcasts and articles' });
  await expect(offer).toBeVisible();
  const [tasterBox, wayOut] = [await tasters.boundingBox(), await card.getByRole('button', { name: 'Open Spoken Margins' }).boundingBox()];
  expect(tasterBox!.y).toBeGreaterThanOrEqual(wayOut!.y + wayOut!.height);
  await tasters.scrollIntoViewIfNeeded();
  await shot(page, info, 'cannot-play-6490-tasters');
  // Hear them again, then the run ends on its own: the section comes back in the room it kept (#6478, audit on c822c92).
  const place = () => tasters.evaluate((el: HTMLElement) => el.offsetTop);
  const settled = await place();
  await card.getByRole('button', { name: 'Hear them again' }).click();
  await expect(tasters).toHaveCount(0);
  await expect(card.getByTestId('listen-status')).toContainText('That was Web fixture’s last Margin.', { timeout: 40_000 });
  await expect(tasters).toBeVisible();
  expect(await place()).toBe(settled);
});

test('the voice reads the source’s words before each Margin, then the Margin', async ({ page }) => {
  await open(page, 'vectorbook01');
  await hearAll(page);
  const lines = await spoken(page);
  expect(lines[0]).toBe('Here are the book’s words just before Web fixture’s Margin: The first quoted sentence of the source.');
  expect(lines[1]).toContain('Web fixture wrote: A written Margin from the web, 1:05 in.');
  expect(lines[2]).toBe('Here are the book’s words just before Web fixture’s Margin: Words before the second Margin.');
  expect(lines[3]).toContain('Web fixture wrote: Another at ten minutes.');
});

test('an episode with no audio reads the time before each Margin, and Go to your web Library shows it tagged', async ({ page }) => {
  const card = await open(page, 'vectornoaud1');
  await hearAll(page);
  const lines = await spoken(page);
  expect(lines[0]).toBe('Web fixture’s Margin is at 0:30 in “An episode with no public audio”.');
  await card.getByRole('button', { name: 'Go to your web Library' }).click();
  await expect(card).toHaveCount(0);
  await expect(page.getByText('An episode with no public audio')).toBeVisible();
  await expect(page.getByText('No audio in the browser', { exact: false })).toBeVisible();
});

test('a voice Margin shows its length, and the playing row is marked', async ({ page }) => {
  const card = await open(page, 'vectorpdf001');
  await expect(card.getByText(/Voice · \d+:\d\d/)).toBeVisible();
  await card.getByRole('button', { name: HEAR }).click();
  await expect(card.getByTestId('listen-row').first()).toContainText('Playing');
});

test('Hear them again plays the spoken Margin again, and so does its row’s own Hear after the run (#5688)', async ({ page }) => {
  const card = await open(page, 'vectorpdf001');
  await hearAll(page);
  const status = card.getByTestId('listen-status');
  const clipStarts = () => page.evaluate(() => (window as unknown as { __clipStarts: number }).__clipStarts);
  await page.evaluate(() => {
    const w = window as unknown as { __clipStarts: number };
    w.__clipStarts = 0;
    const play = HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play = function (this: HTMLMediaElement) {
      if (this.src.startsWith('blob:')) w.__clipStarts += 1;
      return play.call(this);
    };
  });
  await card.getByRole('button', { name: 'Hear them again' }).click();
  await expect(status).toContainText('Web fixture is speaking · 2 of 2', { timeout: 30_000 });
  await expect(status).toContainText('That was Web fixture’s last Margin.', { timeout: 30_000 });
  await expect.poll(clipStarts).toBe(1);
  await card.getByTestId('listen-row').nth(1).getByRole('button', { name: /^Hear Web fixture’s/ }).click();
  await expect(status).toContainText('Web fixture is speaking · 2 of 2', { timeout: 30_000 });
  await expect.poll(clipStarts, { timeout: 10_000 }).toBe(2);
});

test('a double tap on Hear gives one run: the second tap stops the first', async ({ page }) => {
  const card = await open(page, 'vectortext01');
  const button = card.locator('.arrival-starts button');
  await button.dblclick();
  await expect(button).toHaveText(HEAR);
  await expect(card.getByTestId('listen-status')).toContainText('Each Margin plays after the words just before it.');
  const before = (await spoken(page)).length;
  await page.waitForTimeout(1500);
  expect((await spoken(page)).length).toBe(before);
});

test('Hear this one plays that Margin alone, then says which it was', async ({ page }) => {
  const card = await open(page, 'vectortext01');
  await card.getByRole('button', { name: /^Hear Web fixture’s Margin$/ }).click();
  await expect(card.getByTestId('listen-status')).toContainText('That was 2 of 2.', { timeout: 30_000 });
  await expect(card.locator('.arrival-starts button')).toHaveText(HEAR);
  // The text's next step names its noun.
  await expect(card).toContainText('To hear them in place while the text is read aloud');
});

test('offline after the card opens, Hear still plays the first Margin', async ({ page, context }) => {
  const card = await open(page, 'vectorpdf001');
  await context.setOffline(true);
  await card.getByRole('button', { name: HEAR }).click();
  await expect(card.getByTestId('listen-status')).toContainText('Web fixture wrote this · 1 of 2', { timeout: 15_000 });
  await context.setOffline(false);
});

test('a text link stores nothing in the web Library, and Open Spoken Margins still closes the card (#5355)', async ({ page }) => {
  const card = await open(page, 'vectorarticle1');
  await hearAll(page);
  await expect(card.getByRole('button', { name: 'Go to your web Library' })).toHaveCount(0);
  // The card is modal: a first-time friend with an empty web Library must still have a way out (owner, 2026-11-26).
  await card.getByRole('button', { name: 'Open Spoken Margins' }).click();
  await expect(card).toHaveCount(0);
});

test('opened as a file, a PDF’s Margins show on the same card, with “file” words, and nothing is stored', async ({ page }) => {
  const voice = new Uint8Array(readFileSync(fileURLToPath(new URL('../../Contracts/fixtures/web-packets/web-voice.spokenmargins', import.meta.url))));
  const pdf = await withLayer(
    voice,
    (records) => {
      records.forEach((record, i) => {
        record.anchor = i === 0
          ? { anchorType: 'text', exactText: 'The first quoted sentence of the source.', roughPercent: 25, machineEvidenceAssetIds: [] }
          : { anchorType: 'text', prefix: 'Words before the second Margin.', machineEvidenceAssetIds: [] };
      });
    },
    (manifest) => {
      manifest.item = { itemType: 'pdf', title: 'A paper as a PDF' };
      manifest.itemTransport = { kind: 'recipient_supplied' };
    },
  );
  await page.goto('/');
  await page.getByTestId('margin-file').first().setInputFiles({ name: 'paper.spokenmargins', mimeType: 'application/octet-stream', buffer: Buffer.from(pdf) });
  const card = page.getByTestId('arrival-listen');
  await expect(card).toBeVisible();
  await expect(card).toContainText('open Web fixture’s file in Spoken Margins on iPhone, with your own copy of the same PDF.');
  await expect(card).toContainText('After installing, open the file again in the app.');
  await expect(card.getByText('Report this link')).toHaveCount(0);
  await expect(page.locator('.toast')).toHaveCount(0);
  await card.getByRole('button', { name: 'Go to your web Library' }).click();
  await expect(card).toHaveCount(0);
  await expect(page.getByText('A paper as a PDF')).toHaveCount(0);
});

// #6054: on a link whose reply box takes answers, the answer row comes above the card's pinned buttons when the sender's
// Margin ends, and the friend answers in one panel with one tap on "Send to <sender>". `replyessay01` is vectorarticle1's essay
// packet with vectorvoice01's reply part (e2e/link-stub-server.ts).
async function postsIn(page: Page, linkId: string): Promise<Uint8Array[]> {
  const { box } = await (await page.request.get(`${STUB}/__stub/reply/${linkId}`)).json();
  const { posts } = await (await page.request.get(`${STUB}/__stub/box/${box}`)).json();
  return (posts as string[]).map((p) => new Uint8Array(Buffer.from(p, 'base64')));
}

/** Starts the run and waits for the first Margin's answer row, which shows while the run goes on. */
async function offerAfterFirst(page: Page) {
  const card = page.getByTestId('arrival-listen');
  await card.getByRole('button', { name: HEAR }).click();
  // It floats above the pinned buttons, so it says which Margin it answers (#7203).
  await expect(card.getByTestId('answer-row')).toHaveText(/^Answer Web fixture · About 20% in/, { timeout: 30_000 });
}

// #6490 with #6478: the app card can come before the whole run is heard (one row's Hear, then an answer sent). When Hear
// all later ends on its own and the section shows for the first time, the card never moves (audit on b83eda6).
test('#6490: “A good part next” arriving after the app card never pushes it down', async ({ page }) => {
  const card = await open(page, 'replyessay01');
  await card.getByTestId('listen-row').first().locator('.mc-start').click();
  await expect(card.getByTestId('answer-row')).toBeVisible({ timeout: 30_000 });
  await card.getByRole('button', { name: 'Type an answer to Web fixture' }).click();
  const panel = card.getByTestId('card-answer');
  await panel.getByLabel('Answering Web fixture').fill('Typed back before hearing them all.');
  await panel.getByRole('button', { name: 'Send to Web fixture' }).click();
  const sent = card.getByRole('region', { name: 'Sent to Web fixture' });
  await expect(sent).toBeVisible();
  await expect(sent).toHaveCount(0, { timeout: 8_000 });
  const offer = card.getByRole('region', { name: 'Leave Margins on your own podcasts and articles' });
  await expect(offer).toBeVisible();
  const tasters = card.getByRole('region', { name: 'A good part next' });
  await expect(tasters).toHaveCount(0);
  const settled = (await offer.boundingBox())!.y;
  await card.getByRole('button', { name: HEAR }).click();
  await expect(card.getByTestId('listen-status')).toContainText('That was Web fixture’s last Margin.', { timeout: 40_000 });
  await expect(tasters).toBeVisible();
  await expect(offer).toBeVisible();
  expect((await offer.boundingBox())!.y).toBeCloseTo(settled, 0);
});

test('an article link with a reply box: Aa after the ended Margin, one tap on Send to the sender, the Sent line, the run goes on, then the app card (#6054)', async ({ page }, info) => {
  const before = (await postsIn(page, 'replyessay01')).length;
  const card = await open(page, 'replyessay01');
  await offerAfterFirst(page);
  // The run goes on to the second Margin while the row shows.
  await expect(card.getByTestId('listen-status')).toContainText('2 of 2', { timeout: 30_000 });
  await page.waitForTimeout(600); // past the row's rise, for the picture
  await shot(page, info, 'cannot-play-answer-row');
  await card.getByRole('button', { name: 'Type an answer to Web fixture' }).click();
  // One panel in the place of the pinned buttons: the run has paused, and Hear is gone until the panel closes.
  const panel = card.getByTestId('card-answer');
  await expect(panel).toBeVisible();
  await expect(card.getByRole('button', { name: HEAR })).toHaveCount(0);
  // Paused: the status is the card's resting line, and nothing more is said while the panel is open.
  const status = card.getByTestId('listen-status');
  await expect(status).toHaveText('Each Margin plays after the words just before it.');
  const saidBefore = (await spoken(page)).length;
  const box = panel.getByLabel('Answering Web fixture');
  await expect(box).toBeFocused();
  await box.fill('Typed back from the card.');
  await panel.getByLabel('Your name (optional)').fill('Sam');
  await shot(page, info, 'cannot-play-answer-panel');
  expect((await spoken(page)).length).toBe(saidBefore);
  await panel.getByRole('button', { name: 'Send to Web fixture' }).click();
  await expect(card.getByRole('region', { name: 'Sent to Web fixture' })).toContainText('Sent to Web fixture.');
  await expect(panel).toHaveCount(0);
  // The run goes on from the Margin it paused on.
  await expect(status).toContainText('2 of 2', { timeout: 10_000 });

  const posts = await postsIn(page, 'replyessay01');
  expect(posts.length).toBe(before + 1);
  const answer = await readPacket(posts[posts.length - 1]);
  expect(answer.margins.map((m) => m.text)).toEqual(['Typed back from the card.']);
  // It answers the Margin it was offered under, from the link's own packet, and names the article by its own address.
  expect(answer.margins[0].replyToId).toMatch(/^packet:[0-9a-f]{64}:margin-0001$/);
  expect(answer.sender).toBe('Sam');
  expect(answer.episode.title).toBe('An essay on an ordinary site');
  expect(answer.episode.pageUrl).toBe('https://example.com/essay');

  // The run ends without the "answer in the app" line, and the app card follows the Sent line.
  await expect(status).toContainText('That was Web fixture’s last Margin.', { timeout: 40_000 });
  await expect(status).not.toContainText('To answer Web fixture');
  await expect(card.getByRole('region', { name: 'Leave Margins on your own podcasts and articles' })).toBeVisible({ timeout: 10_000 });
  // Answered once: no more rows in this browser.
  await card.getByRole('button', { name: 'Hear them again' }).click();
  await expect(status).toContainText('That was Web fixture’s last Margin.', { timeout: 40_000 });
  await expect(card.getByTestId('answer-row')).toHaveCount(0);
});

// The spoken answer is sent here only as far as Send: Playwright's bundled Chromium records no AAC, so the voice Margin
// can't go into a packet in this run (the phone-* projects' real browsers do; the send path is the typed one's).
test('the card’s mic records with its level wave, and Cancel sends nothing and the run goes on from where it paused (#6054)', async ({ page }) => {
  const before = (await postsIn(page, 'replyessay01')).length;
  const card = await open(page, 'replyessay01');
  await offerAfterFirst(page);
  await card.getByRole('button', { name: 'Answer Web fixture out loud' }).click();
  const panel = card.getByTestId('card-answer');
  await expect(panel).toContainText('Answering Web fixture');
  await expect(panel.getByRole('button', { name: 'Send to Web fixture' })).toBeEnabled({ timeout: 15_000 });
  const wave = panel.getByTestId('level-wave');
  await expect(wave).toBeVisible();
  await expect
    .poll(() => wave.locator('.level-bar').evaluateAll((bars) => Math.max(...bars.map((b) => (b as HTMLElement).offsetHeight))), { timeout: 5_000 })
    .toBeGreaterThan(4);
  await expect(card.getByTestId('listen-status')).toHaveText('Each Margin plays after the words just before it.');
  await panel.getByRole('button', { name: 'Cancel' }).click();
  await expect(card.getByTestId('card-answer')).toHaveCount(0);
  await expect(card.getByTestId('listen-status')).toContainText('2 of 2', { timeout: 10_000 });
  await expect(card.getByTestId('listen-status')).toContainText('That was Web fixture’s last Margin.', { timeout: 40_000 });
  expect((await postsIn(page, 'replyessay01')).length).toBe(before);
});

test('Hear on the card pauses the episode that was playing: a Margin never plays on top of it (#7266)', async ({ page }) => {
  await serveAudio(page, 'https://media.example.com/**');
  await page.goto('/#following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  await page.getByLabel('Name of a show or episode, or a feed link').fill('https://feeds.test/enclosure-only-episodes.rss');
  await page.getByRole('dialog', { name: 'Find a show or episode' }).getByRole('button', { name: 'Follow' }).click();
  await page.getByRole('button', { name: 'Play the newest episode of Spoken Margins Test Show that can play' }).click();
  const audio = () => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => ({ paused: a.paused, time: a.currentTime }));
  await expect.poll(async () => (await audio()).time, { timeout: 10_000 }).toBeGreaterThan(0.3);
  expect((await audio()).paused).toBe(false);

  const essay = await withLayer(
    new Uint8Array(readFileSync(fileURLToPath(new URL('../../Contracts/fixtures/web-packets/web-voice.spokenmargins', import.meta.url)))),
    (records) => {
      for (const record of records) record.anchor = { anchorType: 'text', prefix: 'Words before it.', machineEvidenceAssetIds: [] };
    },
    (manifest) => {
      manifest.item = { itemType: 'pdf', title: 'A paper as a PDF' };
      manifest.itemTransport = { kind: 'recipient_supplied' };
    },
  );
  // The Library keeps the file button; the mini player keeps the episode going there.
  await page.getByRole('button', { name: 'Close Now Playing' }).click();
  await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Library' }).click();
  await page.getByTestId('margin-file').first().setInputFiles({ name: 'paper.spokenmargins', mimeType: 'application/octet-stream', buffer: Buffer.from(essay) });
  const card = page.getByTestId('arrival-listen');
  await card.getByRole('button', { name: HEAR }).click();
  await expect(card.getByTestId('listen-status')).toContainText('1 of 2');
  expect((await audio()).paused).toBe(true);
});
