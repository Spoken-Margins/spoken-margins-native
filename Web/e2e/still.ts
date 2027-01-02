// Watches every control on the page, frame by frame, and records each one that changes place or size with no tap, key
// or scroll behind it (Cole, 2026-12-18: "never, ever have a button shift underneath someone's finger"; #7203).
// `watchControls` goes on before the page opens; `moves` reads what moved by itself since the last read.
import { expect, type BrowserContext, type Page } from '@playwright/test';

export interface Move {
  /** The control's spoken name, or its words. */
  name: string;
  /** What changed, in CSS pixels: across, down, wider, taller. */
  by: [number, number, number, number];
  /** How much of `by` down was the page scrolling. */
  scrolled: number;
  /** Milliseconds since the listener's last tap, key or scroll. */
  since: number;
}

declare global {
  interface Window {
    __moves: Move[];
  }
}

/** A tap's own effects settle within this; what moves later moved by itself. */
const AFTER_A_TAP_MS = 400;

function recorder(afterATapMs: number) {
  window.__moves = [];
  const controls = 'button, a[href], input, select, textarea, summary, [role="slider"]';
  let lastTap = -Infinity;
  const tapped = (event: Event) => {
    if (event.isTrusted) lastTap = performance.now();
  };
  for (const type of ['pointerdown', 'pointerup', 'click', 'keydown', 'input', 'change', 'wheel', 'touchmove']) {
    window.addEventListener(type, tapped, { capture: true, passive: true });
  }
  type Place = { x: number; y: number; w: number; h: number; scroll: number };
  let before = new Map<Element, Place>();
  let viewport = '';
  const nameOf = (el: Element) => (el.getAttribute('aria-label') || el.textContent || el.id || el.className).trim().replace(/\s+/g, ' ').slice(0, 60);
  const scrollAround = (el: Element) => {
    let total = window.scrollY;
    for (let p = el.parentElement; p; p = p.parentElement) total += p.scrollTop;
    return total;
  };
  const look = () => {
    const now = performance.now();
    const size = `${innerWidth}x${innerHeight}@${document.documentElement.style.fontSize}`;
    // A control part-way through its own entrance is measured once it lands.
    const entering = document.getAnimations().some((a) => a.playState === 'running' && a.effect?.getComputedTiming().iterations !== Infinity);
    if (!entering) {
      const places = new Map<Element, Place>();
      for (const el of document.querySelectorAll(controls)) {
        // The player's lane is one kept place whose control takes turns (#6682, link-buttons-stay-put.spec.ts).
        if (el.closest('[inert], .visually-hidden, .np-lane') || getComputedStyle(el).visibility === 'hidden') continue;
        const r = el.getBoundingClientRect();
        if (r.width > 1 && r.height > 1) places.set(el, { x: r.x, y: r.y, w: r.width, h: r.height, scroll: scrollAround(el) });
      }
      if (size === viewport && now - lastTap > afterATapMs) {
        for (const [el, a] of before) {
          const b = places.get(el);
          if (!b) continue;
          const by = [b.x - a.x, b.y - a.y, b.w - a.w, b.h - a.h].map((n) => Math.round(n * 10) / 10) as Move['by'];
          if (by.some((n) => Math.abs(n) >= 1)) window.__moves.push({ name: nameOf(el), by, scrolled: Math.round(a.scroll - b.scroll), since: Math.round(now - lastTap) });
        }
      }
      before = places;
      viewport = size;
    }
    requestAnimationFrame(look);
  };
  requestAnimationFrame(look);
}

export async function watchControls(target: Page | BrowserContext): Promise<void> {
  await target.addInitScript(recorder, AFTER_A_TAP_MS);
}

/** What moved by itself since the last read. */
export async function moves(page: Page): Promise<Move[]> {
  return page.evaluate(() => window.__moves.splice(0));
}

/** Past a tap's own effects, so what comes next counts as moving by itself. */
export async function settle(page: Page): Promise<void> {
  // The recorder's clock is the page's real time, which no locator can wait on.
  await page.waitForTimeout(AFTER_A_TAP_MS + 100);
  await moves(page);
}

export async function expectNothingMoved(page: Page, state: string): Promise<void> {
  // Two frames, so a move in the state just reached has been seen.
  await page.evaluate(() => new Promise<void>((done) => requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(() => done())))));
  const moved = await moves(page);
  expect.soft(moved.map((m) => `${m.name}: ${m.by.join(', ')}${m.scrolled ? ` (scrolled ${m.scrolled})` : ''}`), `moved by itself: ${state}`).toEqual([]);
}
