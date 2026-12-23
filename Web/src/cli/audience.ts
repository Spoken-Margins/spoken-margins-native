// Audience links (#6012), the Mac side: `make-share-link --audience` signs the upload with the owner's key and
// adds a reply box, and `make-share-link answers` fetches what fans sent into it as `.spokenmargins` files the
// creator opens in the web app. Only the owner's Mac runs this; nothing here is bundled into the web app
// (src/app/no-link-creation.test.ts).
//
// The server's side is research/B4/server/internal/audience: it holds the public key and checks the signature
// over the claim and the SHA-256 of every part of the upload. The reply box is the app's (SessionKit ReplyBox,
// held to research/B4/contracts/fixtures/reply-box-vector.json): one random secret K, and HKDF-SHA-256 over it
// with an empty salt for the box id, the read proof, the post proof and the seal key.

import { createHash, createPrivateKey, createPublicKey, generateKeyPairSync, hkdfSync, sign, type KeyObject } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

import { base64url } from '../packet/bytes.ts';
import { sealPart, type SealedLink } from './link-sealing.ts';

/** The reply part's number in a link (SMLINK part 4). */
export const REPLY_PART = 4;
/** The server's box limits (research/B4/server/internal/clubs/reply.go). */
export const BOX_MAX_ANSWERS = 20;
export const BOX_MAX_BYTES = 50 << 20;
export const BOX_READ_DAYS = 7;

/** The claim's bounds (research/B4/server/internal/audience). */
export const MIN_REPORTS = 2;
export const MAX_REPORTS = 10;
export const MAX_DAYS = 30;

export class AudienceError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'AudienceError';
  }
}

/** Where the owner's key and boxes live on the Mac. Overridable for tests with SPOKENMARGINS_CONFIG. */
export function configDir(env: NodeJS.ProcessEnv = process.env): string {
  return env.SPOKENMARGINS_CONFIG ?? join(homedir(), '.config', 'spokenmargins');
}

export const keyPath = (dir: string): string => join(dir, 'audience-key.pem');
export const boxPath = (dir: string, linkId: string): string => join(dir, 'audience', `${linkId}.json`);

const hex = (bytes: Uint8Array): string => Buffer.from(bytes).toString('hex');
const sha256 = (bytes: Uint8Array): string => createHash('sha256').update(bytes).digest('hex');

function hkdf(secret: Uint8Array, info: string, length: number): Uint8Array {
  return new Uint8Array(hkdfSync('sha256', secret, new Uint8Array(0), info, length));
}

/** A reply box from its secret K, as the app's ReplyBox derives it. */
export interface ReplyBoxKeys {
  secret: Uint8Array;
  id: string;
  readProof: string;
  postProof: string;
  readHash: string;
  postHash: string;
  seal: Uint8Array;
}

export function boxFromSecret(secret: Uint8Array): ReplyBoxKeys {
  if (secret.length !== 32) throw new RangeError('a reply box secret is 32 bytes');
  const read = hkdf(secret, 'sm-club-read-v1', 32);
  const post = hkdf(secret, 'sm-club-post-v1', 32);
  return {
    secret,
    id: hex(hkdf(secret, 'sm-club-id-v1', 16)),
    readProof: hex(read),
    postProof: hex(post),
    readHash: sha256(read),
    postHash: sha256(post),
    seal: hkdf(secret, 'sm-club-seal-v1', 32),
  };
}

/** The reply part's plaintext, in the app's key order. */
export function replyPartPlaintext(box: ReplyBoxKeys): Uint8Array {
  return new TextEncoder().encode(JSON.stringify({ box: box.id, post: box.postProof, seal: base64url(box.seal), v: 1 }));
}

/** The four reply headers an upload carries, with the sealed part. */
export async function replyHeaders(box: ReplyBoxKeys, linkKey: Uint8Array, nonce?: Uint8Array): Promise<{ headers: Record<string, string>; part: Uint8Array }> {
  const part = await sealPart(replyPartPlaintext(box), REPLY_PART, linkKey, nonce);
  return {
    part,
    headers: {
      'X-SM-Reply-Id': box.id,
      'X-SM-Reply-Read-Hash': box.readHash,
      'X-SM-Reply-Post-Hash': box.postHash,
      'X-SM-Reply-Part': Buffer.from(part).toString('base64'),
    },
  };
}

