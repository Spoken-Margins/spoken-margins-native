import { test } from 'node:test';
import assert from 'node:assert/strict';
import { PacketError } from '../../packet/errors.ts';
import { NotAacError } from '../../packet/m4a.ts';
import { RecordingUnavailableError } from '../../packet/record.ts';
import { FeedParseError } from '../../sources/feed.ts';
import { NeedsRelayConsent, PaidPostNoVoice, PostPageReadRefused, ReadHttpError, ReadTooLarge, RelayNotConfigured, RelayUnreachable } from '../../sources/read.ts';
import { SearchError } from '../../sources/search.ts';
import { MESSAGES, plainError } from './messages.ts';

test('a refused feed link says the app’s words: try again later, or a fresh RSS link for a paid show (#4176)', () => {
  assert.equal(
    plainError(new ReadHttpError(403, 'direct')),
    'The feed turned this link down. Try again later, or for a paid show, copy a fresh RSS link from the creator’s page.',
  );
  assert.equal(plainError(new ReadHttpError(401, 'direct')), plainError(new ReadHttpError(403, 'direct')));
});

test('feed failures read as what happened and what to do, never a status code', () => {
  const rows: Array<[unknown, string]> = [
    [new ReadHttpError(404, 'direct'), MESSAGES.feedGone],
    [new ReadHttpError(410, 'direct'), MESSAGES.feedGone],
    [new ReadHttpError(403, 'direct'), MESSAGES.feedRefused],
    [new ReadHttpError(401, 'direct'), MESSAGES.feedRefused],
    [new ReadHttpError(500, 'direct'), MESSAGES.feedSiteError],
    // A 502 with no code is the proxy in front of our server failing to reach it: our server never tried the feed.
    [new ReadHttpError(502, 'relay'), MESSAGES.relayUnreachable],
    [new ReadHttpError(429, 'relay'), MESSAGES.relayLimit],
    [new ReadHttpError(503, 'relay'), MESSAGES.relayBusy],
    [new ReadHttpError(503, 'relay', 'busy'), MESSAGES.relayBusy],
    // A switched-off relay is not a busy one: "try again in a minute" would send the listener round in circles.
    [new ReadHttpError(503, 'relay', 'disabled'), MESSAGES.relayOff],
    [new RelayUnreachable(), MESSAGES.relayUnreachable],
    [new PaidPostNoVoice('https://a.example/p/x'), MESSAGES.paidPost],
    [new ReadHttpError(403, 'relay'), MESSAGES.relayOff],
    [new ReadHttpError(404, 'relay'), MESSAGES.relayOff],
    [new FeedParseError('Not an RSS 2.0 feed: no <rss><channel> found.'), MESSAGES.notAFeed],
    [new ReadTooLarge(4), MESSAGES.tooLarge],
    [new RelayNotConfigured(), MESSAGES.noRelay],
    [new PostPageReadRefused('https://a.example/p/x'), MESSAGES.postNeedsTap],
    [new SearchError('Podcast search failed with status 500.'), MESSAGES.searchFailed],
    [new TypeError('Failed to fetch'), MESSAGES.offline],
    [new TypeError('Load failed'), MESSAGES.offline],
  ];
  for (const [error, want] of rows) {
    const got = plainError(error);
    assert.equal(got, want, String(error));
    assert.doesNotMatch(got, /status \d|<rss>|RSS 2\.0/);
  }
});

test('an unreachable relay says so, and says “offline” only when the browser is offline', () => {
  // The common case: the site answered but doesn't allow browser reads, and the relay is down or not deployed.
  // Telling an online listener to check their connection sends them the wrong way.
  const original = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
  const setOnline = (onLine: boolean) => Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { onLine } });
  try {
    setOnline(true);
    assert.equal(plainError(new RelayUnreachable()), MESSAGES.relayUnreachable);
    assert.doesNotMatch(MESSAGES.relayUnreachable, /online|connection/i);
    setOnline(false);
    assert.equal(plainError(new RelayUnreachable()), MESSAGES.offline);
  } finally {
    if (original) Object.defineProperty(globalThis, 'navigator', original);
  }
});

