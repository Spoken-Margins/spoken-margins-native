// The reply box behind a share link (#4675, docs/design/reply-mailbox.md): the sender's phone makes a small box with each
// link, and a friend in the browser answers into it with "Send to <sender>". The web app makes no link and no box (the
// receive-only rule, as the owner allowed on 2026-11-26): it only reads the box's details from the link and posts one
// sealed answer. Plain TypeScript, so `npm run test:web` covers it against research/B4/contracts/fixtures/reply-box-vector.json.
//
// Wire contract (the design's "Wire contract" section):
// - The reply part is `GET <origin>/l/<id>/reply`: JSON {v:1, box, post, seal} sealed with the LINK key as SMLINK part 4,
//   the 8-byte header as additional data. Any failure, or no answer in 5 seconds, is "no reply part": today's Share section.
// - An answer is the `.spokenmargins` packet a file send writes, sealed as a club post: SMLINK part 2 under the seal key,
//   additional data the header then the 16 box id bytes, posted raw to `POST <origin>/api/v1/clubs/<box>/posts` with
//   `Authorization: Bearer <post proof>`.
import { PART, openPart } from '../../packet/share-link.ts';
import type { Margin } from '../../shared/model.ts';
import { readCapped } from './capped-body.ts';
import type { ShareLinkRef } from './share-link.ts';

/** The share-link part numbers with the reply part, which the landing page's own module doesn't know about. */
export const LINK_PART = Object.freeze({ ...PART, reply: 4 as const });

/** A link's reply part that has opened: where and how to post an answer. Never the box's secret, which only the phone holds. */
export interface ReplyBox {
  /** The link server's origin, which also takes the post. */
  origin: string;
  /** The share link's id, which marks the Margins sent through it (`sentThrough`). */
  linkId: string;
  /** The box id: 32 lowercase hex. */
  box: string;
  /** The post proof: 64 lowercase hex, sent as the bearer. */
  post: string;
  /** The 32-byte AES-256-GCM key an answer is sealed with. */
  seal: Uint8Array;
  /**
   * An owner's audience link (#6012): answers reach the creator through Spoken Margins, which hears them too, so the
   * words say so. Only the link server sets it (the `X-SM-Link-Audience` header on the reply part's answer, after it
   * checked the owner's signature); nothing in the sealed part can.
   */
  audience?: true;
}

/** The header an audience link's reply part is served with (research/B4/server/internal/api/audience_upload.go). */
export const LINK_AUDIENCE_HEADER = 'X-SM-Link-Audience';

/** Whether a reply answer's audience header marks an audience link: a report count of 2 or more, and nothing else. */
export function isAudienceHeader(value: string | null): boolean {
  return value !== null && /^[1-9][0-9]?$/.test(value) && Number(value) >= 2;
}

/** A reply fetch that hasn't answered in this long counts as none, so the friend can always act (Default taken 16). */
export const REPLY_FETCH_CEILING_MS = 5_000;
/** The most a sealed reply part takes: the link server's 1 KB (`MaxReplyBytes`), with room to spare. */
export const MAX_SEALED_REPLY_BYTES = 2 << 10;
/** A post that hasn't answered in this long is "Couldn't send": a 10 MB answer on a slow phone line still fits. */
export const REPLY_POST_CEILING_MS = 120_000;

const MAGIC = [0x53, 0x4d, 0x4c, 0x49, 0x4e, 0x4b]; // "SMLINK"
const VERSION = 1;
const NONCE_LENGTH = 12;
const KEY_LENGTH = 32;
const BOX_ID = /^[0-9a-f]{32}$/;
const POST_PROOF = /^[0-9a-f]{64}$/;
const SEAL_KEY = /^[A-Za-z0-9_-]{43}$/;

function hexBytes(hex: string): Uint8Array {
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i += 1) out[i] = Number.parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}

function base64UrlBytes(text: string): Uint8Array | undefined {
  try {
    const binary = atob(text.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (text.length % 4)) % 4));
    return Uint8Array.from(binary, (c) => c.charCodeAt(0));
  } catch {
    return undefined;
  }
}

