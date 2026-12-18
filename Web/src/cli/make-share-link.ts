// Makes a share link on the Mac from a .spokenmargins file, so the owner can open real links on his phone before the
// iPhone can make one (#3239, then #487). It reads the packet with the web importer, builds the preview the web app
// would, seals both with the shared sealing code and uploads them. The key stays in the link's `#` part.
//
//   scripts/make-share-link [--intro] <file.spokenmargins> [--server https://spokenmargins.com]
//   scripts/make-share-link --audience [--days N] [--reports N] <file.spokenmargins> [--server …]
//   scripts/make-share-link answers <link or link id> --out <folder>
//   scripts/make-share-link audience-key
//
// `--audience` makes an audience link (#6012, audience.ts): for many listeners, signed with the owner's key so the
// server knows it is his, with a reply box for answers. It comes down on the third report from different people
// (`--reports`, 2 to 10) except for the categories that act at once, and lasts `--days` (1 to 30, default 30). The
// box's secret is kept in ~/.config/spokenmargins/audience/<link id>.json; `answers` fetches what fans sent as
// `.spokenmargins` files for the creator to open in the web app. `audience-key` makes the owner's key once and
// prints the line for research/B4/server/internal/audience/owner.pub.
//
// `--intro` makes an introduction link (#4784): the sealed preview carries `answers: "none"`, so a browser that opens
// it keeps the listener's Margins in the browser and never offers the sender as a destination. Without it the
// preview is byte-for-byte what it was.
//
// This runs only from a checkout on the Mac. The web app cannot make links (owner, 2026-11-05, #3542); nothing here is
// bundled into it.

import { readFileSync } from 'node:fs';
import { basename } from 'node:path';

import { shareableLink } from '../packet/links.ts';
import { readPacket, type ReadPacketResult } from '../packet/read.ts';
import { AudienceError, audienceHeaders, configDir, fetchAnswers, keepBox, linkIdOf, makeOwnerKey, readKeptBox, readOwnerKey } from './audience.ts';
import { postSealedLink, sealPacket, ShareLinkUploadError, type LinkPreview } from './link-sealing.ts';
import { keyFromFragment } from '../packet/share-link.ts';

export const DEFAULT_SERVER = 'https://spokenmargins.com';
/** The link server's cap on a sealed packet (research/B4/server/internal/links/store.go, MaxPacketBytes). */
export const MAX_SEALED_PACKET_BYTES = 20 << 20;

export class MakeShareLinkError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'MakeShareLinkError';
  }
}

export interface MadeLink {
  url: string;
  expiresAt?: string;
  /** For an audience link: what the server confirmed, and where the box's secret is kept. */
  audience?: { reports: number; days: number; boxFile: string };
  preview: LinkPreview;
  sealedPacketBytes: number;
}

/**
 * The preview sealed next to the packet, as the web app once built it, plus the words of text Margins, since
 * the iPhone exports article packets too. Words only: no quoted source text, as for a podcast.
 */
export function previewOf(read: ReadPacketResult, options: { intro?: boolean } = {}): LinkPreview {
  const margins = [...read.margins, ...read.textMargins]
    .map((m) => (m.text ?? '').trim())
    .filter((text) => text !== '')
    .map((text) => ({ text }));
  if (margins.length === 0) throw new MakeShareLinkError('None of these Margins have words, so there is nothing to put in a link.');
  const url = shareableLink(read.episode.pageUrl);
  const show = read.episode.showTitle?.trim();
  return {
    schema: 'spokenmargins.link-preview.v1',
    source: { title: read.episode.title, ...(show && { show }), ...(url && { url }) },
    margins,
    ...(options.intro && { answers: 'none' as const }),
  };
}

const megabytes = (n: number): string => (n < 1 << 20 ? `${Math.ceil(n / 1024)} KB` : `${(n / (1 << 20)).toFixed(1)} MB`);

/** Reads, seals and uploads one packet. Refuses an oversized packet before anything is sent. */
export async function makeShareLink(
  packet: Uint8Array,
  options: {
    fileName: string;
    server?: string;
    fetch?: typeof fetch;
    intro?: boolean;
    /** An audience link (#6012): the days it lasts and the reports that take it down. */
    audience?: { days: number; reports: number };
    /** Where the owner's key and boxes live; the default is ~/.config/spokenmargins. */
    configDir?: string;
  },
): Promise<MadeLink> {
  if (options.intro && options.audience) throw new MakeShareLinkError('An audience link takes answers, so it cannot also be an introduction link.');
  const dir = options.configDir ?? configDir();
  // Read the key first, so a missing key stops before anything is sealed or sent.
  const ownerKey = options.audience ? readOwnerKey(dir) : undefined;
  const read = await readPacket(packet, { fileName: options.fileName });
  const preview = previewOf(read, { intro: options.intro });
  const sealed = await sealPacket(packet, preview);
  if (sealed.packet.length > MAX_SEALED_PACKET_BYTES) {
    throw new MakeShareLinkError(
      `This packet is ${megabytes(sealed.packet.length)} sealed; the link server takes at most ${megabytes(MAX_SEALED_PACKET_BYTES)}. ` +
        'Share fewer voice Margins, or wait for smaller packets (#3218).',
    );
  }
  const server = options.server ?? DEFAULT_SERVER;
  if (!options.audience || !ownerKey) {
    const made = await postSealedLink(sealed, { server, fetch: options.fetch });
    return { url: made.url, ...(made.expiresAt && { expiresAt: made.expiresAt }), preview, sealedPacketBytes: sealed.packet.length };
  }
  const { headers, box } = await audienceHeaders(sealed, keyFromFragment(sealed.keyFragment), ownerKey, options.audience);
  const made = await postSealedLink(sealed, { server, fetch: options.fetch, headers });
  // The server refuses an audience upload it cannot honour, so an ordinary answer means a server from before #6012.
  if (made.audience?.reports !== options.audience.reports || made.audience?.days !== options.audience.days || made.replyBox !== true) {
    throw new MakeShareLinkError(
      `The server made an ordinary link instead of an audience link (it is too old for audience links): ${made.id}. ` +
        'Do not send it: it is live, one report takes it down, and it takes no answers. Take it down with its page\'s ' +
          '"Report this link", or `smserver takedown` on the server.',
    );
  }
  const boxFile = keepBox(dir, {
    v: 1, server, linkId: made.id, secret: Buffer.from(box.secret).toString('base64url'),
    ...(made.expiresAt && { expiresAt: made.expiresAt }), days: options.audience.days, reports: options.audience.reports, title: read.episode.title,
  });
  return {
    url: made.url,
    ...(made.expiresAt && { expiresAt: made.expiresAt }),
    audience: { ...options.audience, boxFile },
    preview,
    sealedPacketBytes: sealed.packet.length,
  };
}

