// No control in the web app moves unless the listener moved it (#7203; Cole, 2026-12-18). Each test takes a screen to a
// state something else brings on (an answer from a server, a timer, playback, a check for episodes) while e2e/still.ts
// watches every control, at a small phone, a laptop and a narrow phone with text at twice its size. The player's own lane
// and status line are link-buttons-stay-put.spec.ts's.
import { expect, test, type Browser, type Page } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { ANSWER_OFFER_MS } from '../src/app/logic/answer-prompt.ts';
import { FEED_ORIGIN, feedFixture, nowTab, serveAudio, serveFixtures, startFromBeginning, wav } from './fixtures.ts';
import { expectNothingMoved, settle, watchControls } from './still.ts';

const STUB = 'http://127.0.0.1:4174';
const KEY: string = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
).keyFragment;
const link = (id: string) => `${STUB}/l/${id}#${KEY}`;

const SIZES = [
  { name: 'small phone', width: 375, height: 667, root: 16 },
  { name: 'laptop', width: 1280, height: 800, root: 16 },
  { name: 'narrow phone, text twice as large', width: 320, height: 568, root: 32 },
] as const;
type Size = (typeof SIZES)[number];

test.beforeEach(async ({}, info) => {
  test.skip(info.project.name !== 'phone', 'Each test opens its own windows at the three sizes.');
  test.setTimeout(90_000);
});

/** A page at one size, watched. `clock`: its timers can be run forward. */
async function open(browser: Browser, size: Size, { clock = false } = {}): Promise<Page> {
  const context = await browser.newContext({ viewport: { width: size.width, height: size.height }, hasTouch: size.width < 900, serviceWorkers: 'block' });
  const page = await context.newPage();
  await watchControls(page);
  if (size.root !== 16) {
    await page.addInitScript((root) => {
      const grow = () => { document.documentElement.style.fontSize = `${root}px`; };
      if (document.documentElement) grow();
      else new MutationObserver((_, seen) => { if (document.documentElement) { grow(); seen.disconnect(); } }).observe(document, { childList: true });
    }, size.root);
  }
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  if (clock) await page.clock.install();
  return page;
}

/** A gate a test opens: what waits on it arrives when the test says. */
function gate() {
  let open = () => undefined as void;
  const opened = new Promise<void>((resolve) => { open = resolve; });
  return { opened, open: () => open() };
}

