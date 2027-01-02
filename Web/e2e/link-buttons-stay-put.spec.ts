// Buttons stay put on the web player (#6682; Cole, 2026-12-18: "we should strive to never, ever have a button shift
// underneath someone's finger... if it does cover up the button, it should be dismissible"). A friend opens a share link at
// the smallest phone sizes and listens through every state that arrives on its own: the countdown, a Margin playing, the
// answer row, the app card, the end. Play, every row's buttons, Write and Record and the dock keep their frames, and nothing
// sits over Play. On `main` before #6682 the answer card pushed the rows 152 px and the pill rose over Play.
import { expect, test, type Page } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { ANSWER_OFFER_MS } from '../src/app/logic/answer-prompt.ts';
import { nowTab, serveAudio, serveFixtures, startFromBeginning } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const KEY: string = vector.keyFragment;
const LINK = `${STUB}/l/vectorvoice01#${KEY}`;
const EPISODE = 'Episode 1 (example episode)';
const APP_CARD = 'Leave Margins on your own podcasts and articles';

test.beforeEach(async ({}, info) => {
  test.skip(info.project.name !== 'phone', 'Each case opens its own phone-sized context.');
});

type Frame = [number, number, number, number];
interface Frames {
  play: Frame;
  rows: Frame[];
  actions: Frame[];
  dock: Frame;
}

/** Where Play, the Margins rows' buttons, Write/Record and the dock are, rounded to the pixel. */
async function framesOnNow(page: Page): Promise<Frames> {
  return page.evaluate(() => {
    const frame = (el: Element): [number, number, number, number] => {
      const r = el.getBoundingClientRect();
      return [Math.round(r.x), Math.round(r.y), Math.round(r.width), Math.round(r.height)];
    };
    const play = document.querySelector('.np-body .play-button');
    const dock = document.querySelector('.np-dock');
    if (!play || !dock) throw new Error('Now Playing is not open on Now');
    return {
      play: frame(play),
      rows: [...document.querySelectorAll('.np-margins .margin-list button')].map(frame),
      actions: [...document.querySelectorAll('.np-dock-actions button')].map(frame),
      dock: frame(dock),
    };
  });
}

/** What is drawn on top at five points of Play (its middle and just inside its edge): anything but Play itself. */
async function overPlay(page: Page): Promise<string[]> {
  return page.evaluate(() => {
    const play = document.querySelector('.np-body .play-button');
    if (!play) return ['no Play'];
    const r = play.getBoundingClientRect();
    const cx = r.x + r.width / 2;
    const cy = r.y + r.height / 2;
    const points = [[cx, cy], [cx, r.top + 4], [cx, r.bottom - 4], [r.left + 4, cy], [r.right - 4, cy]];
    return points.flatMap(([x, y]) => {
      const hit = document.elementFromPoint(x, y);
      return hit && (hit === play || play.contains(hit)) ? [] : [`${Math.round(x)},${Math.round(y)}: ${hit?.className || hit?.tagName}`];
    });
  });
}

async function expectStill(page: Page, before: Frames, state: string): Promise<void> {
  const now = await framesOnNow(page);
  expect(now.play, `Play, ${state}`).toEqual(before.play);
  expect(now.rows, `the Margins rows' buttons, ${state}`).toEqual(before.rows);
  expect(now.dock, `the dock, ${state}`).toEqual(before.dock);
  expect(await overPlay(page), `nothing over Play, ${state}`).toEqual([]);
}

const audioTo = (page: Page, seconds: number) => page.getByTestId('audio').evaluate((a: HTMLAudioElement, t) => { a.currentTime = t; }, seconds);

