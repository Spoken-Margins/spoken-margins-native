// #7136: the note that confirms an opened Margin file sat over Play, Write and Record for 6 seconds with no way to close
// it. Taps passed through it, so only comparing boxes catches a covered button.
import { expect, test, type Page } from '@playwright/test';
import { fileURLToPath } from 'node:url';
import { serveFixtures, shot } from './fixtures.ts';

const KIT = fileURLToPath(new URL('../../docs/sharing-test-kit/packets/kit-1-episode-a.spokenmargins', import.meta.url));

test.beforeEach(async ({ page }) => {
  await serveFixtures(page);
});

/** Every control of the player that the note's box overlaps, the Margins tab's filter included. */
function covered(page: Page): Promise<string[]> {
  return page.evaluate(() => {
    const note = document.querySelector('.toast-info')!.getBoundingClientRect();
    const controls = document.querySelectorAll('.now-playing button, .now-playing .scrubber');
    return [...controls]
      .filter((el) => {
        const r = el.getBoundingClientRect();
        return r.width > 0 && r.left < note.right && r.right > note.left && r.top < note.bottom && r.bottom > note.top;
      })
      .map((el) => el.getAttribute('aria-label') || el.textContent || el.tagName);
  });
}

for (const [width, height] of [[375, 667], [375, 812], [1280, 800]] as const) {
  test(`the opened-file note leaves the player's buttons clear at ${width}×${height}, and closes`, async ({ page }, info) => {
    await page.setViewportSize({ width, height });
    await page.goto('./');
    await page.getByTestId('margin-file').setInputFiles(KIT);
    const note = page.locator('.toast-info');
    await expect(note).toContainText('Opened 4 Margins');
    // A mouse resting on the note holds it, so the checks below don't race its 6 seconds.
    await note.hover({ force: true }); // forced, so the old pass-through note fails below on its boxes
    for (const tab of ['Margins', 'Now']) {
      await page.getByRole('tab', { name: new RegExp(`^${tab}`) }).click();
      await note.hover({ force: true }); // forced, so the old pass-through note fails below on its boxes
      expect(await covered(page), `${tab} tab`).toEqual([]);
      await shot(page, info, `7136-${tab.toLowerCase()}-${width}x${height}`);
    }
    await note.getByRole('button', { name: 'Close' }).click();
    await expect(note).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Close Now Playing' })).toBeFocused();
  });
}

// #7160: at very large text the same note was tall enough to lie over Write and Record until it was closed.
test('at 320×568 with 200% text the opened-file note leaves Write and Record clear', async ({ page }, info) => {
  await page.setViewportSize({ width: 320, height: 568 });
  await page.goto('./');
  await page.evaluate(() => (document.documentElement.style.fontSize = '200%'));
  await page.getByTestId('margin-file').setInputFiles(KIT);
  const note = page.locator('.toast-info');
  await expect(note).toContainText('Opened 4 Margins');
  await note.hover({ force: true });
  await page.getByRole('tab', { name: /^Now/ }).click();
  await note.hover({ force: true });
  await shot(page, info, '7160-opened-320x568');
  expect((await covered(page)).filter((name) => /a Margin$/.test(name))).toEqual([]);
});
