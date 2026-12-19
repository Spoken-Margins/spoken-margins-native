// What a listener reads when something fails (#2979, "every failure path a listener can hit shows a plain
// message"). The logic modules throw typed errors with technical detail; this turns each into one plain sentence
// that says what happened and what to do. Plain TypeScript, so `npm run test:web` covers it (messages.test.ts).
import { PacketError } from '../../packet/errors.ts';
import { NotAacError } from '../../packet/m4a.ts';
import { RecordingUnavailableError } from '../../packet/record.ts';
import { FeedParseError } from '../../sources/feed.ts';
import { PaidPostNoVoice, PostPageReadRefused, ReadHttpError, ReadTooLarge, RelayNotConfigured, RelayUnreachable } from '../../sources/read.ts';
import { SearchError } from '../../sources/search-error.ts';

export const MESSAGES = Object.freeze({
  feedGone: 'Nothing is at that feed address any more. Check the address, or search for the show by name.',
  // The app's refused sentence (#4176): a paid show's private RSS link that lapsed is the case a fresh link fixes, and
  // "try again later" covers a public feed that turns browsers away.
  feedRefused: 'The feed turned this link down. Try again later, or for a paid show, copy a fresh RSS link from the creator’s page.',
  feedSiteError: 'That feed’s site isn’t answering properly right now. Try again later.',
  notAFeed: 'That address isn’t a podcast or Substack feed. Feed addresses often end in /feed or .rss.',
  tooLarge: 'That feed is too large for the web app to read.',
  noRelay: 'This feed doesn’t let browsers read it, and this copy of the web app has no server to read it through.',
  relayBusy: 'Our server is busy reading other feeds. Try again in a minute.',
  relayLimit: 'Our server has read a lot of feeds for you this hour. Try again later.',
  relayOff: 'Reading feeds through our server isn’t available right now.',
  // Our server answered with an error of its own and no reason this page knows.
  relayFailed: 'Our server couldn’t read that feed. Try again later.',
  // One sentence per reason the relay gives (relayStatus, #6558). A refused address or port is the feed's, not the
  // server being off, and trying again won't change it.
  relayBadAddress: 'Our server can’t read that kind of address. Use the show’s ordinary https:// feed address.',
  relayPortRefused: 'Our server reads feeds only at ordinary web addresses, and this one uses an unusual port (a number after a colon). Ask the show for its usual RSS address.',
  relayAddressRefused: 'This feed is at a private or local network address, which our server doesn’t read.',
  relayNotAllowed: 'This copy of the web app isn’t allowed to read feeds through our server.',
  relayOwnAddress: 'That address leads back to our own server, not to a feed.',
  relayRedirects: 'That feed’s address forwards to too many other addresses for our server to follow. Check you have the show’s current feed address.',
  relayNotAFeed: 'That address answered with something other than a feed or a web page, so our server didn’t read it. Check it’s the show’s RSS address.',
  // The publisher's own refusal, whatever its status (the relay doesn't pass it on): a paid show's lapsed private link
  // is the case a fresh link fixes, as on a direct read (feedRefused).
  relayRefused: 'The feed’s site didn’t give our server the feed. Check the address and try again later, or for a paid show, copy a fresh RSS link from the creator’s page.',
  relaySiteUnreachable: 'Our server couldn’t reach that feed’s site. Check the address, or try again later.',
  relayTimeout: 'That feed’s site took too long to answer our server. Try again later.',
  // A post's page read for its voice (`plainError(error, 'page')`): the feed sentences would send the listener for a
  // fresh RSS link or the show's feed address, which a post page has nothing to do with.
  pageGone: 'Nothing is at that post’s address any more.',
  pageRefused: 'The post’s site wouldn’t give the web app its page. Try again later.',
  pageTooLarge: 'That post’s page is too large for the web app to read.',
  // The publisher's refusal or outage, a slow site, or a reason this page doesn't know: trying again may help.
  pageRelayFailed: 'Our server couldn’t read that post’s page. Try again later.',
  // A refused address, port, answer type or redirect chain: it fails the same way every time, so no "try again".
  pageRelayRefused: 'Our server doesn’t read that post’s page, so the web app can’t play its voice.',
  // The usual case is a site that answered but doesn't let browsers read it, so "check you're online" would be wrong;
  // offline gets `offline` instead (plainError).
  relayUnreachable: 'This feed needs our server, and our server couldn’t be reached. Try again later.',
  offline: 'No connection. Check you’re online, then try again.',
  paidPost: 'This post is for paid subscribers. The web app reads posts without your Substack sign-in, so it can’t play this one.',
  newestSkipped: 'Its newest post can’t be played here, so this is the newest one that can.',
  // The newest item was an episode saved from a page the web can't play, not a post (#4767).
  newestEpisodeSkipped: 'Its newest episode can’t be played here, so this is the newest one that can.',
  noVoice: 'This post has no voice to play: neither the writer nor Substack offers one.',
  // An episode saved from an Apple Podcasts, Spotify or other page: the page was never a post, so "no voice" would blame the wrong thing (#4767).
  noWebAudio: 'The web app can’t find this episode’s audio from its page. The Spoken Margins app on iPhone can play it.',
  searchFailed: 'Search isn’t answering right now. Try again, or paste the show’s feed address.',
  micBlocked: 'The microphone is blocked for this site. Allow it in your browser’s site settings, then try again. Written Margins still work.',
  micMissing: 'No microphone was found. Connect one, then try again. Written Margins still work.',
  micBusy: 'Another app is using the microphone. Close it, then try again.',
  notAac: 'This browser recorded in a format the iPhone app can’t play, so the voice Margin wasn’t kept. Written Margins still work.',
  postNeedsTap: 'A post’s page is read only when you tap that post.',
});