export interface Claim {
  days: number;
  reports: number;
  at: Date;
  nonce: string;
}

/** The claim header, in the one spelling the server reads. */
export function claimHeader(claim: Claim): string {
  return `v1;days=${claim.days};reports=${claim.reports};t=${Math.floor(claim.at.getTime() / 1000)};n=${claim.nonce}`;
}

/** The exact bytes the owner's key signs: the server's audience.Message. */
export function signedMessage(header: string, sealed: Pick<SealedLink, 'packet' | 'preview'>, box: ReplyBoxKeys, part: Uint8Array): Uint8Array {
  return new TextEncoder().encode(
    ['spokenmargins-audience-v1', header, sha256(sealed.packet), sha256(sealed.preview), box.id, box.readHash, box.postHash, sha256(part)].join('\n'),
  );
}

export function checkClaim(days: number, reports: number): void {
  if (!Number.isInteger(days) || days < 1 || days > MAX_DAYS) throw new AudienceError(`--days takes a whole number from 1 to ${MAX_DAYS}.`);
  if (!Number.isInteger(reports) || reports < MIN_REPORTS || reports > MAX_REPORTS) {
    throw new AudienceError(`--reports takes a whole number from ${MIN_REPORTS} to ${MAX_REPORTS}.`);
  }
}

/** The headers of a signed audience upload: the reply box's four, the claim and its signature. */
export async function audienceHeaders(
  sealed: SealedLink,
  linkKey: Uint8Array,
  key: KeyObject,
  options: { days: number; reports: number; now?: Date; secret?: Uint8Array },
): Promise<{ headers: Record<string, string>; box: ReplyBoxKeys }> {
  checkClaim(options.days, options.reports);
  const box = boxFromSecret(options.secret ?? crypto.getRandomValues(new Uint8Array(32)));
  const reply = await replyHeaders(box, linkKey);
  const header = claimHeader({ days: options.days, reports: options.reports, at: options.now ?? new Date(), nonce: hex(crypto.getRandomValues(new Uint8Array(16))) });
  const signature = sign(null, signedMessage(header, sealed, box, reply.part), key);
  return {
    box,
    headers: { ...reply.headers, 'X-SM-Audience': header, 'X-SM-Audience-Sig': signature.toString('base64') },
  };
}

/** Makes the owner's key once; refuses to replace one. Returns the public key line for owner.pub. */
export function makeOwnerKey(dir: string): string {
  const path = keyPath(dir);
  if (existsSync(path)) throw new AudienceError(`A key is already at ${path}. It is not replaced; its public line is:\n${publicLine(readOwnerKey(dir))}`);
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const { privateKey } = generateKeyPairSync('ed25519');
  writeFileSync(path, privateKey.export({ type: 'pkcs8', format: 'pem' }), { mode: 0o600, flag: 'wx' });
  chmodSync(path, 0o600);
  return publicLine(privateKey);
}

export function readOwnerKey(dir: string): KeyObject {
  const path = keyPath(dir);
  if (!existsSync(path)) {
    throw new AudienceError(`No audience key at ${path}. Make one with: scripts/make-share-link audience-key`);
  }
  return createPrivateKey(readFileSync(path));
}

/** "ed25519 <base64 of the raw 32-byte public key>", the server's owner.pub line. */
export function publicLine(key: KeyObject): string {
  const jwk = createPublicKey(key).export({ format: 'jwk' }) as { x?: string };
  if (!jwk.x) throw new AudienceError('not an Ed25519 key');
  return `ed25519 ${Buffer.from(jwk.x, 'base64url').toString('base64')}`;
}

/** What the Mac keeps for one audience link: enough to read its box, never the link's own key. */
export interface KeptBox {
  v: 1;
  server: string;
  linkId: string;
  secret: string;
  expiresAt?: string;
  days: number;
  reports: number;
  title?: string;
}

export function keepBox(dir: string, kept: KeptBox): string {
  const path = boxPath(dir, kept.linkId);
  mkdirSync(join(dir, 'audience'), { recursive: true, mode: 0o700 });
  writeFileSync(path, `${JSON.stringify(kept, null, 2)}\n`, { mode: 0o600, flag: 'wx' });
  return path;
}