/** Reads an opened reply part. Undefined for anything but `{v:1, box, post, seal}` in the wire shapes; unknown keys are ignored. */
export function readReplyPart(plaintext: Uint8Array): Pick<ReplyBox, 'box' | 'post' | 'seal'> | undefined {
  let value: unknown;
  try {
    value = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(plaintext));
  } catch {
    return undefined;
  }
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return undefined;
  const { v, box, post, seal } = value as Record<string, unknown>;
  if (v !== 1 || typeof box !== 'string' || typeof post !== 'string' || typeof seal !== 'string') return undefined;
  if (!BOX_ID.test(box) || !POST_PROOF.test(post) || !SEAL_KEY.test(seal)) return undefined;
  const key = base64UrlBytes(seal);
  if (!key || key.length !== KEY_LENGTH) return undefined;
  return { box, post, seal: key };
}

/**
 * A link's reply box as this browser keeps it across a reload (#5419), with what the Share section needs beside it: the
 * sender's name and the digest of the packet the link carried. Never the link key: only what posting an answer takes.
 */
export interface KeptReplyBox {
  box: ReplyBox;
  sender: string | undefined;
  packetDigest: string;
}

function bytesBase64Url(bytes: Uint8Array): string {
  let binary = '';
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

/** The stored value of a kept reply box (#5419): plain JSON values, the seal key as base64url, as the reply part has it. */
export function replyBoxRowValue(kept: KeptReplyBox): Record<string, unknown> {
  const { box } = kept;
  return {
    v: 1,
    origin: box.origin,
    linkId: box.linkId,
    box: box.box,
    post: box.post,
    seal: bytesBase64Url(box.seal),
    ...(kept.sender === undefined ? {} : { sender: kept.sender }),
    packetDigest: kept.packetDigest,
    ...(box.audience ? { audience: true } : {}),
  };
}

/** Reads a stored reply box value back. Undefined for anything `replyBoxRowValue` wouldn't write, so a bad row is ignored. */
export function readReplyBoxRow(value: unknown): KeptReplyBox | undefined {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return undefined;
  const { v, origin, linkId, box, post, seal, sender, packetDigest, audience } = value as Record<string, unknown>;
  if (v !== 1 || typeof origin !== 'string' || typeof linkId !== 'string' || linkId === '') return undefined;
  if (typeof box !== 'string' || typeof post !== 'string' || typeof seal !== 'string') return undefined;
  if (!BOX_ID.test(box) || !POST_PROOF.test(post) || !SEAL_KEY.test(seal)) return undefined;
  if (typeof packetDigest !== 'string' || packetDigest === '') return undefined;
  if (sender !== undefined && typeof sender !== 'string') return undefined;
  let url: URL;
  try {
    url = new URL(origin);
  } catch {
    return undefined;
  }
  if ((url.protocol !== 'https:' && url.protocol !== 'http:') || url.origin !== origin) return undefined;
  const key = base64UrlBytes(seal);
  if (!key || key.length !== KEY_LENGTH) return undefined;
  return { box: { origin, linkId, box, post, seal: key, ...(audience === true && { audience: true as const }) }, sender, packetDigest };
}

/** Opens a sealed reply part under the link key. Undefined when it doesn't open or isn't a reply part. */
export async function openReplyPart(sealed: Uint8Array, linkKey: Uint8Array): Promise<Pick<ReplyBox, 'box' | 'post' | 'seal'> | undefined> {
  try {
    return readReplyPart(await openPart(sealed, LINK_PART.reply, linkKey));
  } catch {
    return undefined;
  }
}

/** Runs `work` with an abort signal; `fallback` when it fails or hasn't answered in `ms`. Never rejects. */
export function withCeiling<T>(work: (signal: AbortSignal) => Promise<T>, ms: number, fallback: T): Promise<T> {
  const controller = new AbortController();
  return new Promise<T>((resolve) => {
    const timer = setTimeout(() => {
      controller.abort();
      resolve(fallback);
    }, ms);
    work(controller.signal).then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      () => {
        clearTimeout(timer);
        resolve(fallback);
      },
    );
  });
}

/**
 * What a link's reply fetch found (#5419). `gone`: the link's server answered that this link has no reply part (404 or
 * 410: never had one, removed or expired), which is definite. `unreachable`: no answer, a slow or failing server, or a
 * part that didn't open, which may pass; the caller may fall back to a box it kept.
 */