function errorName(error: unknown): string | undefined {
  return typeof error === 'object' && error !== null && 'name' in error && typeof (error as { name: unknown }).name === 'string'
    ? (error as { name: string }).name
    : undefined;
}

/** True only when the browser says it has no network; node (tests) and unknown count as online. */
function isOffline(): boolean {
  const nav = (globalThis as { navigator?: { onLine?: unknown } }).navigator;
  return nav?.onLine === false;
}

/**
 * The relay's reason, from its `{"error": code}` body (research/B4/server/internal/relay/relay.go and
 * internal/api/relay.go). Each code says what went wrong, so it decides the sentence; the status alone can't tell a
 * refused port from a switched-off server (both were 403s and 503s).
 */
const RELAY_CODES: Readonly<Record<string, string>> = {
  bad_url: MESSAGES.relayBadAddress,
  port_refused: MESSAGES.relayPortRefused,
  address_refused: MESSAGES.relayAddressRefused,
  // These two never reach the page today, so their rows are for completeness, not tested paths: a refused origin is
  // answered with no Access-Control-Allow-Origin, so the browser hides it and the page sees RelayUnreachable; and a
  // loop is refused on the relay's own nested request, whose answer the outer read gets as upstream_status.
  origin_refused: MESSAGES.relayNotAllowed,
  loop_refused: MESSAGES.relayOwnAddress,
  too_many_redirects: MESSAGES.relayRedirects,
  type_refused: MESSAGES.relayNotAFeed,
  too_large: MESSAGES.tooLarge,
  upstream_status: MESSAGES.relayRefused,
  upstream_unreachable: MESSAGES.relaySiteUnreachable,
  timeout: MESSAGES.relayTimeout,
  busy: MESSAGES.relayBusy,
  disabled: MESSAGES.relayOff,
  rate_limited: MESSAGES.relayLimit,
};

function relayStatus(status: number, code: string | undefined): string {
  const known = code !== undefined && Object.hasOwn(RELAY_CODES, code) ? RELAY_CODES[code] : undefined;
  if (known) return known;
  // A reason this page doesn't know yet: our server answered, so it was reached.
  if (code !== undefined) return MESSAGES.relayFailed;
  // No code: something in front of the relay answered, or an older server.
  if (status === 429) return MESSAGES.relayLimit;
  if (status === 503) return MESSAGES.relayBusy;
  if (status === 403 || status === 404) return MESSAGES.relayOff;
  // The proxy in front of our server answers 502 or 504 when it can't reach it: our server never tried the feed.
  if (status === 502 || status === 504) return MESSAGES.relayUnreachable;
  return MESSAGES.relayFailed;
}

