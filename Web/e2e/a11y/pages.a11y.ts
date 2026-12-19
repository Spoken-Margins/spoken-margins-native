// The accessibility scan (#6198): every page and state a listener meets on spokenmargins.com, in the web listener and
// from a share link, checked with axe-core's WCAG 2.0, 2.1 and 2.2 level A and AA rules, then a keyboard-only walk of a
// share link's main path (arrive, start, reach the player's tabs, close). Configuration and how to run: playwright.config.ts.
//
// It writes findings and does not judge them: a page with violations still passes, and summary.md lists them. A test
// fails only when the page or state it scans can't be reached, so the scan never reports a clean page it didn't see.
// axe checks only what a machine can; contrast over images, reading order and whether words make sense need a person.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page, type TestInfo } from '@playwright/test';
import { nowTab, serveAudio, serveFixtures } from '../fixtures.ts';

const OUT = process.env.SM_A11Y_DIR ?? fileURLToPath(new URL('../../../artifacts/a11y', import.meta.url));
const AXE = readFileSync(createRequire(import.meta.url).resolve('axe-core/axe.min.js'), 'utf8');
const TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'];
const SITE = `http://127.0.0.1:${Number(process.env.SM_A11Y_SITE_PORT ?? 4175)}`;
const STUB = 'http://127.0.0.1:4174';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const KEY: string = vector.keyFragment;
const LINK = `${STUB}/l/vectorvoice01#${KEY}`;
const EPISODE = 'Episode 1 (example episode)';

/** The Site/ pages, by path. A new page joins this list: Site/accessibility/ says the scan covers every page. */
const SITE_PAGES = ['/', '/accessibility/', '/privacy/', '/terms/', '/support/', '/content-policy/', '/copyright/', '/friends/', '/join/', '/voices/', '/quiz/'];

type Violation = { id: string; impact: string | null; help: string; helpUrl: string; tags: string[]; nodes: { target: string[]; failureSummary?: string }[] };
const found: { page: string; violations: Violation[]; incomplete: number }[] = [];

