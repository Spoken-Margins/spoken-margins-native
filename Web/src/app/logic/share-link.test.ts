import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readPacket } from '../../packet/read.ts';
import { sealPacket } from '../../cli/link-sealing.ts';
import { EXPIRED_MESSAGE, SERVER_MESSAGE } from '../../../../research/B4/server/internal/links/share-link-page.mjs';
import { LINK_MESSAGES, MAX_SEALED_PACKET_BYTES, ShareLinkError, isLinkServer, openSharedPacket, parseShareLink, type LinkHome, type ShareLinkRef } from './share-link.ts';

const repo = new URL('../../../../', import.meta.url);
const vector = JSON.parse(readFileSync(new URL('research/B4/contracts/fixtures/share-link-sealing-vector.json', repo), 'utf8'));
const b64 = (value: string): Uint8Array => Uint8Array.from(Buffer.from(value, 'base64'));
const KEY = vector.keyFragment as string;

/** A fetch that answers one path with `body` and `status`, and records what was asked. */
function server(body: Uint8Array | null, status = 200) {
  const asked: { url: string; init: RequestInit | undefined }[] = [];
  const fetchImpl = (async (url: string | URL | Request, init?: RequestInit) => {
    asked.push({ url: String(url), init });
    return new Response(body as BodyInit | null, { status });
  }) as typeof fetch;
  return { asked, fetchImpl };
}

/** A build made for the link server at example.com, as `VITE_RELAY_ORIGIN` sets. */
const HOME: LinkHome = { linkServer: 'https://example.com' };

function linkFor(url: string): ShareLinkRef {
  const parsed = parseShareLink(url, HOME);
  assert.equal(parsed.kind, 'link', url);
  return (parsed as { kind: 'link'; link: ShareLinkRef }).link;
}

test('the test vector’s link opens: the sealed packet decrypts to its plaintext, byte for byte', async () => {
  const link = linkFor(vector.linkURL);
  assert.equal(link.origin, 'https://spokenmargins.proximitytoprogress.com');
  assert.equal(link.id, 'AbCdEf123456');
  const { asked, fetchImpl } = server(b64(vector.packet.sealedBase64));
  const opened = await openSharedPacket(link, fetchImpl);
  assert.deepEqual(opened, b64(vector.packet.plaintextBase64));
  assert.equal(asked.length, 1);
  assert.equal(asked[0].url, 'https://spokenmargins.proximitytoprogress.com/l/AbCdEf123456/packet');
  assert.ok(!asked[0].url.includes(KEY), 'the key never leaves the browser');
  assert.equal(asked[0].init?.credentials, 'omit');
  assert.equal(asked[0].init?.referrerPolicy, 'no-referrer');
});

