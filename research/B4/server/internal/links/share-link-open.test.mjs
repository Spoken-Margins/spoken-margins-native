// The browser half of share-link sealing (#805), checked against the vector the Swift tests use.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { parseHTML } from 'linkedom';
import {
  DAMAGED_MESSAGE,
  DamagedLinkError,
  MAX_AFTER_CHARACTERS,
  MAX_BEFORE_CHARACTERS,
  PART,
  PreviewUnreadableError,
  checkPreview,
  keyFromFragment,
  openPart,
  openPreview,
  safeSourceURL,
} from './share-link-open.mjs';
import { EXPIRED_MESSAGE, FILE_NOTE, OFFLINE_MESSAGE, SERVER_MESSAGE, playingPageAddress, showSharedMargins } from './share-link-page.mjs';
import * as pageWords from './share-link-page.mjs';

const vector = JSON.parse(
  readFileSync(new URL('../../../contracts/fixtures/share-link-sealing-vector.json', import.meta.url), 'utf8'),
);
const fromBase64 = (value) => new Uint8Array(Buffer.from(value, 'base64'));
const key = keyFromFragment(vector.keyFragment);
const sealedPreview = fromBase64(vector.preview.sealedBase64);
const sealedPacket = fromBase64(vector.packet.sealedBase64);
const damaged = (error) => error instanceof DamagedLinkError && error.message === DAMAGED_MESSAGE;
// A link that can't be opened (no key, wrong key, a flipped byte) versus one that opened but this page can't read (#6540).
const cutOff = (error) => damaged(error) && !(error instanceof PreviewUnreadableError);
const unreadable = (error) => damaged(error) && error instanceof PreviewUnreadableError;

test('the shared vector opens to the same bytes the phone sealed', async () => {
  assert.equal(key.length, 32);
  assert.deepEqual(await openPart(sealedPreview, PART.preview, key), fromBase64(vector.preview.plaintextBase64));
  assert.deepEqual(await openPart(sealedPacket, PART.packet, key), fromBase64(vector.packet.plaintextBase64));
});

test('the landing page reads the key from location.hash and parses the preview', async () => {
  const hash = new URL(vector.linkURL).hash;
  const preview = await openPreview(sealedPreview, hash);
  assert.equal(preview.schema, 'spokenmargins.link-preview.v1');
  assert.equal(preview.source.title, 'Café notes on the Fourier transform');
  assert.equal(preview.margins[0].text, 'This is the part I wanted you to hear 🎧');
});

test('a missing or malformed key fails plainly', async () => {
  for (const hash of ['', '#', `#${vector.keyFragment.slice(0, -3)}`, `#${vector.keyFragment}AAAA`, '#not a key', undefined]) {
    await assert.rejects(openPreview(sealedPreview, hash), cutOff, String(hash));
  }
  assert.deepEqual(keyFromFragment(`#${vector.keyFragment}=`), key);
  assert.equal(keyFromFragment(`#+${vector.keyFragment.slice(1)}`), null);
});

test('the wrong key, a tampered byte or a truncated blob fails plainly', async () => {
  const wrongKey = key.slice();
  wrongKey[0] ^= 1;
  await assert.rejects(openPart(sealedPacket, PART.packet, wrongKey), cutOff);

  for (const index of [0, 7, 8, 20, Math.floor(sealedPacket.length / 2), sealedPacket.length - 1]) {
    const tampered = sealedPacket.slice();
    tampered[index] ^= 1;
    await assert.rejects(openPart(tampered, PART.packet, key), cutOff, `byte ${index}`);
  }
  for (const length of [0, 8, 35, 36, sealedPacket.length - 1]) {
    await assert.rejects(openPart(sealedPacket.slice(0, length), PART.packet, key), cutOff, `length ${length}`);
  }
});

test('a packet cannot be passed off as the preview', async () => {
  await assert.rejects(openPart(sealedPacket, PART.preview, key), cutOff);
  const relabelled = sealedPacket.slice();
  relabelled[7] = PART.preview;
  await assert.rejects(openPart(relabelled, PART.preview, key), cutOff);
});