export type ReplyFetchOutcome = { kind: 'box'; box: ReplyBox } | { kind: 'gone' } | { kind: 'unreachable' };

const UNREACHABLE: ReplyFetchOutcome = Object.freeze({ kind: 'unreachable' });
const GONE: ReplyFetchOutcome = Object.freeze({ kind: 'gone' });

/** Fetches and opens a link's reply part, saying whether a missing part is definite. Never throws. */
export function fetchReplyOutcome(
  link: ShareLinkRef,
  fetchImpl: typeof fetch = fetch,
  ceilingMs: number = REPLY_FETCH_CEILING_MS,
): Promise<ReplyFetchOutcome> {
  return withCeiling(
    async (signal): Promise<ReplyFetchOutcome> => {
      const response = await fetchImpl(`${link.origin}/l/${link.id}/reply`, {
        cache: 'no-store',
        credentials: 'omit',
        redirect: 'error',
        referrerPolicy: 'no-referrer',
        signal,
      });
      if (response.status === 404 || response.status === 410) return GONE;
      if (response.status !== 200) return UNREACHABLE;
      const audience = isAudienceHeader(response.headers.get(LINK_AUDIENCE_HEADER));
      const opened = await openReplyPart(await readCapped(response, MAX_SEALED_REPLY_BYTES), link.key);
      return opened
        ? { kind: 'box', box: { origin: link.origin, linkId: link.id, ...opened, ...(audience && { audience: true as const }) } }
        : UNREACHABLE;
    },
    ceilingMs,
    UNREACHABLE,
  );
}

/**
 * Fetches and opens a link's reply part. Undefined for every failure (no box, an expired link, offline, damage, an older
 * server) and for no answer within `ceilingMs`: the caller then shows today's Share section. Never throws.
 */
export async function fetchReplyBox(
  link: ShareLinkRef,
  fetchImpl: typeof fetch = fetch,
  ceilingMs: number = REPLY_FETCH_CEILING_MS,
): Promise<ReplyBox | undefined> {
  const outcome = await fetchReplyOutcome(link, fetchImpl, ceilingMs);
  return outcome.kind === 'box' ? outcome.box : undefined;
}

/**
 * Seals an answer as a club post: header (SMLINK, version 1, part 2) || nonce || AES-256-GCM(packet), with the header
 * then the 16 box id bytes as additional data. The nonce is fresh unless a test passes the vector's. Named `sealAnswer`,
 * never the link sealer's name: the web bundle must hold no link sealer (src/app/no-link-creation.test.ts).
 */
export async function sealAnswer(
  packet: Uint8Array,
  box: Pick<ReplyBox, 'box' | 'seal'>,
  nonce: Uint8Array = crypto.getRandomValues(new Uint8Array(NONCE_LENGTH)),
): Promise<Uint8Array> {
  if (!BOX_ID.test(box.box)) throw new RangeError('a reply box id is 32 lowercase hex');
  if (box.seal.length !== KEY_LENGTH) throw new RangeError('a seal key is 32 bytes');
  if (nonce.length !== NONCE_LENGTH) throw new RangeError('a nonce is 12 bytes');
  const header = new Uint8Array([...MAGIC, VERSION, LINK_PART.packet]);
  const aad = new Uint8Array([...header, ...hexBytes(box.box)]);
  const key = await crypto.subtle.importKey('raw', box.seal as BufferSource, 'AES-GCM', false, ['encrypt']);
  const sealed = new Uint8Array(
    await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce as BufferSource, additionalData: aad, tagLength: 128 }, key, packet as BufferSource),
  );
  const out = new Uint8Array(header.length + nonce.length + sealed.length);
  out.set(header, 0);
  out.set(nonce, header.length);
  out.set(sealed, header.length + nonce.length);
  return out;
}

/**
 * Screen B's three error rows. `ended`: the box is closed, full or gone, so Send goes and the file button leads.
 * `too-big`: untick something or send a file. `retry`: offline, rate-limited or busy, so "Try again".
 */
export type ReplyFailure = 'ended' | 'too-big' | 'retry';

export type ReplyPostResult = { kind: 'sent' } | { kind: 'failed'; failure: ReplyFailure };

