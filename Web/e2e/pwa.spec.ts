// Installability: the manifest (with the `.spokenmargins` share target), and a service worker that opens
// the app shell with no network.
import { expect, test, type APIRequestContext, type Page } from '@playwright/test';

test.use({ serviceWorkers: 'allow' });

test('the manifest makes the app installable and accepts shared Margin files', async ({ request }) => {
  const manifest = await (await request.get('./manifest.webmanifest')).json();
  expect(manifest.display).toBe('standalone');
  expect(manifest.start_url).toBe('./');
  const sizes = manifest.icons.map((i: { sizes: string }) => i.sizes);
  expect(sizes).toEqual(expect.arrayContaining(['192x192', '512x512']));
  expect(manifest.share_target.method).toBe('POST');
  expect(manifest.share_target.params.files[0].accept).toContain('.spokenmargins');
  for (const icon of manifest.icons) expect((await request.get(`./${icon.src}`)).ok()).toBe(true);
});

test('the app shell opens offline once the service worker has it', async ({ page, context }) => {
  await page.goto('./');
  await page.evaluate(() => navigator.serviceWorker.ready);
  await page.reload();
  await expect.poll(() => page.evaluate(() => Boolean(navigator.serviceWorker.controller))).toBe(true);

  await context.setOffline(true);
  await page.reload();
  await expect(page.getByRole('heading', { name: 'Library' })).toBeVisible();
  await expect(page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name: 'Margins' })).toBeVisible();
  await context.setOffline(false);
});

test('a new version takes over while the app is still open, not when every tab is closed (#7266)', async ({ page }) => {
  await page.goto('./');
  await page.evaluate(() => navigator.serviceWorker.ready);
  await page.reload();
  await expect.poll(() => page.evaluate(() => Boolean(navigator.serviceWorker.controller))).toBe(true);
  // The same worker under a new script address is a new version to the browser: it installs beside the one in charge.
  await page.evaluate(() => navigator.serviceWorker.register('./sw.js?next'));
  await expect.poll(() => page.evaluate(() => navigator.serviceWorker.controller?.scriptURL ?? ''), { timeout: 15_000 }).toContain('sw.js?next');
});

test('a file shared to the installed app reaches the app through the service worker', async ({ page, request }) => {
  // Post the way Android does, to the manifest's own action and field name, so the manifest and the
  // service worker have to agree.
  const { share_target: share } = await (await request.get('./manifest.webmanifest')).json();
  await page.goto('./');
  await page.evaluate(() => navigator.serviceWorker.ready);
  await page.reload();
  await expect.poll(() => page.evaluate(() => Boolean(navigator.serviceWorker.controller))).toBe(true);

  const landed = await page.evaluate(
    async ({ action, field }) => {
      const form = new FormData();
      form.append(field, new File([new Uint8Array([80, 75, 3, 4])], 'from-a-friend.spokenmargins'));
      const response = await fetch(action, { method: 'POST', body: form });
      const keys = await (await caches.open('sm-shared-files')).keys();
      return { url: response.url, parked: keys.length };
    },
    { action: share.action as string, field: share.params.files[0].name as string },
  );
  // The worker answered with its redirect to `?shared=1` (a redirect made by a service worker doesn't
  // set `response.redirected`, so the landing address is the check).
  expect(new URL(landed.url).searchParams.has('shared')).toBe(true);
  expect(landed.parked).toBe(1);

  // Opening the app there hands the file to the packet reader and empties the parking cache. Until the
  // packet reader lands (#2984), the reader refuses it, which shows as a problem naming the file.
  await page.goto(landed.url);
  await expect(page.getByRole('alert')).toContainText('from-a-friend.spokenmargins');
  await expect.poll(() => page.evaluate(async () => (await (await caches.open('sm-shared-files')).keys()).length)).toBe(0);
});

/** The lists the build wrote into the service worker: the shell everyone downloads, and the opt-in files. */
async function precacheLists(request: APIRequestContext) {
  const sw = await (await request.get('./sw.js')).text();
  const list = (name: string): string[] => JSON.parse(new RegExp(`const ${name} = (\\[.*?\\]);`).exec(sw)?.[1] ?? 'null');
  return { shell: list('SHELL'), optIn: list('OPT_IN') };
}

