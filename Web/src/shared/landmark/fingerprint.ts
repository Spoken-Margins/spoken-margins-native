// The open landmark fingerprint of a few seconds of episode audio (#6017). The app computes the same thing in
// Packages/SessionKit/Sources/SessionKit/LandmarkFingerprint.swift, and
// Contracts/fixtures/landmark-fingerprint/cases.json keeps the two in step. The rules are in
// docs/landmark-fingerprint.md; change them only together with ALGORITHM.
// The light part (constants, the hash codec, the clip shape) is in hashes.ts, so the packet code and the app shell carry
// it without the spectrogram and matcher, which load only when a podcast is scanned.
import { CLIP_DURATION_MS, MINIMUM_CLIP_DURATION_MS, SAMPLE_RATE, encodeHashes, type LandmarkClip, type LandmarkHash } from './hashes.ts';

export * from './hashes.ts';

export const FRAME_SIZE = 1024;
export const HOP_SIZE = 256;
export const MINIMUM_VOTES = 12;
export const LEAD_OVER_RIVAL = 2.5;
export const SECONDS_PER_FRAME = HOP_SIZE / SAMPLE_RATE;

const FIRST_BIN = 10;
const BIN_COUNT = 390;
const BAND_WIDTH = 65;
const TIME_NEIGHBOURHOOD = 6;
const FREQUENCY_NEIGHBOURHOOD = 12;
const PEAK_ABOVE_MEAN = 0.5;
const PAIR_LOOKAHEAD = 39;
const MINIMUM_PAIR_GAP = 2;
const MAXIMUM_PAIR_GAP = 50;
const PAIRS_PER_ANCHOR = 8;


export interface Peak {
  frame: number;
  bin: number;
}

// --- FFT -------------------------------------------------------------------------------------------------------

const window = new Float64Array(FRAME_SIZE);
const cosines = new Float64Array(FRAME_SIZE / 2);
const sines = new Float64Array(FRAME_SIZE / 2);
const reversed = new Uint32Array(FRAME_SIZE);
for (let n = 0; n < FRAME_SIZE; n++) window[n] = 0.5 - 0.5 * Math.cos((2 * Math.PI * n) / (FRAME_SIZE - 1));
for (let k = 0; k < FRAME_SIZE / 2; k++) {
  cosines[k] = Math.cos((-2 * Math.PI * k) / FRAME_SIZE);
  sines[k] = Math.sin((-2 * Math.PI * k) / FRAME_SIZE);
}
{
  let bits = 0;
  while (1 << bits < FRAME_SIZE) bits++;
  for (let i = 0; i < FRAME_SIZE; i++) {
    let value = 0;
    for (let bit = 0; bit < bits; bit++) if (i & (1 << bit)) value |= 1 << (bits - 1 - bit);
    reversed[i] = value;
  }
}

function transform(real: Float64Array, imaginary: Float64Array): void {
  for (let i = 0; i < FRAME_SIZE; i++) {
    const j = reversed[i];
    if (j > i) {
      const r = real[i];
      real[i] = real[j];
      real[j] = r;
      const m = imaginary[i];
      imaginary[i] = imaginary[j];
      imaginary[j] = m;
    }
  }
  for (let length = 2; length <= FRAME_SIZE; length <<= 1) {
    const half = length / 2;
    const step = FRAME_SIZE / length;
    for (let start = 0; start < FRAME_SIZE; start += length) {
      for (let k = 0; k < half; k++) {
        const wr = cosines[k * step];
        const wi = sines[k * step];
        const a = start + k;
        const b = a + half;
        const tr = real[b] * wr - imaginary[b] * wi;
        const ti = real[b] * wi + imaginary[b] * wr;
        real[b] = real[a] - tr;
        imaginary[b] = imaginary[a] - ti;
        real[a] += tr;
        imaginary[a] += ti;
      }
    }
  }
}

/** ln(|X| + 1e-6) of bins 10..<400 for each Hann-windowed 1,024-sample frame, 256 samples apart. */
export function logSpectrogram(samples: ArrayLike<number>): Float64Array[] {
  const frames = samples.length >= FRAME_SIZE ? Math.floor((samples.length - FRAME_SIZE) / HOP_SIZE) : 0;
  const rows: Float64Array[] = [];
  const real = new Float64Array(FRAME_SIZE);
  const imaginary = new Float64Array(FRAME_SIZE);
  for (let t = 0; t < frames; t++) {
    const start = t * HOP_SIZE;
    for (let n = 0; n < FRAME_SIZE; n++) {
      real[n] = samples[start + n] * window[n];
      imaginary[n] = 0;
    }
    transform(real, imaginary);
    const row = new Float64Array(BIN_COUNT);
    for (let j = 0; j < BIN_COUNT; j++) {
      const bin = FIRST_BIN + j;
      row[j] = Math.log(Math.sqrt(real[bin] * real[bin] + imaginary[bin] * imaginary[bin]) + 1e-6);
    }
    rows.push(row);
  }
  return rows;
}

