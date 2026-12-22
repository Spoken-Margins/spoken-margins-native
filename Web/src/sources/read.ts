// The read path for feeds and pages (owner, 2026-10-30): the browser's own `fetch` first. Only when that fails
// because the site doesn't allow browser reads (CORS) or the network refuses, ask the listener once and then
// read through the Spoken Margins server's relay, which keeps a public feed for up to half an hour and never a link that looks private (#6458).
//
// A Substack post page is read only when the listener taps that post (owner, 2026-10-21), so `readUrl` refuses a
// post page unless the caller passes `reason: 'listener-tap'`.
//
// Inside the Android app (#2981) the direct read is native HTTP (`native-http.ts`), which no CORS rule blocks, so a
// failed read there is the network's and never offers the relay.

import { discoverFeedUrl, FeedParseError, parseFeed } from './feed.ts';
import type { ParseFeedOptions, ParsedFeed } from './feed.ts';
import { pickReadTransport } from './native-http.ts';
import type { ReadTransport } from './native-http.ts';
import type { FetchLike } from './search.ts';
import { inspectSubstackPost, isSubstackPostUrl } from './substack.ts';
import type { SubstackVoice } from './substack.ts';

/**
 * Why the page is being read. Only an explicit tap may read a Substack post page: the listener's own tap on the post, or
 * the sender's tap on Share link, which lets the app's background check read it once through the app's own transport
 * (#4454, the owner's call of 2026-11-17).
 */
export type ReadReason = 'listener-tap' | 'sender-share-check' | 'feed-refresh' | 'search';

/** The reasons that may read a Substack post page: each is a tap the listener made. */
export const mayReadPostPage = (reason: ReadReason | undefined): boolean => reason === 'listener-tap' || reason === 'sender-share-check';

/** The direct read failed and the relay needs the listener's consent first. Ask once, then retry with `consent: true`. */
export class NeedsRelayConsent extends Error {
  readonly url: string;
  constructor(url: string) {
    super('This site does not allow reading from a browser. Reading it through the Spoken Margins server needs your OK.');
    this.name = 'NeedsRelayConsent';
    this.url = url;
  }
}

/** A Substack post page was asked for without a listener tap. */
export class PostPageReadRefused extends Error {
  readonly url: string;
  constructor(url: string) {
    super('A Substack post page is read only when the listener taps that post.');
    this.name = 'PostPageReadRefused';
    this.url = url;
  }
}

/** The site or the relay answered, with an error status. */
export class ReadHttpError extends Error {
  readonly status: number;
  readonly via: 'direct' | 'relay';
  /**
   * The relay's own reason, from its `{"error": "<code>"}` body: `disabled` (switched off) and `busy` both come as
   * 503, and they mean different things to a listener. Unset for a direct read or a body without one.
   */
  readonly code: string | undefined;
  constructor(status: number, via: 'direct' | 'relay', code?: string) {
    super(`Reading failed with status ${status}${via === 'relay' ? ' (through the server)' : ''}${code ? ` (${code})` : ''}.`);
    this.name = 'ReadHttpError';
    this.status = status;
    this.via = via;
    this.code = code;
  }
}

/**
 * The relay itself couldn't be reached: the request threw, as a browser's `fetch` does when the server is down, when
 * it doesn't list this web app's origin (a CORS refusal), or when the device is offline.
 */
export class RelayUnreachable extends Error {
  constructor() {
    super('The Spoken Margins server could not be reached.');
    this.name = 'RelayUnreachable';
  }
}

/** A tapped Substack post is for paid subscribers, and its page, read without anyone's sign-in, gives no voice. */
export class PaidPostNoVoice extends Error {
  readonly url: string;
  constructor(url: string) {
    super('This post is for paid subscribers, and its page offers no voice without a sign-in.');
    this.name = 'PaidPostNoVoice';
    this.url = url;
  }
}

/** The relay's error code from its JSON `{"error": "<code>"}` body, or undefined. */
async function relayErrorCode(response: Response): Promise<string | undefined> {
  try {
    const body: unknown = JSON.parse(await response.text());
    const code = (body as { error?: unknown } | null)?.error;
    return typeof code === 'string' && /^[a-z_]{1,40}$/.test(code) ? code : undefined;
  } catch {
    return undefined;
  }
}