/** Starts a module worker from `url` and says whether its script loaded. */
function startWorker(page: Page, url: string): Promise<string> {
  return page.evaluate(
    (src) =>
      new Promise<string>((resolve) => {
        const worker = new Worker(src, { type: 'module', name: 'transcription' });
        worker.onerror = () => resolve('failed');
        setTimeout(() => {
          worker.terminate();
          resolve('loaded');
        }, 1500);
      }),
    url,
  );
}

test('the offline precache leaves out the transcription worker, which is kept only once it has been loaded', async ({ page, context, request }, info) => {
  const { shell, optIn } = await precacheLists(request);
  // What a listener downloads: the test builds' page also carries the silence script (e2e/silence, #3375), which no
  // shipped page has, so it is not counted (#6248).
  let bytes = 0;
  for (const path of shell) {
    const body = await (await request.get(path)).body();
    bytes += path === './' ? Buffer.byteLength(body.toString('utf8').replace(/<script id="sm-e2e-silent">[\s\S]*?<\/script>/, '')) : body.length;
  }
  info.annotations.push({ type: 'precache', description: `${shell.length} files, ${bytes} bytes` });
  console.log(`precache: ${shell.length} files, ${(bytes / 1e6).toFixed(2)} MB; opt-in: ${optIn.join(', ')}`);
  expect(shell.filter((path) => /worker|ort-wasm/.test(path))).toEqual([]);
  // The shell was 0.38 MB before transcription (#3024) and 0.94 MB with its worker in it. The Margins tab and arrival
  // preview (part of #3216) took it from about 0.47 MB to 0.50 MB, later work to just under 0.55 MB, and the reply box
  // (#4675) to about 0.56 MB, later work to about 0.59 MB, and pinning a podcast's copy and placing a friend's Margins on
  // it (#6017; its scan itself loads on demand, outside the shell) to about 0.60 MB, and the answer offer and app card
  // (#5802; the ink animations load on demand, outside the shell) to about 0.616 MB, and its audit's fixes (the level
  // wave, the file instead, the answered card) to about 0.620 MB, and later work to about 0.6297 MB, so the app icons were losslessly recompressed
  // (#6183: 642 bytes back, the same pixels) when keeping a friend's Margins the friend's needed about 450. Search, feed
  // reading and voice lookups then moved out of the shell (#6248, src/app/online-sources.ts), taking it to about 0.627 MB
  // with #6184's clip matching in. The share-link page and the Follow sheet then loaded on demand (#6248, src/app/on-demand.ts),
  // and the test builds' silence script stopped counting, taking it to about 0.599 MB, and later work to about 0.63 MB. The link check's
  // new rules (#6555) run at the moment of sending, so they stay in the shell: 0.632 MB, later work about 0.648 MB. The tasters at
  // a friend's item's end (#6490) load on demand with their own styles, outside the shell, adding about 0.0007 MB: 0.6485 MB.
  // The moved-audio look-up after a failed load (#6545) runs in the player, offline-capable like the rest of it: 0.656 MB.
  // Then what only an online screen runs moved out (#6873: feed and page reading, and from the share-link page the listen
  // card's answer panel and its own helpers), and the 512px icon left the shell (offline, the lock screen uses the 192px one).
  // With all of that: 629,677 bytes. 0.66 MB still fails long before a worker gets in.
  expect(bytes).toBeLessThan(660_000);
  expect(optIn).toHaveLength(1);
  expect(optIn[0]).toMatch(/^\.\/assets\/opt-in\/worker-[\w-]+\.js$/);
  const worker = optIn[0] as string;

  await page.goto('./');
  await page.evaluate(() => navigator.serviceWorker.ready);
  await page.reload();
  await expect.poll(() => page.evaluate(() => Boolean(navigator.serviceWorker.controller))).toBe(true);
  const kept = () =>
    page.evaluate(async () => {
      const urls: string[] = [];
      for (const key of await caches.keys()) for (const r of await (await caches.open(key)).keys()) urls.push(r.url);
      return urls.filter((url) => url.includes('/opt-in/'));
    });
  expect(await kept()).toEqual([]);

  // What turning transcription on does first: the page starts the worker, which fetches its script.
  expect(await startWorker(page, worker)).toBe('loaded');
  await expect.poll(kept).toEqual([new URL(worker, page.url()).href]);

  // Offline, a fresh page still starts it.
  await context.setOffline(true);
  await page.reload();
  await expect(page.getByRole('heading', { name: 'Library' })).toBeVisible();
  expect(await startWorker(page, worker)).toBe('loaded');
  await context.setOffline(false);
});
