// Quote links on the web (#6376, docs/quote-links.md): `https://spokenmargins.com/q#episode=…&at=23:10&quote=…&note=…&by=Claude`.
// An AI writes one to open a podcast episode at a passage it quoted, with up to five short notes. The parse is a port of
// SessionKit's `QuoteLink` (Packages/SessionKit/Sources/SessionKit/QuoteLink.swift) and reads the same fixture table
// (Contracts/fixtures/quote-link/parse-cases.json, quote-link.test.ts). The rest is what the web's quote card decides:
// its words, what to ask the server, and what its answer means. Plain TypeScript with no DOM, so `npm run test:web`
// covers every rule. Nothing here fetches; the notes never leave the browser.
import { formatClock } from '../../shared/clock.ts';

/**
 * The longest link, measured as written on the site host (`CANONICAL_QUOTE_PREFIX` and the `#` part): the site's
 * redirect to the web listener's host makes the address longer, and the same link must open here as in the app.
 */
export const MAX_LINK_CHARACTERS = 2_000;
/** A quote link as the format writes it, up to its `#` part (`QuoteLink.canonicalPrefix`). */
export const CANONICAL_QUOTE_PREFIX = 'https://spokenmargins.com/q#';
export const MAX_STOPS = 5;
export const MIN_QUOTE_WORDS = 10;
export const MAX_QUOTE_WORDS = 40;
export const MAX_NOTE_CHARACTERS = 140;
export const MAX_BY_CHARACTERS = 40;
/** The longest `at`: 24 hours. */
export const MAX_AT_MS = 24 * 60 * 60 * 1_000;
/** The hosts a quote link may be on: the same as share links (`QuoteLink.hosts`). */
export const QUOTE_LINK_HOSTS: readonly string[] = ['spokenmargins.com', 'spokenmargins.proximitytoprogress.com'];

export interface QuoteStop {
  /** 1 for the first stop (`at`, `quote`, `note`), 2 to 5 for the numbered ones. */
  number: number;
  atMs?: number;
  /** The quote when it had 10 to 40 words, NFC, on one line. */
  quote?: string;
  note?: string;
  /** The stop came with a quote too short or too long to look for: it opens at `atMs`, "about here". */
  quoteRefused?: boolean;
}

export interface QuoteLink {
  /** The episode's https address. */
  episode: string;
  /** Who wrote it, self-declared. */
  by?: string;
  /** In number order; the first is where the episode opens. May be empty. */
  stops: QuoteStop[];
}

export type QuoteRefusal = 'notAQuoteLink' | 'tooLong' | 'noEpisode';

/** What the listener reads (`QuoteLink.Refusal.words`). */
export const QUOTE_REFUSAL_WORDS: Readonly<Record<QuoteRefusal, string>> = Object.freeze({
  notAQuoteLink: 'This isn’t a Spoken Margins quote link.',
  tooLong: 'This link is too long to open. Ask for a shorter one.',
  noEpisode: 'This link doesn’t say which episode to open.',
});
/** The refused-link sheet's title (Design, screen 10). */
export const QUOTE_REFUSED_TITLE = 'Couldn’t open this link';

export type QuoteParse = { ok: true; link: QuoteLink } | { ok: false; refusal: QuoteRefusal };

const QUOTE_PATH = /^\/q\/?$/;

/**
 * Whether `href` is a quote link's address (`/q` on a Spoken Margins host), whatever its fragment says. `extraOrigins`
 * names origins the web app itself is served from (its own `/q`, after the site's redirect), each as `https://host`.
 */
export function isQuoteLinkAddress(href: string, extraOrigins: readonly string[] = []): boolean {
  let url: URL;
  try {
    url = new URL(href);
  } catch {
    return false;
  }
  if (!QUOTE_PATH.test(url.pathname)) return false;
  if (extraOrigins.includes(url.origin)) return true;
  return url.protocol === 'https:' && QUOTE_LINK_HOSTS.includes(url.hostname.toLowerCase());
}