// A link that decrypts cleanly but holds something that is not a preview: the
// sender's app or someone holding the key sealed it, so the tag is valid and
// only the plaintext is wrong. The page must still show the one plain error,
// not a SyntaxError or a preview with stray replacement characters.
async function seal(plaintext, part, keyBytes) {
  const header = Uint8Array.from([0x53, 0x4d, 0x4c, 0x49, 0x4e, 0x4b, 1, part]);
  const nonce = crypto.getRandomValues(new Uint8Array(12));
  const aesKey = await crypto.subtle.importKey('raw', keyBytes, { name: 'AES-GCM' }, false, ['encrypt']);
  const body = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce, additionalData: header, tagLength: 128 }, aesKey, plaintext));
  return Uint8Array.from([...header, ...nonce, ...body]);
}

test('a correctly sealed preview that is not valid JSON or not valid UTF-8 fails plainly', async () => {
  const text = (value) => new TextEncoder().encode(value);
  const hash = `#${vector.keyFragment}`;

  // Control: the same sealing code with a good preview opens.
  const good = await seal(text('{"schema":"spokenmargins.link-preview.v1"}'), PART.preview, key);
  assert.deepEqual(await openPreview(good, hash), { schema: 'spokenmargins.link-preview.v1' });

  const cases = {
    'not JSON': text('not json'),
    'empty': new Uint8Array(),
    'truncated JSON': text('{"schema":"spokenmargins.link-pre'),
    // Valid JSON once the invalid byte becomes U+FFFD, so only a strict UTF-8 decode refuses it.
    'invalid UTF-8 inside a string': Uint8Array.from([...text('{"schema":"x'), 0xff, ...text('"}')]),
    'only invalid UTF-8': Uint8Array.from([0xff, 0xfe]),
  };
  for (const [name, plaintext] of Object.entries(cases)) {
    const sealed = await seal(plaintext, PART.preview, key);
    await assert.rejects(openPreview(sealed, hash), unreadable, name);
  }
});

// The server can't read the sealed preview (#805), so the page checks what the server's ParsePreview
// used to: a title, at least one Margin, and the excerpt ceilings (#2237), in code points.
const vectorPreview = () => JSON.parse(Buffer.from(vector.preview.plaintextBase64, 'base64').toString('utf8'));

test('the vector preview passes the page check, which keeps only the shown fields', () => {
  assert.deepEqual(checkPreview(vectorPreview()), {
    source: { title: 'Café notes on the Fourier transform', show: 'Signals & Noise', url: '' },
    margins: [{ text: 'This is the part I wanted you to hear 🎧', before: 'the transform', after: 'of a square wave' }],
  });
});

test('#4784 a preview with the introduction mark passes the page check and returns today\'s shape', () => {
  const plain = checkPreview(vectorPreview());
  for (const answers of ['none', 'box', 7, null]) assert.deepEqual(checkPreview({ ...vectorPreview(), answers }), plain, String(answers));
});

test('excerpts are held to their ceilings on each side, in code points', () => {
  for (const [side, max] of [['before', MAX_BEFORE_CHARACTERS], ['after', MAX_AFTER_CHARACTERS]]) {
    for (const [name, text, valid] of [
      ['empty', '', true], ['whitespace', ' \t\n', true], ['punctuation', '—.!?', true], ['case', 'Aa', true],
      ['composed', 'café', true], ['decomposed', 'café', true],
      ['at the cap, ASCII', 'x'.repeat(max), true], ['at the cap, Unicode', '🎧'.repeat(max), true],
      ['over the cap, ASCII', 'x'.repeat(max + 1), false], ['over the cap, Unicode', '🎧'.repeat(max + 1), false],
      ['very long', 'x'.repeat(16000), false],
    ]) {
      const preview = vectorPreview();
      preview.margins[0][side] = text;
      if (valid) assert.equal(checkPreview(preview).margins[0][side], text, `${side}/${name}`);
      else assert.throws(() => checkPreview(preview), unreadable, `${side}/${name}`);
    }
  }
  // The caps differ: 121 characters fit before a Margin, not after it.
  const preview = vectorPreview();
  preview.margins[0].before = 'x'.repeat(MAX_AFTER_CHARACTERS + 1);
  preview.margins[0].after = '';
  assert.doesNotThrow(() => checkPreview(preview));
  preview.margins[0].after = 'x'.repeat(MAX_AFTER_CHARACTERS + 1);
  assert.throws(() => checkPreview(preview), unreadable);
});

