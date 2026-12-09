// Podcast search through the iTunes Search API, which allows browser requests (CORS) so no server is involved.

import type { Show } from '../shared/model.ts';
import { pickReadTransport } from './native-http.ts';

export type FetchLike = (input: string, init?: RequestInit) => Promise<Response>;

export interface SearchOptions {
  /** Injected in tests. Defaults to native HTTP inside the Android app and the browser's `fetch` elsewhere. */
  fetch?: FetchLike;
  /** Results to ask for. Default 15, which is what the recorded fixtures use. */
  limit?: number;
}

export class SearchError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'SearchError';
  }
}

interface ItunesResult {
  kind?: unknown;
  collectionId?: unknown;
  collectionName?: unknown;
  trackName?: unknown;
  artistName?: unknown;
  feedUrl?: unknown;
  artworkUrl600?: unknown;
  artworkUrl100?: unknown;
  trackId?: unknown;
  episodeUrl?: unknown;
  episodeGuid?: unknown;
  trackViewUrl?: unknown;
  releaseDate?: unknown;
  trackTimeMillis?: unknown;
}

/** One podcast episode from Apple's episode search (#5510), with how well it matched the words typed. */
export interface EpisodeHit {
  trackId: number;
  title: string;
  showName: string;
  feedUrl: string;
  audioUrl: string;
  pageUrl?: string;
  guid?: string;
  publishedAt?: string;
  durationSeconds?: number;
  artworkUrl?: string;
  showItunesId?: number;
  author?: string;
  tier: 0 | 1 | 2;
}

function text(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim() ? value.trim() : undefined;
}

function webUrl(value: unknown): string | undefined {
  const raw = text(value);
  if (!raw) return undefined;
  try {
    const url = new URL(raw);
    return url.protocol === 'https:' || url.protocol === 'http:' ? url.href : undefined;
  } catch {
    return undefined;
  }
}

/** Maps one iTunes result to a `Show`, or undefined when it isn't a podcast with a feed. */
export function showFromItunesResult(result: ItunesResult): Show | undefined {
  if (result.kind !== undefined && result.kind !== 'podcast') return undefined;
  const feedUrl = webUrl(result.feedUrl);
  const title = text(result.collectionName) ?? text(result.trackName);
  if (!feedUrl || !title) return undefined;
  const id = typeof result.collectionId === 'number' ? result.collectionId : undefined;
  // `followedAt` stays empty: a search result is not followed until the listener follows it.
  const show: Show = { id: id === undefined ? `feed:${feedUrl}` : `itunes:${id}`, kind: 'podcast', title, feedUrl, followedAt: '' };
  const author = text(result.artistName);
  if (author) show.author = author;
  const artworkUrl = webUrl(result.artworkUrl600) ?? webUrl(result.artworkUrl100);
  if (artworkUrl) show.artworkUrl = artworkUrl;
  if (id !== undefined) show.itunesId = id;
  return show;
}

/** Searches podcasts by name. Results keep iTunes' order (its ranking is the relevance). */
export async function searchPodcasts(term: string, options: SearchOptions = {}): Promise<Show[]> {
  const query = term.trim();
  if (!query) return [];
  const doFetch: FetchLike = options.fetch ?? pickReadTransport().fetch;
  const url = `https://itunes.apple.com/search?media=podcast&term=${encodeURIComponent(query)}&limit=${options.limit ?? 15}`;
  const response = await doFetch(url, { credentials: 'omit' });
  if (!response.ok) throw new SearchError(`Podcast search failed with status ${response.status}.`);
  let body: unknown;
  try {
    body = await response.json();
  } catch {
    throw new SearchError('Podcast search returned something that is not JSON.');
  }
  const results = (body as { results?: unknown } | null)?.results;
  if (!Array.isArray(results)) return [];
  const shows: Show[] = [];
  const seen = new Set<string>();
  for (const result of results) {
    if (typeof result !== 'object' || result === null) continue;
    const show = showFromItunesResult(result as ItunesResult);
    if (!show || seen.has(show.id)) continue;
    seen.add(show.id);
    shows.push(show);
  }
  return shows;
}

/** Maps one iTunes episode result to an `EpisodeHit` without its tier, or undefined when it can't be played and filed. */
export function episodeHitFromItunesResult(result: ItunesResult): Omit<EpisodeHit, 'tier'> | undefined {
  if (result.kind !== undefined && result.kind !== 'podcast-episode') return undefined;
  if (typeof result.trackId !== 'number') return undefined;
  const title = text(result.trackName);
  const showName = text(result.collectionName);
  const feedUrl = webUrl(result.feedUrl);
  // No enclosure, no play: looking it up first would lose Safari's tap gesture (Design, Default 9).
  const audioUrl = webUrl(result.episodeUrl);
  if (!title || !showName || !feedUrl || !audioUrl) return undefined;
  const hit: Omit<EpisodeHit, 'tier'> = { trackId: result.trackId, title, showName, feedUrl, audioUrl };
  const page = webUrl(result.trackViewUrl);
  if (page) {
    const url = new URL(page);
    url.searchParams.delete('uo');
    hit.pageUrl = url.href;
  }
  const guid = text(result.episodeGuid);
  if (guid) hit.guid = guid;
  const released = text(result.releaseDate);
  if (released && !Number.isNaN(new Date(released).getTime())) hit.publishedAt = released;
  if (typeof result.trackTimeMillis === 'number' && result.trackTimeMillis > 0) hit.durationSeconds = Math.round(result.trackTimeMillis / 1000);
  const artworkUrl = webUrl(result.artworkUrl600) ?? webUrl(result.artworkUrl100);
  if (artworkUrl) hit.artworkUrl = artworkUrl;
  if (typeof result.collectionId === 'number') hit.showItunesId = result.collectionId;
  const author = text(result.artistName);
  if (author) hit.author = author;
  return hit;
}