test('a damaged packet, the preview in its place, or the wrong key is "incomplete or damaged"', async () => {
  const sealed = b64(vector.packet.sealedBase64);
  const flipped = sealed.slice();
  flipped[40] ^= 1;
  const cases: Array<[string, Uint8Array, string]> = [
    ['flipped byte', flipped, vector.linkURL],
    ['truncated', sealed.subarray(0, 30), vector.linkURL],
    ['the preview part', b64(vector.preview.sealedBase64), vector.linkURL],
    ['another key', sealed, vector.linkURL.replace(/#.*/, `#${'A'.repeat(43)}`)],
  ];
  for (const [name, bytes, url] of cases) {
    await assert.rejects(openSharedPacket(linkFor(url), server(bytes).fetchImpl), (error: unknown) => {
      assert.ok(error instanceof ShareLinkError, name);
      assert.equal((error as Error).message, 'This link is incomplete or damaged.', name);
      return true;
    });
  }
});

test('server answers become the share page’s plain messages', async () => {
  assert.equal(LINK_MESSAGES.expired, EXPIRED_MESSAGE);
  assert.equal(LINK_MESSAGES.server, SERVER_MESSAGE);
  const link = linkFor(vector.linkURL);
  for (const [status, message, reason] of [
    [404, LINK_MESSAGES.expired, 'expired'],
    [410, LINK_MESSAGES.expired, 'expired'],
    [500, LINK_MESSAGES.server, 'server'],
    [403, LINK_MESSAGES.server, 'server'],
    // Links switched off answer 503 `disabled`: nothing will change in a minute, so it is not "try again".
    [503, LINK_MESSAGES.off, 'off'],
  ] as const) {
    await assert.rejects(openSharedPacket(link, server(null, status).fetchImpl), { message, reason });
  }
  const offline = (async () => {
    throw new TypeError('Failed to fetch');
  }) as typeof fetch;
  await assert.rejects(openSharedPacket(link, offline), { message: LINK_MESSAGES.offline, reason: 'offline' });
});

test('a link its sender withdrew says so; every other ending reads as expired (#6274)', async () => {
  const link = linkFor(vector.linkURL);
  const answering = (status: number, body: string) =>
    (async () => new Response(body, { status, headers: { 'Content-Type': 'application/json' } })) as typeof fetch;
  await assert.rejects(openSharedPacket(link, answering(410, '{"error":"withdrawn"}\n')), {
    message: LINK_MESSAGES.withdrawn,
    reason: 'withdrawn',
  });
  assert.match(LINK_MESSAGES.withdrawn, /^Your friend withdrew this link\. It no longer opens\./);
  for (const [status, body] of [
    [410, '{"error":"expired_or_removed"}'],
    [410, ''],
    [410, 'not json'],
    [404, '{"error":"withdrawn"}'],
  ] as const) {
    await assert.rejects(openSharedPacket(link, answering(status, body)), { message: LINK_MESSAGES.expired, reason: 'expired' }, `${status} ${body}`);
  }
});

test('which text is a share link, which is a damaged one, and which is neither', () => {
  const id = '0123456789abcdef0123456789abcdef';
  const local: LinkHome = { ...HOME, pageOrigin: 'http://127.0.0.1:4173' };
  const kinds: Array<[string, string, LinkHome?]> = [
    [vector.linkURL, 'link'],
    [`  ${vector.linkURL}\n`, 'link'],
    [`https://example.com/l/${id}/#${KEY}`, 'link'],
    [`https://example.com/l/${id}#${KEY}=`, 'link'],
    [`http://127.0.0.1:4174/l/${id}#${KEY}`, 'link', local],
    [`http://localhost/l/${id}#${KEY}`, 'link', local],
    [`http://127.0.0.1:4174/l/${id}#${KEY}`, 'none'],
    [`/l/${id}#${KEY}`, 'link', { pageOrigin: 'https://example.com' }],
    [`https://example.com/l/${id}`, 'damaged'],
    [`https://example.com/l/${id}#`, 'damaged'],
    [`https://example.com/l/${id}#${KEY.slice(0, 20)}`, 'damaged'],
    [`https://example.com/l/${id}#${KEY}!`, 'damaged'],
    [`https://example.com/l/${id}#${KEY}AA`, 'damaged'],
    [`http://example.com/l/${id}#${KEY}`, 'none'],
    [`https://example.com/l/${id}?k=1#${KEY}`, 'none'],
    [`https://user:pw@example.com/l/${id}#${KEY}`, 'none'],
    [`https://example.com/l/${id}/packet#${KEY}`, 'none'],
    [`https://example.com/l/${'a'.repeat(65)}#${KEY}`, 'none'],
    [`https://example.com/x/${id}#${KEY}`, 'none'],
    [`ftp://example.com/l/${id}#${KEY}`, 'none'],
    ['https://example.com/podcast/episode-1', 'none'],
    ['not a link', 'none'],
    ['', 'none'],
    ['   ', 'none'],
  ];
  for (const [text, kind, home] of kinds) assert.equal(parseShareLink(text, home ?? HOME).kind, kind, text);
});

test('a link opens only from a Spoken Margins server, the one this build was made for, or the page’s own', () => {
  const id = '0123456789abcdef0123456789abcdef';
  const home: LinkHome = { pageOrigin: 'https://app.fork.example', linkServer: 'https://links.fork.example' };
  const origins: Array<[string, boolean]> = [
    ['https://spokenmargins.com', true],
    // Links made under the old address keep opening.
    ['https://spokenmargins.proximitytoprogress.com', true],
    ['https://SpokenMargins.com', true],
    ['https://spokenmargins.com:443', true],
    ['https://links.fork.example', true],
    ['https://app.fork.example', true],
    ['https://elsewhere.example', false],
    ['https://spokenmargins.com:8443', false],
    ['https://spokenmargins.com.', false],
    ['https://www.spokenmargins.com', false],
    ['https://spokenmargins.com.elsewhere.example', false],
    ['https://notspokenmargins.com', false],
    ['https://spokenmargins.co', false],
    ['https://spokenmarg\u0456ns.com', false],
    ['http://spokenmargins.com', false],
    ['http://localhost', false],
  ];
  for (const [origin, opens] of origins) {
    assert.equal(parseShareLink(`${origin}/l/${id}#${KEY}`, home).kind, opens ? 'link' : 'none', origin);
    // A cut-off link elsewhere isn't ours either, so nothing offers to report it there.
    assert.equal(parseShareLink(`${origin}/l/${id}`, home).kind, opens ? 'damaged' : 'none', origin);
  }
  // With no link server set and no page, the product's own servers still open.
  assert.equal(parseShareLink(`https://spokenmargins.com/l/${id}#${KEY}`).kind, 'link');
  for (const bad of ['', 'null', 'spokenmargins.com', 'https://spokenmargins.com/', 'https://spokenmargins.com/l']) {
    assert.equal(isLinkServer(bad, { linkServer: '' }), false, bad);
  }
});

test('a sealed packet larger than the link server keeps is dropped as it arrives', async () => {
  const link = linkFor(vector.linkURL);
  const chunk = new Uint8Array(1 << 20);
  let sent = 0;
  const endless = (headers: HeadersInit = {}) =>
    (async () =>
      new Response(new ReadableStream<Uint8Array>({ pull: (c) => { sent += chunk.length; c.enqueue(chunk); } }), { headers })) as typeof fetch;
  await assert.rejects(openSharedPacket(link, endless()), { message: LINK_MESSAGES.damaged, reason: 'damaged' });
  assert.ok(sent <= MAX_SEALED_PACKET_BYTES + 3 * chunk.length, `read ${sent} bytes`);
  sent = 0;
  await assert.rejects(openSharedPacket(link, endless({ 'Content-Length': String(MAX_SEALED_PACKET_BYTES + 1) })), { reason: 'damaged' });
  assert.ok(sent <= 2 * chunk.length, 'an announced size is refused before the body is read');
});

test('a cut-off link names its link for the report form, and never carries a key (#3355)', () => {
  const id = '0123456789abcdef0123456789abcdef';
  for (const hash of ['', '#', `#${KEY.slice(0, 20)}`, `#${KEY}!`]) {
    const parsed = parseShareLink(`https://example.com/l/${id}${hash}`, HOME);
    assert.deepEqual(parsed, { kind: 'damaged', reportable: { origin: 'https://example.com', id } }, hash);
  }
  assert.equal(parseShareLink(`/l/${id}#${KEY.slice(0, 20)}`, { pageOrigin: 'http://localhost:4173' }).kind, 'damaged');
  assert.equal(JSON.stringify(parseShareLink(`https://example.com/l/${id}#${KEY.slice(0, 20)}`, HOME)).includes(KEY.slice(0, 12)), false);
});

test('a sealed link opens back to the same packet, and the importer reads its Margins', async () => {
  const packet = new Uint8Array(readFileSync(new URL('Contracts/fixtures/web-packets/web-voice.spokenmargins', repo)));
  const sealed = await sealPacket(packet, { schema: 'spokenmargins.link-preview.v1', source: { title: 'Episode 1' }, margins: [{ text: 'Hi' }] });
  const link = linkFor(`https://example.com/l/0123456789abcdef0123456789abcdef#${sealed.keyFragment}`);
  const opened = await openSharedPacket(link, server(sealed.packet).fetchImpl);
  const read = await readPacket(opened);
  assert.equal(read.episode.guid, 'example-episode-guid-1');
  assert.deepEqual(read.margins.map((m) => m.atSeconds), [30, 125.25]);
});
