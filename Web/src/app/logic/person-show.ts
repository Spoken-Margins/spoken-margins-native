// A friend on Following (#6546). The web files an episode known only from a friend's file or link under a holder show,
// one per sender ("Shared by Ana", `sharedShowFor`). The holder is a person, not a feed: it is shown by name, never
// refreshed, and its episodes are ordered by when something from that person arrived.
// The stored title never changes; everything here is for display. Plain TypeScript with no DOM, so `npm run test:web`
// covers it (person-show.test.ts).
import type { Episode, Margin, Show } from '../../shared/model.ts';
import { senderInitial } from './arrival.ts';
import { replyName, senderNameOrNone } from './reply-words.ts';

/** Shows that hold a friend's items have ids that start with this (`sharedShowFor`, import.ts). */
export const SHARED_SHOW_PREFIX = 'shared:';

/** Whether the show is a holder for one sender's episodes, not a feed. */
export function isHolder(show: Pick<Show, 'id'>): boolean {
  return show.id.startsWith(SHARED_SHOW_PREFIX);
}

/** The sender's name as the holder keeps it, or undefined when it has none or only a stand-in ("Someone"). */
function namedSender(show: Pick<Show, 'id'>): string | undefined {
  return senderNameOrNone(show.id.slice(SHARED_SHOW_PREFIX.length));
}

/** "Ana", or "Your friend": on its own. */
export function personName(show: Pick<Show, 'id'>): string {
  return namedSender(show) ?? 'Your friend';
}

/** "Ana", or "your friend": for the middle of a line. */
export function personInLine(show: Pick<Show, 'id'>): string {
  return replyName(namedSender(show));
}

export function personInitial(show: Pick<Show, 'id'>): string {
  return senderInitial(namedSender(show));
}

const fold = (name: string): string => name.trim().toLowerCase();

/** A Margin signed with a stand-in name: a friend who gave none. An unsigned Margin is the listener's own, restored. */
function signedByStandIn(margin: Margin): boolean {
  return Boolean(margin.author?.trim()) && senderNameOrNone(margin.author) === undefined;
}

/** Whether the Margin reads as this person's: their name, or for "Your friend" any stand-in name. */
export function isTheirs(show: Pick<Show, 'id'>, margin: Margin): boolean {
  const name = namedSender(show);
  if (name === undefined) return signedByStandIn(margin);
  const author = senderNameOrNone(margin.author);
  return author !== undefined && fold(author) === fold(name);
}

/**
 * The holders that are people. A named sender always is. A nameless holder is one only while its episodes hold a Margin
 * from a friend who gave no name: a restored backup of the listener's own files their unsigned Margins under it too.
 */
export function personIds(shows: readonly Show[], margins: readonly Margin[]): Set<string> {
  const ids = new Set<string>();
  for (const show of shows) {
    if (!isHolder(show)) continue;
    // A holder's episode ids start with its id (`placeImport`).
    if (namedSender(show) !== undefined || margins.some((m) => m.episodeId.startsWith(`${show.id}#`) && signedByStandIn(m))) ids.add(show.id);
  }
  return ids;
}

/** "From Ana · Harbor Review": where an episode's show title would sit. */
export function personKicker(show: Pick<Show, 'id'>, episode: Pick<Episode, 'showTitle'> | undefined): string {
  const from = `From ${personInLine(show)}`;
  return episode?.showTitle ? `${from} · ${episode.showTitle}` : from;
}

/** The line above an episode's title: the show, or the friend it came from. */
export function showLine(show: Show | undefined, episode: Pick<Episode, 'showTitle'> | undefined, persons: ReadonlySet<string>): string | undefined {
  if (!show) return undefined;
  return persons.has(show.id) ? personKicker(show, episode) : show.title;
}

/** What a search matches for an episode's show: for a friend, their name, "From Ana", the real show and the stored title. */
export function showSearchTexts(show: Show | undefined, episode: Pick<Episode, 'showTitle'> | undefined, persons: ReadonlySet<string>): (string | undefined)[] {
  if (!show) return [];
  if (!persons.has(show.id)) return [show.title, show.author];
  return [personName(show), `From ${personInLine(show)}`, episode?.showTitle, show.title];
}

function ms(iso: string | undefined): number {
  const t = iso ? Date.parse(iso) : Number.NaN;
  return Number.isNaN(t) ? Number.NEGATIVE_INFINITY : t;
}

/** When something from this person last landed on the episode. */
export function arrivalOf(show: Show, episode: Episode, theirs: readonly Margin[]): number {
  if (episode.arrivedAt) return ms(episode.arrivedAt);
  const newest = theirs.reduce((best, m) => (m.episodeId === episode.id ? Math.max(best, ms(m.createdAt)) : best), Number.NEGATIVE_INFINITY);
  return newest > Number.NEGATIVE_INFINITY ? newest : ms(show.followedAt);
}

export interface Person {
  /** The listed episodes, the last one sent first. */
  episodes: Episode[];
  /** Their Margins on those episodes, in the order they sit in the audio. */
  margins: Margin[];
  /** How many of those the listener hasn't heard (the Margins tab's "Unheard"). */
  unheard: number;
  /** When something from them last arrived, in milliseconds. */
  arrivedAt: number;
}

/** What a person's row and screen show, from the holder's listed episodes. */
export function personOf(show: Show, listed: readonly Episode[], margins: readonly Margin[]): Person {
  const ids = new Set(listed.map((e) => e.id));
  const theirs = margins.filter((m) => ids.has(m.episodeId) && isTheirs(show, m)).sort((a, b) => a.atSeconds - b.atSeconds);
  const when = new Map(listed.map((e) => [e.id, arrivalOf(show, e, theirs)]));
  const episodes = [...listed].sort((a, b) => when.get(b.id)! - when.get(a.id)! || a.title.localeCompare(b.title));
  return {
    episodes,
    margins: theirs,
    unheard: theirs.filter((m) => m.heard !== true).length,
    arrivedAt: episodes.length > 0 ? when.get(episodes[0]!.id)! : ms(show.followedAt),
  };
}

const counted = (n: number, one: string): string => (n === 1 ? `1 ${one}` : `${n} ${one}s`);

/** "2 new Margins" while any is unheard, else "2 Margins"; undefined with none. */
export function personMarginsLine(margins: readonly Margin[]): { text: string; isNew: boolean } | undefined {
  const unheard = margins.filter((m) => m.heard !== true).length;
  if (unheard > 0) return { text: unheard === 1 ? '1 new Margin' : `${unheard} new Margins`, isNew: true };
  return margins.length > 0 ? { text: counted(margins.length, 'Margin'), isNew: false } : undefined;
}

/** The person screen's one line: "2 Margins on 1 episode", "1 episode" with no Margins left, nothing with none listed. */
export function personSummary(person: Person): string | undefined {
  if (person.episodes.length === 0) return undefined;
  const episodes = counted(person.episodes.length, 'episode');
  return person.margins.length > 0 ? `${counted(person.margins.length, 'Margin')} on ${episodes}` : episodes;
}

/** The Margin shown under an episode on the person's screen: their first unheard one, else their first. */
export function shownMargin(person: Person, episodeId: string): Margin | undefined {
  const own = person.margins.filter((m) => m.episodeId === episodeId);
  return own.find((m) => m.heard !== true) ?? own[0];
}
