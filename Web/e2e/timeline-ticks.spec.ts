// #4094: every Margin has its own mark at its own moment on the timeline, and Margins too close for a tap target of
// their own say how many they are.
import { expect, test, type Page } from '@playwright/test';
import { FEED_ORIGIN, followAndAdd, serveFixtures, shot } from './fixtures.ts';

/** Seconds into the fixture's 180 s audio: a single, a pair, a run of five, a single and a pair. */
const AT = [8, 40, 43, 80, 84, 88, 92, 96, 130, 160, 163];

/** Adds a written Margin at each time to the newest episode in the Library, then reloads so the app reads them. */
async function seedMargins(page: Page): Promise<void> {
  await page.evaluate(async (times) => {
    const db = await new Promise<IDBDatabase>((resolve, reject) => {
      const open = indexedDB.open('spoken-margins');
      open.onsuccess = () => resolve(open.result);
      open.onerror = () => reject(open.error);
    });
    const tx = db.transaction(['episodes', 'margins'], 'readwrite');
    const episodes = await new Promise<Array<{ id: string; title: string }>>((resolve) => {
      const all = tx.objectStore('episodes').getAll();
      all.onsuccess = () => resolve(all.result);
    });
    const episode = episodes.find((e) => e.title.startsWith('Episode 3'))!;
    times.forEach((atSeconds, i) =>
      tx.objectStore('margins').put({ id: `tick-${i}`, episodeId: episode.id, atSeconds, createdAt: new Date(2026, 0, 1, 0, i).toISOString(), text: `Margin ${i + 1}` }),
    );
    await new Promise((resolve) => (tx.oncomplete = resolve));
  }, AT);
  await page.reload();
}

for (const [width, textSize] of [[390, '100%'], [320, '200%']] as const) {
  test(`at ${width} px and ${textSize} text every Margin has a mark at its moment and groups are counted`, async ({ page }, info) => {
    test.skip(info.project.name !== 'phone', 'Sets its own size.');
    await page.setViewportSize({ width, height: 700 });
    await serveFixtures(page);
    await page.goto('./#following');
    await page.getByRole('button', { name: 'Follow a show' }).first().click();
    await page.getByLabel('Name of a show or episode, or a feed link').fill(`${FEED_ORIGIN}/enclosure-only-episodes.rss`);
    await page.getByRole('dialog', { name: 'Find a show or episode' }).getByRole('button', { name: 'Follow' }).click();
    await followAndAdd(page, /^Open Spoken Margins Test Show/, ['Episode 3: No link, GUID and audio']);
    await seedMargins(page);
    await page.evaluate((size) => (document.documentElement.style.fontSize = size), textSize);
    await page.goto('./#library');
    await page.getByRole('button', { name: /Episode 3: No link, GUID and audio/ }).first().click();

    const marks = page.locator('.tick-mark');
    await expect(marks).toHaveCount(AT.length);
    const duration = await page.getByTestId('audio').evaluate((a: HTMLAudioElement) => a.duration);
    const track = (await page.locator('.timeline-ticks').boundingBox())!;
    for (let i = 0; i < AT.length; i += 1) {
      const box = (await marks.nth(i).boundingBox())!;
      expect((box.x + box.width / 2 - track.x) / track.width).toBeCloseTo(AT[i] / duration, 2);
    }
    // A target with no number holds one Margin; the numbers and those add up to every Margin.
    const counts = (await page.locator('.tick-count').allTextContents()).map(Number);
    const singles = (await page.locator('.tick').count()) - counts.length;
    expect(counts.reduce((a, b) => a + b, 0) + singles).toBe(AT.length);
    expect(counts.length).toBeGreaterThan(0);
    // The numbers don't cover each other or leave the screen.
    const boxes = await page.locator('.tick-count').evaluateAll((els) => els.map((el) => el.getBoundingClientRect().toJSON()));
    boxes.forEach((box, i) => {
      expect(box.left).toBeGreaterThanOrEqual(0);
      expect(box.right).toBeLessThanOrEqual(width);
      if (i > 0) expect(box.left).toBeGreaterThanOrEqual(boxes[i - 1].right);
    });
    await shot(page, info, `4094-ticks-${width}-${textSize.replace('%', '')}`);
    // The dock is fixed over the foot of the screen, so bring the timeline clear of it before pointing at it.
    await page.locator('.timeline').evaluate((el) => el.scrollIntoView({ block: 'center' }));
    // Nothing covers the middle of a target, a number included (the journey's "every control" check asks the same).
    const covered = await page.locator('.tick').evaluateAll((els) =>
      els.filter((el) => {
        const r = el.getBoundingClientRect();
        return document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2) !== el;
      }).length,
    );
    expect(covered).toBe(0);
    // A tap on a mark plays from that Margin, grouped or not (#4094).
    await page.getByRole('button', { name: 'Pause', exact: true }).click();
    for (let i = 0; i < AT.length; i += 1) {
      await page.locator('.timeline').evaluate((el) => el.scrollIntoView({ block: 'center' }));
      const box = (await marks.nth(i).boundingBox())!;
      // Marks 3 s apart are about 4 px apart here: aim at the middle of the mark.
      await page.mouse.click(box.x + box.width / 2, box.y + box.height - 2);
      await expect.poll(() => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => Math.round(a.currentTime))).toBe(AT[i]);
    }
    // A tap on a number plays from its group's first Margin: here the pair at 40 s.
    const number = (await page.locator('.tick-count').first().boundingBox())!;
    await page.mouse.click(number.x + number.width / 2, number.y + number.height / 2);
    await expect.poll(() => page.getByTestId('audio').evaluate((a: HTMLAudioElement) => Math.round(a.currentTime))).toBe(40);
  });
}
