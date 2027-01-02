// Opens the course in the real web player (a production build) through the real link server, both on this machine, and plays it
// through Margins in two sources. Only the narration's address is stood in for: it is served from disk.
//
//   node play_in_web.mjs <order.html> <audio dir> <shots dir> [web origin] [link server]
// Needs: smserver on 127.0.0.1:8899 with links on, `vite preview` of the build on 4180 (README.md has the commands).
import { readFileSync, mkdirSync, statSync, openSync, readSync, closeSync } from 'node:fs';
import { createRequire } from 'node:module';
const { chromium } = createRequire(import.meta.url)('playwright');
const [order, audio, shots, WEB = 'http://127.0.0.1:4180', SERVER = 'http://127.0.0.1:8899'] = process.argv.slice(2);
mkdirSync(shots, { recursive: true });
const ORDER = 'http://order.test/';
const browser = await chromium.launch({ args: ['--disable-features=LocalNetworkAccessChecks', '--autoplay-policy=no-user-gesture-required'] });
const size = { width: 430, height: 900 };
const context = await browser.newContext({ viewport: size, deviceScaleFactor: 2, serviceWorkers: 'block', hasTouch: true, recordVideo: { dir: shots, size } });
await context.route(ORDER, (r) => r.fulfill({ contentType: 'text/html', body: readFileSync(order, 'utf8') }));
await context.route('https://narration.example/**', (route) => {
  const file = `${audio}/${new URL(route.request().url()).pathname.slice(1)}`;
  const total = statSync(file).size;
  const range = /bytes=(\d+)-(\d*)/.exec(route.request().headers().range ?? '');
  const from = range ? Number(range[1]) : 0;
  const to = range ? Math.min(range[2] ? Number(range[2]) : from + (1 << 20), total - 1) : total - 1;
  const bytes = Buffer.alloc(to - from + 1);
  const fd = openSync(file, 'r'); readSync(fd, bytes, 0, bytes.length, from); closeSync(fd);
  return route.fulfill({ status: range ? 206 : 200, body: bytes, headers: { 'content-type': 'audio/mp4', 'accept-ranges': 'bytes', 'access-control-allow-origin': '*', ...(range && { 'content-range': `bytes ${from}-${to}/${total}` }) } });
});
await context.route((u) => u.origin === WEB && /^\/l\/[^/]+\/?$/.test(u.pathname), async (route) => {
  const home = await route.fetch({ url: `${WEB}/` });
  await route.fulfill({ response: home, body: (await home.text()).replace('<head>', '<head>\n<base href="/">') });
});
const page = await context.newPage();
const problems = [];
page.on('pageerror', (e) => problems.push(String(e)));
const shot = (name) => page.screenshot({ path: `${shots}/${name}.png` });
const clock = () => page.getByTestId('audio').evaluate((a) => a.currentTime);
const course = JSON.parse(readFileSync(process.env.PLACED, 'utf8'));

await page.goto(ORDER); await shot('1-order');
for (const [round, index] of (process.env.PIECES ?? '0,3').split(',').map(Number).entries()) {
  const piece = course.pieces[index];
  await page.goto(ORDER);
  await page.locator('.go a:first-child').nth(index).click();
  const arrival = page.getByTestId('arrival');
  await arrival.waitFor({ timeout: 20_000 });
  await page.waitForTimeout(800); await shot(`${round + 2}a-arrival`);
  console.log('arrival:', (await arrival.innerText()).replace(/\s+/g, ' ').slice(0, 400));
  await arrival.getByRole('button', { name: 'Start from the beginning', exact: true }).click();
  await page.locator('.now-playing').getByRole('tab', { name: 'Now' }).click();
  await page.waitForFunction(() => document.querySelector('[data-testid=audio]').currentTime > 0.5, null, { timeout: 15_000 });
  const firstHeard = piece.stops.find((s) => s.heard) ?? piece.stops[0];
  for (const [n, stop] of [piece.stops[0], firstHeard, piece.stops.at(-1)].entries()) {
    await page.getByTestId('audio').evaluate((a, t) => { a.currentTime = t; }, Math.max(0, stop.seconds - 2.5));
    const card = page.getByTestId('arrived-margin').filter({ hasText: stop.note.slice(0, 40) });
    await card.waitFor({ timeout: 15_000 });
    const came = await clock();
    await page.waitForTimeout(500); await shot(`${round + 2}${'bcd'[n]}-margin`);
    console.log(`came up at ${came.toFixed(1)} s, placed at ${stop.seconds.toFixed(1)} s:`, stop.note);
    await page.waitForTimeout(1500);
  }
  await page.locator('.now-playing').getByRole('tab', { name: /Margins/ }).click(); await page.waitForTimeout(600); await shot(`${round + 2}e-margins`);
}
console.log('page errors:', problems.length, problems.slice(0, 3));
await context.close(); await browser.close();