export function peaks(samples: ArrayLike<number>): Peak[] {
  const spectrum = logSpectrogram(samples);
  const frames = spectrum.length;
  const result: Peak[] = [];
  for (let t = 0; t < frames; t++) {
    const row = spectrum[t];
    let total = 0;
    for (let j = 0; j < BIN_COUNT; j++) total += row[j];
    const mean = total / BIN_COUNT;
    const lo = Math.max(0, t - TIME_NEIGHBOURHOOD);
    const hi = Math.min(frames, t + TIME_NEIGHBOURHOOD + 1);
    for (let band = 0; band < BIN_COUNT; band += BAND_WIDTH) {
      let k = band;
      const bandEnd = Math.min(BIN_COUNT, band + BAND_WIDTH);
      for (let bin = band; bin < bandEnd; bin++) if (row[bin] > row[k]) k = bin;
      const value = row[k];
      if (!(value > mean + PEAK_ABOVE_MEAN)) continue;
      const kLo = Math.max(0, k - FREQUENCY_NEIGHBOURHOOD);
      const kHi = Math.min(BIN_COUNT, k + FREQUENCY_NEIGHBOURHOOD + 1);
      let isPeak = true;
      rows: for (let r = lo; r < hi; r++) {
        const other = spectrum[r];
        for (let bin = kLo; bin < kHi; bin++) {
          if (other[bin] > value) {
            isPeak = false;
            break rows;
          }
        }
      }
      if (isPeak) result.push({ frame: t, bin: k });
    }
  }
  return result;
}

export function hashesFromPeaks(list: Peak[]): LandmarkHash[] {
  const result: LandmarkHash[] = [];
  for (let i = 0; i < list.length; i++) {
    const anchor = list[i];
    let paired = 0;
    const end = Math.min(list.length, i + 1 + PAIR_LOOKAHEAD);
    for (let j = i + 1; j < end; j++) {
      const other = list[j];
      const gap = other.frame - anchor.frame;
      if (gap >= MINIMUM_PAIR_GAP && gap <= MAXIMUM_PAIR_GAP) {
        result.push({ key: ((anchor.bin << 15) | (other.bin << 6) | gap) >>> 0, frame: anchor.frame });
        paired++;
        if (paired === PAIRS_PER_ANCHOR) break;
      }
    }
  }
  return result;
}

export function hashes(samples: ArrayLike<number>): LandmarkHash[] {
  return hashesFromPeaks(peaks(samples));
}

// --- Matching --------------------------------------------------------------------------------------------------

export interface LandmarkMatch {
  /** Frame in the searched audio where the clip's first frame lands. */
  frame: number;
  votes: number;
  rivalVotes: number;
  queryHashes: number;
}

export type LandmarkIndex = Map<number, number[]>;

export function buildIndex(list: LandmarkHash[]): LandmarkIndex {
  const index: LandmarkIndex = new Map();
  for (const hash of list) {
    const frames = index.get(hash.key);
    if (frames) frames.push(hash.frame);
    else index.set(hash.key, [hash.frame]);
  }
  return index;
}

export const matchSeconds = (match: LandmarkMatch): number => match.frame * SECONDS_PER_FRAME;
export const isConfident = (match: LandmarkMatch): boolean =>
  match.votes >= MINIMUM_VOTES && match.votes >= LEAD_OVER_RIVAL * match.rivalVotes;

/** Where `clip` best lines up in `index`. Votes are counted in two-frame bins; ties go to the earliest bin. */
export function match(clip: LandmarkHash[], index: LandmarkIndex): LandmarkMatch | null {
  const votes = new Map<number, number>();
  for (const hash of clip) {
    const frames = index.get(hash.key);
    if (!frames) continue;
    for (const frame of frames) {
      const bin = Math.floor((frame - hash.frame) / 2);
      votes.set(bin, (votes.get(bin) ?? 0) + 1);
    }
  }
  if (votes.size === 0) return null;
  let best = Number.MAX_SAFE_INTEGER;
  let bestVotes = 0;
  for (const [bin, count] of votes) {
    if (count > bestVotes || (count === bestVotes && bin < best)) {
      best = bin;
      bestVotes = count;
    }
  }
  let rival = 0;
  for (const [bin, count] of votes) if (Math.abs(bin - best) > 3 && count > rival) rival = count;
  return { frame: best * 2, votes: bestVotes, rivalVotes: rival, queryHashes: clip.length };
}

// --- Portable form ---------------------------------------------------------------------------------------------


/** The clip of `samples` (8 kHz mono) starting at `startMs`, or null when it's too short or holds no hashes. */
export function makeClip(samples: ArrayLike<number>, startMs: number): LandmarkClip | null {
  const durationMs = Math.floor((samples.length * 1000) / SAMPLE_RATE);
  if (durationMs < MINIMUM_CLIP_DURATION_MS) return null;
  const list = hashes(samples);
  if (list.length === 0) return null;
  return { clipStartMs: startMs, clipEndMs: startMs + durationMs, hashes: encodeHashes(list) };
}