for (const size of SIZES) {
  test.describe(size.name, () => {
    for (const [what, id] of [['an episode', 'vectorvoice01'], ['an article', 'vectorarticle1'], ['an introduction', 'introvoice01']] as const) {
      test(`a friend's link to ${what}: the "can see that you did" note moves nothing when it arrives`, async ({ browser }) => {
        const page = await open(browser, size);
        const preview = gate();
        await page.route('**/l/*/packet', async (route) => {
          const response = await route.fetch();
          await route.fulfill({ response, headers: { ...response.headers(), 'x-sm-link-opened': '1' } });
        });
        await page.route('**/l/*/preview', async (route) => {
          await preview.opened;
          await route.fulfill({ response: await route.fetch() });
        });
        await page.goto(link(id));
        await expect(page.locator('.arrival-title')).toBeVisible();
        await settle(page);
        preview.open();
        if (id === 'introvoice01') await page.waitForResponse('**/preview');
        else await expect(page.getByTestId('arrival-opened')).toBeVisible();
        await expectNothingMoved(page, 'the note arrived');
        await page.context().close();
      });
    }

    test('a friend’s Margins read out on the card: each step, the answer row, Sent and the app card move nothing', async ({ browser }) => {
      const page = await open(browser, size, { clock: true });
      await page.goto(link('replyessay01'));
      const card = page.getByTestId('arrival-listen');
      await card.getByRole('button', { name: /^Hear .*Margins$/ }).click();
      // The answer row waits while a pointer rests on it; a finger leaves the screen.
      await page.mouse.move(1, 1);
      await settle(page);
      const status = card.getByTestId('listen-status');
      const row = card.getByTestId('answer-row');
      await expect(row).toBeVisible({ timeout: 30_000 });
      await expectNothingMoved(page, 'the answer row arrived');
      await page.clock.fastForward(ANSWER_OFFER_MS);
      await expect(row).toHaveCount(0);
      await expectNothingMoved(page, 'the answer row left');
      await expect(status).toContainText('last Margin', { timeout: 40_000 });
      await expectNothingMoved(page, 'the last Margin ended');
      if (await row.count()) await page.clock.fastForward(ANSWER_OFFER_MS);
      await expect(card.getByTestId('app-offer')).toBeVisible();
      await expect(card.getByTestId('friend-tasters')).toBeVisible();
      await expectNothingMoved(page, 'the app card and “A good part next” arrived');
      await page.context().close();
    });

    for (const [end, cors, answer] of [
      ['found', true, { placed: true, startMs: 95_000 }],
      ['not found', true, { placed: false }],
      ['not reachable', false, { placed: false }],
    ] as const) {
      test(`a quote link, ${end}: the card settles and the player’s buttons stay`, async ({ browser }) => {
        const page = await open(browser, size);
        const audio = wav(180);
        const heard = gate();
        await page.route('https://audio.test/**', async (route) => {
          if (route.request().resourceType() === 'fetch') {
            await heard.opened;
            if (!cors) return route.abort('failed');
          }
          const headers = { 'content-type': 'audio/wav', 'accept-ranges': 'bytes', 'access-control-allow-origin': '*' };
          const range = /bytes=(\d+)-(\d*)/.exec(route.request().headers()['range'] ?? '');
          if (!range) return route.fulfill({ status: 200, body: audio, headers });
          const from = Number(range[1]);
          const to = range[2] ? Math.min(Number(range[2]), audio.length - 1) : audio.length - 1;
          return route.fulfill({ status: 206, body: audio.subarray(from, to + 1), headers: { ...headers, 'content-range': `bytes ${from}-${to}/${audio.length}` } });
        });
        await page.route('**/api/v1/quote', (route) => route.fulfill({ status: 200, body: JSON.stringify(answer), headers: { 'content-type': 'application/json' } }));
        await page.goto(
          `${STUB}/q#episode=${encodeURIComponent('https://audio.test/grid/episode-12.mp3')}&at=1:00&quote=nobody+expected+the+batteries+to+carry+texas+that+winter+the+grid+operators+had+written+them+off&note=The+turn.&by=Claude&at2=2:30&note2=Later.`,
        );
        const state = page.getByTestId('quote-state');
        await expect(state).toHaveText('Finding these words…');
        await expect(page.getByTestId('quote-diamonds')).toBeVisible();
        await expectNothingMoved(page, 'the episode’s length arrived');
        await settle(page);
        heard.open();
        await expect(state).not.toHaveText('Finding these words…');
        if (!cors) await expect(page.getByRole('button', { name: 'Find the exact spot' })).toBeVisible();
        await expectNothingMoved(page, `the words were ${end}`);
        await page.context().close();
      });
    }

    test('recording an answer: the microphone starting moves nothing', async ({ browser }) => {
      const page = await open(browser, size);
      await page.addInitScript(() => {
        // A microphone that takes a second to start, as a real one behind a permission prompt does.
        const real = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
        navigator.mediaDevices.getUserMedia = async (asked) => {
          await new Promise((done) => setTimeout(done, 1_000));
          return real(asked);
        };
      });
      await page.goto(link('vectorvoice01'));
      await startFromBeginning(page);
      await page.locator('.np-margins').getByRole('button', { name: /^Reply/ }).first().click();
      const write = page.locator('.np-composer');
      await expect(write).toBeVisible();
      await write.getByRole('button', { name: 'Cancel' }).click();
      await page.getByRole('button', { name: 'Record a Margin' }).click();
      await settle(page);
      await expect(page.getByRole('button', { name: 'Stop and save' })).toBeEnabled({ timeout: 15_000 });
      await expectNothingMoved(page, 'the microphone started');
      await page.context().close();
    });

    test('a voice Margin heard from its row ends, and the buttons beside it stay', async ({ browser }) => {
      const page = await open(browser, size);
      await page.goto(link('vectorvoice01'));
      await startFromBeginning(page);
      const hear = page.locator('.np-margins').getByRole('button', { name: /^Hear this voice Margin/ }).first();
      await hear.click();
      await settle(page);
      await expect(page.locator('.np-margins').getByRole('button', { name: 'Pause this voice Margin' })).toHaveCount(0, { timeout: 30_000 });
      await expectNothingMoved(page, 'the voice Margin ended');
      await page.context().close();
    });

    test('the Library while an episode plays under it: its row gains progress and no row moves', async ({ browser }) => {
      const page = await open(browser, size);
      await page.goto(link('vectorvoice01'));
      // The sound comes only once the Library is showing, so the row's first progress comes under the listener's finger.
      const sound = gate();
      await page.route('https://example.com/podcast/**', async (route) => {
        await sound.opened;
        await route.fallback();
      });
      await page.getByRole('button', { name: 'Start from the beginning', exact: true }).click();
      await page.getByRole('button', { name: 'Close Now Playing' }).click();
      await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Library' }).click();
      const row = page.getByRole('list', { name: /^Episodes/ }).locator('li').first();
      await expect(row).toBeVisible();
      await expect(row.locator('.progress')).toHaveCount(0);
      await settle(page);
      sound.open();
      await expect(row).toContainText('Playing');
      // Played far enough to count as started; the place is saved every few seconds.
      await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = 60; });
      await expect(row.locator('.progress > span')).toHaveAttribute('style', /width: [1-9]/, { timeout: 30_000 });
      await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.pause());
      await expect(row).toContainText('Paused');
      await expectNothingMoved(page, 'the row’s progress arrived and its episode paused');
      await page.context().close();
    });

    test('Following during an automatic check: a newer episode elsewhere moves no row, here or on the show’s own list', async ({ browser }) => {
      const page = await open(browser, size, { clock: true });
      const old = feedFixture('enclosure-only-episodes.rss').toString('utf8');
      const other = old.replace(/Spoken Margins Test Show/g, 'Another Test Show').replace(/sm-test-show/g, 'another-show').replace(/media\.example\.com\/show/g, 'media.example.com/another').replace(/2026/g, '2025');
      const fresh = (feed: string) => feed.replace('<item>', '<item><title>Episode 4: Fresh this morning</title><guid isPermaLink="false">ep4-fresh</guid><pubDate>Thu, 31 Dec 2026 10:00:00 +0000</pubDate><enclosure url="https://media.example.com/fresh/ep4.mp3" length="1234567" type="audio/mpeg"/></item><item>');
      const feeds: Record<string, string> = { 'one.rss': old, 'two.rss': other };
      let check = gate();
      check.open();
      for (const name of Object.keys(feeds)) {
        await page.route(`${FEED_ORIGIN}/${name}`, async (route) => {
          await check.opened;
          await route.fulfill({ status: 200, body: feeds[name], headers: { 'content-type': 'application/rss+xml', 'access-control-allow-origin': '*' } });
        });
      }
      await page.goto(`${STUB}/#following`);
      for (const name of Object.keys(feeds)) {
        await page.getByRole('button', { name: 'Follow a show' }).first().click();
        await page.getByLabel('Name of a show or episode, or a feed link').fill(`${FEED_ORIGIN}/${name}`);
        await page.getByRole('dialog').getByRole('button', { name: 'Follow', exact: true }).click();
        await expect(page.getByRole('dialog')).toHaveCount(0);
      }
      const rows = page.getByRole('list', { name: 'Shows and friends you follow, newest first' }).getByRole('button', { name: /^Open / });
      await expect(rows.first()).toContainText('Spoken Margins Test Show');
      const checkAgain = async () => {
        check = gate();
        await page.clock.fastForward('31:00');
        await page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
        await settle(page);
        check.open();
      };

      feeds['two.rss'] = fresh(other);
      await checkAgain();
      await expect(rows.filter({ hasText: 'Another Test Show' })).toContainText('4 new');
      await expectNothingMoved(page, 'a newer episode arrived on the second show');
      // The next visit has the newest first.
      await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Library' }).click();
      await page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Following' }).click();
      await expect(rows.first()).toContainText('Another Test Show');

      await page.getByRole('button', { name: /^Open Spoken Margins Test Show/ }).click();
      feeds['one.rss'] = fresh(old);
      await checkAgain();
      await expect(page.getByText(/1 new episode/)).toBeVisible();
      await expectNothingMoved(page, 'a new episode arrived on the show that is open');
      await page.getByRole('button', { name: 'Show', exact: true }).click();
      await expect(page.getByRole('list', { name: /^Episodes of/ }).locator('li').first()).toContainText('Episode 4: Fresh this morning');
      await page.context().close();
    });

    test('the Follow sheet: its contents and a failed follow arrive without moving Close or a button', async ({ browser }) => {
      const page = await open(browser, size);
      const chunk = gate();
      await page.route(/FollowSheet[\w-]*\.js/, async (route) => {
        await chunk.opened;
        await route.continue();
      });
      const feed = gate();
      // What a feed's host answers when it is down.
      await page.route(/substack\.com|dwarkesh|relay\.test|127\.0\.0\.1:4174\/api/, async (route) => {
        await feed.opened;
        await route.fulfill({ status: 500, body: '', headers: { 'access-control-allow-origin': '*' } });
      });
      await page.goto(`${STUB}/#following`);
      const list = page.getByRole('list', { name: 'Suggested shows' });
      await expect(list).toBeVisible();
      await page.getByRole('button', { name: 'Follow a show' }).first().click();
      const sheet = page.getByRole('dialog', { name: 'Find a show or episode' });
      await settle(page);
      chunk.open();
      await expect(sheet.getByRole('list', { name: 'Suggested shows' })).toBeVisible();
      await expectNothingMoved(page, 'the sheet’s contents loaded');
      await sheet.getByRole('button', { name: /^Add / }).first().click();
      await settle(page);
      feed.open();
      await expect(sheet.getByRole('alert')).toBeVisible();
      await expectNothingMoved(page, 'the follow failed');
      await page.context().close();
    });

    test('Settings: the speech model’s download failing by itself moves no switch or button', async ({ browser }) => {
      const page = await open(browser, size);
      const model = gate();
      await page.route(/huggingface\.co/, async (route) => {
        await model.opened;
        await route.fulfill({ status: 503, body: '' });
      });
      await page.goto(`${STUB}/#settings`);
      await expect(page.getByTestId('last-backup')).toBeVisible();
      await page.getByRole('switch', { name: /Write out my words/ }).click();
      await expect(page.getByTestId('transcribe-download')).toBeVisible();
      await settle(page);
      model.open();
      await expect(page.getByText(/speech model didn’t download/)).toBeVisible({ timeout: 30_000 });
      await expectNothingMoved(page, 'the download stopped');
      // A second note stacks beyond the first, whose Close stays where it was.
      const words = page.getByRole('switch', { name: /Write out my words/ });
      // By key: at twice the text size the first note covers the switch.
      await words.press('Space');
      await expect(words).not.toBeChecked();
      await words.press('Space');
      await settle(page);
      await expect(page.locator('.toast-problem')).toHaveCount(2, { timeout: 30_000 });
      await expectNothingMoved(page, 'a second note arrived');
      await page.context().close();
    });
  });
}
