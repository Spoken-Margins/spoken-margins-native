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
// - A Margin with no usable time in this copy plays after the others, when the episode ends, as in the app
//   (SharedMarginPrompts.plan, `.afterOthers`, #3789, #4347): one before 0, or past the end of a copy whose length is
//   known (a copy a few seconds shorter for its ads). It has no moment to cross. Every other Margin keeps its own
//   moment; the end of the episode crosses whatever is left up to and including the end (`CrossingClock.ended`),
//   because the browser's last time update while playing comes before the end and the one at the end arrives paused.
// - The listener's own Margin made since the last time update, unless a seek came between, is not crossed: Record saves
//   its Margin at the playhead and pauses there, so the first update after Play would otherwise fire it. A friend's
//   Margin that appears mid-play (placed once the audio's length is known, imported) still fires on its moment.
import type { Margin } from '../../shared/model.ts';
import { formatClock } from '../../shared/clock.ts';

/** The most media time one time update may cover and still count as playing (browsers send about four a second). */
export const MAX_PLAYING_STEP_SECONDS = 3;

/**
 * The copy's length the rule below reads: the browser's length, but never less than where playback has got (a first
 * length for an MP3 can be a short estimate, and a place playback reached is inside the copy). Undefined when unknown.
 */
export function copyLength(duration: number | undefined, playedTo?: number): number | undefined {
  if (duration === undefined || !Number.isFinite(duration) || duration <= 0) return undefined;
  return playedTo !== undefined && Number.isFinite(playedTo) ? Math.max(duration, playedTo) : duration;
}

/**
 * Whether a Margin plays after the others, when the episode ends (the app's `.afterOthers`, SharedMarginPrompts.swift
 * `plan`): a friend's Margin with no usable time, a time before 0, or one past the end of a copy `length` seconds long
 * (`copyLength`). A Margin exactly at the end keeps its time. As in the app, only a friend's Margin: the listener's own
 * are made at the playhead of this copy, and the app never plays its own Margins after the others.
 */
export function playsAfterOthers(margin: Pick<Margin, 'atSeconds' | 'author'>, length: number | undefined): boolean {
  if (!firesByItself(margin)) return false;
  if (!Number.isFinite(margin.atSeconds) || margin.atSeconds < 0) return true;
  return length !== undefined && margin.atSeconds > length;
}

/** The row words for such a Margin, the app's own (SharedMarginPlacementWording.playsAfterOthers). */
export const AFTER_OTHERS_WORDS = 'Plays after the others';

/** The row's start for such a Margin: it plays where the listener is, so nothing jumps. */
export const AFTER_OTHERS_START = 'Play this Margin';

/** Where a Margin sits, in words: its clock time, or "Plays after the others". The one place every screen asks. */
export function marginClock(margin: Pick<Margin, 'atSeconds' | 'author'>, length: number | undefined): string {
  return playsAfterOthers(margin, length) ? AFTER_OTHERS_WORDS : formatClock(margin.atSeconds);
}

/** The same, inside a line after a name ("Sam plays after the others: …", "Sam 12:34: …"). */
export function inlineMarginClock(margin: Pick<Margin, 'atSeconds' | 'author'>, length: number | undefined): string {
  return playsAfterOthers(margin, length) ? AFTER_OTHERS_WORDS.toLowerCase() : formatClock(margin.atSeconds);
}

/** How near a known length the episode must be for its `ended` to count as the end (the app's 100%, ItemFinishedRule). */
export const END_SLACK_SECONDS = 1;

/** A length reported at the end this much of the longest one known is a corrected estimate, not a cut-off download. */
export const CORRECTED_LENGTH_SHARE = 0.9;

/**
 * Whether an `ended` is the episode's real end, which plays the Margins after the others: the episode was playing, and
 * it stopped within a second of the longest length this load has known. Or within a second of the length the browser
 * reports now, when that is only a little shorter (an estimate corrected downwards). A download cut off at 20:00 of
 * 60:00 fires `ended` too, as can a seek onto the end while paused (reopening a finished episode); neither is the end.
 */
