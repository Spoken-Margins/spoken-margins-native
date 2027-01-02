// A local stand-in for the link server (research/B4, #805, PR #2994) for the link-opening journeys (#3003). It serves
// the Playwright build (`dist-link-stub/`, never hosted) at the app's root and at `/l/<id>`, and the link routes the
// app reads: `GET /l/<id>/packet`, `GET /l/<id>/preview` and `GET /l/<id>/reply`. It takes no uploads: the web app cannot
// make links (owner, 2026-11-05, #3542), so any POST gets 405, except a post into a reply box (#4675, below).
//
// Every reply but a served page or file comes from research/B4/contracts/fixtures/link-stub-replies.json (`answer`), which
// the server's own tests compare with the real handlers (#7264). Don't write a status or an error code here.
//
// Seeded links, all under the test vector's key (research/B4/contracts/fixtures/share-link-sealing-vector.json):
//   AbCdEf123456   the vector's own sealed packet and preview, byte for byte (its packet is not a real packet)
//   vectorvoice01  Contracts/fixtures/web-packets/web-voice.spokenmargins sealed under the vector's key, naming the 180 s the specs serve
//   vectorvoice33  the same, from a copy 33 s longer than the one served: the copy-length note shows (#4614)
//   vectorlongnm1  the same, from a sender named "Ben (synthetic test)": the lane's pills stay one line (#6682)
//   vectorpost01   a Substack post's Margins: the web-written packet's Margins moved onto the post's words, each with
//                  only how far through the post it sits (what the iPhone app writes for an article; #4421)
//   vectorarticle1 an article on an ordinary site (not Substack) with Margins that carry only how far through they sit:
//                  no audio of its own and no voice to look up, so a browser can't play it (#4454)
//   vectorapple01  an Apple Podcasts episode with only its page: the owner's 2026-11-20 share, whose packet held the episode
//                  page and no audio address and no GUID (#4767, #4783). Two timed Margins, as vectorvoice01's
//   vectorapple02  the same page-only shape as the owner's 2026-11-22 share of a 2019 episode: Apple's lookup of the show does not
//                  list it, so its audio is found only in the show's feed (#4783)
//   vectorapplemv  vectorapple01's Apple page with an audio address too, as the app writes it: the address moves (#6545)
//   vectorfeedmv   vectorvoice01's packet naming its show's feed (item.source), as web packets did before #6555: the
//                  address moves and the page reads that feed (#6545)
//   vectorpdf001   a PDF's Margins (#5265): web-voice's Margins moved onto the PDF's words, no address (recipient supplied)
//   vectorbook01   a book's (EPUB) Margins, from web-written, the same way
//   vectortext01   a pasted text's Margins, from web-written, the same way
//   vectornoaud1   a podcast episode on an ordinary site's page with no audio address: web-voice's two timed Margins
//   vectornewer01  vectorvoice01's packet declaring a required capability this page doesn't know, as a packet from a newer
//                  Spoken Margins does: the page says it is a version gap, not damage (#5266)
//   introvoice01   vectorvoice01's packet behind an introduction link: its preview carries `answers: "none"`, as
//                  `make-share-link --intro` seals it (#4784)
//   introreply01   the same introduction preview with a reply part too, which no maker writes: the mark wins (#4784)
//   introslow001   the introduction preview, answered only after 8 seconds: the page has given up by then (5 s) (#4784)
//   expired00001   answers 410, as an expired link does
//   switchedoff1   answers 503 `disabled`, as the server does while links are switched off
//
// Reply boxes (#4675, docs/design/reply-mailbox.md). Each `reply*` link is vectorvoice01's packet and preview with a reply
// part at `GET /l/<id>/reply`: JSON {v:1, box, post, seal} sealed as SMLINK part 4 under the link key, as the phone seals
// it (research/B4/contracts/fixtures/reply-box-vector.json; the post proof and seal key are the vector's, the box id is
// made from the link id). `POST /api/v1/clubs/<box>/posts` (and its OPTIONS preflight, with the link CORS the real server
// sends) checks the bearer, opens the answer with the seal key and the box id as additional data, and answers:
//   replyvoice01   201: the answer is kept, and `GET /__stub/box/<box>` returns what was posted (test-only)
//   replyretry01   429 rate_limited to the first post, 201 after
//   replyclosed1   410 expired_or_removed     replyfull409  409 club_full      replygone404  404 not_found
//   replyfull503   503 full                   replyoff0503  503 disabled       replybig0413  413 too_large
//   replyrate429   429 rate_limited           replybusy503  503 busy
//   replyslow001   201, but its reply part answers only after 8 seconds: the page has given up by then (5 s)
//   replyessay01   201, with vectorarticle1's essay packet: the listen-here card's answer row (#6054)
// `GET /__stub/reply/<link id>` gives a spec the box id of a link, and `POST /__stub/reset` empties every box and gives
// the retry box its one 429 back (test-only).
// Quote links (#6376): `/q` and `/q/` serve the app's page, as the web host does; a spec answers `POST /api/v1/quote`
// with its own route (e2e/quote-link.spec.ts).
// Run: node e2e/link-stub-server.ts (Node 24 strips the types). Port 4174, or SM_LINK_STUB_PORT.
import { createHash } from 'node:crypto';
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { appendFileSync, mkdirSync, readFileSync, statSync } from 'node:fs';
import { dirname } from 'node:path';
import { extname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';
import { keyFromFragment, PART } from '../src/packet/share-link.ts';
import { sealPart } from '../src/cli/link-sealing.ts';
import { withLayer } from '../src/packet/resign.ts';
import { REPORT_PATH, VIOLATIONS_FILE } from './csp.ts';

const web = fileURLToPath(new URL('../', import.meta.url));
const repo = fileURLToPath(new URL('../../', import.meta.url));
const dist = join(web, 'dist-link-stub');
const port = Number(process.env.SM_LINK_STUB_PORT ?? 4174);
/** The web host's Content-Security-Policy headers, as playwright.config.ts passes them (e2e/csp.ts, #6272); sent with every page and file. */
const csp: Record<string, string> = {
  ...(process.env.SM_E2E_CSP ? { 'content-security-policy': process.env.SM_E2E_CSP } : {}),
  ...(process.env.SM_E2E_CSP_REPORT_ONLY ? { 'content-security-policy-report-only': process.env.SM_E2E_CSP_REPORT_ONLY } : {}),
};

const vector = JSON.parse(readFileSync(join(repo, 'research/B4/contracts/fixtures/share-link-sealing-vector.json'), 'utf8'));
const b64 = (value: string): Uint8Array => Uint8Array.from(Buffer.from(value, 'base64'));
const vectorKey = keyFromFragment(vector.keyFragment) as Uint8Array;

interface Reply {
  status: number;
  error?: string;
  body?: unknown;
  headers?: Record<string, string>;
}
const replies = JSON.parse(readFileSync(join(repo, 'research/B4/contracts/fixtures/link-stub-replies.json'), 'utf8')) as Record<string, Reply>;

interface Stored {
  preview: Uint8Array;
  packet: Uint8Array;
  /** The sealed reply part, on a link the phone made with a reply box (#4675). */
  reply?: Uint8Array;
}
const links = new Map<string, Stored>();
const GONE = 'expired00001';
const OFF = 'switchedoff1';

links.set('AbCdEf123456', { preview: b64(vector.preview.sealedBase64), packet: b64(vector.packet.sealedBase64) });
const voicePacket = new Uint8Array(readFileSync(join(repo, 'Contracts/fixtures/web-packets/web-voice.spokenmargins')));
// The committed packet says its episode is 1,800,000 ms (30 minutes); the specs serve 180 seconds of audio, so a link that
// names the committed length would show the copy-length note (#4614). The seeded links name the length the specs serve.
const SERVED_EPISODE_MS = 180_000;
/** The committed voice packet with the length of the copy its Margins were made on. */
const voicePacketOfLength = (durationMs: number): Promise<Uint8Array> =>
  withLayer(
    voicePacket,
    () => {},
    (manifest) => {
      manifest.item = { ...(manifest.item as Record<string, unknown>), durationMs };
    },
  );
links.set('vectorvoice01', {
  preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
  packet: await sealPart(await voicePacketOfLength(SERVED_EPISODE_MS), PART.packet, vectorKey),
});
links.set('vectorfeedmv', {
  preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
  packet: await sealPart(
    await withLayer(await voicePacketOfLength(SERVED_EPISODE_MS), () => {}, (manifest) => {
      manifest.item = { ...(manifest.item as Record<string, unknown>), source: { sourceType: 'podcast_feed', canonicalURL: 'https://example.com/podcast/feed.xml', title: 'Example Show' } };
    }),
    PART.packet,
    vectorKey,
  ),
});
// The same packet from a copy 33 seconds longer than the one served (about 15% of the longer copy): the note shows (#4614).
links.set('vectorvoice33', {
  preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
  packet: await sealPart(await voicePacketOfLength(SERVED_EPISODE_MS + 33_000), PART.packet, vectorKey),
});
// The same packet from a sender with a long name: the lane's pills stay one line, the name alone giving way (#6682).
links.set('vectorlongnm1', {
  preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
  packet: await sealPart(
    await withLayer(voicePacket, () => {}, (manifest) => {
      manifest.item = { ...(manifest.item as Record<string, unknown>), durationMs: SERVED_EPISODE_MS };
      manifest.senderDisplayLabel = 'Ben (synthetic test)';
    }),
    PART.packet,
    vectorKey,
  ),
});
// A packet from a newer Spoken Margins: it needs a capability this page has never heard of (#5266).
links.set('vectornewer01', {
  preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
  packet: await sealPart(
    await withLayer(
      await voicePacketOfLength(SERVED_EPISODE_MS),
      () => {},
      (manifest) => {
        manifest.requiredCapabilities = [...((manifest.requiredCapabilities as string[] | undefined) ?? []), 'spokenmargins.capability.from-the-future.v1'];
      },
    ),
    PART.packet,
    vectorKey,
  ),
});

const writtenPacket = new Uint8Array(readFileSync(join(repo, 'Contracts/fixtures/web-packets/web-written.spokenmargins')));
const articlePacket = await withLayer(
  writtenPacket,
  (records) => {
    // 20% and 60% of the way through the post, on its words, with no time: the app's anchor for a Margin on an article.
    records.forEach((record, i) => {
      record.anchor = { anchorType: 'text', startChar: 400 + 1000 * i, endChar: 460 + 1000 * i, exactText: 'A sentence in the post.', prefix: 'Before.', suffix: 'After.', roughPercent: [20, 60][i], machineEvidenceAssetIds: [] };
    });
  },
  (manifest) => {
    manifest.item = {
      canonicalURL: 'https://thezvi.substack.com/p/leaked-anthropic-draft-ai-regulatory',
      itemType: 'text',
      title: 'Leaked Anthropic Draft AI Regulatory Bill Is Unacceptable and Troubling',
      publisher: 'Zvi Mowshowitz',
      source: { sourceType: 'newsletter', canonicalURL: 'https://thezvi.substack.com/p/leaked-anthropic-draft-ai-regulatory' },
    };
  },
);
links.set('vectorpost01', {
  preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
  packet: await sealPart(articlePacket, PART.packet, vectorKey),
});

const essayPacket = await withLayer(
  writtenPacket,
  (records) => {
    records.forEach((record, i) => {
      record.anchor = { anchorType: 'text', startChar: 400 + 1000 * i, endChar: 460 + 1000 * i, exactText: 'A sentence in the essay.', prefix: 'Before.', suffix: 'After.', roughPercent: [20, 60][i], machineEvidenceAssetIds: [] };
    });
  },
  (manifest) => {
    manifest.item = {
      canonicalURL: 'https://example.com/essay',
      itemType: 'text',
      title: 'An essay on an ordinary site',
      publisher: 'Example Publisher',
      source: { sourceType: 'newsletter', canonicalURL: 'https://example.com/essay' },
    };
  },
);
links.set('vectorarticle1', {
  preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
  packet: await sealPart(essayPacket, PART.packet, vectorKey),
});

// #5265: links whose Margins sit on something a browser can't play, each as the iPhone app writes it. A PDF and a book have
// no address (`recipient_supplied`): the friend needs their own copy. One Margin carries a quote and a rough place, the other
// only the words before it.
const onTheWords = (records: Record<string, unknown>[]) => {
  records.forEach((record, i) => {
    record.anchor = i === 0
      ? { anchorType: 'text', startChar: 120, endChar: 180, exactText: 'The first quoted sentence of the source.', prefix: 'Words before the first.', roughPercent: 25, machineEvidenceAssetIds: [] }
      : { anchorType: 'text', prefix: 'Words before the second Margin.', machineEvidenceAssetIds: [] };
  });
};
const withoutAddress = (itemType: string, title: string) => (manifest: Record<string, unknown>) => {
  manifest.item = { itemType, title };
  manifest.itemTransport = { kind: 'recipient_supplied' };
};
const cannotPlay: Array<[string, Uint8Array]> = [
  ['vectorpdf001', await withLayer(voicePacket, onTheWords, withoutAddress('pdf', 'A paper as a PDF'))],
  ['vectorbook01', await withLayer(writtenPacket, onTheWords, withoutAddress('epub', 'A book as an EPUB'))],
  ['vectortext01', await withLayer(writtenPacket, onTheWords, withoutAddress('text', 'A pasted text'))],
  // A podcast episode on an ordinary site's page with no audio address: nothing to look up, so no audio in a browser.
  ['vectornoaud1', await withLayer(voicePacket, () => {}, (manifest) => {
    manifest.item = { itemType: 'podcast', canonicalURL: 'https://example.org/show/episode-7', title: 'An episode with no public audio', showTitle: 'A private show', durationMs: SERVED_EPISODE_MS };
  })],
];
for (const [id, packet] of cannotPlay) {
  links.set(id, {
    preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
    packet: await sealPart(packet, PART.packet, vectorKey),
  });
}

const APPLE_EPISODE = 'https://podcasts.apple.com/us/podcast/people-parks-and-policy-with-rffs-margaret-walls/id1445582279?i=1000427709574';
const applePacket = await withLayer(
  voicePacket,
  () => {},
  (manifest) => {
    manifest.item = {
      canonicalURL: APPLE_EPISODE,
      originalURL: APPLE_EPISODE,
      itemType: 'podcast',
      title: 'People, Parks, and Policy with RFF’s Margaret Walls',
      showTitle: 'Resources Radio',
      durationMs: SERVED_EPISODE_MS,
    };
  },
);
links.set('vectorapple01', {
  preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
  packet: await sealPart(applePacket, PART.packet, vectorKey),
});

const applePacketOutsideLookup = await withLayer(
  voicePacket,
  () => {},
  (manifest) => {
    manifest.item = {
      canonicalURL: APPLE_EPISODE,
      originalURL: APPLE_EPISODE,
      itemType: 'podcast',
      // As the feed words it, with the straight apostrophe and the comma after "Policy" that Apple's own page leaves out.
      title: "People, Parks, and Policy, with RFF's Margaret Walls",
      showTitle: 'Resources Radio',
      durationMs: 1_295_000,
    };
  },
);
links.set('vectorapple02', {
  preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
  packet: await sealPart(applePacketOutsideLookup, PART.packet, vectorKey),
});

// An Apple Podcasts episode whose packet names its audio address too, as the iPhone app writes one (no feed): when that
// address stops answering, the page asks Apple's lookup where the episode is now (#6545).
links.set('vectorapplemv', {
  preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
  packet: await sealPart(
    await withLayer(voicePacket, () => {}, (manifest) => {
      manifest.item = {
        canonicalURL: APPLE_EPISODE,
        originalURL: APPLE_EPISODE,
        enclosureURL: 'https://example.com/podcast/apple-old-address.mp3',
        itemType: 'podcast',
        title: 'People, Parks, and Policy with RFF’s Margaret Walls',
        showTitle: 'Resources Radio',
        durationMs: SERVED_EPISODE_MS,
      };
    }),
    PART.packet,
    vectorKey,
  ),
});

// Reply boxes (#4675). The vector's post proof and seal key; a box id per link.
const replyVector = JSON.parse(readFileSync(join(repo, 'research/B4/contracts/fixtures/reply-box-vector.json'), 'utf8'));
const POST_PROOF: string = replyVector.postProof;
const SEAL_KEY = Uint8Array.from(Buffer.from(replyVector.sealKeyHex, 'hex'));
const REPLY_PART = 4;
interface Box {
  /** Names in the replies table, given in turn before posts are taken. */
  answers: string[];
  posts: Uint8Array[];
}
const boxes = new Map<string, Box>();
const boxOfLink = new Map<string, string>();
const SLOW_REPLY = 'replyslow001';
const REPLY_LINKS: Record<string, string[]> = {
  replyvoice01: [],
  replyretry01: ['post.rate_limited'],
  replyclosed1: ['post.expired_or_removed'],
  replyfull409: ['post.club_full'],
  replygone404: ['post.not_found'],
  replyfull503: ['post.full'],
  replyoff0503: ['post.disabled'],
  replybig0413: ['post.too_large'],
  replyrate429: ['post.rate_limited'],
  replybusy503: ['post.busy'],
  [SLOW_REPLY]: [],
};
// Reply links whose packet isn't vectorvoice01's: an article the browser can't play, for the listen-here card's answer row (#6054).
const REPLY_PACKETS: Record<string, Uint8Array> = { replyessay01: essayPacket };
REPLY_LINKS.replyessay01 = [];
for (const id of Object.keys(REPLY_LINKS)) {
  const box = createHash('sha256').update(id).digest('hex').slice(0, 32);
  const seal = Buffer.from(SEAL_KEY).toString('base64url');
  const part = new TextEncoder().encode(JSON.stringify({ v: 1, box, post: POST_PROOF, seal }));
  links.set(id, {
    preview: await sealPart(b64(vector.preview.plaintextBase64), PART.preview, vectorKey),
    packet: await sealPart(REPLY_PACKETS[id] ?? await voicePacketOfLength(SERVED_EPISODE_MS), PART.packet, vectorKey),
    reply: await sealPart(part, REPLY_PART, vectorKey),
  });
  boxOfLink.set(id, box);
}

/** Every box as it starts: no posts, and its error answers still to give. `POST /__stub/reset` calls this between tests. */
function resetBoxes(): void {
  for (const [id, answers] of Object.entries(REPLY_LINKS)) {
    // Error rows repeat for every post; the retry row answers its error once, then takes posts.
    boxes.set(boxOfLink.get(id) as string, { answers: id === 'replyretry01' ? [...answers] : answers.length ? Array(1000).fill(answers[0]) : [], posts: [] });
  }
}
resetBoxes();

// Introduction links (#4784): the vector's preview with the mark `make-share-link --intro` adds.
const SLOW_INTRO = 'introslow001';
const introPreviewBytes = new TextEncoder().encode(
  JSON.stringify({ ...JSON.parse(Buffer.from(vector.preview.plaintextBase64, 'base64').toString('utf8')), answers: 'none' }),
);
for (const id of ['introvoice01', 'introreply01', SLOW_INTRO]) {
  links.set(id, {
    preview: await sealPart(introPreviewBytes, PART.preview, vectorKey),
    packet: await sealPart(await voicePacketOfLength(SERVED_EPISODE_MS), PART.packet, vectorKey),
    ...(id === 'introreply01' && { reply: links.get('replyvoice01')?.reply }),
  });
}
boxOfLink.set('introreply01', boxOfLink.get('replyvoice01') as string);

/** Opens an answer as the club server does: SMLINK part 2 under the seal key, the header then the box id as additional data. */
async function openAnswer(sealed: Uint8Array, box: string): Promise<Uint8Array | undefined> {
  const header = sealed.subarray(0, 8);
  const expected = [0x53, 0x4d, 0x4c, 0x49, 0x4e, 0x4b, 1, PART.packet];
  if (sealed.length < 36 || expected.some((byte, i) => header[i] !== byte)) return undefined;
  try {
    const key = await crypto.subtle.importKey('raw', SEAL_KEY, 'AES-GCM', false, ['decrypt']);
    const additionalData = new Uint8Array([...header, ...Buffer.from(box, 'hex')]);
    return new Uint8Array(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: sealed.subarray(8, 20), additionalData }, key, sealed.subarray(20)));
  } catch {
    return undefined;
  }
}

