import assert from 'node:assert/strict';
import { createPublicKey, verify } from 'node:crypto';
import { mkdtempSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

import { boxFromSecret, claimHeader, fetchAnswers, keyPath, linkIdOf, makeOwnerKey, openAnswer, publicLine, readOwnerKey, replyHeaders, signedMessage } from './audience.ts';
import { makeShareLink } from './make-share-link.ts';
import { PART, keyFromFragment, openPart } from '../packet/share-link.ts';

const vector = JSON.parse(readFileSync(new URL('../../../research/B4/contracts/fixtures/reply-box-vector.json', import.meta.url), 'utf8'));
const fixture = (name: string): Uint8Array =>
  new Uint8Array(readFileSync(new URL(`../../../Contracts/fixtures/web-packets/${name}`, import.meta.url)));
const fromB64url = (s: string): Uint8Array => new Uint8Array(Buffer.from(s, 'base64url'));
const fromHex = (s: string): Uint8Array => new Uint8Array(Buffer.from(s, 'hex'));

test("the Mac derives the app's reply box from its secret, byte for byte", async () => {
  const box = boxFromSecret(fromB64url(vector.boxKeyFragment));
  assert.equal(box.id, vector.id);
  assert.equal(box.readProof, vector.readProof);
  assert.equal(box.postProof, vector.postProof);
  assert.equal(box.readHash, vector.readHash);
  assert.equal(box.postHash, vector.postHash);
  assert.equal(Buffer.from(box.seal).toString('hex'), vector.sealKeyHex);
  const { headers } = await replyHeaders(box, fromB64url(vector.linkKeyFragment), fromHex(vector.replyPart.nonceHex));
  assert.deepEqual(headers, vector.uploadHeaders);
});

test("the Mac opens an answer the browser sealed into the box", async () => {
  const box = boxFromSecret(fromB64url(vector.boxKeyFragment));
  const opened = await openAnswer(new Uint8Array(Buffer.from(vector.answer.sealedBase64, 'base64')), box);
  assert.deepEqual(Buffer.from(opened).toString('base64'), vector.answer.plaintextBase64);
});

test('the owner key is made once, private to the Mac, and prints its owner.pub line', () => {
  const dir = mkdtempSync(join(tmpdir(), 'sm-aud-'));
  const line = makeOwnerKey(dir);
  assert.match(line, /^ed25519 [A-Za-z0-9+/]{43}=$/);
  assert.equal(statSync(keyPath(dir)).mode & 0o777, 0o600);
  assert.equal(publicLine(readOwnerKey(dir)), line);
  assert.throws(() => makeOwnerKey(dir), /already/);
});

/** A stand-in server answering as research/B4/server does for an audience upload. */
function audienceServer(answer: Record<string, unknown>, status = 201) {
  const sent: { headers: Headers; parts: Map<string, Uint8Array> }[] = [];
  const fetchFake = (async (_url: URL | string, init?: RequestInit) => {
    const parts = new Map<string, Uint8Array>();
    for (const [name, value] of (init?.body as FormData).entries()) parts.set(name, new Uint8Array(await (value as Blob).arrayBuffer()));
    sent.push({ headers: new Headers(init?.headers), parts });
    return new Response(JSON.stringify(answer), { status });
  }) as typeof fetch;
  return { sent, fetchFake };
}

test('an audience upload is signed over its parts and keeps its box on the Mac only', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sm-aud-'));
  const line = makeOwnerKey(dir);
  const id = '0123456789abcdef0123456789abcdef';
  const { sent, fetchFake } = audienceServer({ id, path: `/l/${id}`, expiresAt: '2027-01-02T00:00:00Z', replyBox: true, audience: { reports: 3, days: 15 } });
  const made = await makeShareLink(fixture('web-voice.spokenmargins'), {
    fileName: 'w.spokenmargins', fetch: fetchFake, configDir: dir, audience: { days: 15, reports: 3 },
  });
  const h = sent[0]?.headers as Headers;
  const claim = h.get('X-SM-Audience') as string;
  assert.match(claim, /^v1;days=15;reports=3;t=\d+;n=[0-9a-f]{32}$/);
  const box = boxFromSecret(fromB64url(JSON.parse(readFileSync(made.audience?.boxFile as string, 'utf8')).secret));
  assert.equal(h.get('X-SM-Reply-Id'), box.id);
  assert.equal(h.get('X-SM-Reply-Read-Hash'), box.readHash);
  const part = new Uint8Array(Buffer.from(h.get('X-SM-Reply-Part') as string, 'base64'));
  const msg = signedMessage(claim, { packet: sent[0]?.parts.get('packet') as Uint8Array, preview: sent[0]?.parts.get('preview') as Uint8Array }, box, part);
  const pub = createPublicKey({ key: { kty: 'OKP', crv: 'Ed25519', x: Buffer.from(line.split(' ')[1] as string, 'base64').toString('base64url') }, format: 'jwk' });
  assert.ok(verify(null, msg, pub, Buffer.from(h.get('X-SM-Audience-Sig') as string, 'base64')));
  // The reply part opens with the link's key to the box's post proof and seal key, never its secret or read proof.
  const key = keyFromFragment(made.url.split('#')[1] as string) as Uint8Array;
  const plain = JSON.parse(new TextDecoder().decode(await openPart(part, 4 as typeof PART.packet, key)));
  assert.deepEqual(Object.keys(plain).sort(), ['box', 'post', 'seal', 'v']);
  assert.equal(plain.post, box.postProof);
  // Nothing the server was sent holds the box's secret or read proof.
  const everything = [...h.values()].join('\n');
  assert.ok(!everything.includes(box.readProof) && !everything.includes(Buffer.from(box.secret).toString('base64url')));
  assert.equal(statSync(made.audience?.boxFile as string).mode & 0o777, 0o600);
});

