// When a received Margin fires during episode playback (#3058). Plain TypeScript with no DOM, so `npm run test:web`
// covers it. The player feeds a `CrossingClock` its audio element's events, and asks it on every time update while
// the episode plays.
//
// The rules, after the iPhone app:
// - Only a friend's Margin fires by itself (it has an `author`). The listener's own Margins wait for a tap.
// - A Margin fires when playback crosses its moment: the previous time is at or before it and the new time is past
//   it. Starting to play exactly on a Margin (the "Play from the first Margin" landing) therefore plays it: after a
//   seek the previous time is the point it landed on, so the Margin plays even when the first update after the seek
//   is already past it, as on a slow machine (#3254).
// - Skipping forward past one does not fire it: a step bigger than normal playback can make is a jump, not a crossing.
// - Seeking back and playing over a Margin again fires it again: the listener rewound to hear it. Time that merely
//   runs on after the Margin has played never does, since the previous time is already past it.
// - The web model keeps no "approximate" flag on a Margin (a percent-placed one is stored at its estimated second),
//   so every Margin fires at its stored moment.
// - A Margin at or past the end of this copy (the sender's closing Margin on their last second, a copy a few seconds
//   shorter for its ads) is reached one second before the end, as a Margin placed by percent is (import.ts). The
//   browser's last time update while playing comes before the end, and the one at the end arrives paused, so a Margin
//   there was never crossed and never played. One before the start is reached at 0. The copy's length is read on each
//   update, so a length that changes after load counts; with no known length nothing is moved.
// - The listener's own Margin made since the last time update, unless a seek came between, is not crossed: Record saves
//   its Margin at the playhead and pauses there, so the first update after Play would otherwise fire it. A friend's
//   Margin that appears mid-play (placed once the audio's length is known, imported) still fires on its moment.
import type { Margin } from '../../shared/model.ts';

/** The most media time one time update may cover and still count as playing (browsers send about four a second). */
export const MAX_PLAYING_STEP_SECONDS = 3;

/** How far before the end of the copy a Margin at or past its end is reached. */
export const END_ROOM_SECONDS = 1;

/**
 * Where playback reaches a Margin at `atSeconds` on a copy `duration` seconds long: its own moment, but no earlier than
 * 0 and no later than one second before the end. An unknown or endless length moves nothing past the start.
 */
export function reachableMoment(atSeconds: number, duration: number | undefined): number {
  if (!Number.isFinite(atSeconds)) return atSeconds;
  const from0 = Math.max(0, atSeconds);
  if (duration === undefined || !Number.isFinite(duration) || duration <= 0) return from0;
  return Math.min(from0, Math.max(0, duration - END_ROOM_SECONDS));
}

/** True for a Margin that fires by itself during playback. */
export function firesByItself(margin: Margin): boolean {
  return margin.author !== undefined && margin.author !== '';
}

/**
 * The Margins whose moment playback just crossed, in the order they come, going from `previous` to `now` seconds.
 * Undefined `previous` means nothing to compare with: nothing fires.
 */
export function dueMargins(
  margins: readonly Margin[],
  previous: number | undefined,
  now: number,
  /** Which Margins count. The Margins tab's Autoplay (part of #3216) passes every Margin and decides itself what plays. */
  counts: (margin: Margin) => boolean = firesByItself,
  /** The copy's length now, when known: a Margin at or past its end is reached just before it (`reachableMoment`). */
  duration?: number,
): Margin[] {
  if (previous === undefined || !Number.isFinite(previous) || !Number.isFinite(now)) return [];
  const step = now - previous;
  if (step <= 0 || step > MAX_PLAYING_STEP_SECONDS) return [];
  return margins
    .map((m) => ({ m, at: reachableMoment(m.atSeconds, duration) }))
    .filter(({ m, at }) => counts(m) && at >= previous && at < now)
    .sort((a, b) => a.at - b.at || a.m.atSeconds - b.m.atSeconds)
    .map(({ m }) => m);
}

