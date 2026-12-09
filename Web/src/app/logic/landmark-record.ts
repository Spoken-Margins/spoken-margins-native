// Records the landmark clips of the listener's own podcast Margin (#6017): the 8 seconds before it and the 8 after, in
// the exact copy they heard, fingerprinted from two small byte ranges of that copy, never the whole episode. The friend's
// player looks for them in its own copy (shared/landmark/placer.ts) and plays the Margin where they are found.
// Plain TypeScript with no DOM: `fetch` and `decode` are passed in, so the tests run under Node.
import { CLIP_DURATION_MS, MINIMUM_CLIP_DURATION_MS, SAMPLE_RATE, makeClip } from '../../shared/landmark/fingerprint.ts';
import { byteAtSeconds, firstFrame, parseLayout, secondsAtByte, type MP3Layout } from '../../shared/landmark/mp3-layout.ts';
import { PREFIX_BYTES, type Decode, type Fetch } from '../../shared/landmark/placer.ts';
import type { MarginLandmark } from '../../shared/model.ts';

/** The most bytes one Margin's recording may fetch. */
export const RECORD_BYTE_BUDGET = 2 * 1024 * 1024;
/** Extra seconds fetched on each side, for the frame sync and the decoder's start-up. */
const GUARD_SECONDS = 1;

/**
 * The landmark clips of a Margin at `atSeconds` in the copy of `totalBytes` bytes that `fetch` reads, or null when the
 * copy can't give them: too near the start (under 3 seconds of audio before it), not a constant-bitrate MP3, a fetch or
 * decode that fails, or more than the budget. Never throws.
 */
export async function recordLandmark(
  atSeconds: number,
  options: { totalBytes: number; fetch: Fetch; decode: Decode; byteBudget?: number },
): Promise<MarginLandmark | null> {
  const { totalBytes, fetch, decode } = options;
  const budget = options.byteBudget ?? RECORD_BYTE_BUDGET;
  const clipSeconds = CLIP_DURATION_MS / 1000;
  const minimumSeconds = MINIMUM_CLIP_DURATION_MS / 1000;
  if (!Number.isFinite(atSeconds) || atSeconds < minimumSeconds || !(totalBytes > PREFIX_BYTES)) return null;
  try {
    let spent = 0;
    const read = async (start: number, end: number): Promise<Uint8Array> => {
      spent += end - start;
      if (spent > budget) throw new Error('budget');
      return fetch(start, end);
    };
    let layout: MP3Layout | null = null;
    let prefixLength = PREFIX_BYTES;
    for (let attempt = 0; attempt < 2 && !layout; attempt++) {
      const parsed = parseLayout(await read(0, Math.min(totalBytes, prefixLength)));
      if (parsed.kind === 'layout') layout = parsed.layout;
      else if (parsed.kind === 'needsPrefix') prefixLength = parsed.length;
      else return null;
    }
    if (!layout) return null;

    const from = Math.max(layout.audioStart, byteAtSeconds(layout, atSeconds - clipSeconds - GUARD_SECONDS));
    const to = Math.min(totalBytes, byteAtSeconds(layout, atSeconds + clipSeconds + GUARD_SECONDS));
    if (to <= from) return null;
    const bytes = await read(from, to);
    const first = firstFrame(bytes, 0);
    if (!first) return null;
    const sliceStart = secondsAtByte(layout, from + first.offset);
    const samples = await decode(bytes.subarray(first.offset));
    const index = (seconds: number): number => Math.max(0, Math.min(samples.length, Math.round((seconds - sliceStart) * SAMPLE_RATE)));

    // The before clip ends at the Margin; it starts 8 seconds earlier, or where the decoded slice starts.
    const beforeStart = Math.max(0, atSeconds - clipSeconds, sliceStart);
    const endIndex = index(atSeconds);
    const startIndex = index(beforeStart);
    if (endIndex - startIndex < MINIMUM_CLIP_DURATION_MS * SAMPLE_RATE / 1000) return null;
    const startMs = Math.round((sliceStart + startIndex / SAMPLE_RATE) * 1000);
    const clip = makeClip(samples.subarray(startIndex, endIndex), startMs);
    if (!clip) return null;

    // The after clip starts at the Margin and runs 8 seconds, or to the copy's end; under 3 seconds it is left out.
    const afterEnd = Math.min(samples.length, endIndex + clipSeconds * SAMPLE_RATE);
    const after = afterEnd - endIndex >= MINIMUM_CLIP_DURATION_MS * SAMPLE_RATE / 1000
      ? makeClip(samples.subarray(endIndex, afterEnd), Math.round((sliceStart + endIndex / SAMPLE_RATE) * 1000))
      : null;
    return after ? { clip, after } : { clip };
  } catch {
    return null;
  }
}
