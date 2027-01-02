// The app's own article reader, outside the app: the page's HTML with its scripts, pictures and everything else blocked,
// then the bundled capture script (App/SharedResources/browserTextCapture.js) as AppOwnedReadablePageExtractor runs it.
//
//   node read_page.mjs <out dir> <name> <https url> [<name> <url> ...]
//
// Writes <name>.page.json: {requestedURL, status, htmlBytes, text, source}. One page at a time, as the phone does, once
// each: a page already in <out dir> is not asked for again. A page over the app's 1 MB limit, or one that answers 400 or
// more, is reported as the app would refuse it. Chromium, not WebKit: the phone's engine can differ.
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const { chromium } = createRequire(import.meta.url)('playwright');
const script = readFileSync(fileURLToPath(new URL('../../App/SharedResources/browserTextCapture.js', import.meta.url)), 'utf8');
const [out, ...pairs] = process.argv.slice(2);
const MAX = 1024 * 1024;
const browser = await chromium.launch();
let failed = 0;
for (let i = 0; i + 1 < pairs.length; i += 2) {
  const [name, url] = [pairs[i], pairs[i + 1]];
  const file = `${out}/${name}.page.json`;
  if (existsSync(file)) { console.log(`kept\t${name}`); continue; }
  const context = await browser.newContext({ serviceWorkers: 'block' });
  const page = await context.newPage();
  await page.route('**/*', (route) => (route.request().resourceType() === 'document' ? route.continue() : route.abort()));
  try {
    const response = await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 30_000 });
    const status = response?.status() ?? 0;
    const htmlBytes = (await response.body()).length;
    if (status >= 400) throw new Error(`The site answered with HTTP ${status} instead of the article.`);
    if (htmlBytes > MAX) throw new Error(`The article exceeds the 1 MB safety limit (${htmlBytes} bytes).`);
    await page.evaluate(script);
    const payload = await page.evaluate(() => globalThis.SpokenMarginsBrowserTextCapture.captureReadablePage(document));
    if (!payload?.text?.trim()) throw new Error('No readable article text was found.');
    writeFileSync(file, JSON.stringify({ requestedURL: url, status, htmlBytes, text: payload.text, source: payload.source }, null, 1));
    console.log(`read\t${name}\t${payload.text.split(/\s+/).length} words\t${payload.source.title}`);
  } catch (error) {
    failed += 1;
    console.log(`refused\t${name}\t${url}\t${String(error.message).split('\n')[0]}`);
  }
  await context.close();
}
await browser.close();
process.exit(failed ? 1 : 0);