test('a preview without a title or a Margin, or with odd types, fails plainly', () => {
  const variants = {
    null: () => null,
    array: () => [],
    'no source': (p) => { delete p.source; return p; },
    'blank title': (p) => { p.source.title = ' \n'; return p; },
    'numeric title': (p) => { p.source.title = 7; return p; },
    'object show': (p) => { p.source.show = {}; return p; },
    'no margins': (p) => { p.margins = []; return p; },
    'margins not a list': (p) => { p.margins = { text: 'x' }; return p; },
    'margin without text': (p) => { delete p.margins[0].text; return p; },
    'numeric before': (p) => { p.margins[0].before = 3; return p; },
    'null margin': (p) => { p.margins = [null]; return p; },
  };
  for (const [name, change] of Object.entries(variants)) {
    assert.throws(() => checkPreview(change(vectorPreview())), unreadable, name);
  }
  const extra = vectorPreview();
  extra.unknown = true;
  extra.margins[0].unknown = '<b>';
  assert.doesNotThrow(() => checkPreview(extra));
});

test('the source link is left out when it could disclose a private URL', () => {
  for (const [url, safe] of [
    ['https://example.org/episode', true], ['http://example.org/a', true], ['HTTPS://example.org/A', true],
    ['https://other.example/episode', true], ['https://examp1e.org/episode', true], ['https://example.org/caf%C3%A9', true],
    ['https://example.org/episode?token=PRIVATE', false], ['https://example.org/episode?', false],
    ['https://PRIVATE:secret@example.org/episode', false], ['https://PRIVATE@example.org/episode', false],
    ['https://example.org/episode#PRIVATE', false], ['javascript:alert(1)', false], ['//example.org/a', false],
    ['', false], [' https://example.org/a', false], ['https://example.org/\nPRIVATE', false], ['https://', false],
    ['https://example.org/%zz', false], ['data:text/html,hi', false], [undefined, false],
    // A known episode page keeps its one episode key, in the form the phone rebuilds it to (owner, 2026-11-17).
    ['https://podcasts.apple.com/us/podcast/imaginary-worlds/id916273527?i=1000543006547', true],
    ['https://podcasts.apple.com/us/podcast/x/id1', true], ['https://www.youtube.com/watch?v=dQw4w9WgXcQ', true],
    ['https://podcasts.apple.com/us/podcast/x/id1?i=42&uo=4', false], ['https://podcasts.apple.com/us/podcast/x/id1?i=abc', false],
    ['https://podcasts.apple.com/us/podcast/x/id1?i=', false], ['https://podcasts.apple.com/us/podcast/x/id1?i=42#t', false],
    ['https://podcasts.apple.com/us/podcast/x/id1?token=PRIVATE', false], ['http://podcasts.apple.com/us/podcast/x/id1?i=42', false],
    ['https://podcasts.apple.com.example.net/x/id1?i=42', false], ['https://evilpodcasts.apple.com/x/id1?i=42', false],
    ['https://example.org/episode?i=42', false], ['https://www.youtube.com/results?v=dQw4w9WgXcQ', false],
    ['https://www.youtube.com/watch?v=short', false], ['https://PRIVATE@podcasts.apple.com/x/id1?i=42', false],
  ]) {
    assert.equal(safeSourceURL(url) !== '', safe, String(url));
  }
});

// The page module against a DOM, with the shell the server renders (links.Render).
const LINK_ID = 'ab'.repeat(16);
function shell() {
  const { document } = parseHTML(
    `<!doctype html><html><body><section id="margins" data-link="${LINK_ID}"><p id="status" role="status"></p></section></body></html>`,
  );
  return document;
}
const answer = (status, bytes = new Uint8Array()) => ({
  status,
  arrayBuffer: async () => bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength),
});
const linkHash = `#${vector.keyFragment}`;
const sealJSON = (value) => seal(new TextEncoder().encode(JSON.stringify(value)), PART.preview, key);

