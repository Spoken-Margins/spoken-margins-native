// Places a friend's podcast Margins, first to last, against small byte ranges of the exact copy the listener plays,
// without downloading the episode (#6017). The app mirror is
// Packages/SessionKit/Sources/SessionKit/LandmarkStreamPlacer.swift; the rules are in docs/landmark-fingerprint.md.

import {
  buildIndex,
  hashes,
  isConfident,
  match,
  matchSeconds,
  MINIMUM_CLIP_DURATION_MS,
  type LandmarkHash,
} from './fingerprint.ts';
import { byteAtSeconds, checkedFrames, firstFrame, parseLayout, secondsAtByte, type MP3Layout } from './mp3-layout.ts';

export interface PlacementRequest {
  marginId: string;
  /** The Margin's time in the sender's copy. */
  senderMediaTimeMs: number;
  clipStartMs: number;
  clipEndMs: number;
  hashes: LandmarkHash[];
  /** The clip of the seconds after the Margin, when the sender's copy had them. It must line up with the same shift. */
  after?: { clipStartMs: number; clipEndMs: number; hashes: LandmarkHash[] } | null;
}

/** How far the after clip's shift may differ from the before clip's, in seconds. */
export const AGREEMENT_SECONDS = 0.25;

export type PlacementOutcome =
  | { kind: 'placed'; listenerMediaTimeMs: number; votes: number; rivalVotes: number }
  | { kind: 'notPlaced'; reason: string };

export interface PlacementReport {
  outcomes: Map<string, PlacementOutcome>;
  bytesFetched: number;
  /** Why the scan didn't run, or stopped early; null when every window of every unplaced Margin has been searched. */
  stopReason: string | null;
}

/**
 * What earlier scans of one copy found and searched, so the next scan of the same copy goes on from there without
 * reading those bytes again. `placeMargins` writes into it as it goes, so a scan cancelled partway keeps what it did. It
 * holds only for that copy (the same address and length), and is kept in memory.
 */
export interface PlacementProgress {
  layout: MP3Layout | null;
  found: Map<string, { listenerMediaTimeMs: number; votes: number; rivalVotes: number; shiftSeconds: number }>;
  /** Each Margin's byte ranges already searched, as [start, end). */
  searched: Map<string, [number, number][]>;
  missReason: Map<string, string>;
}

export const newProgress = (): PlacementProgress => ({ layout: null, found: new Map(), searched: new Map(), missReason: new Map() });

export type Fetch = (start: number, endExclusive: number) => Promise<Uint8Array>;
/** MP3 bytes starting at a frame → 8 kHz mono samples. */
export type Decode = (mp3: Uint8Array) => Promise<Float32Array>;

export const DEFAULT_BYTE_BUDGET = 24 * 1024 * 1024;
export const PREFIX_BYTES = 65536;
export const PROBE_COUNT = 6;
export const PROBE_BYTES = 4096;
/** Each Margin is looked for within ± these many seconds of where the nearest placed Margin's offset puts it. */
export const WINDOWS_SECONDS = [20, 90, 240];
const GUARD_SECONDS = 1;
/** After this many Margins missed in a row, the shift has probably moved past the middle window: read the widest. */
const MISSES_BEFORE_WIDEST = 3;

/**
 * The Margins are placed first to last, and the budget is shared in two passes:
 * 1. Each Margin gets the narrow window and, on a miss, the middle one. The widest follows at once for a Margin right
 *    after a placed one, with room left for the narrow search of every Margin not searched yet; and for one with none
 *    placed before it, or the latest of MISSES_BEFORE_WIDEST misses in a row, with that room counted up to half the
 *    budget.
 * 2. What is left goes to the windows held back, every narrower one before any wider one.
 */