for (const viewport of [{ width: 375, height: 667 }, { width: 375, height: 812 }]) {
  test(`at ${viewport.width}×${viewport.height}, nothing that arrives on its own moves or covers a button on Now (#6682)`, async ({ browser }) => {
    // Seconds of real playback through two Margins.
    test.setTimeout(120_000);
    const context = await browser.newContext({ viewport, hasTouch: true, serviceWorkers: 'block' });
    const page = await context.newPage();
    await serveFixtures(page);
    await serveAudio(page, 'https://example.com/podcast/**');
    await page.clock.install();
    await page.goto(LINK);
    await startFromBeginning(page);
    const playing = page.getByRole('dialog', { name: EPISODE });
    await nowTab(page);
    const line = playing.getByTestId('now-status');

    // At rest: the countdown in the lane, the line under Play says how many and when.
    await expect(playing.getByTestId('next-margin')).toContainText('Next Margin in');
    await expect(line).toHaveText('2 Margins from Web fixture · next at 0:30');
    const rest = await framesOnNow(page);
    expect(rest.rows.length).toBeGreaterThan(0);
    expect(rest.actions.length).toBe(2);
    expect(await overPlay(page)).toEqual([]);

    // The written Margin at 0:30 plays: its words on the line, Skip Margin in the lane, its row filled.
    await audioTo(page, 28);
    await expect(line).toHaveAttribute('data-kind', 'playing', { timeout: 30_000 });
    await expect(line).toContainText('A written Margin at half a minute.');
    await expect(playing.getByTestId('skip-margin')).toBeVisible();
    await expect(playing.locator('.np-margins .margin.is-playing')).toHaveCount(1);
    await expectStill(page, rest, 'while a written Margin plays');
    expect((await framesOnNow(page)).actions).toEqual(rest.actions);

    // It ends: Answer Web fixture in the lane, the Margin's words on the line.
    const answer = playing.getByRole('region', { name: 'Answer Web fixture' });
    await expect(answer).toBeVisible({ timeout: 30_000 });
    // The written Margin's words stay on the line while its row is up.
    await expect(line).toContainText('A written Margin at half a minute.');
    await expectStill(page, rest, 'with the answer row');
    expect((await framesOnNow(page)).actions).toEqual(rest.actions);
    await page.clock.fastForward(ANSWER_OFFER_MS);
    await expect(answer).toHaveCount(0);
    await expect(playing.getByTestId('next-margin')).toBeVisible();
    await expectStill(page, rest, 'after the answer row');

    // The spoken Margin at 2:05, the sender's last: heard to its end, then the answer row, then the app card.
    await audioTo(page, 124);
    await expect(playing.getByTestId('arrived-margin')).toContainText('Web fixture is speaking · 2 of 2', { timeout: 30_000 });
    await expect(line).toHaveAttribute('data-kind', 'playing');
    await expectStill(page, rest, 'while a spoken Margin plays');
    await expect(answer).toBeVisible({ timeout: 30_000 });
    await expectStill(page, rest, 'with the answer row after the last Margin');
    await page.clock.fastForward(ANSWER_OFFER_MS);
    const card = playing.getByRole('region', { name: APP_CARD });
    await expect(card).toBeVisible();
    // The card takes the lane's and Write/Record's room: the dock is no taller, and nothing is over Play.
    await expectStill(page, rest, 'with the app card');
    const cardFrame = await card.boundingBox();
    // Within the dock (its 1 px top rule aside).
    expect(cardFrame && cardFrame.y).toBeGreaterThanOrEqual(rest.dock[1] - 1);
    await expect(playing.getByRole('button', { name: 'Write a Margin' })).toBeHidden();
    // Not now puts it away: Write and Record are back where they were.
    await card.getByRole('button', { name: 'Not now' }).click();
    await expect(card).toHaveCount(0);
    await expect(playing.getByRole('button', { name: 'Write a Margin' })).toBeVisible();
    await expectStill(page, rest, 'after the app card');
    expect((await framesOnNow(page)).actions).toEqual(rest.actions);
    await context.close();
  });
}