test('the page opens the vector preview from the server and shows it as text', async () => {
  const document = shell();
  const asked = [];
  const shown = await showSharedMargins(document, linkHash, async (path) => {
    asked.push(path);
    return answer(200, sealedPreview);
  });
  assert.equal(shown, '');
  assert.deepEqual(asked, [`/l/${LINK_ID}/preview`]);
  const article = document.querySelector('article');
  assert.match(article.textContent, /This is the part I wanted you to hear 🎧/);
  assert.match(article.textContent, /Café notes on the Fourier transform/);
  assert.match(article.textContent, /Signals & Noise/);
  assert.match(article.textContent, /Quotation from the source · before this Margin/);
  assert.equal(document.querySelector('a'), null, 'the vector has no source URL');
  assert.ok(document.getElementById('margins').textContent.includes(FILE_NOTE), 'no public page, so the note shows');
  assert.equal(document.getElementById('status').textContent, '');
});

test('HTML in a sealed preview is shown as text, and only a safe source URL is linked', async () => {
  const preview = {
    source: { title: 'A source <title>', show: 'A show & name', url: 'https://example.org/episode?token=PRIVATE' },
    margins: [{ text: 'My <script>alert(1)</script>', before: 'Before <img src=x>', after: 'After & <b>text</b>' }],
  };
  const document = shell();
  const sealed = await sealJSON(preview);
  await showSharedMargins(document, linkHash, async () => answer(200, sealed));
  const section = document.getElementById('margins');
  assert.equal(section.querySelector('script, img, b'), null);
  assert.match(section.textContent, /My <script>alert\(1\)<\/script>/);
  assert.match(section.textContent, /A source <title>/);
  assert.equal(section.querySelector('a'), null);
  assert.doesNotMatch(section.innerHTML, /PRIVATE/);

  preview.source.url = 'https://example.org/episode';
  const second = shell();
  const safe = await sealJSON(preview);
  await showSharedMargins(second, linkHash, async () => answer(200, safe));
  const link = second.querySelector('a');
  assert.equal(link.getAttribute('href'), 'https://example.org/episode');
  assert.equal(link.getAttribute('rel'), 'noreferrer noopener');
});

test('a link whose item has no public page says the item came as a file, once, and a public one does not', async () => {
  const withUrl = (url) => ({
    source: { title: 'A pasted article', show: 'My notes', url },
    margins: [{ text: 'One', before: '', after: '' }, { text: 'Two', before: '', after: '' }],
  });
  const none = shell();
  const sealedNone = await sealJSON(withUrl(''));
  await showSharedMargins(none, linkHash, async () => answer(200, sealedNone));
  const text = none.getElementById('margins').textContent;
  assert.equal(text.split(FILE_NOTE).length - 1, 1, 'one note, however many Margins');
  assert.match(text, /A pasted article/);
  assert.match(text, /My notes/);

  // A private-feed address is left off the page, so the friend is pointed at the file too.
  const feed = shell();
  const sealedFeed = await sealJSON(withUrl('https://example.org/feed?token=PRIVATE'));
  await showSharedMargins(feed, linkHash, async () => answer(200, sealedFeed));
  assert.match(feed.getElementById('margins').textContent, new RegExp(FILE_NOTE));
  assert.doesNotMatch(feed.getElementById('margins').innerHTML, /PRIVATE/);

  const publicPage = shell();
  const sealedPublic = await sealJSON(withUrl('https://example.org/episode'));
  await showSharedMargins(publicPage, linkHash, async () => answer(200, sealedPublic));
  assert.doesNotMatch(publicPage.getElementById('margins').textContent, new RegExp(FILE_NOTE));
});