export async function placeMargins(
  requests: PlacementRequest[],
  options: {
    totalBytes: number;
    fetch: Fetch;
    decode: Decode;
    byteBudget?: number;
    signal?: AbortSignal;
    /** What earlier scans of this copy did; updated in place. */
    progress?: PlacementProgress;
    /** Called as this scan places each Margin, so it plays at its place before the whole scan ends. */
    onPlaced?: (marginId: string, listenerMediaTimeMs: number) => void;
  },
): Promise<PlacementReport> {
  const { totalBytes, fetch, decode } = options;
  const byteBudget = options.byteBudget ?? DEFAULT_BYTE_BUDGET;
  const progress = options.progress ?? newProgress();
  const report: PlacementReport = { outcomes: new Map(), bytesFetched: 0, stopReason: null };
  const ordered = [...requests].sort((a, b) =>
    a.senderMediaTimeMs !== b.senderMediaTimeMs
      ? a.senderMediaTimeMs - b.senderMediaTimeMs
      : a.marginId < b.marginId
        ? -1
        : a.marginId > b.marginId
          ? 1
          : 0,
  );
  for (const request of ordered) {
    const found = progress.found.get(request.marginId);
    if (found) {
      const { listenerMediaTimeMs, votes, rivalVotes } = found;
      report.outcomes.set(request.marginId, { kind: 'placed', listenerMediaTimeMs, votes, rivalVotes });
    } else if (request.clipEndMs - request.clipStartMs < MINIMUM_CLIP_DURATION_MS || request.hashes.length === 0) {
      report.outcomes.set(request.marginId, { kind: 'notPlaced', reason: 'clip_too_short' });
    }
  }
  const stop = (reason: string): PlacementReport => {
    for (const request of ordered) {
      if (!report.outcomes.has(request.marginId)) report.outcomes.set(request.marginId, { kind: 'notPlaced', reason });
    }
    report.stopReason = reason;
    return report;
  };
  const read = async (start: number, end: number): Promise<Uint8Array | null> => {
    if (options.signal?.aborted) {
      report.stopReason = 'cancelled';
      return null;
    }
    try {
      const bytes = await fetch(start, end);
      report.bytesFetched += bytes.length;
      return bytes;
    } catch {
      report.stopReason = 'fetch_failed';
      return null;
    }
  };

  const open = ordered.map((_, index) => index).filter((index) => !report.outcomes.has(ordered[index].marginId));
  if (open.length === 0) return report;

  if (!progress.layout) {
    if (totalBytes <= PREFIX_BYTES) return stop('episode_too_small');
    let layout: MP3Layout | null = null;
    let prefixLength = PREFIX_BYTES;
    for (let attempt = 0; attempt < 2 && !layout; attempt++) {
      const prefix = await read(0, Math.min(totalBytes, prefixLength));
      if (!prefix) return stop(report.stopReason ?? 'fetch_failed');
      const parsed = parseLayout(prefix);
      if (parsed.kind === 'layout') layout = parsed.layout;
      else if (parsed.kind === 'needsPrefix') prefixLength = parsed.length;
      else return stop(parsed.reason);
    }
    if (!layout) return stop('id3_tag_too_large');

    for (let probe = 1; probe <= PROBE_COUNT; probe++) {
      const at = layout.audioStart + Math.floor(((totalBytes - layout.audioStart) * probe) / (PROBE_COUNT + 1));
      const bytes = await read(at, Math.min(totalBytes, at + PROBE_BYTES));
      if (!bytes) return stop(report.stopReason ?? 'fetch_failed');
      const first = firstFrame(bytes, 0);
      if (!first || checkedFrames(layout, bytes, first.offset) === null) return stop('bitrate_not_constant');
    }
    progress.layout = layout;
  }
  const layout = progress.layout;

  /**
   * The bytes of one window of one Margin, around where the nearest placed Margin's offset puts it (the one before it,
   * else the one after); null when the window holds no audio.
   */
  const range = (index: number, level: number): [number, number] | null => {
    const request = ordered[index];
    let nearest: string | undefined;
    for (let i = index - 1; i >= 0 && nearest === undefined; i--) if (progress.found.has(ordered[i].marginId)) nearest = ordered[i].marginId;
    for (let i = index + 1; i < ordered.length && nearest === undefined; i++) if (progress.found.has(ordered[i].marginId)) nearest = ordered[i].marginId;
    const shift = (nearest === undefined ? undefined : progress.found.get(nearest)?.shiftSeconds) ?? 0;
    const window = WINDOWS_SECONDS[level];
    const expected = request.clipStartMs / 1000 + shift;
    const clipSeconds = (request.clipEndMs - request.clipStartMs) / 1000;
    const afterEnd = request.after ? (request.after.clipEndMs - request.clipStartMs) / 1000 : clipSeconds;
    const from = Math.max(layout.audioStart, byteAtSeconds(layout, expected - window - GUARD_SECONDS));
    const to = Math.min(totalBytes, byteAtSeconds(layout, expected + Math.max(clipSeconds, afterEnd) + window + GUARD_SECONDS));
    return to - from > layout.header.length * 4 ? [from, to] : null;
  };
  /**
   * `range`, unless the Margin was already searched across all of it. The guard seconds at each end don't count: a shift
   * that moved by less would read the same bytes again.
   */
  const unsearched = (index: number, level: number): [number, number] | null => {
    const wanted = range(index, level);
    if (!wanted) return null;
    const done = progress.searched.get(ordered[index].marginId) ?? [];
    const guard = byteAtSeconds(layout, GUARD_SECONDS) - byteAtSeconds(layout, 0);
    return done.some(([from, to]) => from <= wanted[0] + guard && wanted[1] - guard <= to) ? null : wanted;
  };
  /** The bytes the narrow window of every later Margin not searched yet would take. */
  const laterNarrow = (index: number): number => {
    let total = 0;
    for (let later = index + 1; later < ordered.length; later++) {
      const laterId = ordered[later].marginId;
      if (report.outcomes.has(laterId) || progress.searched.has(laterId)) continue;
      const narrow = range(later, 0);
      if (narrow) total += narrow[1] - narrow[0];
    }
    return total;
  };
  /** Reads one range and looks for one Margin in it. Returns why the whole scan must stop, or null to go on. */
  const search = async ([from, to]: [number, number], request: PlacementRequest): Promise<string | null> => {
    const id = request.marginId;
    const remember = (): void => {
      progress.searched.set(id, [...(progress.searched.get(id) ?? []), [from, to]]);
    };
    const bytes = await read(from, to);
    if (!bytes) return report.stopReason ?? 'fetch_failed';
    const first = firstFrame(bytes, 0);
    if (!first) {
      remember();
      return null;
    }
    if (checkedFrames(layout, bytes, first.offset) === null) return 'bitrate_not_constant';
    const sliceStart = secondsAtByte(layout, from + first.offset);
    let samples: Float32Array;
    try {
      samples = await decode(bytes.subarray(first.offset));
    } catch {
      return 'decode_failed';
    }
    if (samples.length === 0) return 'decode_failed';
    const searched = buildIndex(hashes(samples));
    remember();
    const found = match(request.hashes, searched);
    if (!found || !isConfident(found)) return null;
    const clipStart = request.clipStartMs / 1000;
    const clipSeconds = (request.clipEndMs - request.clipStartMs) / 1000;
    const listenerClipStart = sliceStart + matchSeconds(found);
    if (request.after) {
      // The same moment must be found from both sides: a clip that is an ad in the sender's copy can match the same ad
      // elsewhere in the listener's, but the episode after it won't agree.
      const afterFound = match(request.after.hashes, searched);
      const afterShift = afterFound ? sliceStart + matchSeconds(afterFound) - request.after.clipStartMs / 1000 : NaN;
      if (!afterFound || !isConfident(afterFound) || !(Math.abs(afterShift - (listenerClipStart - clipStart)) <= AGREEMENT_SECONDS)) {
        // A wider window may hold the after clip, or the right place for both; if none agrees, it stays unplaced.
        progress.missReason.set(id, 'clips_disagree');
        return null;
      }
    }
    const listenerMediaTimeMs = Math.max(
      0,
      Math.round((listenerClipStart + clipSeconds) * 1000) + (request.senderMediaTimeMs - request.clipEndMs),
    );
    const { votes, rivalVotes } = found;
    progress.found.set(id, { listenerMediaTimeMs, votes, rivalVotes, shiftSeconds: listenerClipStart - clipStart });
    report.outcomes.set(id, { kind: 'placed', listenerMediaTimeMs, votes, rivalVotes });
    options.onPlaced?.(id, listenerMediaTimeMs);
    return null;
  };
  const length = (r: [number, number]): number => r[1] - r[0];
  const widest = WINDOWS_SECONDS.length - 1;

  // Pass 1.
  let missesInARow = 0;
  let triedWidest = false;
  for (let index = 0; index < ordered.length; index++) {
    const id = ordered[index].marginId;
    let wasRead = false;
    for (let level = 0; level < widest && !report.outcomes.has(id); level++) {
      const wanted = unsearched(index, level);
      if (!wanted || report.bytesFetched + length(wanted) > byteBudget) continue;
      const reason = await search(wanted, ordered[index]);
      if (reason) return stop(reason);
      wasRead = true;
    }
    // The widest window, at once: after a placed Margin (an advert probably came between them), or while no earlier
    // one is placed (the listener's shift is not known yet).
    const afterPlaced = index > 0 && progress.found.has(ordered[index - 1].marginId);
    const shiftUnknown = !ordered.slice(0, index).some((earlier) => progress.found.has(earlier.marginId));
    if (!report.outcomes.has(id) && (afterPlaced || shiftUnknown)) {
      const wanted = unsearched(index, widest);
      if (wanted) {
        const narrow = laterNarrow(index);
        if (report.bytesFetched + length(wanted) + (afterPlaced ? narrow : Math.min(narrow, byteBudget / 2)) <= byteBudget) {
          const reason = await search(wanted, ordered[index]);
          if (reason) return stop(reason);
          wasRead = true;
        }
      }
    }
    if (progress.found.has(id)) {
      missesInARow = 0;
      triedWidest = false;
      continue;
    }
    if (!wasRead) continue;
    missesInARow += 1;
    const wanted = !triedWidest && missesInARow >= MISSES_BEFORE_WIDEST ? unsearched(index, widest) : null;
    if (wanted && report.bytesFetched + length(wanted) + Math.min(laterNarrow(index), byteBudget / 2) <= byteBudget) {
      triedWidest = true;
      const reason = await search(wanted, ordered[index]);
      if (reason) return stop(reason);
    }
  }

  // Pass 2: a Margin placed here moves the later ones' windows, so the choice is made afresh each time.
  for (;;) {
    let next: { level: number; index: number; range: [number, number] } | null = null;
    for (const index of open) {
      if (report.outcomes.has(ordered[index].marginId)) continue;
      for (let level = 0; level < (next?.level ?? WINDOWS_SECONDS.length); level++) {
        const wanted = unsearched(index, level);
        if (!wanted || report.bytesFetched + length(wanted) > byteBudget) continue;
        next = { level, index, range: wanted };
        break;
      }
    }
    if (!next) break;
    const reason = await search(next.range, ordered[next.index]);
    if (reason) return stop(reason);
  }

  for (const index of open) {
    const id = ordered[index].marginId;
    if (report.outcomes.has(id)) continue;
    // A scan cancelled just before this one, sharing `progress`, may have placed it while this one ran.
    const meanwhile = progress.found.get(id);
    if (meanwhile) {
      const { listenerMediaTimeMs, votes, rivalVotes } = meanwhile;
      report.outcomes.set(id, { kind: 'placed', listenerMediaTimeMs, votes, rivalVotes });
      options.onPlaced?.(id, listenerMediaTimeMs);
      continue;
    }
    const held = WINDOWS_SECONDS.some((_, level) => unsearched(index, level) !== null);
    if (held) report.stopReason = 'byte_budget';
    report.outcomes.set(id, { kind: 'notPlaced', reason: held ? 'byte_budget' : (progress.missReason.get(id) ?? 'not_found') });
  }
  return report;
}
