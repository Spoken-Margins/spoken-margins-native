// What the share-link page says and does about the listener's own place in an episode (#3798). Only that page asks, so
// this loads with it, outside the offline shell (#6873).
import { formatClock } from '../../shared/clock.ts';
import type { Episode, PlaybackPosition } from '../../shared/model.ts';
import type { PacketRead } from '../ports.ts';
import { leading, possessive } from './arrival.ts';
import { findEpisode } from './import.ts';
import { listenState } from './library.ts';

/**
 * Where Play starts: the listener's own saved place in this episode, when they have started it (the Library row says
 * "Resume at" for the same place), else the beginning (#3798). `undefined` means the beginning. A finished episode
 * starts over, as the Library's own play does.
 */
export function arrivalResumeAt(
  read: PacketRead,
  episodes: readonly Episode[],
  positions: readonly PlaybackPosition[],
): number | undefined {
  const own = findEpisode(read, episodes);
  if (!own) return undefined;
  const position = positions.find((p) => p.episodeId === own.id);
  return listenState(own, position) === 'started' ? position?.seconds : undefined;
}

/** The line under the Play button, saying what Play does: one place, the same one Play then goes to. */
export const playHint = (who: string, resumeAt?: number): string =>
  `${resumeAt === undefined ? 'Starts at the beginning.' : `Picks up at ${formatClock(resumeAt)}.`} ${leading(possessive(who))} Margins play when the episode reaches them.`;