export function readKeptBox(dir: string, linkId: string): KeptBox {
  const path = boxPath(dir, linkId);
  if (!existsSync(path)) throw new AudienceError(`No audience box is kept for link ${linkId} on this Mac (${path}).`);
  return JSON.parse(readFileSync(path, 'utf8')) as KeptBox;
}

/** The link id from a link or a bare id. */
export function linkIdOf(text: string): string {
  const match = /(?:\/l\/)?([0-9a-f]{32})(?:[#?/].*)?$/.exec(text.trim());
  if (!match?.[1]) throw new AudienceError(`Not a share link or link id: ${text}`);
  return match[1];
}

/** Opens an answer: SMLINK part 2 under the seal key, additional data the header and the 16 box id bytes. */
export async function openAnswer(sealed: Uint8Array, box: ReplyBoxKeys): Promise<Uint8Array> {
  if (sealed.length < 8 + 12 + 16) throw new AudienceError('An answer is too short to be sealed.');
  const header = sealed.subarray(0, 8);
  const aad = new Uint8Array([...header, ...Buffer.from(box.id, 'hex')]);
  const key = await crypto.subtle.importKey('raw', box.seal as BufferSource, 'AES-GCM', false, ['decrypt']);
  return new Uint8Array(await crypto.subtle.decrypt(
    { name: 'AES-GCM', iv: sealed.subarray(8, 20) as BufferSource, additionalData: aad, tagLength: 128 }, key, sealed.subarray(20) as BufferSource,
  ));
}

export interface FetchedAnswers {
  written: string[];
  already: number;
  total: number;
  answersLeft: number;
  megabytesLeft: number;
  readUntil?: string;
}

/**
 * Fetches every answer in an audience link's box and writes each new one as `answer-NN.spokenmargins` in outDir (NN
 * is the box's own number, so a second run writes only what is new). The read proof never leaves the request header.
 */
export async function fetchAnswers(kept: KeptBox, outDir: string, fetchImpl: typeof fetch = fetch): Promise<FetchedAnswers> {
  const box = boxFromSecret(new Uint8Array(Buffer.from(kept.secret, 'base64url')));
  const base = new URL(kept.server);
  const auth = { Authorization: `Bearer ${box.readProof}` };
  const list = await fetchImpl(new URL(`/api/v1/clubs/${box.id}/posts?after=0`, base), { headers: auth });
  if (list.status === 404 || list.status === 410) {
    throw new AudienceError('The box has ended: answers can be fetched until 7 days after the link ends.');
  }
  if (!list.ok) throw new AudienceError(`The server answered ${list.status} for the box's list.`);
  const posts = ((await list.json()) as { posts?: { seq: number; size: number }[] }).posts ?? [];
  mkdirSync(outDir, { recursive: true });
  const written: string[] = [];
  let already = 0;
  for (const post of posts) {
    const name = join(outDir, `answer-${String(post.seq).padStart(2, '0')}.spokenmargins`);
    if (existsSync(name)) {
      already += 1;
      continue;
    }
    const item = await fetchImpl(new URL(`/api/v1/clubs/${box.id}/posts/${post.seq}`, base), { headers: auth });
    if (!item.ok) throw new AudienceError(`The server answered ${item.status} for answer ${post.seq}.`);
    const packet = await openAnswer(new Uint8Array(await item.arrayBuffer()), box);
    writeFileSync(name, packet, { flag: 'wx' });
    written.push(name);
  }
  const used = posts.reduce((sum, p) => sum + p.size, 0);
  const readUntil = kept.expiresAt ? new Date(Date.parse(kept.expiresAt) + BOX_READ_DAYS * 86_400_000).toISOString().slice(0, 10) : undefined;
  return {
    written,
    already,
    total: posts.length,
    answersLeft: Math.max(0, BOX_MAX_ANSWERS - posts.length),
    megabytesLeft: Math.max(0, Math.floor((BOX_MAX_BYTES - used) / (1 << 20))),
    ...(readUntil && { readUntil }),
  };
}
