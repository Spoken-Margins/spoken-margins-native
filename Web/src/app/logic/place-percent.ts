// Where an article-text Margin with a rough place lands on the audio that plays the article (#4421). Only a share link
// plays such an article, so this loads with the share-link page, outside the offline shell (#6873).
import type { Episode, Margin, PercentMargin } from '../../shared/model.ts';
import { sameMargin } from './import.ts';

/** How near the end a Margin placed by percent may sit: a Margin on the very last moment would never be reached. */
const END_ROOM_SECONDS = 1;

/**
 * Places a friend's article-text Margins on the audio that plays the article. The app's own Timeline puts a shared
 * Margin it can't match at the sender's rough percent of its copy; this does the same on the audio's length, since the
 * browser has no map from the article's words to the voice (#4421). `episode` is the one the audio belongs to, with its
 * own `durationSeconds`: the length of the audio itself, never the sender's narration. A Margin already here (the same
 * words at the same moment) is left out. With no usable length nothing can be placed.
 */
export function placeByPercent(
  pending: readonly PercentMargin[],
  episode: Pick<Episode, 'id' | 'title' | 'durationSeconds'>,
  existing: readonly Margin[] = [],
): Margin[] {
  const length = episode.durationSeconds;
  if (length === undefined || !Number.isFinite(length) || length <= 0) return [];
  const last = Math.max(0, length - END_ROOM_SECONDS);
  const placed = pending.map(({ margin, percent }) => ({
    ...margin,
    episodeId: episode.id,
    atSeconds: Math.min(last, Math.max(0, (Math.min(100, Math.max(0, percent)) / 100) * length)),
  }));
  return placed.filter((m) => !existing.some((e) => sameMargin(e, m, episode.title))).sort((a, b) => a.atSeconds - b.atSeconds);
}
