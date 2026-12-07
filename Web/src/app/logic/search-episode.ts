// The Follow sheet's episode results (#5510): how the two result sections are cut, and what tapping an episode stores.
// Pure, so the rules are tested without a browser; `data.tsx` and `Following.tsx` call them.

import type { Episode, Show } from '../../shared/model.ts';
import type { EpisodeHit, ShowsAndEpisodes } from '../../sources/search.ts';
import { findStoredShow } from './follow-state.ts';
import { findSameEpisode } from './import.ts';

export type SearchSectionKey = 'shows' | 'episodes';

export type SearchSection =
  | { key: 'shows'; rows: Show[]; moreCount?: number }
  | { key: 'episodes'; rows: EpisodeHit[]; moreCount?: number };

/** When both sections have results, each shows this many until its "Show all" is tapped. */
export const SEARCH_CAPS: Readonly<Record<SearchSectionKey, number>> = { shows: 3, episodes: 5 };

/**
 * The sections the sheet draws, in the order that matched better. An empty section is left out. With both present,
 * each is capped (`moreCount` is how many the cap hid) until it is in `expanded`; a lone section shows everything.
 */
export function searchSections(results: Pick<ShowsAndEpisodes, 'shows' | 'episodes' | 'showsFirst'>, expanded: ReadonlySet<SearchSectionKey>): SearchSection[] {
  const both = results.shows.length > 0 && results.episodes.length > 0;
  const cut = <T>(key: SearchSectionKey, rows: T[]): { rows: T[]; moreCount?: number } => {
    if (!both || expanded.has(key) || rows.length <= SEARCH_CAPS[key]) return { rows };
    return { rows: rows.slice(0, SEARCH_CAPS[key]), moreCount: rows.length - SEARCH_CAPS[key] };
  };
  const shows: SearchSection | undefined = results.shows.length > 0 ? { key: 'shows', ...cut('shows', results.shows) } : undefined;
  const episodes: SearchSection | undefined = results.episodes.length > 0 ? { key: 'episodes', ...cut('episodes', results.episodes) } : undefined;
  const ordered = results.showsFirst ? [shows, episodes] : [episodes, shows];
  return ordered.filter((section): section is SearchSection => section !== undefined);
}

export interface SearchEpisodeOpen {
  /** The episode id to open and play. */
  openId: string;
  /** A show record to write, only when no stored show has the hit's feed. */
  show?: Show;
  /** An episode record to write, only when the episode isn't stored already. */
  episode?: Episode;
}

/**
 * What a tap on an episode result stores (Design, "What a tap stores"):
 * 1. the episode is stored already, under any show (a friend's `shared:` copy included): open it, write nothing;
 * 2. a stored show has the same feed, followed or not: file a new episode under it;
 * 3. otherwise an unfollowed show record (so it stays out of Following and refresh) and the episode, with the id a
 *    feed read of that show gives, so following it later merges rather than adding a second copy.
 */
export function searchEpisodeOpen(shows: readonly Show[], episodes: readonly Episode[], hit: EpisodeHit, now: string): SearchEpisodeOpen {
  const stored = findSameEpisode({ guid: hit.guid, audioUrl: hit.audioUrl, pageUrl: hit.pageUrl }, episodes);
  if (stored) return { openId: stored.id };
  const feedShowId = `feed:${hit.feedUrl}`;
  const storedShow = findStoredShow(shows, { id: feedShowId, feedUrl: hit.feedUrl } as Show);
  const showId = storedShow?.id ?? feedShowId;
  const episode: Episode = {
    id: `${showId}#${hit.guid ?? hit.audioUrl}`,
    showId,
    title: hit.title,
    audioUrl: hit.audioUrl,
    audioOrigin: 'podcast-enclosure',
  };
  if (hit.guid) episode.guid = hit.guid;
  if (hit.pageUrl) episode.pageUrl = hit.pageUrl;
  if (hit.durationSeconds) episode.durationSeconds = hit.durationSeconds;
  if (hit.publishedAt) episode.publishedAt = hit.publishedAt;
  if (storedShow) return { openId: episode.id, episode };
  const show: Show = { id: feedShowId, kind: 'podcast', title: hit.showName, feedUrl: hit.feedUrl, followedAt: '', unfollowedAt: now };
  if (hit.author) show.author = hit.author;
  if (hit.artworkUrl) show.artworkUrl = hit.artworkUrl;
  if (hit.showItunesId !== undefined) show.itunesId = hit.showItunesId;
  return { openId: episode.id, show, episode };
}

/**
 * Stores a tapped episode with the mirror first (Design, "The order inside the tap"): `apply` runs synchronously, so
 * the player finds the episode in the same tap and `play()` keeps Safari's gesture. `write` then runs unawaited by the
 * caller; when it fails `notSaved` tells the listener, and the episode keeps playing from the mirror this session.
 */
export function storeMirrorFirst(apply: () => void, write: () => Promise<unknown>, notSaved: (error: unknown) => void): Promise<void> {
  apply();
  return write().then(
    () => undefined,
    (error: unknown) => notSaved(error),
  );
}
