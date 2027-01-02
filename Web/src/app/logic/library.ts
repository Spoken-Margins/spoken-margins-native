// Ordering and grouping for the Library, Following and Margins tabs. Plain TypeScript with no DOM, so
// `npm run test:web` covers it (library.test.ts).
import type { Episode, Margin, PlaybackPosition, Show } from '../../shared/model.ts';
import { personOf, showSearchTexts, type Person } from './person-show.ts';
import { matchesSearch } from './search.ts';

/** Seconds from the end at which an episode counts as finished. */
export const FINISHED_WITHIN_SECONDS = 15;

/** A short, stable id from text (FNV-1a, 32-bit, hex). Ids only need to be stable, not secret. */
export function stableId(text: string): string {
  let hash = 0x811c9dc5;
  for (let i = 0; i < text.length; i += 1) {
    hash ^= text.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  return hash.toString(16).padStart(8, '0');
}

function time(iso: string | undefined): number {
  if (!iso) return Number.NEGATIVE_INFINITY;
  const t = Date.parse(iso);
  return Number.isNaN(t) ? Number.NEGATIVE_INFINITY : t;
}

/** Newest first by published date. Undated items go last, in title order, so the list never jumps. */
export function newestFirst(episodes: readonly Episode[]): Episode[] {
  return [...episodes].sort((a, b) => {
    const d = time(b.publishedAt) - time(a.publishedAt);
    if (d !== 0 && !Number.isNaN(d)) return d;
    return a.title.localeCompare(b.title);
  });
}

export type ListenState = 'new' | 'started' | 'finished';

export interface LibraryRow {
  episode: Episode;
  show: Show | undefined;
  /** Where to resume, when the listener has started it. */
  resumeAt: number | undefined;
  /** 0 to 1, when both a position and a duration are known. */
  progress: number | undefined;
  state: ListenState;
}

export function listenState(episode: Episode, position: PlaybackPosition | undefined): ListenState {
  if (!position || position.seconds <= 0) return 'new';
  const duration = episode.durationSeconds;
  if (duration && position.seconds >= duration - FINISHED_WITHIN_SECONDS) return 'finished';
  return 'started';
}

export function libraryRows(
  episodes: readonly Episode[],
  shows: readonly Show[],
  positions: readonly PlaybackPosition[],
): LibraryRow[] {
  const showById = new Map(shows.map((s) => [s.id, s]));
  const positionById = new Map(positions.map((p) => [p.episodeId, p]));
  return newestFirst(episodes.filter((e) => showById.has(e.showId))).map((episode) => {
    const position = positionById.get(episode.id);
    const state = listenState(episode, position);
    const duration = episode.durationSeconds;
    return {
      episode,
      show: showById.get(episode.showId),
      resumeAt: state === 'started' ? position?.seconds : undefined,
      progress: position && duration ? Math.min(1, Math.max(0, position.seconds / duration)) : undefined,
      state,
    };
  });
}

export interface FollowingRow {
  show: Show;
  newest: Episode | undefined;
  /** The show's listed episodes (all of them with no `listed` predicate), newest first. */
  episodes: Episode[];
  /** Episodes the listener hasn't started. */
  newCount: number;
  /** The show's episodes `listed` left out (dismissed, #4426). 0 with no predicate. */
  dismissedCount: number;
  /** Set on a friend's row (#6546): `episodes` and `newest` are then in the order they were sent, not published. */
  person?: Person;
}

/** The friends among the shows (`personIds`), with the Margins their rows count. */
export interface Friends {
  ids: ReadonlySet<string>;
  margins: readonly Margin[];
}

/**
 * One row per show and friend, newest first (Four tabs: "sorted by newest"): a show by its newest episode, a friend by
 * when something from them last arrived (#6546).
 */
export function followingRows(
  shows: readonly Show[],
  episodes: readonly Episode[],
  positions: readonly PlaybackPosition[],
  listed?: (episode: Episode) => boolean,
  friends?: Friends,
): FollowingRow[] {
  const started = new Set(positions.filter((p) => p.seconds > 0).map((p) => p.episodeId));
  // Grouped once, so a long feed costs one pass rather than one per show.
  const byShow = new Map<string, Episode[]>();
  for (const episode of episodes) {
    const list = byShow.get(episode.showId);
    if (list) list.push(episode);
    else byShow.set(episode.showId, [episode]);
  }
  const rows = shows.map((show) => {
    const all = byShow.get(show.id) ?? [];
    const shown = listed ? all.filter(listed) : all;
    const person = friends?.ids.has(show.id) ? personOf(show, shown, friends.margins) : undefined;
    const own = person ? person.episodes : newestFirst(shown);
    return { show, newest: own[0], episodes: own, newCount: own.filter((e) => !started.has(e.id)).length, dismissedCount: all.length - own.length, ...(person && { person }) };
  });
  const at = (row: FollowingRow) => (row.person ? row.person.arrivedAt : time(row.newest?.publishedAt));
  return rows.sort((a, b) => {
    const d = at(b) - at(a);
    if (d !== 0 && !Number.isNaN(d)) return d;
    return a.show.title.localeCompare(b.show.title);
  });
}

/** What a Following search finds (#4427): the shows, in the list's order, and the episodes from every show, newest first. */
export interface FollowingMatches {
  shows: FollowingRow[];
  episodes: Episode[];
}

/**
 * A Following search (#4427 Design, 2026-11-22). A show matches on its title or its author, a friend on their name, "From
 * Ana", the real shows they sent from and the stored title (#6546). An episode matches on its own
 * title only, so searching a show's name lists the show and not every one of its episodes. Episodes come from every row,
 * each once. A blank query keeps every show and lists no episodes.
 */
export function followingMatches(query: string, rows: readonly FollowingRow[]): FollowingMatches {
  if (query.trim() === '') return { shows: [...rows], episodes: [] };
  const shows = rows.filter((row) =>
    matchesSearch(
      query,
      row.person
        ? [...showSearchTexts(row.show, undefined, new Set([row.show.id])), ...row.episodes.map((e) => e.showTitle)]
        : [row.show.title, row.show.author],
    ),
  );
  const seen = new Set<string>();
  const episodes: Episode[] = [];
  for (const row of rows) {
    for (const episode of row.episodes) {
      if (seen.has(episode.id)) continue;
      seen.add(episode.id);
      if (matchesSearch(query, [episode.title])) episodes.push(episode);
    }
  }
  return { shows, episodes: newestFirst(episodes) };
}

export interface MarginGroup {
  episodeId: string;
  episode: Episode | undefined;
  /** In the order they sit in the audio. */
  margins: Margin[];
  newestAt: string;
}

/**
 * Margins grouped by episode, the group holding the newest Margin first (Four tabs: "groups are ordered
 * by their newest Margin"), so the Margin added last is always in the top group.
 */
export function marginGroups(margins: readonly Margin[], episodes: readonly Episode[]): MarginGroup[] {
  const episodeById = new Map(episodes.map((e) => [e.id, e]));
  const groups = new Map<string, Margin[]>();
  for (const margin of margins) {
    const list = groups.get(margin.episodeId) ?? [];
    list.push(margin);
    groups.set(margin.episodeId, list);
  }
  return [...groups.entries()]
    .map(([episodeId, list]) => {
      const newestAt = list.reduce((best, m) => (time(m.createdAt) > time(best) ? m.createdAt : best), list[0].createdAt);
      return {
        episodeId,
        episode: episodeById.get(episodeId),
        margins: [...list].sort((a, b) => a.atSeconds - b.atSeconds),
        newestAt,
      };
    })
    .sort((a, b) => time(b.newestAt) - time(a.newestAt));
}

/** One Margins group as a search shows it (#4427): the Margins left, and whether the group's own title matched. */
export interface MarginGroupMatch {
  group: MarginGroup;
  /** The Margins that show, in the group's order: all of them when `byTitle`. */
  margins: Margin[];
  /** The episode's or the show's title matched, so the whole group shows. */
  byTitle: boolean;
}

/**
 * A Margins search (#4427 Design, 2026-11-22). A group whose episode title or show title matches keeps all its Margins;
 * any other group keeps the Margins whose text (written words or a voice Margin's transcript) or author matches, and is
 * dropped when none do. The screen's stand-in titles for a missing episode or show are never searched: `showTitle` and
 * `group.episode` give undefined for those. Group and Margin order are the input's. A blank query keeps everything.
 */
export function marginMatches(
  query: string,
  groups: readonly MarginGroup[],
  showTitle: (showId: string | undefined, episode?: Episode) => string | undefined | (string | undefined)[],
): MarginGroupMatch[] {
  if (query.trim() === '') return groups.map((group) => ({ group, margins: group.margins, byTitle: false }));
  const found: MarginGroupMatch[] = [];
  for (const group of groups) {
    if (matchesSearch(query, [group.episode?.title, ...[showTitle(group.episode?.showId, group.episode)].flat()])) {
      found.push({ group, margins: group.margins, byTitle: true });
      continue;
    }
    const margins = group.margins.filter((m) => matchesSearch(query, [m.text, m.author]));
    if (margins.length > 0) found.push({ group, margins, byTitle: false });
  }
  return found;
}

/** The id of the newest Margin overall, for the "Newest" label. */
export function newestMarginId(margins: readonly Margin[]): string | undefined {
  let best: Margin | undefined;
  for (const m of margins) if (!best || time(m.createdAt) > time(best.createdAt)) best = m;
  return best?.id;
}

export const SPEEDS: readonly number[] = [0.8, 1, 1.25, 1.5, 1.75, 2];

/** The next playback speed in the cycle; an unknown speed goes back to 1×. */
export function nextSpeed(rate: number): number {
  const i = SPEEDS.findIndex((s) => Math.abs(s - rate) < 0.001);
  if (i < 0) return 1;
  return SPEEDS[(i + 1) % SPEEDS.length];
}

/** Where a Margin sits along the timeline, 0 to 1. Unknown durations put it at the start. */
export function timelineFraction(atSeconds: number, durationSeconds: number | undefined): number {
  if (!durationSeconds || !Number.isFinite(durationSeconds) || durationSeconds <= 0) return 0;
  return Math.min(1, Math.max(0, atSeconds / durationSeconds));
}

/** One post on the timeline: the Margins close enough together to share it, earliest first. */
export interface TimelinePost {
  atSeconds: number;
  fraction: number;
  margins: Margin[];
  /** Each of `margins`' own place along the track: every one is drawn where it is, grouped or not (#4094). */
  fractions: number[];
}

/**
 * Margins closer to the one before than `minGap` (a fraction of the track's width: 24 px over the track) share a
 * post, so the groups the listener sees are the clumps of marks, with a clear gap between two of them. While the
 * length is unknown no Margin has a place, so there are no posts rather than all of them at the start (#4094).
 */
export function timelinePosts(margins: readonly Margin[], durationSeconds: number | undefined, minGap: number): TimelinePost[] {
  const posts: TimelinePost[] = [];
  if (!durationSeconds || !Number.isFinite(durationSeconds) || durationSeconds <= 0) return posts;
  for (const margin of [...margins].sort((a, b) => a.atSeconds - b.atSeconds)) {
    const fraction = timelineFraction(margin.atSeconds, durationSeconds);
    const last = posts.at(-1);
    if (last && fraction - last.fractions[last.fractions.length - 1] < minGap) {
      last.margins.push(margin);
      last.fractions.push(fraction);
    } else posts.push({ atSeconds: margin.atSeconds, fraction, margins: [margin], fractions: [fraction] });
  }
  return posts;
}

/**
 * Whether a Library row answers a search (#4422): the query is in the episode's title, its show or publication, or the
 * name of someone who left a Margin on it, so a friend's items are found by the friend's name. Same rules as the app's.
 */
export function libraryRowMatches(
  query: string,
  row: LibraryRow,
  authors: ReadonlyMap<string, readonly string[]>,
  persons: ReadonlySet<string> = new Set(),
): boolean {
  if (query.trim() === '') return true;
  return matchesSearch(query, [row.episode.title, ...showSearchTexts(row.show, row.episode, persons), ...(authors.get(row.episode.id) ?? [])]);
}

/** The names on each episode's Margins, by episode id: built once per change of Margins, not once per row per keystroke. */
export function marginAuthors(margins: readonly Margin[]): Map<string, string[]> {
  const byEpisode = new Map<string, string[]>();
  for (const m of margins) {
    if (!m.author) continue;
    const names = byEpisode.get(m.episodeId) ?? [];
    if (!names.includes(m.author)) names.push(m.author);
    byEpisode.set(m.episodeId, names);
  }
  return byEpisode;
}

/** With this many groups or fewer, every group starts open; with more, only the one holding the newest Margin does (#4423). */
export const GROUPS_OPEN_UP_TO = 3;

/**
 * Whether a Margins group starts collapsed (#4423): a few groups are all shown, but a long list opens on the newest
 * group only, so reaching another item's Margins is a tap on its title, not a scroll past every Margin above it.
 * `index` is the group's place in `marginGroups` order, newest first.
 */
export function startsCollapsed(index: number, total: number): boolean {
  return total > GROUPS_OPEN_UP_TO && index > 0;
}
