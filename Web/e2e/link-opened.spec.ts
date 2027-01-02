// Opened marks on the link arrival (#5275), against the local link stub. The stub answers like a server from before
// #5275; these tests add its `X-SM-Link-Opened: 1` header to the packet answer and catch `POST /l/<id>/opened` in the
// page, so nothing reaches a real server. What a friend sees: one line under "From …" with Don't tell, and the first
// start control sends exactly the opened-token, once.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page } from '@playwright/test';
import { serveAudio, serveFixtures } from './fixtures.ts';

const STUB = 'http://127.0.0.1:4174';
const WEB = `http://127.0.0.1:${Number(process.env.SM_E2E_PORT ?? 4173)}`;
const RELAY = 'https://relay.test';
const vector = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/share-link-sealing-vector.json', import.meta.url)), 'utf8'),
);
const LINK = `${STUB}/l/vectorvoice01#${vector.keyFragment as string}`;
const NOTICE = 'When you open these Margins, Web fixture can see that you did.';

test.beforeEach(async ({}, info) => {
  test.skip(info.project.name !== 'phone', 'One size is enough for one line and one request.');
});

// What the server answers a mark it took, from the table its own tests compare with its handlers (#7264).
const KEPT: number = JSON.parse(
  readFileSync(fileURLToPath(new URL('../../research/B4/contracts/fixtures/link-stub-replies.json', import.meta.url)), 'utf8'),
)['opened.kept'].status;

/** The page, with the packet answering as a server that keeps marks (or not), and every opened post recorded. */
async function friend(page: Page, offers: boolean): Promise<string[]> {
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  const posts: string[] = [];
  await page.context().route('**/l/*/packet', async (route) => {
    const response = await route.fetch();
    await route.fulfill({ response, headers: { ...response.headers(), ...(offers ? { 'x-sm-link-opened': '1' } : {}) } });
  });
  await page.context().route('**/l/*/opened', async (route) => {
    posts.push(`${route.request().method()} ${route.request().postData() ?? ''}`);
    await route.fulfill({ status: KEPT });
  });
  return posts;
}

test('the first start control sends the token once, and the notice goes', async ({ page }) => {
  const posts = await friend(page, true);
  await page.goto(LINK);
  const arrival = page.getByTestId('arrival');
  await expect(arrival.getByTestId('arrival-opened')).toHaveText(`${NOTICE} Don’t tell Web fixture`);
  await arrival.getByRole('button', { name: 'Start from the beginning', exact: true }).click();
  await expect.poll(() => posts.length).toBe(1);
  expect(posts[0]).toMatch(/^POST [0-9a-f]{64}$/);
  // Once the page has stored the link as signalled, opening it again shows no notice and sends nothing.
  await expect
    .poll(() =>
      page.evaluate(
        () =>
          new Promise<boolean>((resolve) => {
            const open = indexedDB.open('spoken-margins');
            open.onsuccess = () => {
              const get = open.result.transaction('settings').objectStore('settings').get('openedSignalled');
              get.onsuccess = () => resolve(Object.hasOwn(get.result?.value ?? {}, 'vectorvoice01'));
              get.onerror = () => resolve(false);
            };
            open.onerror = () => resolve(false);
          }),
      ),
    )
    .toBe(true);
  const again = await page.context().newPage();
  await serveFixtures(again);
  await serveAudio(again, 'https://example.com/podcast/**');
  await again.goto(LINK);
  await expect(again.getByTestId('arrival').getByRole('heading', { level: 1 })).toBeVisible();
  await expect(again.getByTestId('arrival-opened')).toHaveCount(0);
  await again.getByTestId('arrival').getByRole('button', { name: 'Start from the beginning', exact: true }).click();
  await again.locator('.now-playing').waitFor();
  expect(posts.length, 'a link this browser already signalled is not signalled again').toBe(1);
});

test('Don’t tell turns the switch off and swaps the notice; nothing is sent', async ({ page }) => {
  const posts = await friend(page, true);
  await page.goto(LINK);
  const arrival = page.getByTestId('arrival');
  await arrival.getByRole('button', { name: 'Don’t tell Web fixture' }).click();
  await expect(arrival.getByTestId('arrival-opened')).toHaveText('Web fixture won’t be told. Change this in Settings.');
  await arrival.getByRole('button', { name: 'Start from the beginning', exact: true }).click();
  await page.locator('.now-playing').waitFor();
  expect(posts).toEqual([]);
});

