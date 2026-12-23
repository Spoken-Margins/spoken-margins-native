import assert from 'node:assert/strict';
import { mock, test } from 'node:test';
import { PIN_TIMEOUT_MS, isPodcastAudio, pinCopy, rangeReader, savesData, swapSource, totalFromContentRange, type FetchLike } from './pinned-copy.ts';

const ORIGINAL = 'https://feeds.example.com/episode.mp3';
const FINAL = 'https://cdn.example.net/copies/abc123/episode.mp3?token=secret';

/** A Response whose `url` is the final address after redirects, as fetch gives one. */
function answer(status: number, url: string, headers: Record<string, string> = {}, body: Uint8Array = new Uint8Array([0])): Response {
  const response = new Response(status === 204 ? null : (body as BodyInit), { status, headers });
  Object.defineProperty(response, 'url', { value: url });
  return response;
}

test('pinning plays the address the publisher redirects to, with the total from Content-Range', async () => {
  const seen: Array<{ url: string; init: RequestInit }> = [];
  const fetchImpl: FetchLike = async (url, init) => {
    seen.push({ url, init });
    return answer(206, FINAL, { 'Content-Range': 'bytes 0-0/48000000' });
  };
  const pinned = await pinCopy(ORIGINAL, fetchImpl);
  assert.deepEqual(pinned, { playUrl: FINAL, pinned: true, totalBytes: 48_000_000 });
  assert.equal(seen.length, 1);
  assert.equal(seen[0].url, ORIGINAL);
  assert.deepEqual(seen[0].init.headers, { Range: 'bytes=0-0' });
  assert.equal(seen[0].init.cache, 'no-store');
  assert.equal(seen[0].init.redirect, 'follow');
  assert.equal(seen[0].init.credentials, 'omit', 'no cookies go to the publisher');
});

test('a host that hides Content-Range gives the length through a plain request to the pinned address', async () => {
  const seen: Array<{ url: string; init: RequestInit }> = [];
  const pinned = await pinCopy(ORIGINAL, async (url, init) => {
    seen.push({ url, init });
    return seen.length === 1 ? answer(206, FINAL, { 'Content-Length': '1' }) : answer(200, FINAL, { 'Content-Length': '61396259' });
  });
  assert.deepEqual(pinned, { playUrl: FINAL, pinned: true, totalBytes: 61_396_259 });
  assert.equal(seen[1].url, FINAL, 'the length is asked of the pinned copy, not the original');
  assert.equal(seen[1].init.credentials, 'omit');
  assert.equal((seen[1].init.headers as Record<string, string> | undefined)?.Range, undefined);
});

test('no length is taken from a plain request that lands on another address or is not a whole file', async () => {
  for (const second of [answer(200, 'https://cdn.example.net/other.mp3', { 'Content-Length': '61396259' }), answer(206, FINAL, { 'Content-Length': '61396259' }), answer(200, FINAL, { 'Content-Length': '12' })]) {
    let calls = 0;
    const pinned = await pinCopy(ORIGINAL, async () => (++calls === 1 ? answer(206, FINAL) : second));
    assert.deepEqual(pinned, { playUrl: FINAL, pinned: true });
  }
});

test('a host that ignores Range (200) pins the address but gives no total', async () => {
  const pinned = await pinCopy(ORIGINAL, async () => answer(200, FINAL, { 'Content-Length': '1' }));
  assert.deepEqual(pinned, { playUrl: FINAL, pinned: true });
});

test('no redirect keeps the original address, unpinned, with its total', async () => {
  const pinned = await pinCopy(ORIGINAL, async () => answer(206, ORIGINAL, { 'Content-Range': 'bytes 0-0/1000000' }));
  assert.deepEqual(pinned, { playUrl: ORIGINAL, pinned: false, totalBytes: 1_000_000 });
});

test('a publisher slower than 2.5 s is still pinned: the original already plays, so the wait is long (#6017)', async () => {
  // Planet Money's redirect chain plus the length request took over 2.5 s about half the time on a real run, and each
  // listen that gave up recorded and placed nothing.
  mock.timers.enable({ apis: ['setTimeout'] });
  try {
    const answers: Array<(response: Response) => void> = [];
    const pinning = pinCopy(ORIGINAL, (_url, init) => new Promise<Response>((resolve, reject) => {
      answers.push(resolve);
      init.signal?.addEventListener('abort', () => reject(new Error('aborted')));
    }));
    mock.timers.tick(4_000);
    answers[0](answer(206, FINAL, { 'Content-Range': 'bytes 0-0/48000000' }));
    assert.deepEqual(await pinning, { playUrl: FINAL, pinned: true, totalBytes: 48_000_000 });
  } finally {
    mock.timers.reset();
  }
});

test('a publisher that never answers is given up on at the limit, and the original keeps playing', async () => {
  mock.timers.enable({ apis: ['setTimeout'] });
  try {
    const pinning = pinCopy(ORIGINAL, (_url, init) => new Promise<Response>((_, reject) => {
      init.signal?.addEventListener('abort', () => reject(new Error('aborted')));
    }));
    mock.timers.tick(PIN_TIMEOUT_MS);
    assert.deepEqual(await pinning, { playUrl: ORIGINAL, pinned: false });
  } finally {
    mock.timers.reset();
  }
});

