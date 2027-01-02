// Share links in the web app (#3003, phase 1 of #2168). Opening: a `/l/<id>#<key>` link, loaded or pasted, fetches
// the sealed packet from `/l/<id>/packet` and opens it here with the key from the `#` part, which the browser never
// sends to a server (#805). The importer then places the Margins as it does a file. The web app is receive-only for
// links: it cannot make one (owner, 2026-11-05, #3542). Plain TypeScript, so the node tests cover it.
import { DAMAGED_MESSAGE, PART, keyFromFragment, openPart } from '../../packet/share-link.ts';
import { BodyTooLargeError, readCapped } from './capped-body.ts';

/** What the listener reads. Expired and server match the share page and the app's ShareLinkPacketDownloader. */
export const LINK_MESSAGES = Object.freeze({
  damaged: DAMAGED_MESSAGE,
  expired: 'This link has expired. Ask your friend to share it again.',
  /** The sender withdrew the link (#6274): the server's 410 says `{"error":"withdrawn"}`. */
  withdrawn: 'Your friend withdrew this link. It no longer opens. If you’d still like it, ask them to send it again.',
  offline: 'You’re offline. Reconnect, then open the link again.',
  server: 'The server had a problem. Try again in a minute.',
  notALink: 'That isn’t a Spoken Margins link. A link looks like https://…/l/… with a # part.',
  off: 'Links are switched off for now. Ask your friend to send the Margins as a file.',
});

/** Why a link didn't open, for a screen that words it its own way (the arrival page). */
export type ShareLinkFailure = 'damaged' | 'expired' | 'withdrawn' | 'offline' | 'server' | 'off' | 'other';

/** Whether a 410's body is the server's `{"error":"withdrawn"}` (#6274). A server from before says otherwise, or nothing. */
async function saysWithdrawn(response: Response): Promise<boolean> {
  try {
    const body: unknown = await response.json();
    return typeof body === 'object' && body !== null && (body as { error?: unknown }).error === 'withdrawn';
  } catch {
    return false;
  }
}

export class ShareLinkError extends Error {
  readonly reason: ShareLinkFailure;
  constructor(message: string, reason: ShareLinkFailure = 'other') {
    super(message);
    this.name = 'ShareLinkError';
    this.reason = reason;
  }
}

export interface ShareLinkRef {
  /** The link server's origin, e.g. `https://spokenmargins.com`. */
  origin: string;
  id: string;
  key: Uint8Array;
}

/**
 * A damaged link still names its link when the path matched (#3355), so a friend whose link was cut off can reach the
 * report form. Never the key: it is missing or malformed, and nothing here may carry any part of it.
 */
export type DamagedLink = { kind: 'damaged'; reportable?: Pick<ShareLinkRef, 'origin' | 'id'> };

export type ParsedLink = { kind: 'link'; link: ShareLinkRef } | DamagedLink | { kind: 'none' };

// The server's ids are 32 hex characters; the id is any URL-safe text here, within reason.
const LINK_PATH = /\/l\/([A-Za-z0-9_-]{1,64})\/?$/;
const LOOPBACK = ['localhost', '127.0.0.1', '[::1]'];

/**
 * The servers Spoken Margins links live on, as the iPhone app lists them (`ShareLinkURL.shareHosts`): links made under the
 * old address keep opening. Exact origins only.
 */
export const LINK_SERVER_ORIGINS: readonly string[] = ['https://spokenmargins.com', 'https://spokenmargins.proximitytoprogress.com'];

/** Where this page is, and the link server its build was made for (`VITE_RELAY_ORIGIN`; empty for none). */
export interface LinkHome {
  pageOrigin?: string;
  linkServer?: string;
}

/**
 * Whether a share link, or a reply box kept from one, may use this server: a Spoken Margins one, the one this build was
 * made for, or the page's own. A page served from this machine over http (a development or test server) also takes links
 * on this machine.
 */
export function isLinkServer(origin: string, home: LinkHome = {}): boolean {
  let url: URL;
  try {
    url = new URL(origin);
  } catch {
    return false;
  }
  if (url.origin !== origin) return false;
  if (LINK_SERVER_ORIGINS.includes(origin) || origin === home.linkServer || origin === home.pageOrigin) return true;
  return isLocalHttp(origin) && home.pageOrigin !== undefined && isLocalHttp(home.pageOrigin);
}