test('packet and recording errors keep their own plain words', () => {
  const packet = new PacketError('notAPacket', 'file name x.txt has the wrong extension');
  assert.equal(plainError(packet), packet.message);
  assert.match(plainError(packet), /isn't a Spoken Margins file/);
  assert.doesNotMatch(plainError(packet), /extension/, 'the technical detail stays out');
  assert.equal(plainError(new RecordingUnavailableError()), new RecordingUnavailableError().message);
  assert.equal(plainError(new NotAacError('opus')), MESSAGES.notAac);
});

test('browser microphone errors are about the microphone only when recording', () => {
  const dom = (name: string) => new DOMException('raw browser text', name);
  assert.equal(plainError(dom('NotAllowedError'), 'microphone'), MESSAGES.micBlocked);
  assert.equal(plainError(dom('SecurityError'), 'microphone'), MESSAGES.micBlocked);
  assert.equal(plainError(dom('NotFoundError'), 'microphone'), MESSAGES.micMissing);
  assert.equal(plainError(dom('OverconstrainedError'), 'microphone'), MESSAGES.micMissing);
  assert.equal(plainError(dom('NotReadableError'), 'microphone'), MESSAGES.micBusy);
  assert.equal(plainError(dom('NotFoundError')), 'raw browser text', 'an IndexedDB NotFoundError is not a missing microphone');
});

test('anything else falls back to its message', () => {
  assert.equal(plainError(new Error('Something specific.')), 'Something specific.');
  assert.equal(plainError('text'), 'text');
  assert.equal(plainError(new NeedsRelayConsent('https://a.example/feed')), new NeedsRelayConsent('https://a.example/feed').message);
});

// Every answer the relay (research/B4/server/internal/relay/relay.go, internal/api/relay.go) and a direct read can give,
// against the sentence the listener reads. A refusal of the address or its port used to read "isn’t available right
// now", which is untrue and sends the listener to try again; a paid show's lapsed private link, which the publisher
// refuses, lost the "copy a fresh RSS link" advice when it went through the relay (#6558).
const outcomes: Array<{ why: string; error: ReadHttpError; want: string }> = [
  // The relay's own codes, with the status it sends each with.
  { why: 'a URL that is not http(s), has a name or password, or a numeric-looking host', error: new ReadHttpError(400, 'relay', 'bad_url'), want: MESSAGES.relayBadAddress },
  { why: 'a port other than 80 or 443, at the start or on a redirect', error: new ReadHttpError(403, 'relay', 'port_refused'), want: MESSAGES.relayPortRefused },
  { why: 'a private, local or special address, at the start or on a redirect', error: new ReadHttpError(403, 'relay', 'address_refused'), want: MESSAGES.relayAddressRefused },
  // Not reachable today (no CORS header on the refusal, so the page sees RelayUnreachable): kept for completeness.
  { why: 'this copy of the web app is not a listed origin', error: new ReadHttpError(403, 'relay', 'origin_refused'), want: MESSAGES.relayNotAllowed },
  // Not reachable today (refused on the relay's nested request, so the outer read gets upstream_status): kept for completeness.
  { why: 'the address leads back to the relay itself', error: new ReadHttpError(403, 'relay', 'loop_refused'), want: MESSAGES.relayOwnAddress },
  { why: 'too many redirects', error: new ReadHttpError(502, 'relay', 'too_many_redirects'), want: MESSAGES.relayRedirects },
  { why: 'an answer that is not a feed or a page (text/plain, audio)', error: new ReadHttpError(502, 'relay', 'type_refused'), want: MESSAGES.relayNotAFeed },
  { why: 'a feed over the relay’s size cap', error: new ReadHttpError(502, 'relay', 'too_large'), want: MESSAGES.tooLarge },
  { why: 'the publisher answered 401, 403, 404, 410, 429, 5xx', error: new ReadHttpError(502, 'relay', 'upstream_status'), want: MESSAGES.relayRefused },
  { why: 'the publisher’s site could not be reached (DNS, refused connection)', error: new ReadHttpError(502, 'relay', 'upstream_unreachable'), want: MESSAGES.relaySiteUnreachable },
  { why: 'the publisher took too long', error: new ReadHttpError(504, 'relay', 'timeout'), want: MESSAGES.relayTimeout },
  { why: 'every relay slot in use', error: new ReadHttpError(503, 'relay', 'busy'), want: MESSAGES.relayBusy },
  { why: 'the owner switched the relay off', error: new ReadHttpError(503, 'relay', 'disabled'), want: MESSAGES.relayOff },
  { why: 'this listener’s hourly allowance is used', error: new ReadHttpError(429, 'relay', 'rate_limited'), want: MESSAGES.relayLimit },
  // No code: something in front of the relay answered, or a server without it.
  { why: 'no relay route on this server', error: new ReadHttpError(404, 'relay'), want: MESSAGES.relayOff },
  { why: 'a refusal from in front of the relay', error: new ReadHttpError(403, 'relay'), want: MESSAGES.relayOff },
  { why: 'the proxy could not reach our server', error: new ReadHttpError(502, 'relay'), want: MESSAGES.relayUnreachable },
  { why: 'the proxy timed out reaching our server', error: new ReadHttpError(504, 'relay'), want: MESSAGES.relayUnreachable },
  { why: 'our server failed', error: new ReadHttpError(500, 'relay'), want: MESSAGES.relayFailed },
  { why: 'a code this page does not know yet (our server answered)', error: new ReadHttpError(502, 'relay', 'something_new'), want: MESSAGES.relayFailed },
  // A direct read: the publisher's own status.
  { why: 'direct 404', error: new ReadHttpError(404, 'direct'), want: MESSAGES.feedGone },
  { why: 'direct 410', error: new ReadHttpError(410, 'direct'), want: MESSAGES.feedGone },
  { why: 'direct 401', error: new ReadHttpError(401, 'direct'), want: MESSAGES.feedRefused },
  { why: 'direct 403', error: new ReadHttpError(403, 'direct'), want: MESSAGES.feedRefused },
  { why: 'direct 429', error: new ReadHttpError(429, 'direct'), want: MESSAGES.feedSiteError },
  { why: 'direct 500', error: new ReadHttpError(500, 'direct'), want: MESSAGES.feedSiteError },
];

for (const row of outcomes) {
  test(`${row.error.via} ${row.error.status} ${row.error.code ?? '(no code)'}: ${row.why}`, () => {
    assert.ok(row.want, 'a sentence exists for this outcome');
    assert.equal(plainError(row.error), row.want);
  });
}

test('a refused address or port never reads as the server being unavailable, and a lapsed paid link keeps its advice', () => {
  for (const code of ['bad_url', 'port_refused', 'address_refused', 'loop_refused', 'type_refused', 'too_many_redirects']) {
    assert.doesNotMatch(plainError(new ReadHttpError(403, 'relay', code)), /available right now|try again/i, code);
  }
  assert.match(plainError(new ReadHttpError(502, 'relay', 'upstream_status')), /copy a fresh RSS link/);
});

test('a post page read for its voice gets a page’s sentence, never a feed’s advice (#6558)', () => {
  const page = (error: unknown) => plainError(error, 'page');
  assert.equal(page(new ReadHttpError(404, 'direct')), MESSAGES.pageGone);
  assert.equal(page(new ReadHttpError(410, 'direct')), MESSAGES.pageGone);
  assert.equal(page(new ReadHttpError(403, 'direct')), MESSAGES.pageRefused);
  assert.equal(page(new ReadHttpError(500, 'direct')), MESSAGES.pageRefused);
  // Where trying again can help: the publisher's refusal or outage, or a slow site.
  for (const code of ['upstream_status', 'upstream_unreachable', 'timeout']) {
    assert.equal(page(new ReadHttpError(502, 'relay', code)), MESSAGES.pageRelayFailed, code);
  }
  // The relay's own size cap (5 MiB) is above the web app's (4 MiB): both say the page is too large.
  assert.equal(page(new ReadHttpError(502, 'relay', 'too_large')), MESSAGES.pageTooLarge);
  // A refusal fails the same way every time, so it never says to try again (#6561 audit).
  for (const code of ['bad_url', 'port_refused', 'address_refused', 'origin_refused', 'loop_refused', 'too_many_redirects', 'type_refused', 'too_large']) {
    const said = page(new ReadHttpError(code.endsWith('_refused') || code === 'bad_url' ? 403 : 502, 'relay', code));
    assert.doesNotMatch(said, /try again/i, code);
    assert.doesNotMatch(said, /RSS|feed/i, code);
    if (code !== 'too_large') assert.equal(said, MESSAGES.pageRelayRefused, code);
  }
  // A code this page doesn't know yet may be anything, so it keeps the general sentence.
  assert.equal(page(new ReadHttpError(502, 'relay', 'something_new')), MESSAGES.pageRelayFailed);
  // The server's own state reads the same for a page as for a feed.
  assert.equal(page(new ReadHttpError(503, 'relay', 'busy')), MESSAGES.relayBusy);
  assert.equal(page(new ReadHttpError(503, 'relay', 'disabled')), MESSAGES.relayOff);
  assert.equal(page(new ReadHttpError(429, 'relay', 'rate_limited')), MESSAGES.relayLimit);
  assert.equal(page(new ReadHttpError(502, 'relay')), MESSAGES.relayUnreachable);
  assert.equal(page(new ReadTooLarge(4)), MESSAGES.pageTooLarge);
  for (const status of [401, 403, 404, 500]) {
    for (const via of ['direct', 'relay'] as const) {
      assert.doesNotMatch(page(new ReadHttpError(status, via, via === 'relay' ? 'upstream_status' : undefined)), /RSS|feed address/);
    }
  }
  // A feed keeps the feed's sentences.
  assert.equal(plainError(new ReadHttpError(403, 'direct')), MESSAGES.feedRefused);
});
