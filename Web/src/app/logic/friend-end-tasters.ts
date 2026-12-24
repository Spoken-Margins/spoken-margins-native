/**
 * What a friend reads next once they have finished what they were sent (#6490): one or two of the catalog's tasters
 * (#6005), free articles with a passage worth starting at. The app picks with the same rule
 * (`FriendEndTasters.pick` in SessionKit), so a friend meets the same pair in the browser and in the app.
 *
 * The web listener can't read an outside article aloud (it is receive-only, README), so a taster opens the writer's
 * own page at its passage, through a text fragment where the browser knows them; elsewhere the fragment is ignored and
 * the page opens at its top.
 */
import { TASTERS } from './friend-end-tasters.data.ts';

export interface Taster {
  pack: string;
  url: string;
  title: string;
  source: string;
  quote: string;
  note: string;
  minutes: number;
  startPercent: number;
}

/** The heading on both surfaces (one name for one thing). */
export const FRIEND_END_TITLE = 'A good part next';
export const OPEN_AT_PART = 'Read from that part';
export const STARTS_AT = 'It starts';
export const COUNT = 2;

/** 32-bit FNV-1a over the seed's UTF-8 bytes, as SessionKit's `FriendEndTasters.fnv1a`. */
export function fnv1a(text: string): number {
  let hash = 0x811c9dc5;
  for (const byte of new TextEncoder().encode(text)) hash = Math.imul(hash ^ byte, 0x01000193) >>> 0;
  return hash >>> 0;
}

/** A page's host without a leading "www.", lowercased. */
export function host(raw: string): string | undefined {
  try {
    const h = new URL(raw.trim()).hostname.toLowerCase();
    return h.startsWith('www.') ? h.slice(4) : h || undefined;
  } catch {
    return undefined;
  }
}

/** The same page however it was pasted: no scheme, "www.", query, fragment or trailing slash. */
export function addressKey(raw: string): string | undefined {
  const h = host(raw);
  if (!h) return undefined;
  const path = new URL(raw.trim()).pathname.replace(/\/+$/, '');
  return (h + path).toLowerCase();
}

/**
 * Up to two tasters in a stable rotation keyed by `seed` (the shared item's id), skipping the item's own site and
 * pages this browser already has.
 */
export function pickTasters(seed: string, itemUrl?: string, haveUrls: readonly string[] = [], list: readonly Taster[] = TASTERS): Taster[] {
  if (list.length === 0) return [];
  const itemHost = itemUrl ? host(itemUrl) : undefined;
  const have = new Set(haveUrls.map(addressKey).filter((k): k is string => k !== undefined));
  const start = fnv1a(seed) % list.length;
  const picked: Taster[] = [];
  for (let offset = 0; offset < list.length && picked.length < COUNT; offset += 1) {
    const taster = list[(start + offset) % list.length]!;
    if (itemHost !== undefined && host(taster.url) === itemHost) continue;
    const key = addressKey(taster.url);
    if (key !== undefined && have.has(key)) continue;
    picked.push(taster);
  }
  return picked;
}

/** Minutes left from the passage to the end, at least 1 (SessionKit's `minutesFromStop`). */
export function minutesFromStop(taster: Taster): number {
  const left = (taster.minutes * (100 - Math.min(Math.max(taster.startPercent, 0), 100))) / 100;
  return Math.max(1, Math.round(left));
}

/**
 * The writer's page, opening at the passage: a text fragment of the quote's first and last few words. A browser that
 * doesn't know fragments, or a page whose words changed, opens at the top; nothing breaks. (Safari on iOS opens
 * some Substack pages at the top even with a fragment, #6514, so the card also shows the passage's opening words.)
 */
export function passageUrl(taster: Taster): string {
  const words = taster.quote.normalize('NFC').replace(/\s+/g, ' ').trim().split(' ');
  const enc = (part: string[]) => encodeURIComponent(part.join(' ')).replace(/-/g, '%2D');
  const fragment = words.length <= 8 ? enc(words) : `${enc(words.slice(0, 4))},${enc(words.slice(-4))}`;
  const base = taster.url.split('#')[0];
  return `${base}#:~:text=${fragment}`;
}

/**
 * The passage's first words, as the card shows them under the note, so a friend whose browser opens the page at the
 * top can find the part (#6514): the first 8 words of the quote, then "…" when the quote goes on.
 */
export function openingWords(taster: Pick<Taster, 'quote'>, count = 8): string {
  const words = taster.quote.normalize('NFC').replace(/\s+/g, ' ').trim().split(' ');
  const head = words.slice(0, count).join(' ');
  return words.length > count ? `${head.replace(/[,;:.!?]+$/, '')}…` : head;
}