function body(req: IncomingMessage): Promise<Uint8Array> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    req.on('data', (chunk: Buffer) => chunks.push(chunk));
    req.on('end', () => resolve(new Uint8Array(Buffer.concat(chunks))));
    req.on('error', reject);
  });
}

/** The CORS the real server sends on a reply box's post route, before any check (link_cors.go's pattern). */
function boxCors(req: IncomingMessage, res: ServerResponse): void {
  const origin = req.headers.origin;
  if (typeof origin === 'string') {
    res.setHeader('Access-Control-Allow-Origin', origin);
    res.setHeader('Vary', 'Origin');
  }
}

async function postToBox(req: IncomingMessage, res: ServerResponse, boxId: string): Promise<void> {
  boxCors(req, res);
  if (req.method === 'OPTIONS') {
    return answer(res, 'post.preflight');
  }
  if (req.method !== 'POST') return answer(res, 'method');
  const box = boxes.get(boxId);
  const sealed = await body(req);
  if (!box || req.headers.authorization !== `Bearer ${POST_PROOF}`) return answer(res, 'post.not_found');
  const refusal = box.answers.shift();
  if (refusal) return answer(res, refusal);
  const opened = await openAnswer(sealed, boxId);
  if (!opened) return answer(res, 'post.bad_packet');
  box.posts.push(opened);
  answer(res, 'post.taken');
}