export function isRealEnd(end: { at: number; longest: number | undefined; duration?: number; wasPlaying: boolean }): boolean {
  if (!end.wasPlaying || !Number.isFinite(end.at)) return false;
  const longest = copyLength(end.longest);
  if (longest === undefined) return false;
  if (end.at >= longest - END_SLACK_SECONDS) return true;
  const now = copyLength(end.duration);
  return now !== undefined && now >= longest * CORRECTED_LENGTH_SHARE && end.at >= now - END_SLACK_SECONDS;
}

/** The Margins that play after the others, in the order they were left (the app gives them one position, `.max`). */
function afterOthers(margins: readonly Margin[], length: number | undefined): Margin[] {
  return margins.filter((m) => playsAfterOthers(m, length));
}

/**
 * Where a move the page was asked to make lands on a copy `length` seconds long (#6556). A move into the last second or
 * past the end (a shared time on a copy a few seconds shorter for its ads) would leave nothing to play, and the Margin
 * there would never be reached: it lands `leadIn` seconds before the end, so the ending plays and the Margin follows.
 * With no known length, the asked place stands.
 */
export function landingWithin(at: number, length: number | undefined, leadIn: number): number {
  const copy = copyLength(length);
  if (copy === undefined || !(at >= copy - END_SLACK_SECONDS)) return at;
  return Math.max(0, copy - leadIn);
}

/** True for a Margin that fires by itself during playback. */
export function firesByItself(margin: Pick<Margin, 'author'>): boolean {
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
  /** The browser's length now, when known: a friend's Margin past it plays after the others, not here (`playsAfterOthers`). */
  duration?: number,
): Margin[] {
  if (previous === undefined || !Number.isFinite(previous) || !Number.isFinite(now)) return [];
  const step = now - previous;
  if (step <= 0 || step > MAX_PLAYING_STEP_SECONDS) return [];
  return margins
    .filter((m) => counts(m) && !playsAfterOthers(m, copyLength(duration, now)) && m.atSeconds >= previous && m.atSeconds < now)
    .sort((a, b) => a.atSeconds - b.atSeconds);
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

  /**
   * The episode really ended (`isRealEnd`) at `end` seconds: the Margins playback crossed on its way there (from the last
   * update up to and including the end, which no time update while playing reaches), then those that play after the
   * others (#4347), in the order they were left. A jump to the end crosses nothing on the way, as any skip, but the end
   * is still reached, so those after the others play. `length` is the copy's length (`copyLength`), `end` by default.
   */
  ended(margins: readonly Margin[], end: number, counts: (margin: Margin) => boolean = firesByItself, length: number = end): Margin[] {
    const last = this.last;
    const known = this.known;
    const candidates = known ? margins.filter((m) => known.has(m.id) || firesByItself(m)) : margins;
    const copy = copyLength(length, end);
    const step = last === undefined || !Number.isFinite(end) ? Infinity : end - last;
    const crossed =
      last !== undefined && step >= 0 && step <= MAX_PLAYING_STEP_SECONDS
        ? candidates
            .filter((m) => counts(m) && !playsAfterOthers(m, copy) && m.atSeconds >= last && m.atSeconds <= end)
            .sort((a, b) => a.atSeconds - b.atSeconds)
        : [];
    if (Number.isFinite(end)) this.last = end;
    return [...crossed, ...afterOthers(candidates.filter(counts), copy)];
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

  /** Whether a friend's Margin whose moment playback just crossed plays again because the listener went back over it. */
  replays(margin: Margin): boolean {
    if (!firesByItself(margin) || this.replayed.has(margin.id)) return false;
    return this.windows.some((w) => margin.atSeconds <= w.to && wentOver(margin.atSeconds, w.from));
  }

  /** The Margin played again: it waits for the next going back before it may replay. */
  played(margin: Margin): void {
    this.replayed.set(margin.id, margin.atSeconds);
  }
}