/** The body was larger than the cap. */
export class ReadTooLarge extends Error {
  constructor(limit: number) {
    super(`The page is larger than ${limit} bytes.`);
    this.name = 'ReadTooLarge';
  }
}

/** The relay was needed and consented to, but no relay address was configured. */
export class RelayNotConfigured extends Error {
  constructor() {
    super('No Spoken Margins server address is configured for the relay.');
    this.name = 'RelayNotConfigured';
  }
}

export interface ReadOptions {
  /** Injected in tests: a browser-style `fetch`. Without it (and without `transport`) the read path picks one. */
  fetch?: FetchLike;
  /** Injected in tests. Defaults to native HTTP inside the Android app and the browser's `fetch` elsewhere. */
  transport?: ReadTransport;
  /** True once the listener agreed to read through the server. Without it a blocked direct read throws `NeedsRelayConsent`. */
  consent?: boolean;
  /** The share-link server's base address, such as `https://example.org`. The relay is `GET <base>/api/v1/relay?url=…`. */
  relayBase?: string;
  /** Required to be `'listener-tap'` or `'sender-share-check'` for a Substack post page. */
  reason?: ReadReason;
  /** Largest body to accept. Default 4 MiB for a page, like the iPhone app. */
  maxBytes?: number;
  /**
   * A read the listener asked for by tapping refresh (#6544): through the relay it sends `fresh=1`, so the server
   * answers from its feed memory only when that copy was confirmed in the last minute, and otherwise asks the
   * publisher. Every other read leaves it off and may get a copy up to half an hour old.
   */
  fresh?: boolean;
}

export interface ReadResult {
  body: string;
  via: 'direct' | 'relay';
  /**
   * Where the read ended after redirects: `Response.url` on a direct read, the relay's `X-Final-URL` through the
   * relay (#2979). Unset only when a relay doesn't send a usable one.
   */
  finalUrl?: string;
}

/** The header the relay names the address after redirects in (`research/B4/server/internal/relay`, #2979). */
export const RELAY_FINAL_URL_HEADER = 'x-final-url';

/** An http(s) address the relay reported, or undefined for a missing or unusable one. */
function relayFinalUrl(response: Response): string | undefined {
  const raw = response.headers.get(RELAY_FINAL_URL_HEADER)?.trim();
  if (!raw) return undefined;
  try {
    const url = new URL(raw);
    return url.protocol === 'https:' || url.protocol === 'http:' ? url.href : undefined;
  } catch {
    return undefined;
  }
}

export const DEFAULT_MAX_BYTES = 4 * 1024 * 1024;

export function relayUrl(relayBase: string, target: string, options: { fresh?: boolean } = {}): string {
  return `${relayBase.replace(/\/+$/, '')}/api/v1/relay?url=${encodeURIComponent(target)}${options.fresh ? '&fresh=1' : ''}`;
}

async function readBody(response: Response, maxBytes: number): Promise<string> {
  const declared = Number(response.headers.get('content-length'));
  if (Number.isFinite(declared) && declared > maxBytes) throw new ReadTooLarge(maxBytes);
  const body = await response.text();
  if (new TextEncoder().encode(body).length > maxBytes) throw new ReadTooLarge(maxBytes);
  return body;
}

/**
 * Reads a URL as text. Direct first; a thrown `fetch` (what a CORS block or a network failure looks like in a
 * browser) means the relay, and the relay needs consent. An HTTP error status is the site's answer, so it is
 * reported as `ReadHttpError` and never retried through the relay.
 */