test('the page says plainly when the link is missing its key, expired, damaged, unreadable or unreachable', async () => {
  const never = async () => assert.fail('fetched without a usable key');
  for (const missing of ['', '#', '#not a key', `#${vector.keyFragment.slice(0, -3)}`]) {
    assert.equal(await showSharedMargins(shell(), missing, never), pageWords.CUT_OFF_MESSAGE, missing);
  }
  const overCap = vectorPreview();
  overCap.margins[0].after = 'x'.repeat(MAX_AFTER_CHARACTERS + 1);
  const overCapSealed = await sealJSON(overCap);
  const tampered = sealedPreview.slice();
  tampered[30] ^= 1;
  for (const [name, respond, message] of [
    ['expired', async () => answer(410), EXPIRED_MESSAGE],
    ['unknown', async () => answer(404), EXPIRED_MESSAGE],
    ['rate limited', async () => answer(429), SERVER_MESSAGE],
    ['switched off', async () => answer(503), SERVER_MESSAGE],
    ['offline', async () => { throw new TypeError('Failed to fetch'); }, OFFLINE_MESSAGE],
    ['tampered', async () => answer(200, tampered), pageWords.CUT_OFF_MESSAGE],
    ['the packet served as the preview', async () => answer(200, sealedPacket), pageWords.CUT_OFF_MESSAGE],
    ['an excerpt over its ceiling', async () => answer(200, overCapSealed), pageWords.UNREADABLE_MESSAGE],
  ]) {
    const document = shell();
    assert.equal(await showSharedMargins(document, linkHash, respond), message, name);
    assert.equal(document.getElementById('status').textContent, message, name);
    assert.equal(document.querySelector('article'), null, name);
  }
});

function shellWithWeb(web) {
  const { document } = parseHTML(
    `<!doctype html><html><body><section id="margins" data-link="${LINK_ID}"${web === undefined ? '' : ` data-web="${web}"`}><p id="status"></p></section></body></html>`,
  );
  return document;
}

test('a browser holding the key is sent to the web app’s page for the link, key in the # part only (#2168)', () => {
  const web = 'https://app.spokenmargins.com';
  assert.equal(playingPageAddress(shellWithWeb(web), linkHash, ''), `${web}/l/${LINK_ID}${linkHash}`);
  // The same with a query the server ignores, and the localhost origin a developer runs.
  assert.equal(playingPageAddress(shellWithWeb(web), linkHash, '?utm=x'), `${web}/l/${LINK_ID}${linkHash}`);
  assert.equal(playingPageAddress(shellWithWeb('http://127.0.0.1:4173'), linkHash, ''), `http://127.0.0.1:4173/l/${LINK_ID}${linkHash}`);
});

test('the page stays where it is without a web app, without a usable key, or for the report form', () => {
  const web = 'https://app.spokenmargins.com';
  assert.equal(playingPageAddress(shellWithWeb(undefined), linkHash, ''), undefined, 'no web app named');
  assert.equal(playingPageAddress(shellWithWeb(''), linkHash, ''), undefined, 'empty web app');
  assert.equal(playingPageAddress(shellWithWeb(web), linkHash, '?report'), undefined, 'the report form');
  assert.equal(playingPageAddress(shellWithWeb(web), linkHash, '?report=1'), undefined);
  // An origin the server never writes (a path, a script, userinfo) is not followed.
  for (const hostile of ['javascript:alert(1)', 'https://evil.test/x', 'https://u:p@evil.test', '//evil.test', 'https://app.example.com/path']) {
    assert.equal(playingPageAddress(shellWithWeb(hostile), linkHash, ''), undefined, hostile);
  }
});

