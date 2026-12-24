// Where focus goes when a web layer closes (#6582, WCAG 2.4.3). Each layer is drawn on its own by e2e/layers/harness.tsx,
// served by a Vite dev server this spec starts, and opened and closed from the keyboard. Closing "See what it does" used
// to drop focus on the page body: its opener, the app card, is gone by then, so focus has to land on the screen's Play.
// Nothing here plays sound; the harness page gets the silence script like every other test page (#3375).
import { fileURLToPath } from 'node:url';
import type { AddressInfo } from 'node:net';
import { expect, test, type Page } from '@playwright/test';
import { createServer, type ViteDevServer } from 'vite';

const web = fileURLToPath(new URL('..', import.meta.url));
let server: ViteDevServer;
let origin = '';

test.beforeAll(async () => {
  process.env.VITE_E2E_SILENT = '1';
  server = await createServer({ root: web, configFile: `${web}vite.config.ts`, logLevel: 'warn', server: { host: '127.0.0.1', port: 0, strictPort: false } });
  await server.listen();
  origin = `http://127.0.0.1:${(server.httpServer!.address() as AddressInfo).port}`;
});

test.afterAll(async () => {
  await server?.close();
});

test.beforeEach(async ({}, info) => {
  test.skip(info.project.name !== 'laptop', 'Keyboard focus: one browser size is enough.');
});

const open = async (page: Page, scene: string) => {
  await page.goto(`${origin}/e2e/layers/index.html?scene=${scene}`);
  await expect(page.locator('#root button').first()).toBeVisible();
};

test('a layer is a named modal dialog, keeps Tab inside, closes on Escape and gives focus back to its opener', async ({ page }) => {
  await open(page, 'layer');
  const opener = page.getByRole('button', { name: 'Open layer' });
  await opener.focus();
  await page.keyboard.press('Enter');
  const layer = page.getByRole('dialog', { name: 'Test layer' });
  await expect(layer).toHaveAttribute('aria-modal', 'true');
  await expect(layer.getByRole('button', { name: 'First' })).toBeFocused();
  // Tab from the last control comes round to the first, and Shift+Tab from the first goes to the last.
  await page.keyboard.press('Tab');
  await expect(layer.getByRole('button', { name: 'Last' })).toBeFocused();
  await page.keyboard.press('Tab');
  await expect(layer.getByRole('button', { name: 'First' })).toBeFocused();
  await page.keyboard.press('Shift+Tab');
  await expect(layer.getByRole('button', { name: 'Last' })).toBeFocused();
  await page.keyboard.press('Escape');
  await expect(layer).toHaveCount(0);
  await expect(opener).toBeFocused();
  // Closing with a button inside does the same.
  await page.keyboard.press('Enter');
  await layer.getByRole('button', { name: 'Last' }).focus();
  await page.keyboard.press('Enter');
  await expect(layer).toHaveCount(0);
  await expect(opener).toBeFocused();
});

for (const how of ['Escape', 'Close'] as const) {
  test(`closing See what it does with ${how} puts focus on the episode's Play, not the page (#6582)`, async ({ page }) => {
    await open(page, 'pitch');
    await page.getByRole('button', { name: 'See what it does' }).focus();
    await page.keyboard.press('Enter');
    const pitch = page.getByRole('dialog', { name: 'What Spoken Margins does' });
    await expect(pitch).toBeVisible();
    await expect(pitch.getByRole('button', { name: 'Close' })).toBeFocused();
    await expect(page.getByRole('button', { name: 'See what it does' })).toHaveCount(0);
    if (how === 'Escape') await page.keyboard.press('Escape');
    else await page.keyboard.press('Enter');
    await expect(pitch).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Play' })).toBeFocused();
  });
}

