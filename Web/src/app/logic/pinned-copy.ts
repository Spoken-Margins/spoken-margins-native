// The exact copy of a podcast episode the listener plays (#6017). A podcast with dynamic ads answers each request with
// another file, so the player asks the publisher once where the episode is (a one-byte Range request that follows the
// redirects) and plays that final address, and the landmark recording and placement read byte ranges of the same file.
// The audio itself still comes straight from the publisher. The pinned address lives in memory for this load only: it
// is never stored, logged, put in a packet, a share link or analytics, since it may carry a signed or per-listener token.
// Plain TypeScript with no DOM: `fetch` is passed in, so the tests run under Node.

export type FetchLike = (url: string, init: RequestInit) => Promise<Response>;

/**
 * How long the player waits for the publisher's answer before it gives up and keeps the original address. The original
 * is already playing (the tap started it), so a late answer only moves the element later; giving up means nothing is
 * recorded or placed on this load. Planet Money's four tracking hops and the length request took 0.8 to 1.9 s from a
 * quiet page and more than 2.5 s about half the time while the element loaded the same chain (2026-12-16), so the old
 * 2.5 s left half the listens unplaced. The app waits 10 s too (`StreamedPodcastLandmarks.resolve`).
 */
export const PIN_TIMEOUT_MS = 10_000;

export interface PinnedCopy {
  /** The address the player plays: the final one after redirects, or the original when pinning failed. */
  playUrl: string;
  /** Whether `playUrl` is a resolved address of its own (and so may fall back to the original once). */
  pinned: boolean;
  /** The file's length in bytes, when the publisher said it (Content-Range, or Content-Length of a plain request). */
  totalBytes?: number;
  /**
   * The browser wasn't allowed to follow the publisher's answer (a tracker hop with no CORS, or no network): `fetch`
   * itself failed. A quote link's placement then needs the relay's consent (#6376). Unset on every other outcome.
   */
  blocked?: true;
}

/** The total from a `Content-Range: bytes a-b/total` header, or undefined for `*` or anything unreadable. */
export function totalFromContentRange(header: string | null): number | undefined {
  const match = header ? /^\s*bytes\s+(?:\d+-\d+|\*)\/(\d+)\s*$/i.exec(header) : null;
  if (!match) return undefined;
  const total = Number(match[1]);
  return Number.isSafeInteger(total) && total > 0 ? total : undefined;
}

/** A whole file's length from Content-Length; anything under 4 KB is no episode (a one-byte answer, an error page). */
export function totalFromContentLength(header: string | null): number | undefined {
  const total = header && /^\s*\d+\s*$/.test(header) ? Number(header) : NaN;
  return Number.isSafeInteger(total) && total >= 4096 ? total : undefined;
}

/**
 * Resolves the address the player should play. Any failure (CORS, a timeout, an answer that isn't 200 or 206, a
 * non-http address) plays the original as before. Never throws.
 */
export async function pinCopy(url: string, fetchImpl: FetchLike, timeoutMs = PIN_TIMEOUT_MS): Promise<PinnedCopy> {
  const original: PinnedCopy = { playUrl: url, pinned: false };
  if (!/^https?:\/\//i.test(url)) return original;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await Promise.race([
      fetchImpl(url, { headers: { Range: 'bytes=0-0' }, cache: 'no-store', credentials: 'omit', redirect: 'follow', signal: controller.signal }),
      new Promise<never>((_, reject) => controller.signal.addEventListener('abort', () => reject(new Error('timeout')), { once: true })),
    ]);
    // Only the address and the length are wanted: the byte (or a whole file, from a host that ignores Range) is let go.
    void response.body?.cancel().catch(() => undefined);
    if (response.status !== 206 && response.status !== 200) return original;
    const finalUrl = response.url || url;
    if (!/^https?:\/\//i.test(finalUrl)) return original;
    let totalBytes = response.status === 206
      ? totalFromContentRange(response.headers.get('content-range'))
      : totalFromContentLength(response.headers.get('content-length')); // a 200 is the whole file
    if (totalBytes === undefined && response.status === 206) {
      // Most hosts don't expose Content-Range to pages, but Content-Length is always readable: a plain request to the
      // pinned address says the file's length, and its body is let go at once (#6017).
      const whole = await Promise.race([
        fetchImpl(finalUrl, { cache: 'no-store', credentials: 'omit', redirect: 'follow', signal: controller.signal }),
        new Promise<never>((_, reject) => controller.signal.addEventListener('abort', () => reject(new Error('timeout')), { once: true })),
      ]);
      void whole.body?.cancel().catch(() => undefined);
      if (whole.status === 200 && (whole.url || finalUrl) === finalUrl) totalBytes = totalFromContentLength(whole.headers.get('content-length'));
    }
    return { playUrl: finalUrl, pinned: finalUrl !== url, ...(totalBytes !== undefined && { totalBytes }) };
  } catch (error) {
    // A browser reports a CORS refusal (and no network) only as a TypeError from fetch; a timeout is our own abort.
    return error instanceof TypeError && !controller.signal.aborted ? { ...original, blocked: true } : original;
  } finally {
    clearTimeout(timer);
    controller.abort();
  }
}

/**
 * A byte-range reader of the pinned copy, for the landmark recording and placement: `[start, endExclusive)`. It throws
 * unless the answer is a 206 with exactly the bytes asked for and, when the publisher says the total, the same total,
 * so bytes of another copy are never read as this one.
 */
export function rangeReader(
  url: string,
  totalBytes: number,
  fetchImpl: FetchLike,
  signal?: AbortSignal,
): (start: number, endExclusive: number) => Promise<Uint8Array> {
  return async (start, endExclusive) => {
    if (!(start >= 0 && endExclusive > start && endExclusive <= totalBytes)) throw new Error('range out of bounds');
    const response = await fetchImpl(url, {
      headers: { Range: `bytes=${start}-${endExclusive - 1}` },
      cache: 'no-store',
      credentials: 'omit',
      redirect: 'follow',
      ...(signal && { signal }),
    });
    if (response.status !== 206) {
      void response.body?.cancel().catch(() => undefined);
      throw new Error(`range answer ${response.status}`);
    }
    const total = totalFromContentRange(response.headers.get('content-range'));
    if (total !== undefined && total !== totalBytes) {
      void response.body?.cancel().catch(() => undefined);
      throw new Error('another copy');
    }
    const bytes = new Uint8Array(await response.arrayBuffer());
    if (bytes.length !== endExclusive - start) throw new Error('short range');
    return bytes;
  };
}

/** The browser said it wants to save data: no landmark bytes are fetched then. */
export function savesData(nav: { connection?: { saveData?: boolean } } | undefined): boolean {
  return nav?.connection?.saveData === true;
}

/** A podcast's own audio, the only kind pinned: a Substack voice is one file with no ads stitched in. */
export function isPodcastAudio(episode: { audioUrl?: string; audioOrigin?: string }): boolean {
  return !!episode.audioUrl && (episode.audioOrigin === undefined || episode.audioOrigin === 'podcast-enclosure');
}

/**
 * Moves a playing element to another address of the same episode (the pinned copy, or back to the original). A new
 * source resets `playbackRate` to `defaultPlaybackRate`, so both are set to the listener's speed with it (#6017).
 */
export function swapSource(
  element: { src: string; playbackRate: number; defaultPlaybackRate: number },
  url: string,
  rate: number,
): void {
  element.defaultPlaybackRate = rate;
  element.src = url;
  element.playbackRate = rate;
}