async function scan(page: Page, info: TestInfo, name: string): Promise<void> {
  await page.waitForLoadState('load');
  await page.addScriptTag({ content: AXE });
  const result = await page.evaluate(async (tags) => {
    // @ts-expect-error axe is the injected global.
    const r = await window.axe.run(document, { runOnly: { type: 'tag', values: tags }, resultTypes: ['violations', 'incomplete'] });
    return {
      violations: r.violations.map((v: Violation) => ({
        id: v.id, impact: v.impact, help: v.help, helpUrl: v.helpUrl, tags: v.tags,
        nodes: v.nodes.map((n) => ({ target: n.target, failureSummary: n.failureSummary })),
      })),
      incomplete: r.incomplete.map((v: Violation) => ({ id: v.id, help: v.help, count: v.nodes.length })),
    };
  }, TAGS);
  const key = `${info.project.name}-${name}`;
  mkdirSync(OUT, { recursive: true });
  writeFileSync(join(OUT, `${key}.json`), JSON.stringify({ url: page.url().replace(/#.*/, '#<key>'), ...result }, null, 2));
  await page.screenshot({ path: join(OUT, `${key}.png`) });
  found.push({ page: name, violations: result.violations, incomplete: result.incomplete.length });
}

test.afterAll(async ({}, info) => {
  const lines = [`# Accessibility scan, ${info.project.name}`, '', `axe-core rules tagged ${TAGS.join(', ')}.`, ''];
  for (const { page, violations, incomplete } of found) {
    const count = violations.reduce((n, v) => n + v.nodes.length, 0);
    lines.push(`## ${page}: ${violations.length} rules failed on ${count} elements; ${incomplete} rules need a person to judge`);
    for (const v of violations) {
      lines.push(`- ${v.id} (${v.impact}): ${v.help}. ${v.nodes.length} elements, first ${v.nodes[0]?.target.join(' ')}`);
    }
    lines.push('');
  }
  mkdirSync(OUT, { recursive: true });
  writeFileSync(join(OUT, `summary-${info.project.name}.md`), lines.join('\n'));
});

test('spokenmargins.com pages', async ({ page }, info) => {
  for (const path of SITE_PAGES) {
    const response = await page.goto(`${SITE}${path}`);
    expect(response?.status(), path).toBe(200);
    await scan(page, info, `site${path.replace(/\/$/, '').replace(/\//g, '-') || '-home'}`);
  }
});

test('the web listener with nothing in it yet', async ({ page }, info) => {
  await page.goto(`${STUB}/`);
  await expect(page.getByRole('navigation', { name: 'Sections' })).toBeVisible();
  await scan(page, info, 'web-first-visit');
  await page.goto(`${STUB}/#margins`);
  await expect(page.getByRole('button', { name: 'Open a link' })).toBeVisible();
  await scan(page, info, 'web-margins-tab');
  await page.getByRole('button', { name: 'Open a link' }).click();
  await expect(page.getByRole('textbox', { name: 'A friend’s Spoken Margins link' })).toBeVisible();
  await scan(page, info, 'web-open-a-link');
});

test('a share link: arrival, the player tabs, and a link that has expired', async ({ page }, info) => {
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await page.goto(LINK);
  const arrival = page.getByTestId('arrival');
  await expect(arrival.getByRole('heading', { name: EPISODE })).toBeVisible();
  await scan(page, info, 'link-arrival');
  await arrival.getByRole('button', { name: 'Start from the beginning', exact: true }).click();
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing).toBeVisible();
  await nowTab(page);
  await scan(page, info, 'link-player-now');
  // The web player has two tabs, Now and Margins.
  await playing.getByRole('tab', { name: 'Margins' }).click();
  await expect(playing.getByRole('tab', { name: 'Margins' })).toHaveAttribute('aria-selected', 'true');
  await scan(page, info, 'link-player-margins');
  await page.goto(`${STUB}/l/expired00001#${KEY}`);
  await expect(page.getByRole('heading', { name: 'This link has expired.' })).toBeVisible();
  await scan(page, info, 'link-expired');
});

test('the link server page and its report form', async ({ page }, info) => {
  const seeded = join(tmpdir(), 'sm-landing-seeded-link.txt');
  await expect.poll(() => existsSync(seeded), { timeout: 15_000 }).toBe(true);
  const link = readFileSync(seeded, 'utf8').trim();
  const { origin, pathname } = new URL(link);
  await page.goto(link);
  await scan(page, info, 'server-link-page');
  await page.goto(`${origin}${pathname}?report`);
  await expect(page.locator('form')).toBeVisible();
  await scan(page, info, 'server-report-form');
});

/** What the keyboard is on: its role, its name, and whether a focus ring shows. */
async function focused(page: Page): Promise<{ tag: string; role: string; name: string; ring: boolean; inView: boolean }> {
  return page.evaluate(() => {
    const el = document.activeElement as HTMLElement | null;
    if (!el || el === document.body) return { tag: 'body', role: '', name: '', ring: false, inView: true };
    const style = getComputedStyle(el);
    const ring = (style.outlineStyle !== 'none' && parseFloat(style.outlineWidth) > 0) || style.boxShadow !== 'none';
    const box = el.getBoundingClientRect();
    const inView = box.bottom > 0 && box.top < innerHeight && box.width > 0 && box.height > 0;
    const labelled = el.getAttribute('aria-labelledby')?.split(/\s+/).map((id) => document.getElementById(id)?.textContent ?? '').join(' ');
    const label = (el as HTMLInputElement).labels?.[0]?.textContent;
    const name = (el.getAttribute('aria-label') ?? labelled ?? label ?? el.textContent ?? '').replace(/\s+/g, ' ').trim().slice(0, 60);
    const kind = el instanceof HTMLInputElement ? `${el.tagName.toLowerCase()}[type=${el.type}]` : el.tagName.toLowerCase();
    return { tag: kind, role: el.getAttribute('role') ?? '', name, ring, inView };
  });
}

test('keyboard only: a share link from arrival to the playing episode and back', async ({ page }, info) => {
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  await page.goto(LINK);
  await expect(page.getByTestId('arrival').getByRole('heading', { name: EPISODE })).toBeVisible();
  const walk: string[] = [`# Keyboard walk, ${info.project.name}`, '', '## Arrival: Tab from the top until "Start from the beginning"', ''];
  let reached = false;
  for (let i = 1; i <= 40 && !reached; i += 1) {
    await page.keyboard.press('Tab');
    const f = await focused(page);
    walk.push(`${i}. ${f.tag}${f.role ? `[${f.role}]` : ''} "${f.name}"${f.ring ? '' : ' (NO FOCUS RING)'}${f.inView ? '' : ' (OUT OF VIEW)'}`);
    reached = f.name === 'Start from the beginning';
  }
  walk.push('', reached ? 'Reached the start button.' : 'NOT REACHED in 40 Tabs.');
  expect(reached, 'Tab reaches "Start from the beginning"').toBe(true);
  await page.keyboard.press('Enter');
  const playing = page.getByRole('dialog', { name: EPISODE });
  await expect(playing).toBeVisible();
  await expect.poll(() => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.currentTime), { timeout: 10_000 }).toBeGreaterThan(0.3);
  walk.push('', 'Enter started the episode; Now Playing opened and the clock advanced.', '', '## Now Playing: where focus went, then 30 Tabs', '');
  const start = await focused(page);
  walk.push(`Focus after Enter: ${start.tag}${start.role ? `[${start.role}]` : ''} "${start.name}"`, '');
  for (let i = 1; i <= 30; i += 1) {
    await page.keyboard.press('Tab');
    const f = await focused(page);
    const inside = await page.evaluate(() => !!document.activeElement?.closest('[role="dialog"]'));
    walk.push(`${i}. ${f.tag}${f.role ? `[${f.role}]` : ''} "${f.name}"${f.ring ? '' : ' (NO FOCUS RING)'}${inside ? '' : ' (OUTSIDE THE DIALOG)'}`);
  }
  // The names a screen reader reads for the player's tabs (a count badge can run into its tab's word).
  walk.push('', '## The tabs, as a screen reader is given them', '', '```', await playing.getByRole('tablist').ariaSnapshot(), '```');
  await page.keyboard.press('Escape');
  const closedByEscape = !(await playing.isVisible());
  walk.push('', `Escape ${closedByEscape ? 'closed' : 'did not close'} Now Playing.`);
  mkdirSync(OUT, { recursive: true });
  writeFileSync(join(OUT, `keyboard-${info.project.name}.md`), walk.join('\n') + '\n');
  // What a screen reader is given on the arrival: the accessibility tree, as text.
  await page.goto(LINK);
  await expect(page.getByTestId('arrival').getByRole('heading', { name: EPISODE })).toBeVisible();
  writeFileSync(join(OUT, `tree-arrival-${info.project.name}.yaml`), await page.locator('body').ariaSnapshot());
});