test('a server that keeps no marks shows no notice and gets no post', async ({ page }) => {
  const posts = await friend(page, false);
  await page.goto(LINK);
  const arrival = page.getByTestId('arrival');
  await expect(arrival.getByRole('heading', { level: 1 })).toBeVisible();
  await expect(arrival.getByTestId('arrival-opened')).toHaveCount(0);
  await arrival.getByRole('button', { name: 'Start from the beginning', exact: true }).click();
  await page.locator('.now-playing').waitFor();
  expect(posts).toEqual([]);
});

test('an introduction link shows no notice and gets no post: nobody reads its opens (#4784)', async ({ page }) => {
  // `introvoice01` carries `answers: "none"` in its sealed preview, as `make-share-link --intro` seals it. The server
  // still offers marks, but a Mac introduction link has no sending app to read them, so the page claims nothing.
  const posts = await friend(page, true);
  await page.goto(`${STUB}/l/introvoice01#${vector.keyFragment as string}`);
  const arrival = page.getByTestId('arrival');
  await expect(arrival.getByRole('heading', { level: 1 })).toBeVisible();
  // Past the moment the preview has answered, so a notice that came late would be on screen by now.
  await expect.poll(() => page.evaluate(() => performance.getEntriesByType('resource').some((e) => e.name.includes('/preview')))).toBe(true);
  await page.waitForTimeout(500);
  await expect(arrival.getByTestId('arrival-opened')).toHaveCount(0);
  await arrival.getByRole('button', { name: 'Start from the beginning', exact: true }).click();
  await page.locator('.now-playing').waitFor();
  expect(posts).toEqual([]);
});

test('with the app and the link server on different origins, as in production, Play still sends the token', async ({ page }) => {
  // In production the app (app.spokenmargins.com) and the link server are different origins. A cross-origin `no-cors`
  // post that asks for `redirect: 'error'` fails in the browser before it leaves, so no friend's open ever reached
  // the sender (found on the real server, 2026-12-01). The stub above serves the app and the links from one origin,
  // which hid it. Here the app is the build on 4173, whose link server is https://relay.test, answered by the stub.
  await serveFixtures(page);
  await serveAudio(page, 'https://example.com/podcast/**');
  const context = page.context();
  await context.route(
    (url) => url.origin === WEB && /^\/l\/[^/]+\/?$/.test(url.pathname),
    async (route) => {
      const home = await route.fetch({ url: `${WEB}/` });
      await route.fulfill({ response: home, body: (await home.text()).replace('<head>', '<head>\n    <base href="/" />') });
    },
  );
  const posts: string[] = [];
  const origins: (string | null)[] = [];
  await context.route(`${RELAY}/**`, async (route) => {
    const url = new URL(route.request().url());
    if (url.pathname.endsWith('/opened')) {
      origins.push(await route.request().headerValue('origin'));
      posts.push(`${route.request().method()} ${route.request().postData() ?? ''}`);
      await route.fulfill({ status: KEPT });
      return;
    }
    const answer = await route.fetch({ url: `${STUB}${url.pathname}${url.search}` });
    const offers = url.pathname.endsWith('/packet') ? { 'x-sm-link-opened': '1', 'access-control-expose-headers': 'X-SM-Link-Opened' } : {};
    await route.fulfill({ response: answer, headers: { ...answer.headers(), 'access-control-allow-origin': '*', ...offers } });
  });
  await page.goto(`${WEB}/l/vectorvoice01#${vector.keyFragment as string}`);
  const arrival = page.getByTestId('arrival');
  await expect(arrival.getByTestId('arrival-opened')).toHaveText(`${NOTICE} Don’t tell Web fixture`);
  await arrival.getByRole('button', { name: 'Start from the beginning', exact: true }).click();
  await expect.poll(() => posts.length).toBe(1);
  expect(posts[0]).toMatch(/^POST [0-9a-f]{64}$/);
  expect(origins, 'the post crossed from the app to the link server').toEqual([WEB]);
});

test('on the listen-here card (an article link), the notice shows and Hear sends the token (#5351)', async ({ page }) => {
  const posts = await friend(page, true);
  await page.goto(`${STUB}/l/vectorarticle1#${vector.keyFragment as string}`);
  const card = page.getByTestId('arrival-listen');
  await expect(card.getByTestId('arrival-opened')).toHaveText(`${NOTICE} Don’t tell Web fixture`);
  await card.getByRole('button', { name: 'Hear Web fixture’s Margins' }).click();
  await expect.poll(() => posts.length).toBe(1);
  expect(posts[0]).toMatch(/^POST [0-9a-f]{64}$/);
  await expect(card.getByTestId('arrival-opened')).toHaveCount(0);
});