test('a CORS refusal, an error status, a timeout or a strange address plays the original as before', async () => {
  const cases: Array<[string, FetchLike, string?]> = [
    ['cors', async () => { throw new TypeError('Failed to fetch'); }],
    ['404', async () => answer(404, FINAL)],
    ['416', async () => answer(416, FINAL)],
    ['timeout', (_url, init) => new Promise((_, reject) => init.signal?.addEventListener('abort', () => reject(new Error('aborted'))))],
    ['never-settles', () => new Promise(() => undefined)],
    ['blob', async () => answer(206, FINAL), 'blob:https://example.com/x'],
  ];
  for (const [name, fetchImpl, url] of cases) {
    const pinned = await pinCopy(url ?? ORIGINAL, fetchImpl, 30);
    // Only a refusal says so (a quote link's placement then offers the relay, #6376).
    const want = name === 'cors' ? { playUrl: ORIGINAL, pinned: false, blocked: true } : { playUrl: url ?? ORIGINAL, pinned: false };
    assert.deepEqual(pinned, want, name);
  }
});

test('pinning keeps the address only in what it returns: nothing is stored, logged or sent anywhere', async () => {
  const logged: unknown[] = [];
  const original = { log: console.log, info: console.info, warn: console.warn, error: console.error, debug: console.debug };
  for (const k of Object.keys(original) as (keyof typeof original)[]) console[k] = (...args: unknown[]) => { logged.push(args); };
  const storage = new Map<string, string>();
  const g = globalThis as { localStorage?: unknown; sessionStorage?: unknown };
  const fakeStorage = { getItem: (k: string) => storage.get(k) ?? null, setItem: (k: string, v: string) => storage.set(k, v), removeItem: () => undefined, clear: () => undefined, key: () => null, length: 0 };
  g.localStorage = fakeStorage;
  g.sessionStorage = fakeStorage;
  const requested: string[] = [];
  try {
    await pinCopy(ORIGINAL, async (url) => {
      requested.push(url);
      return answer(206, FINAL, { 'Content-Range': 'bytes 0-0/10' });
    });
  } finally {
    Object.assign(console, original);
    delete g.localStorage;
    delete g.sessionStorage;
  }
  assert.deepEqual(logged, []);
  assert.equal(storage.size, 0);
  assert.deepEqual(requested, [ORIGINAL]);
});

test('totalFromContentRange reads only a whole total', () => {
  const rows: Array<[string | null, number | undefined]> = [
    ['bytes 0-0/1234', 1234], ['BYTES 0-0/1234', 1234], [' bytes 0-0/1234 ', 1234], ['bytes */1234', 1234],
    ['bytes 0-0/*', undefined], ['bytes 0-0/0', undefined], ['bytes 0-0/-5', undefined], ['bytes 0-0/12.5', undefined],
    ['', undefined], [null, undefined], ['items 0-0/1234', undefined], ['bytes 0-0/99999999999999999999', undefined],
  ];
  for (const [header, total] of rows) assert.equal(totalFromContentRange(header), total, String(header));
});

test('the range reader reads exactly the bytes asked for from the same copy, or throws', async () => {
  const file = new Uint8Array(1000).map((_, i) => i & 0xff);
  const good: FetchLike = async (_url, init) => {
    const [, a, b] = /bytes=(\d+)-(\d+)/.exec((init.headers as Record<string, string>).Range)!;
    return answer(206, FINAL, { 'Content-Range': `bytes ${a}-${b}/1000` }, file.slice(Number(a), Number(b) + 1));
  };
  assert.deepEqual([...await rangeReader(FINAL, 1000, good)(10, 14)], [10, 11, 12, 13]);
  const failing: Array<[string, FetchLike]> = [
    ['whole file (200)', async () => answer(200, FINAL, {}, file)],
    ['short', async () => answer(206, FINAL, { 'Content-Range': 'bytes 10-13/1000' }, file.slice(10, 12))],
    ['another copy', async () => answer(206, FINAL, { 'Content-Range': 'bytes 10-13/1200' }, file.slice(10, 14))],
  ];
  for (const [name, fetchImpl] of failing) await assert.rejects(rangeReader(FINAL, 1000, fetchImpl)(10, 14), Error, name);
  await assert.rejects(rangeReader(FINAL, 1000, good)(990, 1001), Error, 'past the end');
});

test('saveData and podcast audio', () => {
  assert.equal(savesData({ connection: { saveData: true } }), true);
  assert.equal(savesData({ connection: { saveData: false } }), false);
  assert.equal(savesData({}), false);
  assert.equal(savesData(undefined), false);
  assert.equal(isPodcastAudio({ audioUrl: ORIGINAL, audioOrigin: 'podcast-enclosure' }), true);
  assert.equal(isPodcastAudio({ audioUrl: ORIGINAL }), true);
  assert.equal(isPodcastAudio({ audioUrl: ORIGINAL, audioOrigin: 'substack-voiceover' }), false);
  assert.equal(isPodcastAudio({}), false);
});

test('moving to the pinned copy keeps the listener speed, though a new source resets the rate', () => {
  class FakeElement {
    playbackRate = 1.5;
    defaultPlaybackRate = 1;
    private url = 'https://feeds.example.com/ep.mp3';
    get src() { return this.url; }
    set src(value: string) { this.url = value; this.playbackRate = this.defaultPlaybackRate; }
  }
  const element = new FakeElement();
  swapSource(element, 'https://cdn.example.com/ep-abc.mp3', 1.5);
  assert.equal(element.src, 'https://cdn.example.com/ep-abc.mp3');
  assert.equal(element.playbackRate, 1.5);
  assert.equal(element.defaultPlaybackRate, 1.5);
});