function isLocalHttp(origin: string): boolean {
  try {
    const url = new URL(origin);
    return url.protocol === 'http:' && LOOPBACK.includes(url.hostname);
  } catch {
    return false;
  }
}

/** The most a sealed packet takes: the link server's 20 MB and its seal, as the iPhone app's `maximumSealedBytes`. */
export const MAX_SEALED_PACKET_BYTES = (20 << 20) + 1024;

/**
 * Reads a share link. `none` when the text isn't one at all (so a caller can ignore it); `damaged` when it is a
 * link whose key is missing or malformed, which nothing can open. http is accepted only for this machine, and the link's
 * server must be one of ours (`isLinkServer`): a link anywhere else isn't a Spoken Margins link.
 */
export function parseShareLink(text: string, home: LinkHome = {}): ParsedLink {
  const trimmed = text.trim();
  if (!trimmed) return { kind: 'none' };
  let url: URL;
  try {
    url = home.pageOrigin === undefined ? new URL(trimmed) : new URL(trimmed, home.pageOrigin);
  } catch {
    return { kind: 'none' };
  }
  const secure = url.protocol === 'https:' || (url.protocol === 'http:' && LOOPBACK.includes(url.hostname));
  if (!secure || url.username || url.password || url.search) return { kind: 'none' };
  if (!isLinkServer(url.origin, home)) return { kind: 'none' };
  const match = LINK_PATH.exec(url.pathname);
  if (!match) return { kind: 'none' };
  const key = keyFromFragment(url.hash);
  if (!key) return { kind: 'damaged', reportable: { origin: url.origin, id: match[1] } };
  return { kind: 'link', link: { origin: url.origin, id: match[1], key } };
}

/**
 * Fetches and opens a link's sealed packet. Throws ShareLinkError with the listener's message: expired for 404 and
 * 410, offline when nothing answers, damaged when the bytes don't open under the key or are more than a packet can be.
 */
export async function openSharedPacket(link: ShareLinkRef, fetchImpl: typeof fetch = fetch): Promise<Uint8Array> {
  return (await openSharedPacketWithExpiry(link, fetchImpl)).bytes;
}

/** The header the link server sends with the packet: the UTC day the link stops working, `YYYY-MM-DD` (#2168). */
export const LINK_EXPIRES_HEADER = 'X-SM-Link-Expires';

/** The header a link server that keeps opened marks sends with the packet, as `1` (#5275). */
export const LINK_OPENED_HEADER = 'X-SM-Link-Opened';

/**
 * As openSharedPacket, and the expiry day the server sent with it, if it sent one (only the day, never a time), and
 * whether the server keeps opened marks (#5275).
 */
export async function openSharedPacketWithExpiry(
  link: ShareLinkRef,
  fetchImpl: typeof fetch = fetch,
): Promise<{ bytes: Uint8Array; expires: string | undefined; offersOpened: boolean }> {
  let response: Response;
  try {
    response = await fetchImpl(`${link.origin}/l/${link.id}/packet`, {
      cache: 'no-store',
      credentials: 'omit',
      redirect: 'error',
      referrerPolicy: 'no-referrer',
    });
  } catch {
    throw new ShareLinkError(LINK_MESSAGES.offline, 'offline');
  }
  if (response.status === 410 && (await saysWithdrawn(response))) throw new ShareLinkError(LINK_MESSAGES.withdrawn, 'withdrawn');
  if (response.status === 404 || response.status === 410) throw new ShareLinkError(LINK_MESSAGES.expired, 'expired');
  // The server answers 503 while links are switched off: nothing will change in a minute, so it isn't "try again".
  if (response.status === 503) throw new ShareLinkError(LINK_MESSAGES.off, 'off');
  if (response.status !== 200) throw new ShareLinkError(LINK_MESSAGES.server, 'server');
  let sealed: Uint8Array;
  try {
    sealed = await readCapped(response, MAX_SEALED_PACKET_BYTES);
  } catch (error) {
    if (error instanceof BodyTooLargeError) throw new ShareLinkError(LINK_MESSAGES.damaged, 'damaged');
    throw new ShareLinkError(LINK_MESSAGES.offline, 'offline');
  }
  try {
    const bytes = await openPart(sealed, PART.packet, link.key);
    return { bytes, expires: response.headers.get(LINK_EXPIRES_HEADER) ?? undefined, offersOpened: response.headers.get(LINK_OPENED_HEADER) === '1' };
  } catch {
    throw new ShareLinkError(LINK_MESSAGES.damaged, 'damaged');
  }
}