test('the Margins tab: the answer row and the pill take the lane, so the rows never move (#6682)', async ({ browser }) => {
  test.setTimeout(90_000);
  const context = await browser.newContext({ viewport: { width: 375, height: 667 }, hasTouch: true, serviceWorkers: 'block' });
  const page = await context.newPage();
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await page.clock.install();
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await playing.getByRole('tab', { name: /Margins/ }).click();
  const frames = () =>
    page.evaluate(() =>
      [...document.querySelectorAll('.np-body-margins button, .np-dock .mc-dock-line button')].map((el) => {
        const r = el.getBoundingClientRect();
        return [Math.round(r.x), Math.round(r.y), Math.round(r.width), Math.round(r.height)];
      }),
    );
  await expect(playing.getByTestId('next-margin')).toBeVisible();
  const rest = await frames();
  expect(rest.length).toBeGreaterThan(3);
  await audioTo(page, 28);
  await expect(playing.getByTestId('skip-margin')).toBeVisible({ timeout: 30_000 });
  expect(await frames(), 'while a Margin plays').toEqual(rest);
  const answer = playing.getByRole('region', { name: 'Answer Web fixture' });
  await expect(answer).toBeVisible({ timeout: 30_000 });
  // On the Margins tab, which has no line under Play, the row names the Margin's moment.
  await expect(answer).toContainText('Answer Web fixture · 0:30');
  expect(await frames(), 'with the answer row').toEqual(rest);
  // The spoken Margin at 2:05 sounds, so it is marked Heard: its row keeps its size, so no button below its words
  // rises (the live check of 2026-12-23 saw 2 to 6 px). The written one at 0:30 stays unheard here: no browser voice.
  await page.clock.fastForward(ANSWER_OFFER_MS);
  await expect(answer).toHaveCount(0);
  await audioTo(page, 124);
  const spoken = playing.getByRole('group', { name: 'Web fixture’s Margin at 2:05' });
  await expect(spoken).toContainText('Playing', { timeout: 30_000 });
  await expect(answer).toBeVisible({ timeout: 30_000 });
  await expect(spoken).toContainText('Heard');
  expect(await frames(), 'once a Margin is marked Heard').toEqual(rest);
  await context.close();
});

test('Margins off from the arrival: the lane says so, and Play and the rows sit where a normal listen has them (#6682)', async ({ browser }) => {
  const viewport = { width: 375, height: 667 };
  const open = async (quiet: boolean) => {
    const context = await browser.newContext({ viewport, hasTouch: true, serviceWorkers: 'block' });
    const page = await context.newPage();
    await serveFixtures(page);
    await serveAudio(page, 'https://example.com/podcast/**');
    await page.goto(LINK);
    if (quiet) await page.getByTestId('arrival').getByRole('button', { name: /^Episode first, Margins later\./ }).click();
    else await startFromBeginning(page);
    await nowTab(page);
    await expect(page.getByTestId(quiet ? 'margins-off' : 'next-margin')).toBeVisible();
    return { context, frames: await framesOnNow(page), over: await overPlay(page) };
  };
  const normal = await open(false);
  const quiet = await open(true);
  expect(quiet.frames).toEqual(normal.frames);
  expect(quiet.over).toEqual([]);
  await normal.context.close();
  await quiet.context.close();
});

test('a long sender name: "Skip to … Margins" stays one line inside the screen, the name alone giving way (#6682)', async ({ browser }) => {
  test.setTimeout(90_000);
  const context = await browser.newContext({ viewport: { width: 375, height: 667 }, hasTouch: true, serviceWorkers: 'block' });
  const page = await context.newPage();
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await page.goto(`${STUB}/l/vectorlongnm1#${KEY}`);
  await page.getByTestId('arrival').getByRole('button', { name: /^Episode first, Margins later\./ }).click();
  await expect(page.getByTestId('margins-off')).toBeVisible();
  await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => { a.currentTime = a.duration - 3; });
  await expect.poll(() => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.ended), { timeout: 30_000 }).toBe(true);
  const pill = page.getByTestId('skip-to-margins');
  await expect(pill).toHaveAccessibleName('Skip to Ben (synthetic test)’s Margins · 1 min');
  const box = await pill.boundingBox();
  expect(box).not.toBeNull();
  if (!box) return;
  expect(box.x).toBeGreaterThanOrEqual(0);
  expect(box.x + box.width).toBeLessThanOrEqual(375);
  // One line: no taller than the lane's 48 px.
  expect(box.height).toBeLessThanOrEqual(48);
  await expect(pill).toContainText('’s Margins · 1 min');
  await context.close();
});