/** The relay codes about the server itself, not about what it was asked to read: the same sentence for a feed or a page. */
const SERVER_STATE_CODES = new Set(['busy', 'disabled', 'rate_limited']);

/** The relay codes where the same page may read later: the publisher's refusal or outage, or a slow site. */
const PAGE_RETRY_CODES = new Set(['upstream_status', 'upstream_unreachable', 'timeout']);

/** A post page's read failed: page sentences, except where the server's own state is the news. */
function pageReadError(error: ReadHttpError): string {
  if (error.via === 'direct') return error.status === 404 || error.status === 410 ? MESSAGES.pageGone : MESSAGES.pageRefused;
  const code = error.code;
  if (code === undefined || SERVER_STATE_CODES.has(code)) return relayStatus(error.status, code);
  // The relay's cap (5 MiB) is above the web app's (4 MiB), so a big page can fail at either: one sentence for both.
  if (code === 'too_large') return MESSAGES.pageTooLarge;
  if (PAGE_RETRY_CODES.has(code)) return MESSAGES.pageRelayFailed;
  // Every other known code is a refusal that retrying can't change; an unknown one may be anything, so it keeps
  // the general sentence, as relayStatus does for a feed.
  return Object.hasOwn(RELAY_CODES, code) ? MESSAGES.pageRelayRefused : MESSAGES.pageRelayFailed;
}

/**
 * One plain sentence for any error a listener can meet. `microphone` says the error came from starting or stopping
 * a recording, where the browser's DOMException names (NotAllowedError and the rest) are about the microphone. `page`
 * says it came from reading a post's page for its voice, not a feed (#6558).
 */
export function plainError(error: unknown, context?: 'microphone' | 'page'): string {
  if (error instanceof PacketError || error instanceof RecordingUnavailableError) return error.message;
  if (error instanceof NotAacError) return MESSAGES.notAac;
  if (context === 'page' && error instanceof ReadHttpError) return pageReadError(error);
  if (context === 'page' && error instanceof ReadTooLarge) return MESSAGES.pageTooLarge;
  if (error instanceof ReadHttpError) {
    if (error.via === 'relay') return relayStatus(error.status, error.code);
    if (error.status === 404 || error.status === 410) return MESSAGES.feedGone;
    if (error.status === 401 || error.status === 403) return MESSAGES.feedRefused;
    return MESSAGES.feedSiteError;
  }
  if (error instanceof FeedParseError) return MESSAGES.notAFeed;
  if (error instanceof ReadTooLarge) return MESSAGES.tooLarge;
  if (error instanceof RelayNotConfigured) return MESSAGES.noRelay;
  if (error instanceof RelayUnreachable) return isOffline() ? MESSAGES.offline : MESSAGES.relayUnreachable;
  if (error instanceof PaidPostNoVoice) return MESSAGES.paidPost;
  if (error instanceof PostPageReadRefused) return MESSAGES.postNeedsTap;
  if (error instanceof SearchError) return MESSAGES.searchFailed;
  const name = errorName(error);
  // What `fetch` throws with no network ("Failed to fetch" in Chrome, "Load failed" in Safari).
  if (name === 'TypeError' && /fetch|network|load failed/i.test(error instanceof Error ? error.message : '')) return MESSAGES.offline;
  if (context === 'microphone') {
    switch (name) {
      case 'NotAllowedError':
      case 'SecurityError':
      case 'PermissionDeniedError':
        return MESSAGES.micBlocked;
      case 'NotFoundError':
      case 'OverconstrainedError':
      case 'DevicesNotFoundError':
        return MESSAGES.micMissing;
      case 'NotReadableError':
      case 'TrackStartError':
        return MESSAGES.micBusy;
    }
  }
  return error instanceof Error ? error.message : String(error);
}
