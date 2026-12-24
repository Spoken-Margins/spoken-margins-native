// "Margins off for this listen" (#5689): the web twin of SessionKit's `QuietListen`. The listener takes an episode in on
// its own ("Episode first, Margins later" on the arrival, or the Next Margin pill's bubble), then hears the Margins on a
// second listen ("Skip to Sam's Margins"). Plain TypeScript with no DOM: quiet-listen.test.ts runs it under
// `npm run test:web`.
//
// The rule (design for #5689, "Off for this listen: the rule"):
// - Per episode, never global, never in a Margin, a packet or a backup: the web store's setting `quietEpisodeIds`, an
//   episode id to the time quiet started. An older copy of the web app ignores the setting.
// - While quiet, playback crossing a Margin plays nothing and sounds no tone (`crossing`), the countdown cards and the
//   Margins tab's landing stay away, and nothing is marked heard (nothing was heard).
// - It ends on the pill, on any start the listener asks for (a row's start, Next Margin, "Skip to …"), and when the
//   episode reaches its end. Seeking and scrubbing don't end it. It also lapses 14 days after it started, so a half-heard
//   episode never stays quiet for good.
// - The Autoplay menu stays the standing preference; quiet sits above it and clears itself.
import type { Margin } from '../../shared/model.ts';
import { leading, marginsSeconds, possessive, stopsPlayback } from './arrival.ts';
import { LEAD_IN_MS, playQueue, threads, type Autoplay, type Row } from './margins-control-center.ts';
import { senderNameOrNone } from './reply-words.ts';

/** How long quiet lasts untouched: 14 days from its start (builder answer 1). */
export const QUIET_LASTS_MS = 14 * 24 * 60 * 60 * 1000;

/** Episode id to the time (ms since 1970) quiet started for it. */
export type QuietEpisodes = Readonly<Record<string, number>>;

/** The part of the web store's settings this reads. */
export interface QuietSettings {
  readonly quietEpisodeIds: QuietEpisodes;
}

const live = (startedAt: number | undefined, now: number): boolean =>
  typeof startedAt === 'number' && Number.isFinite(startedAt) && now - startedAt < QUIET_LASTS_MS;

/** The arrival's third start (#5689): "Episode" on the episode preview and the Play card, "Article" on the article card. */
export const QUIET_START = Object.freeze({ episode: 'Episode first, Margins later', article: 'Article first, Margins later' });

/** Its spoken name: the words shown, then what they mean. "Episode first, Margins later. Sam’s Margins stay quiet for this listen." */
export function quietStartSpoken(who: string, noun: keyof typeof QUIET_START = 'episode'): string {
  return `${QUIET_START[noun]}. ${leading(possessive(who))} Margins stay quiet for this listen.`;
}

/** Whether the Margins of `episodeId` are off for this listen at `now`. False once 14 days have passed since it started. */
export function isQuiet(settings: QuietSettings, episodeId: string | undefined, now: number): boolean {
  if (episodeId === undefined || !Object.hasOwn(settings.quietEpisodeIds, episodeId)) return false;
  return live(settings.quietEpisodeIds[episodeId], now);
}

/** Quiet starts for `episodeId` now. Lapsed entries are dropped on the way, so the setting never grows. */
export function start(quiet: QuietEpisodes, episodeId: string, now: number): QuietEpisodes {
  const kept = Object.entries(quiet).filter(([id, at]) => id !== episodeId && live(at, now));
  return Object.freeze(Object.fromEntries([...kept, [episodeId, now]]));
}

/** Quiet ends for `episodeId`. The same object back when it wasn't quiet, so a caller can skip the write. */
export function end(quiet: QuietEpisodes, episodeId: string): QuietEpisodes {
  if (!Object.hasOwn(quiet, episodeId)) return quiet;
  return Object.freeze(Object.fromEntries(Object.entries(quiet).filter(([id]) => id !== episodeId)));
}

/**
 * What one time update does with the Margins it crossed (the gate beside `arrival(...)` in player.tsx).
 * `started`: the Margins the listener asked to hear that playback just reached; they always play, quiet or not.
 * `due`: the Margins whose moment playback just crossed by itself. `plays`: whether Autoplay plays one (`arrival`).
 * While quiet, crossed Margins fire nothing and sound no tone. Otherwise the ones Autoplay plays fire, and a tone marks
 * the moment when nothing fires.
 */
export function crossing<T>(input: { quiet: boolean; started: readonly T[]; due: readonly T[]; plays: (margin: T) => boolean }): { fire: T[]; tone: boolean } {
  const automatic = input.quiet ? [] : input.due.filter(input.plays);
  const fire = [...input.started, ...automatic];
  return { fire, tone: fire.length === 0 && !input.quiet && input.due.length > 0 };
}

// ---------- The second listen: "Skip to Sam's Margins · 2 min" (the pill's third state) ----------