test('an ordinary answer to an audience upload is refused loudly, and no box is kept', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sm-aud-'));
  makeOwnerKey(dir);
  const id = '0123456789abcdef0123456789abcdef';
  const { fetchFake } = audienceServer({ id, path: `/l/${id}`, expiresAt: '2027-01-17T00:00:00Z' });
  await assert.rejects(
    makeShareLink(fixture('web-voice.spokenmargins'), { fileName: 'w.spokenmargins', fetch: fetchFake, configDir: dir, audience: { days: 15, reports: 3 } }),
    /ordinary link instead of an audience link.*Do not send it/,
  );
  assert.deepEqual(readdirSync(dir).filter((n) => n === 'audience'), []);
});

test('no key on the Mac stops an audience link before anything is sent', async () => {
  const { sent, fetchFake } = audienceServer({});
  await assert.rejects(
    makeShareLink(fixture('web-voice.spokenmargins'), { fileName: 'w.spokenmargins', fetch: fetchFake, configDir: mkdtempSync(join(tmpdir(), 'sm-aud-')), audience: { days: 15, reports: 3 } }),
    /audience-key/,
  );
  assert.equal(sent.length, 0);
});

test('bad --days or --reports stop before anything is sent', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sm-aud-'));
  makeOwnerKey(dir);
  for (const [days, reports] of [[0, 3], [31, 3], [15, 1], [15, 11], [1.5, 3]] as const) {
    const { sent, fetchFake } = audienceServer({});
    await assert.rejects(makeShareLink(fixture('web-voice.spokenmargins'), { fileName: 'w.spokenmargins', fetch: fetchFake, configDir: dir, audience: { days, reports } }));
    assert.equal(sent.length, 0, `${days} ${reports}`);
  }
});

test('answers are fetched once each, as packets, with the room left and the last day', async () => {
  const box = boxFromSecret(fromB64url(vector.boxKeyFragment));
  const sealed = new Uint8Array(Buffer.from(vector.answer.sealedBase64, 'base64'));
  const asked: string[] = [];
  const fetchFake = (async (url: URL | string, init?: RequestInit) => {
    asked.push(String(url));
    assert.equal(new Headers(init?.headers).get('Authorization'), `Bearer ${box.readProof}`);
    if (String(url).endsWith('/posts?after=0')) return new Response(JSON.stringify({ posts: [{ seq: 1, size: sealed.length }, { seq: 2, size: sealed.length }] }));
    return new Response(sealed as BodyInit);
  }) as typeof fetch;
  const out = mkdtempSync(join(tmpdir(), 'sm-ans-'));
  const kept = { v: 1 as const, server: 'https://spokenmargins.com', linkId: 'x', secret: vector.boxKeyFragment, expiresAt: '2027-01-02T00:00:00Z', days: 15, reports: 3 };
  const first = await fetchAnswers(kept, out, fetchFake);
  assert.deepEqual(first.written.map((p) => p.slice(out.length + 1)), ['answer-01.spokenmargins', 'answer-02.spokenmargins']);
  assert.equal(Buffer.from(readFileSync(join(out, 'answer-01.spokenmargins'))).toString('base64'), vector.answer.plaintextBase64);
  assert.equal(first.answersLeft, 18);
  assert.equal(first.readUntil, '2027-01-09');
  asked.length = 0;
  const second = await fetchAnswers(kept, out, fetchFake);
  assert.equal(second.written.length, 0);
  assert.equal(second.already, 2);
  assert.equal(asked.length, 1, 'only the list is asked for again');
});

test('a link or a bare id names the box', () => {
  const id = '0123456789abcdef0123456789abcdef';
  for (const text of [id, `https://spokenmargins.com/l/${id}`, `https://spokenmargins.com/l/${id}#ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8`, ` /l/${id} `]) {
    assert.equal(linkIdOf(text), id, text);
  }
  assert.throws(() => linkIdOf('https://spokenmargins.com/l/xyz'));
  assert.equal(claimHeader({ days: 15, reports: 3, at: new Date(1765000000_000), nonce: 'ab'.repeat(16) }), `v1;days=15;reports=3;t=1765000000;n=${'ab'.repeat(16)}`);
});