test('the episode can’t play: the line under Play shows its whole first line of words, "Get help" beside them (#6682)', async ({ browser }) => {
  for (const viewport of [{ width: 375, height: 667 }, { width: 390, height: 844 }]) {
    const context = await browser.newContext({ viewport, hasTouch: true, serviceWorkers: 'block' });
    const page = await context.newPage();
    await serveFixtures(page);
    await page.route('https://example.com/podcast/**', (route) => route.fulfill({ status: 404, body: 'Not found', headers: { 'content-type': 'text/html' } }));
    await page.goto(LINK);
    await startFromBeginning(page);
    await nowTab(page);
    const line = page.getByTestId('now-status');
    await expect(line).toHaveAttribute('data-kind', 'unplayable', { timeout: 20_000 });
    const boxes = await line.evaluate((el) => {
      const box = (q: Element | null) => {
        if (!q) return null;
        const r = q.getBoundingClientRect();
        return { top: r.top, bottom: r.bottom, height: r.height };
      };
      return { line: box(el), words: box(el.querySelector('.now-status-words')), help: box(el.querySelector('.help-link')) };
    });
    const { line: l, words: w, help: h } = boxes;
    expect(l && w && h, `${viewport.width}×${viewport.height}`).toBeTruthy();
    if (!l || !w || !h) return;
    // The words sit inside the one-line room, not dropped below its clip.
    expect(w.top, `words top, ${viewport.width}×${viewport.height}`).toBeGreaterThanOrEqual(l.top - 1);
    expect(w.bottom, `words bottom, ${viewport.width}×${viewport.height}`).toBeLessThanOrEqual(l.bottom + 1);
    // "Get help" keeps a 44 pt target, centred on the line.
    expect(h.height).toBeGreaterThanOrEqual(44);
    expect(Math.abs((h.top + h.bottom) / 2 - (l.top + l.bottom) / 2)).toBeLessThanOrEqual(1);
    // Its taller target covers no other control.
    const covered = await line.evaluate((el) => {
      const help = el.querySelector('.help-link');
      if (!help) return ['no help link'];
      const h = help.getBoundingClientRect();
      // Now Playing's own controls: the tab behind the layer is under all of it and can't be tapped.
      const layer = el.closest('dialog, [role="dialog"]');
      if (!layer) return ['no Now Playing layer'];
      return [...layer.querySelectorAll('button, a, input, [role="slider"]')]
        .filter((c) => c !== help && !help.contains(c) && !c.contains(help))
        .filter((c) => {
          const r = c.getBoundingClientRect();
          return r.width > 0 && r.left < h.right && r.right > h.left && r.top < h.bottom && r.bottom > h.top;
        })
        .map((c) => c.getAttribute('aria-label') || c.textContent?.trim() || c.tagName);
    });
    expect(covered, `controls under "Get help", ${viewport.width}×${viewport.height}`).toEqual([]);
    await context.close();
  }
});

test('a long sender name never wraps a Margins row’s head, so marking it Heard can’t push its buttons down (#6682)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 375, height: 667 }, hasTouch: true, serviceWorkers: 'block' });
  const page = await context.newPage();
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await playing.getByRole('tab', { name: /Margins/ }).click();
  const head = playing.getByTestId('mc-row').first().locator('.mc-head');
  const before = await head.boundingBox();
  // The head as a heard row draws it, under a name too long to share the line with "Heard".
  await head.evaluate((el) => {
    const who = el.querySelector('.mc-who');
    if (who) who.textContent = 'Bartholomew Montgomery-Featherstonehaugh of the Sunday Book Club';
    const tag = document.createElement('span');
    tag.className = 'mc-heardtag';
    tag.textContent = 'Heard';
    who?.after(tag);
  });
  expect((await head.boundingBox())?.height).toBe(before?.height);
  await context.close();
});