// A table of neighbouring addresses (#3355): what a messaging app does to a long link. With a web app named, every
// one of them goes to the web app's page, which words a bad key itself; only `?report` stays on the server page.
const CUT_OFF = 'This link is cut off. Copy the whole link from the message and open it again.';
const fullKey = vector.keyFragment;
const swapCase = (text) => text.replace(/[A-Za-z]/g, (c) => (c === c.toLowerCase() ? c.toUpperCase() : c.toLowerCase()));
const WEB = 'https://app.spokenmargins.com';
// [name, hash, search, goesToWebApp, fallbackSays] -- fallbackSays is what the server page says without a web app,
// where '' means the Margins open.
const ADDRESS_ROWS = [
  ['empty hash', '', '', true, CUT_OFF],
  ['# alone', '#', '', true, CUT_OFF],
  ['key cut to 20 characters', `#${fullKey.slice(0, 20)}`, '', true, CUT_OFF],
  ['key one character short', `#${fullKey.slice(0, -1)}`, '', true, CUT_OFF],
  ['full key', `#${fullKey}`, '', true, ''],
  ['full key with = padding', `#${fullKey}=`, '', true, ''],
  ['full key with a trailing .', `#${fullKey}.`, '', true, CUT_OFF],
  ['full key with a trailing )', `#${fullKey})`, '', true, CUT_OFF],
  ['full key with a trailing space as %20', `#${fullKey}%20`, '', true, CUT_OFF],
  ['key wrapped onto a new line as %0A', `#${fullKey.slice(0, 20)}%0A${fullKey.slice(20)}`, '', true, CUT_OFF],
  ['key in other case (well formed, wrong key)', `#${swapCase(fullKey)}`, '', true, CUT_OFF],
  ['non-ASCII after the key', `#${fullKey}é`, '', true, CUT_OFF],
  ['a lookalike letter in the key', `#${fullKey.slice(0, 10)}а${fullKey.slice(11)}`, '', true, CUT_OFF],
  ['a very long fragment', `#${'A'.repeat(5000)}`, '', true, CUT_OFF],
  ['?report with the full key', `#${fullKey}`, '?report', false, ''],
  ['?report with no key', '', '?report', false, ''],
  ['?report with a cut key', `#${fullKey.slice(0, 20)}`, '?report', false, ''],
  ['?utm=x with no key', '', '?utm=x', true, CUT_OFF],
  ['?utm=x with the full key', `#${fullKey}`, '?utm=x', true, ''],
];

test('the exact words for a cut-off link are shared by the page and the web app', () => {
  assert.equal(pageWords.CUT_OFF_MESSAGE, CUT_OFF);
  assert.equal(readFileSync(new URL('../../../../../Web/src/app/logic/arrival.ts', import.meta.url), 'utf8').includes(`cutOff: '${CUT_OFF}'`), true);
});

test('every neighbouring address goes to the web app unless it asks for the report form (#3355)', () => {
  const wrong = [];
  for (const [name, hash, search, goes] of ADDRESS_ROWS) {
    const want = goes ? `${WEB}/l/${LINK_ID}${hash}` : undefined;
    if (playingPageAddress(shellWithWeb(WEB), hash, search) !== want) wrong.push(name);
  }
  assert.deepEqual(wrong, [], 'rows that went to the wrong place');
});

test('a bad id, or no web app, keeps the page where it is (#3355)', () => {
  assert.equal(playingPageAddress(shellWithWeb(undefined), '', ''), undefined, 'no web app');
  const { document } = parseHTML(`<!doctype html><html><body><section id="margins" data-link="not-an-id" data-web="${WEB}"></section></body></html>`);
  assert.equal(playingPageAddress(document, `#${fullKey}`, ''), undefined, 'bad id');
});

test('a hash that is not a # part adds nothing to the address, and nothing alters the path or origin (#3355)', () => {
  for (const hash of ['abc', '/evil', '//evil.test', 'javascript:alert(1)', '?x', undefined]) {
    assert.equal(playingPageAddress(shellWithWeb(WEB), hash, ''), `${WEB}/l/${LINK_ID}`, String(hash));
  }
  for (const hash of ['#/../x', '#@evil.test', '#\\evil.test', '#?a=b']) {
    const where = new URL(playingPageAddress(shellWithWeb(WEB), hash, ''));
    assert.equal(where.origin, WEB, hash);
    assert.equal(where.pathname, `/l/${LINK_ID}`, hash);
  }
});

test('without a web app, the page says the same words as the web app for every neighbouring address (#3355)', async () => {
  const wrong = [];
  for (const [name, hash, search, , says] of ADDRESS_ROWS) {
    const document = shell();
    const shown = await showSharedMargins(document, hash, async () => answer(200, sealedPreview), search);
    if (shown !== says || document.getElementById('status').textContent !== says || (says && document.querySelector('article'))) wrong.push(`${name}: said ${JSON.stringify(shown)}`);
  }
  assert.deepEqual(wrong, [], 'rows that said the wrong thing');
  const bad = shell();
  assert.equal(await showSharedMargins(bad, `#${fullKey}`, async () => answer(200, sealedPacket)), CUT_OFF, 'a damaged blob');
});