/** Reads a whole quote link. `extraOrigins` as in `isQuoteLinkAddress`. */
export function parseQuoteLink(href: string, extraOrigins: readonly string[] = []): QuoteParse {
  if (!isQuoteLinkAddress(href, extraOrigins)) return { ok: false, refusal: 'notAQuoteLink' };
  const hash = href.indexOf('#');
  const fragment = hash < 0 ? '' : href.slice(hash + 1);
  if (characters(CANONICAL_QUOTE_PREFIX) + characters(fragment) > MAX_LINK_CHARACTERS) return { ok: false, refusal: 'tooLong' };
  return parseQuoteFragment(fragment);
}

/** The fragment alone (`episode=…&at=…`), percent-encoded as it arrived. */
export function parseQuoteFragment(fragment: string): QuoteParse {
  if (characters(fragment) > MAX_LINK_CHARACTERS) return { ok: false, refusal: 'tooLong' };
  const fields = new Map<string, string>();
  for (const pair of fragment.split('&')) {
    if (!pair) continue;
    const eq = pair.indexOf('=');
    const key = decode(eq < 0 ? pair : pair.slice(0, eq));
    if (key === undefined || key === '' || fields.has(key)) continue;
    fields.set(key, eq < 0 ? '' : (decode(pair.slice(eq + 1)) ?? ''));
  }
  const episode = httpsAddress(fields.get('episode'));
  if (!episode) return { ok: false, refusal: 'noEpisode' };

  const stops: QuoteStop[] = [];
  for (let number = 1; number <= MAX_STOPS; number += 1) {
    const suffix = number === 1 ? '' : String(number);
    const atText = fields.get(`at${suffix}`);
    const atMs = atText === undefined ? undefined : parseAt(atText);
    const noteText = fields.get(`note${suffix}`);
    const note = noteText === undefined ? undefined : cleanNote(noteText);
    const quoteText = fields.get(`quote${suffix}`);
    const raw = quoteText === undefined ? undefined : oneLine(quoteText);
    let quote: string | undefined;
    let refused = false;
    if (raw !== undefined) {
      const words = raw.split(/\s+/u).filter(Boolean).length;
      if (words >= MIN_QUOTE_WORDS && words <= MAX_QUOTE_WORDS) quote = raw;
      else refused = true;
    }
    if (quote === undefined && note === undefined && !refused) continue;
    stops.push({
      number,
      ...(atMs !== undefined && { atMs }),
      ...(quote !== undefined && { quote }),
      ...(note !== undefined && { note }),
      ...(refused && { quoteRefused: true }),
    });
  }
  const byText = fields.get('by');
  const byLine = byText === undefined ? undefined : oneLine(byText);
  const by = byLine === undefined ? undefined : prefix(byLine, MAX_BY_CHARACTERS);
  return { ok: true, link: { episode, ...(by !== undefined && { by }), stops } };
}

/** `at` as milliseconds: seconds (`1390`, `1390.5`) or a clock (`23:10`, `1:02:03`). Undefined for anything else. */
export function parseAt(text: string): number | undefined {
  const trimmed = text.replace(/^[ \t]+|[ \t]+$/g, '');
  if (!trimmed) return undefined;
  const parts = trimmed.split(':');
  if (parts.length < 1 || parts.length > 3) return undefined;
  let total = 0;
  for (let index = 0; index < parts.length; index += 1) {
    const part = parts[index];
    const isLast = index === parts.length - 1;
    if (!part || !(isLast ? /^[0-9.]+$/ : /^[0-9]+$/).test(part)) return undefined;
    const piece = Number(part);
    if (!Number.isFinite(piece)) return undefined;
    if (index > 0 && piece >= 60) return undefined;
    total = total * 60 + piece;
  }
  const ms = Math.round(total * 1_000);
  return ms <= MAX_AT_MS ? ms : undefined;
}