test('very large text on a narrow phone: a Margins row keeps its sender’s name, nothing scrolls sideways, and its head is as tall heard as unheard (#6864)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 320, height: 667 }, hasTouch: true, serviceWorkers: 'block' });
  const page = await context.newPage();
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await page.goto(LINK);
  await startFromBeginning(page);
  const playing = page.getByRole('dialog', { name: EPISODE });
  await playing.getByRole('tab', { name: /Margins/ }).click();
  const head = playing.getByTestId('mc-row').first().locator('.mc-head');
  await expect(head).toBeVisible();
  // At normal text size every head is one line, an indented reply's too: the first row again, drawn as its reply.
  await head.evaluate((el) => {
    const replies = document.createElement('div');
    replies.className = 'mc-replies';
    replies.append(el.closest('.mc-row')?.cloneNode(true) as Node);
    el.closest('.mc-thread')?.append(replies);
  });
  for (const one of [head, playing.locator('.mc-replies .mc-head')]) expect((await one.boundingBox())?.height).toBeLessThanOrEqual(24);
  for (const root of [16, 24, 32]) {
    for (const who of ['Ada', 'Bartholomew Montgomery-Featherstonehaugh of the Sunday Book Club']) {
      for (const when of ['0:30', 'Plays after the others', 'to Ada Lovelace']) {
        // The head as each state draws it: the unheard dot before the name, or "Playing" or "Heard" in the state's place.
        const seen = await head.evaluate((el, { root, who, when }) => {
          document.documentElement.style.fontSize = `${root}px`;
          const name = el.querySelector('.mc-who') as HTMLElement;
          name.textContent = who;
          const time = [...el.children].find((c) => c.tagName === 'SPAN' && !c.className) as HTMLElement;
          time.textContent = when;
          // A reply to a reply, or a Margin with no time, as the list marks it.
          el.classList.toggle('mc-long', when !== '0:30');
          return ['unheard', 'playing', 'heard'].map((state) => {
            el.querySelectorAll('.mc-dot, .mc-playtag, .mc-heardtag').forEach((n) => n.remove());
            const mark = document.createElement('span');
            if (state === 'unheard') {
              mark.className = 'mc-dot';
              el.prepend(mark);
            } else {
              mark.className = state === 'playing' ? 'mc-playtag' : 'mc-heardtag';
              mark.textContent = state === 'playing' ? 'Playing' : '✓ Heard';
              const slot = el.querySelector('.mc-state');
              if (slot) slot.append(mark);
              else el.querySelector('.mc-spacer')?.before(mark);
            }
            const row = el.closest('.mc-row') as HTMLElement;
            const right = row.getBoundingClientRect().right;
            return {
              state,
              height: Math.round(el.getBoundingClientRect().height),
              name: name.getBoundingClientRect().width,
              // Stacked, the time's line is above the line of "Heard" or "Playing".
              timeFirst: state === 'unheard' || time.getBoundingClientRect().top <= mark.getBoundingClientRect().top,
              spills: [...el.querySelectorAll('span')].filter((s) => s.getBoundingClientRect().right > right + 1).map((s) => s.textContent),
            };
          });
        }, { root, who, when });
        const at = `${root}px, ${who.slice(0, 11)}, ${when}`;
        const sideways = await page.locator('.now-playing').evaluate((el) => el.scrollWidth - el.clientWidth);
        expect(sideways, `sideways scroll, ${at}`).toBeLessThanOrEqual(0);
        for (const s of seen) {
          expect(s.name, `name width, ${s.state}, ${at}`).toBeGreaterThan(root * 1.5);
          // Stacked, at large text. (At 16px a long head keeps the state on the name's line.)
          if (root > 16) expect(s.timeFirst, `the time before the state, ${s.state}, ${at}`).toBe(true);
          expect(s.spills, `past the row’s edge, ${s.state}, ${at}`).toEqual([]);
          expect(s.height, `head height, ${s.state}, ${at}`).toBe(seen[0].height);
        }
      }
    }
  }
  await context.close();
});

test('the arrival’s own list keeps each head on one line on a narrow phone at normal text size (#6864)', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 320, height: 667 }, hasTouch: true, serviceWorkers: 'block' });
  const page = await context.newPage();
  await serveFixtures(page);
  await page.goto(`${STUB}/l/vectorpdf001#${KEY}`);
  const heads = page.getByTestId('listen-row').locator('.mc-head');
  await expect(heads.first()).toBeVisible();
  for (const head of await heads.all()) expect((await head.boundingBox())?.height).toBeLessThanOrEqual(24);
  await context.close();
});

test('tapping Don’t tell leaves the arrival’s start buttons where they are (#7211)', async ({ browser }) => {
  for (const viewport of [{ width: 375, height: 667 }, { width: 320, height: 568 }]) {
    const context = await browser.newContext({ viewport, hasTouch: true, serviceWorkers: 'block' });
    const page = await context.newPage();
    await serveFixtures(page);
    await context.route('**/l/*/packet', async (route) => {
      const response = await route.fetch();
      await route.fulfill({ response, headers: { ...response.headers(), 'x-sm-link-opened': '1' } });
    });
    await page.goto(LINK);
    const arrival = page.getByTestId('arrival');
    await expect(arrival.locator('.arrival-host')).toBeVisible();
    const frames = () =>
      arrival.locator('.arrival-starts button').evaluateAll((all) => all.map((el) => JSON.stringify(el.getBoundingClientRect())));
    const before = await frames();
    expect(before).toHaveLength(3);
    await arrival.getByRole('button', { name: /^Don’t tell/ }).click();
    await expect(arrival.getByTestId('arrival-opened').locator('p > span')).toHaveCount(2);
    expect(await frames()).toEqual(before);
    await context.close();
  }
});