const TYPES: Record<string, string> = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.webmanifest': 'application/manifest+json',
};

/** The app's page. At `/l/<id>` it gets `<base href="/">`, as a host serving the app there would add. */
function page(res: ServerResponse, atLink: boolean): void {
  let html = readFileSync(join(dist, 'index.html'), 'utf8');
  if (atLink) html = html.replace('<head>', '<head>\n    <base href="/" />');
  res.writeHead(200, { 'content-type': TYPES['.html'], 'cache-control': 'no-store', ...csp });
  res.end(html);
}

function file(res: ServerResponse, path: string): boolean {
  const full = normalize(join(dist, path));
  if (!full.startsWith(dist)) return false;
  try {
    if (!statSync(full).isFile()) return false;
  } catch {
    return false;
  }
  res.writeHead(200, { 'content-type': TYPES[extname(full)] ?? 'application/octet-stream', ...csp });
  res.end(readFileSync(full));
  return true;
}

/** One reply from the table: its status, and its error code or body as JSON. */
function answer(res: ServerResponse, name: string): void {
  const reply = replies[name];
  if (!reply) throw new Error(`no reply named ${name}`);
  const body = reply.error ? { error: reply.error } : reply.body;
  res.writeHead(reply.status, { ...(body !== undefined && { 'content-type': 'application/json' }), ...reply.headers });
  res.end(body === undefined ? undefined : JSON.stringify(body));
}