const USAGE = [
  'usage: scripts/make-share-link [--intro] <file.spokenmargins> [--server https://spokenmargins.com]',
  '       scripts/make-share-link --audience [--days 1-30] [--reports 2-10] <file.spokenmargins> [--server …]',
  '       scripts/make-share-link answers <link or link id> --out <folder>',
  '       scripts/make-share-link audience-key',
].join('\n');

/** The owner's words for a refused upload. */
function uploadFailure(error: unknown): string {
  const { status, code } = error instanceof ShareLinkUploadError ? error : { status: (error as { status?: number }).status, code: undefined };
  if (code === 'audience_off') return 'The server has no audience key yet, so it makes no audience link. Add the line from `scripts/make-share-link audience-key` to research/B4/server/internal/audience/owner.pub and deploy.';
  if (code === 'replies_off') return 'The server has answers (the replies switch) off, so it makes no audience link. No link was made.';
  if (code === 'audience_clock') return "This Mac's clock is more than 10 minutes from the server's. Fix the clock and try again. No link was made.";
  if (code === 'bad_audience') return "The server did not accept this Mac's audience key. No link was made.";
  if (status === 503) return 'The server has share links switched off. See the PR for #3239 for the steps to turn them on.';
  if (status === 413) return 'The server refused the packet as too large.';
  if (status === 429) return 'The server is rate-limiting uploads from this address. Try again later.';
  return (error as Error).message;
}

async function answersCommand(args: string[]): Promise<number> {
  let out = '';
  const rest: string[] = [];
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--out') out = args[++i] ?? '';
    else rest.push(args[i] as string);
  }
  if (rest.length !== 1 || !out) {
    console.error(USAGE);
    return 2;
  }
  const kept = readKeptBox(configDir(), linkIdOf(rest[0] as string));
  const got = await fetchAnswers(kept, out);
  console.error(`${kept.title ?? kept.linkId}: ${got.written.length} new ${got.written.length === 1 ? 'answer' : 'answers'}, ${got.total} in the box`);
  console.error(`room for ${got.answersLeft} more ${got.answersLeft === 1 ? 'answer' : 'answers'} (${got.megabytesLeft} MB)`);
  if (got.readUntil) console.error(`answers can be fetched until ${got.readUntil}`);
  for (const file of got.written) console.log(file);
  return 0;
}

async function main(args: string[]): Promise<number> {
  try {
    if (args[0] === 'audience-key') {
      console.error('Key made. Add this line to research/B4/server/internal/audience/owner.pub:');
      console.log(makeOwnerKey(configDir()));
      return 0;
    }
    if (args[0] === 'answers') return await answersCommand(args.slice(1));
  } catch (error) {
    console.error((error as Error).message);
    return 1;
  }
  let server = DEFAULT_SERVER;
  let intro = false;
  let audience = false;
  let days: number | undefined;
  let reports: number | undefined;
  const files: string[] = [];
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--server') server = args[++i] ?? '';
    else if (args[i] === '--intro') intro = true;
    else if (args[i] === '--audience') audience = true;
    else if (args[i] === '--days') days = Number(args[++i]);
    else if (args[i] === '--reports') reports = Number(args[++i]);
    else if (args[i] === '-h' || args[i] === '--help') {
      console.log(USAGE);
      return 0;
    } else files.push(args[i] as string);
  }
  if (files.length !== 1 || !server || (!audience && (days !== undefined || reports !== undefined))) {
    console.error(USAGE);
    return 2;
  }
  const path = files[0] as string;
  try {
    const made = await makeShareLink(new Uint8Array(readFileSync(path)), {
      fileName: basename(path), server, intro, ...(audience && { audience: { days: days ?? 30, reports: reports ?? 3 } }),
    });
    console.error(`${made.preview.source.title}: ${made.preview.margins.length} Margins with words, ${megabytes(made.sealedPacketBytes)} sealed`);
    if (made.expiresAt) console.error(`expires ${made.expiresAt}`);
    if (intro) console.error('Introduction link: answers stay with each listener.');
    if (made.audience) {
      console.error(`Audience link: ${made.audience.days} days, down on ${made.audience.reports} reports from different people; answers on.`);
      console.error(`Its box is kept in ${made.audience.boxFile}. Fetch answers with: scripts/make-share-link answers ${made.url.split('#')[0]} --out <folder>`);
    }
    console.log(made.url);
    return 0;
  } catch (error) {
    console.error(error instanceof AudienceError || error instanceof MakeShareLinkError ? error.message : uploadFailure(error));
    return 1;
  }
}

if (import.meta.main) process.exitCode = await main(process.argv.slice(2));