export async function readUrl(url: string, options: ReadOptions = {}): Promise<ReadResult> {
  if (isSubstackPostUrl(url) && !mayReadPostPage(options.reason)) throw new PostPageReadRefused(url);
  const transport: ReadTransport = options.transport ?? (options.fetch ? { kind: 'browser', fetch: options.fetch } : pickReadTransport());
  const doFetch = transport.fetch;
  const maxBytes = options.maxBytes ?? DEFAULT_MAX_BYTES;

  let direct: Response | undefined;
  try {
    direct = await doFetch(url, { credentials: 'omit' });
  } catch (error) {
    // Native HTTP meets no CORS block, so its failure is the network's: the relay would not help, and asking for
    // consent would be a pop-up the Android app promises not to show.
    if (transport.kind === 'native') throw error;
    direct = undefined;
  }
  if (direct) {
    if (!direct.ok) throw new ReadHttpError(direct.status, 'direct');
    const finalUrl = direct.url || url;
    // A redirect can land on a post page the listener never tapped.
    if (finalUrl !== url && isSubstackPostUrl(finalUrl) && !mayReadPostPage(options.reason)) throw new PostPageReadRefused(finalUrl);
    return { body: await readBody(direct, maxBytes), via: 'direct', finalUrl };
  }

  if (!options.consent) throw new NeedsRelayConsent(url);
  if (!options.relayBase) throw new RelayNotConfigured();
  let relayed: Response;
  try {
    relayed = await doFetch(relayUrl(options.relayBase, url, { fresh: options.fresh }), { credentials: 'omit' });
  } catch {
    throw new RelayUnreachable();
  }
  if (!relayed.ok) throw new ReadHttpError(relayed.status, 'relay', await relayErrorCode(relayed));
  const finalUrl = relayFinalUrl(relayed);
  // The same rule as a direct read: a redirect can land on a post page the listener never tapped.
  if (finalUrl && finalUrl !== url && isSubstackPostUrl(finalUrl) && !mayReadPostPage(options.reason)) throw new PostPageReadRefused(finalUrl);
  const body = await readBody(relayed, maxBytes);
  return finalUrl ? { body, via: 'relay', finalUrl } : { body, via: 'relay' };
}

/**
 * Reads a feed and parses it. The show keeps the address asked for (`feedUrl`, what the listener follows); relative
 * links resolve against where the read ended after redirects.
 *
 * A web page instead of a feed, such as a Substack's home page (`https://www.astralcodexten.com`), is what a listener
 * pastes when the box asks for "a Substack address". Its `<link rel="alternate" type="application/rss+xml">` names
 * the feed, which is read once in its place, and the show follows that feed's address, so a refresh reads the feed
 * and not the page. One hop only: a feed link that leads to another page is not a feed.
 */
export async function readFeed(
  url: string,
  options: ReadOptions & Pick<ParseFeedOptions, 'maxItems' | 'followedAt' | 'keepWithoutAudio'> = {},
): Promise<ParsedFeed> {
  const { body, finalUrl } = await readUrl(url, options);
  const parse = { maxItems: options.maxItems, followedAt: options.followedAt, keepWithoutAudio: options.keepWithoutAudio };
  try {
    return parseFeed(body, { feedUrl: url, baseUrl: finalUrl, ...parse });
  } catch (error) {
    if (!(error instanceof FeedParseError)) throw error;
    const discovered = discoverFeedUrl(body, finalUrl ?? url);
    if (!discovered || discovered === url || discovered === finalUrl) throw error;
    const feed = await readUrl(discovered, options);
    return parseFeed(feed.body, { feedUrl: discovered, baseUrl: feed.finalUrl, ...parse });
  }
}

/**
 * Reads one Substack post page and finds its voice, for a post the listener just tapped. Passes
 * `reason: 'listener-tap'` unless the sender's share check says `'sender-share-check'`, so call it only from a tap. Null when the post has no playable voice; throws
 * `PaidPostNoVoice` when that is because the post is for paid subscribers.
 */
export async function readSubstackVoice(
  postUrl: string,
  options: Omit<ReadOptions, 'reason'> & { reason?: 'listener-tap' | 'sender-share-check' } = {},
): Promise<SubstackVoice | null> {
  const result = await readUrl(postUrl, { ...options, reason: options.reason ?? 'listener-tap' });
  const post = inspectSubstackPost(result.body, result.finalUrl === undefined ? {} : { finalUrl: result.finalUrl });
  // A paid post's voice is behind the paywall, not missing: "no voice" would be the wrong thing to say.
  if (!post.voice && post.paidOnly) throw new PaidPostNoVoice(postUrl);
  return post.voice;
}