createServer(async (req, res) => {
  const url = new URL(req.url ?? '/', `http://127.0.0.1:${port}`);
  const parts = /^\/l\/([A-Za-z0-9_-]{1,64})(?:\/(packet|preview|reply))?\/?$/.exec(url.pathname);
  // A post into a reply box (#4675), the one write a browser may make. Creating a club or a box is not here: 405.
  const boxRoute = /^\/api\/v1\/clubs\/([0-9a-f]{32})\/posts$/.exec(url.pathname);
  if (boxRoute) return postToBox(req, res, boxRoute[1]);
  if (url.pathname === REPORT_PATH && req.method === 'POST') return recordViolation(req, res);
  if (url.pathname === '/__stub/reset' && req.method === 'POST') {
    resetBoxes();
    res.writeHead(204);
    res.end();
    return;
  }
  if (req.method !== 'GET') return answer(res, 'method');
  const peek = /^\/__stub\/(box|reply)\/([A-Za-z0-9_-]{1,64})$/.exec(url.pathname);
  if (peek && peek[1] === 'box') {
    const box = boxes.get(peek[2]);
    return box ? json(res, { posts: box.posts.map((p) => Buffer.from(p).toString('base64')) }) : answer(res, 'fetch.not_found');
  }
  if (peek) return boxOfLink.has(peek[2]) ? json(res, { box: boxOfLink.get(peek[2]) }) : answer(res, 'fetch.not_found');
  if (parts && parts[2]) {
    if (parts[1] === GONE) return answer(res, 'fetch.expired');
    if (parts[1] === OFF) return answer(res, 'fetch.disabled');
    const stored = links.get(parts[1]);
    if (!stored) return answer(res, 'fetch.not_found');
    if (parts[2] === 'reply') {
      if (!stored.reply) return answer(res, 'reply.none');
      if (parts[1] === SLOW_REPLY) await new Promise((resolve) => setTimeout(resolve, 8_000));
    }
    if (parts[2] === 'preview' && parts[1] === SLOW_INTRO) await new Promise((resolve) => setTimeout(resolve, 8_000));
    res.writeHead(200, { 'content-type': 'application/octet-stream', 'cache-control': 'no-store' });
    res.end(parts[2] === 'packet' ? stored.packet : parts[2] === 'reply' ? stored.reply : stored.preview);
    return;
  }
  if (parts) return page(res, true);
  // A quote link's page (#6376): the web host's q/index.html is link.html, the app with a base tag (deploy-web.sh).
  if (url.pathname === '/q' || url.pathname === '/q/') return page(res, true);
  if (url.pathname === '/' || url.pathname === '/index.html') return page(res, false);
  if (file(res, url.pathname)) return;
  answer(res, 'fetch.not_found');
}).listen(port, '127.0.0.1', () => console.log(`link stub on http://127.0.0.1:${port}/`));

/** What a spec peeks at (`/__stub/…`, test-only): not a reply the real server has. */
function json(res: ServerResponse, body: unknown): void {
  res.writeHead(200, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
}

/** A page's Content-Security-Policy violation report (report-uri): one line per report, for csp-setup.ts to read. */
async function recordViolation(req: IncomingMessage, res: ServerResponse): Promise<void> {
  let line = Buffer.from(await body(req)).toString('utf8');
  try {
    const report = (JSON.parse(line) as { 'csp-report'?: Record<string, unknown> })['csp-report'] ?? {};
    const keep = ['document-uri', 'effective-directive', 'violated-directive', 'blocked-uri', 'source-file', 'line-number', 'script-sample'];
    line = JSON.stringify(Object.fromEntries(keep.filter((key) => key in report).map((key) => [key, report[key]])));
  } catch {
    line = JSON.stringify({ unparsed: line.slice(0, 500) });
  }
  mkdirSync(dirname(VIOLATIONS_FILE), { recursive: true });
  appendFileSync(VIOLATIONS_FILE, `${line}\n`);
  res.writeHead(204);
  res.end();
}