/** Trimmed, one line, cut at a word to at most `MAX_NOTE_CHARACTERS` with its ellipsis. */
export function cleanNote(text: string): string | undefined {
  const flat = oneLine(text);
  if (flat === undefined) return undefined;
  const chars = graphemes(flat);
  if (chars.length <= MAX_NOTE_CHARACTERS) return flat;
  const cut = chars.slice(0, MAX_NOTE_CHARACTERS - 1);
  const space = cut.lastIndexOf(' ');
  if (space >= 0 && space > MAX_NOTE_CHARACTERS / 2) return `${cut.slice(0, space).join('')}…`;
  return `${cut.join('')}…`;
}

function decode(text: string): string | undefined {
  try {
    return decodeURIComponent(text.replace(/\+/g, ' '));
  } catch {
    return undefined;
  }
}

function httpsAddress(text: string | undefined): string | undefined {
  const trimmed = text?.trim();
  if (!trimmed) return undefined;
  try {
    const url = new URL(trimmed);
    return url.protocol === 'https:' && url.hostname ? url.href : undefined;
  } catch {
    return undefined;
  }
}

function oneLine(text: string): string | undefined {
  const flat = text.normalize('NFC').split(/\s+/u).filter(Boolean).join(' ');
  return flat ? flat : undefined;
}

const segmenter = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
/** The text's characters as a person counts them (Swift's `Character`). */
function graphemes(text: string): string[] {
  return Array.from(segmenter.segment(text), (s) => s.segment);
}
const characters = (text: string): number => graphemes(text).length;
const prefix = (text: string, count: number): string => graphemes(text).slice(0, count).join('');

// The card (Design, screens 7 and 8).

/** "Says it's from Claude"; "From a link" without `by`. Anyone can write `by`, so the card never asserts it. */
export function quoteEyebrow(by: string | undefined): string {
  return by ? `Says it’s from ${by}` : 'From a link';
}