/** The row for a server answer that isn't 2xx: its status, and the `error` code from its JSON body when there was one. */
export function replyFailureFor(status: number, code: string | undefined): ReplyFailure {
  if (status === 410 || status === 409 || status === 404) return 'ended';
  if (status === 413) return 'too-big';
  if (status === 503 && (code === 'full' || code === 'disabled')) return 'ended';
  // 429 rate_limited, 503 busy, and anything unexpected: the friend can try again, and the file button stays.
  return 'retry';
}

async function errorCode(response: Response): Promise<string | undefined> {
  try {
    const body = (await response.json()) as unknown;
    const code = body !== null && typeof body === 'object' ? (body as { error?: unknown }).error : undefined;
    return typeof code === 'string' ? code : undefined;
  } catch {
    return undefined;
  }
}

/**
 * What makes two tries the same answer (#6538): the Margins it holds, as the packet writes them, and the name it is
 * signed with. A friend who changes a tick, a word or their name is sending a new answer. Ids alone would not do: a
 * Margin edited between tries must go as it now reads.
 */
export function answerRetryKey(
  margins: ReadonlyArray<Pick<Margin, 'id' | 'atSeconds' | 'text' | 'replyToId' | 'readAloud' | 'voice'>>,
  senderName: string,
): string {
  const rows = [...margins]
    .sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
    .map((m) => [m.id, m.atSeconds, m.text ?? null, m.replyToId ?? null, m.readAloud ?? null, m.voice ? [m.voice.blob.size, m.voice.durationSeconds] : null]);
  return JSON.stringify([senderName, rows]);
}

/**
 * Sealed answers kept after a try whose outcome this page never learnt (#6538), by box and answer: a network failure,
 * no answer by the ceiling, or a server error. The post may have been stored all the same, so "Try again" sends these
 * very bytes, and the server answers a byte-equal post with the number it already gave instead of keeping it twice
 * (research/B4/server/internal/clubs/clubs.go, samePost): the seal's fresh nonce is the client-made id. Only this
 * page's memory holds them; a reload writes the answer afresh.
 */
const unconfirmedSeals = new Map<string, Uint8Array>();

/**
 * Seals `packet` and posts it into the box. Any 2xx is sent (the body's fields are not relied on); a network failure or
 * no answer within `ceilingMs` is `retry`. Never throws. With `retryKey` (see `answerRetryKey`), a try after a `retry`
 * for the same box and key sends the first try's sealed bytes instead of sealing `packet` again.
 */
export async function postAnswer(
  box: ReplyBox,
  packet: Uint8Array,
  fetchImpl: typeof fetch = fetch,
  ceilingMs: number = REPLY_POST_CEILING_MS,
  retryKey?: string,
): Promise<ReplyPostResult> {
  const kept = retryKey === undefined ? undefined : `${box.origin} ${box.box} ${retryKey}`;
  let sealed: Uint8Array;
  try {
    sealed = (kept !== undefined ? unconfirmedSeals.get(kept) : undefined) ?? (await sealAnswer(packet, box));
  } catch {
    return { kind: 'failed', failure: 'retry' };
  }
  if (kept !== undefined) unconfirmedSeals.set(kept, sealed);
  const result = await postSealed(box, sealed, fetchImpl, ceilingMs);
  // Kept only while the box may hold it unconfirmed; an answer the server took or refused is settled.
  if (kept !== undefined && !(result.kind === 'failed' && result.failure === 'retry')) unconfirmedSeals.delete(kept);
  return result;
}

function postSealed(box: ReplyBox, sealed: Uint8Array, fetchImpl: typeof fetch, ceilingMs: number): Promise<ReplyPostResult> {
  const retry: ReplyPostResult = { kind: 'failed', failure: 'retry' };
  return withCeiling(
    async (signal) => {
      const response = await fetchImpl(`${box.origin}/api/v1/clubs/${box.box}/posts`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${box.post}`, 'Content-Type': 'application/octet-stream' },
        body: sealed as BodyInit,
        cache: 'no-store',
        credentials: 'omit',
        redirect: 'error',
        referrerPolicy: 'no-referrer',
        signal,
      });
      if (response.ok) return { kind: 'sent' } as const;
      return { kind: 'failed', failure: replyFailureFor(response.status, await errorCode(response)) } as const;
    },
    ceilingMs,
    retry,
  );
}