/** Where playback last was, from the audio element's events, so each time update can tell which Margins it crossed. */
export class CrossingClock {
  private last: number | undefined;
  // The Margins there at the last time update; undefined after a load or a seek, when every Margin counts (see above).
  private known: Set<string> | undefined;

  /** A new episode is loading: nothing to compare with until it plays. */
  reset(): void {
    this.last = undefined;
    this.known = undefined;
  }

  /** Where playback last was: the last time update, the start of play, or where the last seek landed. */
  get position(): number | undefined {
    return this.last;
  }

  /** A seek began, landing at `at` (the audio element's currentTime while seeking). */
  seeking(at: number): void {
    this.last = at;
    this.known = undefined;
  }

  /**
   * Playback started or resumed at `at`. A seek or an earlier update already said where it was, and overwriting that
   * would skip a Margin the clock passed before this event arrived.
   */
  playing(at: number): void {
    this.last ??= at;
  }

  /** A time update while playing: the Margins crossed since the last one. */
  update(margins: readonly Margin[], now: number, counts?: (margin: Margin) => boolean, duration?: number): Margin[] {
    const known = this.known;
    const due = dueMargins(known ? margins.filter((m) => known.has(m.id) || firesByItself(m)) : margins, this.last, now, counts, duration);
    this.last = now;
    this.known = new Set(margins.map((m) => m.id));
    return due;
  }
}

/**
 * A friend's Margin the listener went back over plays again, even once heard (#5688). Under Autoplay's Unheard a heard
 * Margin only gets a tone, so a friend who replayed the episode (Play after it ended, the 15-second back, the scrubber,
 * or opening a finished episode, which starts it again) heard none of the sender's Margins a second time, and said they
 * had disappeared. Going back is the listener asking to hear that stretch again, Margins included. Off still plays only
 * tones, the listener's own Margins still wait for a tap, and each Margin plays once per going back.
 */
/**
 * Whether a Margin at `at` sits inside a going back that landed at `landing`: at or after where it landed. A move that
 * lands exactly on a friend's Margin (a timeline tick, a Margin tapped in the list) is the listener asking to hear it, so
 * it counts, a Margin at 0:00 included.
 *
 * Reply once moved to the answered Margin's own moment, and a guess here (a landing up to half a second short of a
 * Margin was taken for Reply) kept that Margin quiet, but not at 0:00, where it can't be told from a start again
 * (#5714). Since #5802 Reply pauses where the listener is and never moves, so it goes back over nothing and needs no
 * guess here; a tick or a list tap that lands on a Margin now plays it.
 */
function wentOver(at: number, landing: number): boolean {
  return at >= landing;
}

export class GoingBack {
  private windows: Array<{ from: number; to: number }> = [];
  private replayed = new Map<string, number>();

  /** A new episode, or the same one loaded again: nothing has been gone back over yet. */
  clear(): void {
    this.windows = [];
    this.replayed.clear();
  }

  /** Playback moved from `from` back to `to`. Moving forward, or with no known `from`, is not going back. */
  wentBack(from: number | undefined, to: number): void {
    if (from === undefined || !Number.isFinite(from) || !Number.isFinite(to) || to >= from) return;
    this.windows.push({ from: to, to: from });
    // A Margin replayed after an earlier going back may play again after this one.
    for (const [id, at] of this.replayed) if (at <= from && wentOver(at, to)) this.replayed.delete(id);
  }

  /**
   * Whether a friend's Margin whose moment playback just crossed plays again because the listener went back over it.
   * `duration` is the copy's length, so a Margin past its end counts where playback reaches it (`reachableMoment`).
   */
  replays(margin: Margin, duration?: number): boolean {
    if (!firesByItself(margin) || this.replayed.has(margin.id)) return false;
    const at = reachableMoment(margin.atSeconds, duration);
    return this.windows.some((w) => at <= w.to && wentOver(at, w.from));
  }

  /** The Margin played again: it waits for the next going back before it may replay. */
  played(margin: Margin, duration?: number): void {
    this.replayed.set(margin.id, reachableMoment(margin.atSeconds, duration));
  }
}