/** The quote in curly quotes, any quote marks at its ends taken off first. */
export function quoteShown(quote: string): string {
  const bare = quote.replace(/^["'“”‘’«»„\s]+|["'“”‘’«»„\s]+$/g, '');
  return `“${bare}”`;
}

/** The card's one state at a time. */
export type QuoteCardState =
  /** The server is listening to the listener's copy. */
  | { kind: 'finding' }
  | { kind: 'found'; startMs: number }
  /**
   * Opened at the guess. `offerRelay`: the browser couldn't follow the show's tracker hop and the relay isn't allowed,
   * so "Find the exact spot" offers it (screen 8).
   */
  | { kind: 'about-here'; atMs: number; offerRelay?: boolean };

export const FINDING_WORDS = 'Finding these words…';
export const ABOUT_HERE_WORDS = 'About here. I couldn’t hear these words.';
/** A note-only link, or a first quote refused for its length: nothing to hear (`QuoteLinkCardState.aboutHereNoQuoteWords`). */
export const ABOUT_HERE_NO_QUOTE_WORDS = 'About here.';
export const FIND_EXACT_WORDS = 'Find the exact spot';
export const OPEN_IN_APP_WORDS = 'Open in the Spoken Margins app ›';

/** The state line (`QuoteLinkCardState.statusText`). `hasQuote`: the first stop has a quote to listen for. */
export function stateWords(state: QuoteCardState, hasQuote = true): string {
  if (state.kind === 'finding') return FINDING_WORDS;
  if (state.kind === 'found') return `Starts at ${formatClock(state.startMs / 1_000)}`;
  return hasQuote ? ABOUT_HERE_WORDS : ABOUT_HERE_NO_QUOTE_WORDS;
}

/** "24 minutes 52", "1 hour 2 minutes 3" (`QuoteLinkCardState.spokenClock`). */
export function spokenClock(ms: number): string {
  const total = Math.floor(Math.max(0, ms) / 1_000);
  const hours = Math.floor(total / 3_600);
  const minutes = Math.floor((total % 3_600) / 60);
  const words: string[] = [];
  if (hours > 0) words.push(hours === 1 ? '1 hour' : `${hours} hours`);
  words.push(minutes === 1 ? '1 minute' : `${minutes} minutes`);
  words.push(String(total % 60));
  return words.join(' ');
}

/**
 * What a screen reader reads for the card (`QuoteLinkCardState.accessibilityLabel`): "Quote the link says is from
 * Claude: <quote>. Starts at 24 minutes 52."; "from a link" without `by`; "Note …" with no quote.
 */
export function cardLabel(link: QuoteLink, state: QuoteCardState): string {
  const quote = link.stops[0]?.quote;
  const source = link.by ? `the link says is from ${link.by}` : 'from a link';
  const head = quote ? `Quote ${source}: ${quote}.` : `Note ${source}.`;
  const tail = state.kind === 'finding'
    ? 'Finding these words.'
    : state.kind === 'found'
      ? `Starts at ${spokenClock(state.startMs)}.`
      : quote ? 'About here. Couldn’t hear these words.' : 'About here.';
  return `${head} ${tail}`;
}

/**
 * "2 more link notes · 31:05, 47:40"; "1 more link note · 31:05"; only the count when no later stop has a time or when
 * `compact`. Undefined for a link with one stop (`QuoteLinkCardState.moreLine`).
 */
export function moreLine(stops: readonly QuoteStop[], compact = false): string | undefined {
  const later = stops.slice(1);
  if (later.length === 0) return undefined;
  const head = later.length === 1 ? '1 more link note' : `${later.length} more link notes`;
  const times = later.flatMap((stop) => (stop.atMs === undefined ? [] : [formatClock(stop.atMs / 1_000)]));
  return compact || times.length === 0 ? head : `${head} · ${times.join(', ')}`;
}

/** Where the episode opens: the first stop's `at`, else the start. */
export function openAtMs(link: QuoteLink): number {
  return link.stops[0]?.atMs ?? 0;
}

/**
 * The card's first state. A quote to look for: finding. No quote (a note-only link, or a quote outside 10 to 40
 * words): "About here" at `at`, or "Starts at 0:00" with no `at`. No stops at all: no card.
 */
export function initialCardState(link: QuoteLink): QuoteCardState | undefined {
  const first = link.stops[0];
  if (!first) return undefined;
  if (first.quote) return { kind: 'finding' };
  if (first.atMs !== undefined) return { kind: 'about-here', atMs: first.atMs };
  return { kind: 'found', startMs: 0 };
}

/** Stops 2 to 5, as the "Link notes" rows list them: "about 31:05" when the stop has a time, and its note (or quote). */
export interface LinkNoteRow {
  number: number;
  /** "about 31:05", or undefined for a stop with no time. */
  when?: string;
  atMs?: number;
  text: string;
}

/**
 * The rows. While the card is open it shows the first stop itself, so the list starts at stop 2; once kept, the list is
 * all of them, the first at the start the server found (no "about") when it found one.
 */
export function linkNoteRows(stops: readonly QuoteStop[], options: { includeFirst?: boolean; firstStartMs?: number } = {}): LinkNoteRow[] {
  return stops
    .filter((stop) => (options.includeFirst === true || stop.number > 1) && (stop.note !== undefined || stop.quote !== undefined))
    .map((stop) => {
      const found = stop.number === 1 ? options.firstStartMs : undefined;
      const atMs = found ?? stop.atMs;
      const when = found !== undefined ? formatClock(found / 1_000) : atMs !== undefined ? `about ${formatClock(atMs / 1_000)}` : undefined;
      return {
        number: stop.number,
        ...(atMs !== undefined && { when, atMs }),
        text: stop.note ?? (stop.quote ? quoteShown(stop.quote) : ''),
      };
    });
}

/**
 * The diamonds on the scrubber, in seconds: the first stop where the card put it (the found start or the guess), and
 * each later stop with a time. `dashed` marks the first stop's "about here".
 */
export function diamonds(stops: readonly QuoteStop[], state: QuoteCardState | undefined): Array<{ number: number; atSeconds: number; dashed: boolean }> {
  const out: Array<{ number: number; atSeconds: number; dashed: boolean }> = [];
  for (const stop of stops) {
    if (stop.number === 1 && state?.kind === 'found') out.push({ number: 1, atSeconds: state.startMs / 1_000, dashed: false });
    else if (stop.atMs !== undefined) out.push({ number: stop.number, atSeconds: stop.atMs / 1_000, dashed: stop.number === 1 });
  }
  return out;
}

// Placing the quote: the server listens to the listener's own copy (research/B4/server/internal/api/quote.go).

/** The quote route on the share-link server: `POST {RELAY_ORIGIN}/api/v1/quote`. */
export const QUOTE_PATH_ON_SERVER = '/api/v1/quote';

export function quoteRouteUrl(origin: string): string {
  return `${origin.replace(/\/+$/, '')}${QUOTE_PATH_ON_SERVER}`;
}

/** How pinning the player's copy went (`pinned-copy.ts`), as the placement needs it. */
export type CopyOutcome =
  /** The browser followed the publisher's redirects: `url` is the final address of the copy it plays. */
  | { kind: 'copy'; url: string }
  /** The browser was not allowed to follow a hop (no CORS on a tracker), so it can't name its copy. */
  | { kind: 'blocked'; original: string }
  /** Anything else: a timeout, an error answer. */
  | { kind: 'failed' };

export type PlacementStep =
  /**
   * POST this address with the quote. `copy` says whose copy the answer's time is in: `players` when the address is the
   * one the player plays; `servers` when it is a tracker address the browser couldn't follow, which the server follows
   * to its own copy (perhaps with other dynamic ads), named in the answer (`foundMove`).
   */
  | { kind: 'ask'; url: string; copy: 'players' | 'servers' }
  /** Show "Find the exact spot": the relay's consent would let the server follow the hop. */
  | { kind: 'offer-relay' }
  | { kind: 'about-here' };

/**
 * What to do once the copy is pinned. The pinned address goes to the server with no consent: it is the copy the
 * listener's browser already fetches. A tracker hop the browser can't follow goes through the server only under the
 * relay's consent, as a feed does (#2979): with it, the original address (the server follows the hops itself); without
 * it, the offer. No relay configured, or any other failure: "About here".
 */
export function placementStep(copy: CopyOutcome, settings: { relayAllowed: boolean; relayConfigured: boolean }): PlacementStep {
  if (!settings.relayConfigured) return { kind: 'about-here' };
  if (copy.kind === 'copy') return { kind: 'ask', url: copy.url, copy: 'players' };
  if (copy.kind === 'blocked') return settings.relayAllowed ? { kind: 'ask', url: copy.original, copy: 'servers' } : { kind: 'offer-relay' };
  return { kind: 'about-here' };
}

/** The request's body. The notes are never sent: only the address, the quote, the guess and the length. */
export function quoteRequestBody(input: { url: string; quote: string; atMs: number | undefined; durationSeconds: number | undefined }): string {
  const durationMs = input.durationSeconds !== undefined && Number.isFinite(input.durationSeconds) && input.durationSeconds > 0
    ? Math.round(input.durationSeconds * 1_000)
    : undefined;
  return JSON.stringify({
    url: input.url,
    quote: input.quote,
    atMs: input.atMs ?? 0,
    ...(durationMs !== undefined && durationMs <= MAX_AT_MS && { durationMs }),
  });
}

/** `audioUrl`: the copy the server's time is in, after the host's redirects, when it named a playable one. */
export type QuoteAnswer = { placed: true; startMs: number; audioUrl?: string } | { placed: false; reason: string };

/** The longest copy address the page takes from the server's answer. */
const MAX_COPY_URL_LENGTH = 4_096;

/** An address the page may move its player to: absolute https, a host, no user info. Undefined otherwise. */
export function playableCopyUrl(value: unknown): string | undefined {
  if (typeof value !== 'string' || value.length === 0 || value.length > MAX_COPY_URL_LENGTH) return undefined;
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return undefined;
  }
  if (url.protocol !== 'https:' || url.hostname === '' || url.username !== '' || url.password !== '') return undefined;
  return url.href;
}

/** The server's answer. Anything but a 200 with a usable time is "not placed": 503 switched off, 429 busy, an error. */
export function readQuoteAnswer(status: number, body: unknown): QuoteAnswer {
  const record = typeof body === 'object' && body !== null && !Array.isArray(body) ? (body as Record<string, unknown>) : {};
  const reason = typeof record.reason === 'string' ? record.reason : typeof record.error === 'string' ? record.error : `http-${status}`;
  if (status !== 200) return { placed: false, reason };
  const start = record.startMs;
  if (record.placed === true && typeof start === 'number' && Number.isFinite(start) && start >= 0 && start <= MAX_AT_MS) {
    const audioUrl = playableCopyUrl(record.audioUrl);
    return { placed: true, startMs: Math.round(start), ...(audioUrl !== undefined && { audioUrl }) };
  }
  return { placed: false, reason };
}

export type FoundMove =
  /** The time is in the copy the player plays: seek there. */
  | { kind: 'seek'; startMs: number }
  /** The time is in the server's copy: move the player to it first, and say "Starts at" only once it is there. */
  | { kind: 'swap-then-seek'; url: string; startMs: number }
  /** Not placed, or placed in a copy the player can't move to: a confident time would be wrong. */
  | { kind: 'about-here' };

/**
 * What a placed answer does to the player. A dynamic-ad host can serve the server and the browser different ads, so a
 * time from the server's own copy (`copy: 'servers'`) holds only once the player plays that same copy.
 */
export function foundMove(answer: QuoteAnswer, copy: 'players' | 'servers'): FoundMove {
  if (!answer.placed) return { kind: 'about-here' };
  if (copy === 'players') return { kind: 'seek', startMs: answer.startMs };
  return answer.audioUrl !== undefined ? { kind: 'swap-then-seek', url: answer.audioUrl, startMs: answer.startMs } : { kind: 'about-here' };
}

/**
 * The card after the server's answer, or after the listener pressed Play first (`played`): found only when the server
 * placed it and nothing was heard yet; every other end is "About here" at the guess.
 */
export function stateAfterAnswer(answer: QuoteAnswer | 'played', guessMs: number): QuoteCardState {
  if (answer !== 'played' && answer.placed) return { kind: 'found', startMs: answer.startMs };
  return { kind: 'about-here', atMs: guessMs };
}

/** Whether a found start may move the player: only while it is still paused where the link put it. */
export function maySeekToFound(paused: boolean): boolean {
  return paused;
}

// The episode a quote link names.

/** The title an episode from a quote link carries until Apple's lookup names it. */
export const LINKED_EPISODE_TITLE = 'Episode from a link';
/** The holder show for episodes a quote link added: unfollowed, so it stays out of Following and refresh. */
export const QUOTE_SHOW_ID = 'link:quote';
export const QUOTE_SHOW_TITLE = 'From a link';

/**
 * How the web adds the episode, as a pasted or shared one is added: an Apple Podcasts episode page or a Substack post is
 * a page whose audio is looked up on the listener's tap (`episodeVoice`); any other address is the audio itself.
 */
export function quoteEpisodeAddress(episode: string, isLookupPage: (url: string) => boolean): { pageUrl: string } | { audioUrl: string } {
  return isLookupPage(episode) ? { pageUrl: episode } : { audioUrl: episode };
}

// Keep: the link's notes stay on the episode in this browser (never in a share, a packet or a backup). Each link kept
// on an episode is its own row, `linkNotes:<episode id>:<digest>`, so keeping a second link never replaces the first and
// Undo takes away only the link it undoes (`QuoteLinkStops.digest`: the same link kept twice is one row).

/** How many of the link's stops Keep stores: those with a note (`QuoteLinkStops.keptStops`). */
export function linkNoteCount(link: QuoteLink): number {
  return link.stops.filter((stop) => stop.note !== undefined).length;
}

/**
 * Names a link's notes on an episode: a hash of `by` and every stop's number, quote and note, as `QuoteLinkStops.digest`
 * reads them. 14 hex digits (53 bits); it only has to tell apart the links kept on one episode in one browser.
 */
export function linkNotesDigest(link: Pick<QuoteLink, 'by' | 'stops'>): string {
  const text = ['quote-link', link.by ?? '', ...link.stops.map((stop) => `${stop.number}\u001f${stop.quote ?? ''}\u001f${stop.note ?? ''}`)].join('\u001e');
  // cyrb53 (public domain): two 32-bit lanes mixed into 53 bits.
  let h1 = 0xdeadbeef;
  let h2 = 0x41c6ce57;
  for (let i = 0; i < text.length; i += 1) {
    const code = text.charCodeAt(i);
    h1 = Math.imul(h1 ^ code, 2_654_435_761);
    h2 = Math.imul(h2 ^ code, 1_597_334_677);
  }
  h1 = Math.imul(h1 ^ (h1 >>> 16), 2_246_822_507) ^ Math.imul(h2 ^ (h2 >>> 13), 3_266_489_909);
  h2 = Math.imul(h2 ^ (h2 >>> 16), 2_246_822_507) ^ Math.imul(h1 ^ (h1 >>> 13), 3_266_489_909);
  return (4_294_967_296 * (2_097_151 & h2) + (h1 >>> 0)).toString(16).padStart(14, '0');
}

const DIGEST = /^[0-9a-f]{14}$/;

/** The part of a `linkNotes:` row's key after the prefix: `<episode id>:<digest>`. */
export function linkNotesKey(episodeId: string, digest: string): string {
  return `${episodeId}:${digest}`;
}

/** Reads a `linkNotes:` row's key (after the prefix). Undefined for anything else; an episode id may hold colons. */
export function readLinkNotesKey(key: string): { episodeId: string; digest: string } | undefined {
  const colon = key.lastIndexOf(':');
  if (colon <= 0) return undefined;
  const digest = key.slice(colon + 1);
  return DIGEST.test(digest) ? { episodeId: key.slice(0, colon), digest } : undefined;
}

export interface KeptLinkNotes {
  by?: string;
  stops: QuoteStop[];
  /** Where the card placed the first stop, when the server found it. */
  firstStartMs?: number;
  keptAt: string;
}

export function keptLinkNotes(link: QuoteLink, state: QuoteCardState | undefined, now: string): KeptLinkNotes {
  return {
    ...(link.by !== undefined && { by: link.by }),
    // Only the stops with a note, as the app keeps them: the toast's count and the kept list agree.
    stops: link.stops.filter((stop) => stop.note !== undefined).map((stop) => ({ ...stop })),
    ...(state?.kind === 'found' && { firstStartMs: state.startMs }),
    keptAt: now,
  };
}

/** A stored row, checked field by field; undefined when it doesn't read. */
export function readKeptLinkNotes(value: unknown): KeptLinkNotes | undefined {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return undefined;
  const row = value as Record<string, unknown>;
  if (!Array.isArray(row.stops) || typeof row.keptAt !== 'string') return undefined;
  const stops: QuoteStop[] = [];
  for (const item of row.stops.slice(0, MAX_STOPS)) {
    if (typeof item !== 'object' || item === null) continue;
    const s = item as Record<string, unknown>;
    if (typeof s.number !== 'number' || !Number.isInteger(s.number) || s.number < 1 || s.number > MAX_STOPS) continue;
    stops.push({
      number: s.number,
      ...(typeof s.atMs === 'number' && Number.isFinite(s.atMs) && s.atMs >= 0 && { atMs: s.atMs }),
      ...(typeof s.quote === 'string' && { quote: s.quote }),
      ...(typeof s.note === 'string' && { note: s.note }),
      ...(s.quoteRefused === true && { quoteRefused: true }),
    });
  }
  return {
    ...(typeof row.by === 'string' && { by: row.by }),
    stops,
    ...(typeof row.firstStartMs === 'number' && Number.isFinite(row.firstStartMs) && { firstStartMs: row.firstStartMs }),
    keptAt: row.keptAt,
  };
}
