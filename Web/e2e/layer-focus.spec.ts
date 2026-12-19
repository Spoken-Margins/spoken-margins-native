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
