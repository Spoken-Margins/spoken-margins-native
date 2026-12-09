// Where a friend's podcast Margins sit in the copy this listener plays (#6017). The player runs the placer
// (shared/landmark/placer.ts) on the pinned copy; what it finds is kept in memory and laid over the stored Margins, so
// every reader of a Margin's time (Autoplay's crossing, the Margins list's starts, the arrival countdown) uses the placed
// time without knowing about placement. A placed Margin keeps the sender's time in `senderAtSeconds`, and
// `withoutPlacement` puts it back before a Margin is stored or written into a packet. Plain TypeScript with no DOM.
import { decodeHashes } from '../../shared/landmark/fingerprint.ts';
import type { PlacementOutcome, PlacementRequest } from '../../shared/landmark/placer.ts';
import type { Margin } from '../../shared/model.ts';

/** The placer's requests for the friend's Margins on this episode that carry landmark clips. */
export function placementRequests(margins: readonly Margin[]): PlacementRequest[] {
  const requests: PlacementRequest[] = [];
  for (const margin of margins) {
    if (!margin.author || !margin.landmark) continue;
    const hashes = decodeHashes(margin.landmark.clip.hashes);
    if (!hashes || hashes.length === 0) continue;
    const { after } = margin.landmark;
    const afterHashes = after ? decodeHashes(after.hashes) : null;
    if (after && (!afterHashes || afterHashes.length === 0)) continue;
    const senderSeconds = margin.senderAtSeconds ?? margin.atSeconds;
    requests.push({
      marginId: margin.id,
      senderMediaTimeMs: Math.round(senderSeconds * 1000),
      clipStartMs: margin.landmark.clip.clipStartMs,
      clipEndMs: margin.landmark.clip.clipEndMs,
      hashes,
      ...(after && afterHashes && { after: { clipStartMs: after.clipStartMs, clipEndMs: after.clipEndMs, hashes: afterHashes } }),
    });
  }
  return requests;
}

/** Margin id to its placed time in seconds, for the placed outcomes only. */
export function placedTimes(outcomes: ReadonlyMap<string, PlacementOutcome>): Map<string, number> {
  const placed = new Map<string, number>();
  for (const [id, outcome] of outcomes) if (outcome.kind === 'placed') placed.set(id, outcome.listenerMediaTimeMs / 1000);
  return placed;
}

/**
 * The Margins as this copy has them: each friend's Margin in `placed` at its placed time, with the sender's time kept in
 * `senderAtSeconds`. Returns the same array when nothing changes, so a render that places nothing keeps its identity.
 */
export function withPlacedTimes(margins: Margin[], placed: ReadonlyMap<string, number>): Margin[] {
  if (placed.size === 0) return margins;
  let changed = false;
  const result = margins.map((margin) => {
    const seconds = margin.author ? placed.get(margin.id) : undefined;
    if (seconds === undefined || !Number.isFinite(seconds)) return margin;
    changed = true;
    return { ...margin, atSeconds: seconds, senderAtSeconds: margin.senderAtSeconds ?? margin.atSeconds };
  });
  return changed ? result : margins;
}

/** The Margin as it is kept: with the sender's own time, never the placed one. */
export function withoutPlacement(margin: Margin): Margin {
  if (margin.senderAtSeconds === undefined) return margin;
  const { senderAtSeconds, ...rest } = margin;
  return { ...rest, atSeconds: senderAtSeconds };
}

/** Whether the Margin is placed on this copy: its time was found in the listener's own audio, not taken on trust. */
export const isPlaced = (margin: Margin): boolean => margin.senderAtSeconds !== undefined;

/**
 * A rewrite of a Margin built from an older copy (its words, its reply link) keeps the landmark clips recorded on it
 * since, like the star (`keepingStar`). A rewrite that carries clips of its own keeps those.
 */
export function keepingLandmark(margin: Margin, stored: Margin | undefined): Margin {
  if (margin.landmark || !stored?.landmark || stored.atSeconds !== margin.atSeconds) return margin;
  return { ...margin, landmark: stored.landmark };
}
