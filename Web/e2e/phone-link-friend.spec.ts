// The friend's two main journeys in Safari's engine (#7266): open a share link and hear the episode, and send an answer
// back through the link. Everyone who opens a link on an iPhone gets WebKit, and the `link-*` and `reply-box` specs run
// only in Chromium, so these two run in the `phone-*` projects (playwright.config.ts). Against the local link stub.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page } from '@playwright/test';
import { readPacket } from '../src/packet/read.ts';
import { serveAudio, serveFixtures, startFromBeginning } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const KEY: string = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
).keyFragment;
const EPISODE = 'Episode 1 (example episode)';
const SENDER = 'Web fixture';

const audio = (page: Page) => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => ({ time: a.currentTime, paused: a.paused }));

async function openLink(page: Page, id: string) {
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await page.goto(`${STUB}/l/${id}#${KEY}`);
  await expect(page.getByTestId('arrival').getByText(`From ${SENDER}`)).toBeVisible();
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  // The friend's tap starts the sound: the clock moves.
  await expect.poll(async () => (await audio(page)).time, { timeout: 15_000 }).toBeGreaterThan(0.3);
  expect((await audio(page)).paused).toBe(false);
  return playing;
}

test('a share link opens, and the friend’s tap plays the episode from the beginning with the sender’s Margin ahead', async ({ page }) => {
  const playing = await openLink(page, 'vectorvoice01');
  expect((await audio(page)).time).toBeLessThan(10);
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
});

test('an answer typed on a link with a reply box reaches the box', async ({ page }) => {
  const postsIn = async () => {
    const { box } = await (await page.request.get(`${STUB}/__stub/reply/replyvoice01`)).json();
    const { posts } = await (await page.request.get(`${STUB}/__stub/box/${box}`)).json();
    return (posts as string[]).map((p) => new Uint8Array(Buffer.from(p, 'base64')));
  };
  const playing = await openLink(page, 'replyvoice01');
  const before = (await postsIn()).length;
  await playing.getByRole('button', { name: 'Write a Margin' }).click();
  await playing.getByLabel(/Your Margin at/).fill('Typed on a phone.');
  await playing.getByRole('button', { name: 'Save Margin' }).click();
  await playing.getByRole('button', { name: `Send to ${SENDER}` }).click();
  await expect(playing.locator('#share-why-not')).toContainText(`Sent to ${SENDER}.`);
  const posts = await postsIn();
  expect(posts.length).toBe(before + 1);
  expect((await readPacket(posts[posts.length - 1])).margins.map((m) => m.text)).toEqual(['Typed on a phone.']);
});