test('while a layer is open the page behind is inert, focus that lands outside comes back, and inert is undone on close', async ({ page }) => {
  await open(page, 'layer');
  const before = page.getByRole('button', { name: 'Before' });
  const opener = page.getByRole('button', { name: 'Open layer' });
  await opener.focus();
  await page.keyboard.press('Enter');
  const layer = page.getByRole('dialog', { name: 'Test layer' });
  await expect(layer.getByRole('button', { name: 'First' })).toBeFocused();
  await expect(before).toHaveJSProperty('inert', true);
  // Something drawn after the layer opened is not inert: focusing it from a script still lands back in the layer.
  await page.evaluate(() => {
    const late = document.createElement('button');
    late.textContent = 'Late';
    document.body.append(late);
    late.focus();
  });
  await expect(layer.getByRole('button', { name: 'First' })).toBeFocused();
  await page.keyboard.press('Escape');
  await expect(layer).toHaveCount(0);
  await expect(before).toHaveJSProperty('inert', false);
  await expect(opener).toBeFocused();
});

test('with no Get the app, Tab through the ink animations frame never leaves See what it does (#6582)', async ({ page }) => {
  await open(page, 'pitch&app=no');
  await page.getByRole('button', { name: 'See what it does' }).focus();
  await page.keyboard.press('Enter');
  const pitch = page.getByRole('dialog', { name: 'What Spoken Margins does' });
  await expect(pitch.locator('iframe')).toBeAttached();
  await expect(pitch.getByRole('link', { name: 'Get the app' })).toHaveCount(0);
  const insidePitch = () => page.evaluate(() => Boolean(document.querySelector('[data-testid="pitch"]')?.contains(document.activeElement)));
  let backToClose = false;
  for (let i = 0; i < 40 && !backToClose; i += 1) {
    await page.keyboard.press('Tab');
    expect(await insidePitch(), `focus left the layer after Tab ${i + 1}`).toBe(true);
    backToClose = await pitch.getByRole('button', { name: 'Close' }).evaluate((el) => el === document.activeElement);
    if (i > 0) expect(await page.getByTestId('presses').textContent()).toBe('0');
  }
  expect(backToClose, 'Tab came round to Close').toBe(true);
});

test('Escape with focus inside the ink animations frame closes See what it does too (#6582)', async ({ page }) => {
  await open(page, 'pitch');
  await page.getByRole('button', { name: 'See what it does' }).focus();
  await page.keyboard.press('Enter');
  const pitch = page.getByRole('dialog', { name: 'What Spoken Margins does' });
  await expect(pitch.getByRole('button', { name: 'Close' })).toBeFocused();
  // The frame's own controls are drawn by its script: once one is there, Tab goes from Close into the frame.
  const frame = page.frameLocator('iframe.pitch-frame');
  await expect(frame.locator('button').first()).toBeVisible();
  await page.keyboard.press('Tab');
  await expect.poll(() => frame.locator('body').evaluate((body) => body.contains(document.activeElement) && document.activeElement !== body)).toBe(true);
  await page.keyboard.press('Escape');
  await expect(pitch).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Play' })).toBeFocused();
});

test('a held Enter on Close puts focus on Play only once it is up, and never presses Play (#6582)', async ({ page }) => {
  await open(page, 'pitch');
  await page.getByRole('button', { name: 'See what it does' }).focus();
  await page.keyboard.press('Enter');
  const pitch = page.getByRole('dialog', { name: 'What Spoken Margins does' });
  await expect(pitch.getByRole('button', { name: 'Close' })).toBeFocused();
  await page.keyboard.down('Enter');
  await expect(pitch).toHaveCount(0);
  // Two frames on, past the one focus used to come back in, the key repeats while held: nothing has focus yet, so
  // nothing is pressed.
  await page.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))));
  await page.keyboard.down('Enter');
  await page.keyboard.down('Enter');
  await expect(page.getByRole('button', { name: 'Play' })).not.toBeFocused();
  await page.keyboard.up('Enter');
  await expect(page.getByRole('button', { name: 'Play' })).toBeFocused();
  await expect(page.getByTestId('presses')).toHaveText('0');
});
