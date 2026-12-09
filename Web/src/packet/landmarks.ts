// The packet's optional landmark fingerprint part (#6017), read and written as the app does
// (Packages/SessionKit/Sources/SessionKit/LandmarkFingerprintArtifact.swift). The reader is lenient: a part it can't use
// is skipped, never a reason to refuse the friend's Margins; within it, an entry out of bounds is dropped whole.
import { ALGORITHM, MINIMUM_CLIP_DURATION_MS, decodeHashes, type LandmarkClip } from '../shared/landmark/fingerprint.ts';
import type { MarginLandmark } from '../shared/model.ts';
import { LANDMARK_FINGERPRINTS_ID, LANDMARK_FINGERPRINTS_VERSION } from './format.ts';

export const MAXIMUM_MARGINS = 500;
export const MAXIMUM_HASHES_PER_CLIP = 4000;
export const MAXIMUM_CLIP_DURATION_MS = 30_000;

export interface LandmarkEntry {
  packageScopedId: string;
  clip: LandmarkClip;
  after?: LandmarkClip;
}

/** The part's JSON body for these entries, in the app's field order. */
export function landmarkArtifact(entries: readonly LandmarkEntry[]): unknown {
  return {
    id: LANDMARK_FINGERPRINTS_ID,
    schemaVersion: LANDMARK_FINGERPRINTS_VERSION,
    algorithm: ALGORITHM,
    margins: entries.map((e) => ({
      packageScopedId: e.packageScopedId,
      clip: clipJSON(e.clip),
      ...(e.after && { after: clipJSON(e.after) }),
    })),
  };
}

const clipJSON = (clip: LandmarkClip): LandmarkClip => ({ clipStartMs: clip.clipStartMs, clipEndMs: clip.clipEndMs, hashes: clip.hashes });

const isInteger = (value: unknown): value is number => typeof value === 'number' && Number.isSafeInteger(value);

/** Whether the value has a clip's shape (Swift's `Codable` would decode it): two integers and a string. */
function isClipShape(value: unknown): value is LandmarkClip {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false;
  const { clipStartMs, clipEndMs, hashes } = value as Record<string, unknown>;
  return isInteger(clipStartMs) && isInteger(clipEndMs) && typeof hashes === 'string';
}

/** Whether the value has an entry's shape; `after` may be absent or null. */
function isEntryShape(value: unknown): value is { packageScopedId: string; clip: LandmarkClip; after?: LandmarkClip | null } {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false;
  const { packageScopedId, clip, after } = value as Record<string, unknown>;
  return typeof packageScopedId === 'string' && isClipShape(clip) && (after == null || isClipShape(after));
}

/** Whether a clip is in bounds (Swift `isUsable`). */
export function isUsableClip(clip: LandmarkClip): boolean {
  const duration = clip.clipEndMs - clip.clipStartMs;
  if (clip.clipStartMs < 0 || duration < MINIMUM_CLIP_DURATION_MS || duration > MAXIMUM_CLIP_DURATION_MS) return false;
  const decoded = decodeHashes(clip.hashes);
  return !!decoded && decoded.length > 0 && decoded.length <= MAXIMUM_HASHES_PER_CLIP;
}

/**
 * Package-scoped Margin id to its clips, for the entries a reader may use (Swift `usableEntries`): the known algorithm,
 * at most 500 entries, each clip in bounds (an entry whose after clip is not is dropped whole), the first usable entry
 * per Margin. A body the app couldn't decode at all (a wrong shape anywhere) gives an empty map, as the app skips it.
 */
export function usableLandmarks(value: unknown): Map<string, MarginLandmark> {
  const result = new Map<string, MarginLandmark>();
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return result;
  const body = value as Record<string, unknown>;
  if (typeof body.id !== 'string' || typeof body.schemaVersion !== 'string') return result;
  if (body.algorithm !== ALGORITHM || !Array.isArray(body.margins) || body.margins.length > MAXIMUM_MARGINS) return result;
  if (!body.margins.every(isEntryShape)) return result;
  for (const entry of body.margins as Array<{ packageScopedId: string; clip: LandmarkClip; after?: LandmarkClip | null }>) {
    if (result.has(entry.packageScopedId)) continue;
    if (!isUsableClip(entry.clip) || (entry.after != null && !isUsableClip(entry.after))) continue;
    result.set(entry.packageScopedId, entry.after != null
      ? { clip: clipJSON(entry.clip), after: clipJSON(entry.after) }
      : { clip: clipJSON(entry.clip) });
  }
  return result;
}