const STOP_WORDS = new Set(['the', 'a', 'an', 'podcast', 'show', 'with']);

/** The words a search compares: apostrophes and possessives dropped, accents folded, stop words left out. */
export function searchWords(value: string): string[] {
  return value
    .replace(/\u2019/g, "'")
    .replace(/'s(?=$|[^\p{L}\p{N}])/giu, '')
    .replace(/'/g, '')
    .replace(/%/g, ' percent ')
    .toLowerCase()
    .normalize('NFD')
    .replace(/\p{M}+/gu, '')
    .split(/[^\p{L}\p{N}]+/u)
    .filter((word) => word !== '' && !STOP_WORDS.has(word));
}

function holdsAll(have: string[], words: string[]): boolean {
  const set = new Set(have);
  return words.every((word) => set.has(word));
}

/** 0: the title is the query; 1: title and author hold every query word; 2: anything else. */
export function showTier(show: Pick<Show, 'title' | 'author'>, words: string[]): 0 | 1 | 2 {
  if (words.length === 0) return 2;
  const title = searchWords(show.title);
  if (title.join(' ') === words.join(' ')) return 0;
  return holdsAll([...title, ...searchWords(show.author ?? '')], words) ? 1 : 2;
}

/** 0: title and show name hold every query word; 1: the title alone holds at least half of them; 2: anything else. */
export function episodeTier(hit: Pick<EpisodeHit, 'title' | 'showName'>, words: string[]): 0 | 1 | 2 {
  if (words.length === 0) return 2;
  const title = searchWords(hit.title);
  if (holdsAll([...title, ...searchWords(hit.showName)], words)) return 0;
  const inTitle = new Set(title);
  const count = new Set(words.filter((word) => inTitle.has(word))).size;
  return count >= Math.ceil(new Set(words).size / 2) ? 1 : 2;
}

function sameFeedUrl(a: string, b: string): boolean {
  const key = (url: string) => url.trim().toLowerCase().replace(/^https?:\/\//, '').replace(/\/+$/, '');
  return key(a) === key(b);
}

async function itunesResults(url: string, doFetch: FetchLike, what: string): Promise<unknown[]> {
  const response = await doFetch(url, { credentials: 'omit' });
  if (!response.ok) throw new SearchError(`${what} failed with status ${response.status}.`);
  let body: unknown;
  try {
    body = await response.json();
  } catch {
    throw new SearchError(`${what} returned something that is not JSON.`);
  }
  const results = (body as { results?: unknown } | null)?.results;
  return Array.isArray(results) ? results : [];
}

/** Searches podcast episodes by name: decoded, de-duplicated and ranked by tier, Apple's order kept within a tier. */
export async function searchEpisodes(term: string, options: SearchOptions = {}): Promise<EpisodeHit[]> {
  const query = term.trim();
  if (!query) return [];
  const doFetch: FetchLike = options.fetch ?? pickReadTransport().fetch;
  const url = `https://itunes.apple.com/search?media=podcast&entity=podcastEpisode&term=${encodeURIComponent(query)}&limit=${options.limit ?? 15}`;
  const results = await itunesResults(url, doFetch, 'Episode search');
  const words = searchWords(query);
  const hits: EpisodeHit[] = [];
  const seenIds = new Set<number>();
  for (const result of results) {
    if (typeof result !== 'object' || result === null) continue;
    const hit = episodeHitFromItunesResult(result as ItunesResult);
    if (!hit || seenIds.has(hit.trackId)) continue;
    if (hit.guid && hits.some((h) => h.guid === hit.guid && sameFeedUrl(h.feedUrl, hit.feedUrl))) continue;
    seenIds.add(hit.trackId);
    hits.push({ ...hit, tier: episodeTier(hit, words) });
  }
  // A stable sort keeps Apple's order inside each tier.
  return hits.sort((a, b) => a.tier - b.tier);
}

export interface ShowsAndEpisodes {
  shows: Show[];
  episodes: EpisodeHit[];
  /** Shows go above episodes when a show matched well, or when nothing but stop words was typed. */
  showsFirst: boolean;
  /** The episode search failed or was refused, so only shows are here. */
  episodesFailed: boolean;
}

/**
 * Both searches at once (#5510). One that fails leaves the other's results; it throws `SearchError` only when both
 * fail, or when one fails and the other finds nothing.
 */
export async function searchShowsAndEpisodes(term: string, options: SearchOptions = {}): Promise<ShowsAndEpisodes> {
  const query = term.trim();
  if (!query) return { shows: [], episodes: [], showsFirst: true, episodesFailed: false };
  const [shows, episodes] = await Promise.allSettled([searchPodcasts(query, options), searchEpisodes(query, options)]);
  if (shows.status === 'rejected' && episodes.status === 'rejected') throw shows.reason;
  if (shows.status === 'rejected') {
    if (episodes.status === 'fulfilled' && episodes.value.length === 0) throw shows.reason;
    return { shows: [], episodes: episodes.status === 'fulfilled' ? episodes.value : [], showsFirst: false, episodesFailed: false };
  }
  if (episodes.status === 'rejected') {
    if (shows.value.length === 0) throw episodes.reason;
    return { shows: shows.value, episodes: [], showsFirst: true, episodesFailed: true };
  }
  const words = searchWords(query);
  const showsFirst = words.length === 0 || shows.value.some((show) => showTier(show, words) < 2);
  return { shows: shows.value, episodes: episodes.value, showsFirst, episodesFailed: false };
}