test('?report opens the report form and nothing else does (#3355)', () => {
  const { document } = parseHTML('<!doctype html><html><body><details id="report"><summary>Report this link</summary></details></body></html>');
  pageWords.openReportForm(document, '');
  assert.equal(document.getElementById('report').hasAttribute('open'), false);
  pageWords.openReportForm(document, '?utm=x');
  assert.equal(document.getElementById('report').hasAttribute('open'), false);
  pageWords.openReportForm(document, '?report');
  assert.equal(document.getElementById('report').hasAttribute('open'), true);
});

// #6540: the sealed preview is authenticated, so once it opens the link is whole. What fails after that is a preview this
// page can't read, never "cut off"; what fails before it stays "cut off"; only a download that breaks is "offline".
test('a preview that opens but the page can’t read says so, not cut off or offline (#6540)', async () => {
  const UNREADABLE = 'This page can’t read these Margins. Open the link in the Spoken Margins app on iPhone.';
  assert.equal(pageWords.UNREADABLE_MESSAGE, UNREADABLE);
  const text = (value) => new TextEncoder().encode(value);
  const sealText = (bytes) => seal(bytes, PART.preview, key);
  const changed = (change) => { const preview = vectorPreview(); change(preview); return sealJSON(preview); };
  const wrongKey = key.slice();
  wrongKey[0] ^= 1;
  const otherKeyHash = `#${Buffer.from(wrongKey).toString('base64url')}`;
  const tampered = sealedPreview.slice();
  tampered[sealedPreview.length - 1] ^= 1;
  const brokenBody = { status: 200, arrayBuffer: async () => { throw new TypeError('network error'); } };
  const rows = [
    ['the vector preview', linkHash, async () => answer(200, sealedPreview), ''],
    ['before over its ceiling', linkHash, async () => answer(200, await changed((p) => { p.margins[0].before = 'x'.repeat(MAX_BEFORE_CHARACTERS + 1); })), UNREADABLE],
    ['after over its ceiling', linkHash, async () => answer(200, await changed((p) => { p.margins[0].after = 'x'.repeat(MAX_AFTER_CHARACTERS + 1); })), UNREADABLE],
    ['no title', linkHash, async () => answer(200, await changed((p) => { p.source.title = ''; })), UNREADABLE],
    ['no Margins', linkHash, async () => answer(200, await changed((p) => { p.margins = []; })), UNREADABLE],
    ['a Margin with no text', linkHash, async () => answer(200, await changed((p) => { delete p.margins[0].text; })), UNREADABLE],
    ['not JSON', linkHash, async () => answer(200, await sealText(text('not json'))), UNREADABLE],
    ['empty plaintext', linkHash, async () => answer(200, await sealText(new Uint8Array())), UNREADABLE],
    ['invalid UTF-8', linkHash, async () => answer(200, await sealText(Uint8Array.from([0xff, 0xfe]))), UNREADABLE],
    ['the wrong key', otherKeyHash, async () => answer(200, sealedPreview), pageWords.CUT_OFF_MESSAGE],
    ['a flipped byte', linkHash, async () => answer(200, tampered), pageWords.CUT_OFF_MESSAGE],
    ['a blob cut short', linkHash, async () => answer(200, sealedPreview.slice(0, 30)), pageWords.CUT_OFF_MESSAGE],
    ['the packet served as the preview', linkHash, async () => answer(200, sealedPacket), pageWords.CUT_OFF_MESSAGE],
    ['the download breaks mid-body', linkHash, async () => brokenBody, OFFLINE_MESSAGE],
    ['the fetch fails', linkHash, async () => { throw new TypeError('Failed to fetch'); }, OFFLINE_MESSAGE],
  ];
  const wrong = [];
  for (const [name, hash, respond, says] of rows) {
    const document = shell();
    const shown = await showSharedMargins(document, hash, respond);
    const articles = document.querySelectorAll('article').length;
    if (shown !== says || document.getElementById('status').textContent !== says || (says ? articles !== 0 : articles === 0)) {
      wrong.push(`${name}: said ${JSON.stringify(shown)}`);
    }
  }
  assert.deepEqual(wrong, [], 'rows that said the wrong thing');
});
