// After a typed answer to a friend's Margin is sent, the episode carries on if it was playing when the listener began
// the answer (owner, 2026-12-08: answering pauses the episode where the friend is; it carries on after Send or Cancel).
// Found by the 2027-01-02 test audit: with the `player.play()` after an answer removed (NowPlaying.tsx), the episode
// stayed paused after Send and every suite stayed green: reply-box.spec.ts checks the post and the Sent line, never
// the episode.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test } from '@playwright/test';
import { serveAudio, serveFixtures, startFromBeginning } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const KEY: string = vector.keyFragment;
const EPISODE = 'Episode 1 (example episode)';
const SENDER = 'Web fixture';

test.beforeEach(async ({}, info) => {
  test.skip(info.project.name !== 'phone', 'One run, in its own laptop-sized context.');
});

test('after a typed answer is sent, the episode that was playing carries on', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, serviceWorkers: 'block' });
  const page = await context.newPage();
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await page.goto(`${STUB}/l/replyvoice01#${KEY}`);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  const audio = page.getByTestId('audio');

  // Hear the sender's spoken Margin at 2:05, as reply-box.spec.ts does; the episode carries on after it.
  await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
  await audio.evaluate((a: HTMLAudioElement) => { a.currentTime = 124; });
  const arrived = playing.getByTestId('arrived-margin');
  await expect(arrived).toContainText(`${SENDER} is speaking · 2 of 2`, { timeout: 30_000 });
  await expect(arrived).toHaveCount(0, { timeout: 30_000 });
  await expect.poll(() => audio.evaluate((a: HTMLAudioElement) => !a.paused), { timeout: 10_000 }).toBe(true);

  // Typing an answer holds the episode where the listener is.
  await playing.getByRole('region', { name: `Answer ${SENDER}` }).getByRole('button', { name: `Type an answer to ${SENDER}` }).click();
  await expect.poll(() => audio.evaluate((a: HTMLAudioElement) => a.paused)).toBe(true);
  const heldAt = await audio.evaluate((a: HTMLAudioElement) => a.currentTime);
  await playing.getByLabel(`Answering ${SENDER}`).fill('Typed straight back.');
  await playing.getByRole('button', { name: `Send to ${SENDER}` }).click();
  await expect(playing.getByRole('region', { name: `Sent to ${SENDER}` })).toBeVisible();

  // It was playing when the answer began, so it plays on from there.
  await expect.poll(() => audio.evaluate((a: HTMLAudioElement) => !a.paused), { timeout: 10_000 }).toBe(true);
  await expect.poll(() => audio.evaluate((a: HTMLAudioElement) => a.currentTime), { timeout: 10_000 }).toBeGreaterThan(heldAt + 0.5);
  await context.close();
});
