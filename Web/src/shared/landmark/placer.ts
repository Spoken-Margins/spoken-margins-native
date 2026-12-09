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
  stopReason: string | null;
}

export type Fetch = (start: number, endExclusive: number) => Promise<Uint8Array>;
/** MP3 bytes starting at a frame → 8 kHz mono samples. */
export type Decode = (mp3: Uint8Array) => Promise<Float32Array>;

export const DEFAULT_BYTE_BUDGET = 24 * 1024 * 1024;
export const PREFIX_BYTES = 65536;
export const PROBE_COUNT = 6;
export const PROBE_BYTES = 4096;
/** Each Margin is looked for within ± these many seconds of where the previous Margin's offset puts it, in turn. */
export const WINDOWS_SECONDS = [20, 90, 240];
const GUARD_SECONDS = 1;

export async function placeMargins(
  requests: PlacementRequest[],
  options: {
    totalBytes: number;
    fetch: Fetch;
    decode: Decode;
    byteBudget?: number;
    signal?: AbortSignal;
    /** Called as each Margin is placed, first to last, so a Margin plays at its place before the whole scan ends. */
    onPlaced?: (marginId: string, listenerMediaTimeMs: number) => void;
  },
): Promise<PlacementReport> {
  const { totalBytes, fetch, decode } = options;
  const byteBudget = options.byteBudget ?? DEFAULT_BYTE_BUDGET;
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
  const stop = (reason: string, from = 0): PlacementReport => {
    for (const request of ordered.slice(from)) {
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

  if (ordered.length === 0) return report;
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

  let shiftSeconds = 0;
  for (let index = 0; index < ordered.length; index++) {
    const request = ordered[index];
    const clipStart = request.clipStartMs / 1000;
    const clipSeconds = (request.clipEndMs - request.clipStartMs) / 1000;
    if (clipSeconds * 1000 < MINIMUM_CLIP_DURATION_MS || request.hashes.length === 0) {
      report.outcomes.set(request.marginId, { kind: 'notPlaced', reason: 'clip_too_short' });
      continue;
    }
    let outcome: PlacementOutcome = { kind: 'notPlaced', reason: 'not_found' };
    for (const window of WINDOWS_SECONDS) {
      const expected = clipStart + shiftSeconds;
      const from = Math.max(layout.audioStart, byteAtSeconds(layout, expected - window - GUARD_SECONDS));
      const afterEnd = request.after ? (request.after.clipEndMs - request.clipStartMs) / 1000 : clipSeconds;
      const to = Math.min(totalBytes, byteAtSeconds(layout, expected + Math.max(clipSeconds, afterEnd) + window + GUARD_SECONDS));
      if (to - from <= layout.header.length * 4) continue;
      if (report.bytesFetched + (to - from) > byteBudget) return stop('byte_budget', index);
      const bytes = await read(from, to);
      if (!bytes) return stop(report.stopReason ?? 'fetch_failed', index);
      const first = firstFrame(bytes, 0);
      if (!first) continue;
      if (checkedFrames(layout, bytes, first.offset) === null) return stop('bitrate_not_constant', index);
      const sliceStart = secondsAtByte(layout, from + first.offset);
      let samples: Float32Array;
      try {
        samples = await decode(bytes.subarray(first.offset));
      } catch {
        return stop('decode_failed', index);
      }
      if (samples.length === 0) return stop('decode_failed', index);
      const searched = buildIndex(hashes(samples));
      const found = match(request.hashes, searched);
      if (!found || !isConfident(found)) continue;
      const listenerClipStart = sliceStart + matchSeconds(found);
      if (request.after) {
        // The same moment must be found from both sides: a clip that is an ad in the sender's copy can match the same
        // ad elsewhere in the listener's, but the episode after it won't agree.
        const afterFound = match(request.after.hashes, searched);
        const afterShift = afterFound ? sliceStart + matchSeconds(afterFound) - request.after.clipStartMs / 1000 : NaN;
        if (!afterFound || !isConfident(afterFound) || !(Math.abs(afterShift - (listenerClipStart - clipStart)) <= AGREEMENT_SECONDS)) {
          // A wider window may hold the after clip, or the right place for both; if none agrees, it stays unplaced.
          outcome = { kind: 'notPlaced', reason: 'clips_disagree' };
          continue;
        }
      }
      shiftSeconds = listenerClipStart - clipStart;
      const listenerMs =
        Math.round((listenerClipStart + clipSeconds) * 1000) + (request.senderMediaTimeMs - request.clipEndMs);
      outcome = {
        kind: 'placed',
        listenerMediaTimeMs: Math.max(0, listenerMs),
        votes: found.votes,
        rivalVotes: found.rivalVotes,
      };
      break;
    }
    report.outcomes.set(request.marginId, outcome);
    if (outcome.kind === 'placed') options.onPlaced?.(request.marginId, outcome.listenerMediaTimeMs);
  }
  return report;
}