export interface SecondListen {
  /** "Sam’s", "your" or "the": whose Margins the skip hears. */
  readonly whose: string;
  readonly minutes: number;
  /** The pill's words: "Skip to Sam’s Margins · 2 min". */
  readonly label: string;
  /** Where the tap moves to, and the start it hands the player. */
  readonly seekToMs: number;
  readonly atMs: number;
  readonly queue: readonly string[];
  /** Margins with no time in this copy: they play where the listener is, and nothing moves. */
  readonly here?: true;
}

/**
 * The second listen, when one can start (builder answer 4): unheard friends' Margins win, from the lead-in of the first
 * thread holding one (the arrival's "Start with unheard Margins"); with none unheard, the listener's own Margins, else
 * the heard friends', from the first such thread's root. Null when none of that set can start: a Margin with no time,
 * or a written one the sender asked not to be read aloud (silent), doesn't count. `rows` are the episode's rows
 * (marginRows), `margins` the same episode's Margins. Margins already heard (the listener's own, the heard friends')
 * wait for `reachedEnd`: mid-listen, with nothing ahead, they all sit behind the playhead and would only send the
 * listener back (#5794). Unheard friends' Margins show past the last Margin too, as the app's pill does.
 */
export function secondListen(rows: readonly Row[], margins: readonly Margin[], autoplay: Autoplay, reachedEnd: boolean): SecondListen | null {
  const byId = new Map(margins.map((m) => [m.id, m]));
  const startable = (row: Row) => {
    const margin = byId.get(row.id);
    return row.timeMs !== null && row.startHereMs !== null && margin !== undefined && stopsPlayback(margin);
  };
  const unheard = rows.filter((r) => r.hearing === 'unheard' && startable(r));
  if (unheard.length > 0) {
    const senders = new Set(unheard.map((r) => senderNameOrNone(r.sender)));
    const named = senders.size === 1 ? [...senders][0] : undefined;
    const whose = named !== undefined ? `${named}’s` : 'the';
    // The arrival's "Start with unheard Margins": the lead-in of the first thread holding one, its first unheard Margin.
    const thread = threads(rows).find((t) => t[0].startHereMs !== null && t[0].timeMs !== null && t.some((r) => unheard.includes(r)));
    const first = thread?.find((r) => unheard.includes(r));
    if (thread && first && thread[0].startHereMs !== null && thread[0].timeMs !== null) {
      return listen(whose, unheard, rows, byId, thread[0].startHereMs, thread[0].timeMs, playQueue(rows, first.id, autoplay === 'none' ? 'none' : 'unheard'));
    }
  }
  if (!reachedEnd) return null;
  // At the end, unheard Margins with no time in this copy (they play after the others) are still to be heard (#6556).
  const left = rows.filter((r) => {
    const margin = byId.get(r.id);
    return r.hearing === 'unheard' && r.timeMs === null && margin !== undefined && stopsPlayback(margin);
  });
  if (left.length > 0) {
    const senders = new Set(left.map((r) => senderNameOrNone(r.sender)));
    const named = senders.size === 1 ? [...senders][0] : undefined;
    const minutes = Math.max(1, Math.round(marginsSeconds(left.flatMap((r) => byId.get(r.id) ?? [])) / 60));
    const whose = named !== undefined ? `${named}’s` : 'the';
    return { whose, minutes, label: `Skip to ${whose} Margins · ${minutes} min`, seekToMs: 0, atMs: 0, queue: left.map((r) => r.id), here: true };
  }
  for (const set of [rows.filter((r) => r.hearing === 'yours' && startable(r)), rows.filter((r) => r.hearing === 'heard' && startable(r))]) {
    if (set.length === 0) continue;
    const whose = set[0].hearing === 'yours' ? 'your' : 'the';
    const thread = threads(rows).find((t) => t.some((r) => set.includes(r)));
    const root = thread?.[0];
    if (!root || root.timeMs === null || root.startHereMs === null) continue;
    return listen(whose, set, rows, byId, root.startHereMs, root.timeMs, playQueue(rows, root.id, 'all'));
  }
  return null;
}

function listen(whose: string, set: readonly Row[], rows: readonly Row[], byId: ReadonlyMap<string, Margin>, seekToMs: number, atMs: number, queue: readonly string[]): SecondListen {
  // The estimate the item screen's "Skip to …" uses: each Margin's length, plus one lead-in for each thread it sits in.
  const heardSeconds = marginsSeconds(set.flatMap((r) => byId.get(r.id) ?? []));
  const threadCount = threads(rows).filter((t) => t.some((r) => set.includes(r))).length;
  const minutes = Math.max(1, Math.round((heardSeconds + (threadCount * LEAD_IN_MS) / 1000) / 60));
  return { whose, minutes, label: `Skip to ${whose} Margins · ${minutes} min`, seekToMs, atMs, queue };
}
