// An Apple Podcasts episode's audio, found in the show's own feed (#4783). Apple's public lookup lists a show's newest 200
// episodes, so an older episode (the owner's 2026-11-22 share was from 2019) is not in it, though the show's feed still holds it.
// The iPhone app falls back to the feed the same way (`PublicPodcastLinkResolver.resolveAppleLookup`).
//
// The match is by title, and only when it is certain: a title that names exactly one feed item. Two items with the same title
// (a rebroadcast, a re-upload) are never told apart by a guess, so neither is played. Plain TypeScript, no DOM.
import { titlesAgree } from '../packet/title-agree.ts';
import type { Episode } from '../shared/model.ts';

/**
 * What two spellings of one title share: accents folded, lower case, apostrophes and quotes dropped (`RFF's`, `RFF’s` and
 * `RFFs` are one word), dash variants made one, and commas, colons, brackets and the like read as a space, so the comma Apple's
 * page leaves out doesn't matter. Everything else stays, because it tells titles apart: the dot and slash in `Episode 1.5` and
 * `Mailbag 1/12`, the plus in `C++`, the ampersand, the spaces between words and numbers (`Part 1 2` is not `Part 12`), an emoji.
 */
export function titleKey(title: string): string {
  return title
    .normalize('NFKD')
    .replace(/\p{M}+/gu, '')
    .toLowerCase()
    .replace(/['`\u00b4\u2018\u2019\u201b\u02bc]/gu, '')
    .replace(/[\u2010-\u2015\u2212]/gu, '-')
    .replace(/[,;:!?()[\]{}"\u201c\u201d\u00ab\u00bb]/gu, ' ')
    .replace(/\s+/gu, ' ')
    .trim();
}

/** What the packet knows of the episode, to find it again in its show's feed (#6545). */
export interface EpisodeIdentity {
  title: string;
  /** The feed item's guid. Compared trimmed, case kept: a guid is case-sensitive. */
  guid?: string;
  /** When it was published (ISO). Two items with one title are told apart by the day (UTC), never by a guess. */
  publishedAt?: string;
}

/**
 * Where the episode stands in a feed's items: `found` (exactly one item is it), `ambiguous` (more than one could be, so
 * none is), or `none` (no item has its guid or its title). The guid wins when exactly one item carries it; otherwise the
 * title must name exactly one item, of the same day when the packet says one. A title found only on other days is
 * `ambiguous`, never `none`: a host may re-date an episode.
 */
export type FeedMatch = { kind: 'found'; episode: Episode } | { kind: 'ambiguous' } | { kind: 'none' };

export function matchInFeed(episodes: readonly Episode[], identity: EpisodeIdentity): FeedMatch {
  const guid = identity.guid?.trim();
  if (guid) {
    const byGuid = episodes.filter((episode) => episode.guid?.trim() === guid);
    if (byGuid.length === 1 && byGuid[0]) return { kind: 'found', episode: byGuid[0] };
    if (byGuid.length > 1) return { kind: 'ambiguous' };
  }
  const key = titleKey(identity.title);
  // A title with no letters or digits compares with nothing: the feed can't be said not to list it.
  if (key === '' || !/[\p{L}\p{N}]/u.test(key)) return { kind: 'ambiguous' };
  // The title is a packet's, which a sender cuts past 500 characters (#6455): a feed item agrees with it whole, or once both
  // are cut by the same rule, as the app compares (`SharedItemTitle.agree`).
  const sameKey = (a: string, b: string): boolean => titleKey(a) === titleKey(b);
  let same = episodes.filter((episode) => titlesAgree(episode.title, identity.title, sameKey));
  const day = utcDay(identity.publishedAt);
  if (same.length === 0) return { kind: 'none' };
  // The same title on another day is a lookalike (a rerun, next week's part two) or this episode re-dated by its host:
  // never it, and never proof that the feed dropped it (#6545 audit).
  if (day !== undefined) {
    const sameDay = same.filter((episode) => utcDay(episode.publishedAt) === day || utcDay(episode.publishedAt) === undefined);
    if (sameDay.length !== 1 || !sameDay[0]) return { kind: 'ambiguous' };
    if (same.length > 1 && utcDay(sameDay[0].publishedAt) === undefined) return { kind: 'ambiguous' };
    return { kind: 'found', episode: sameDay[0] };
  }
  if (same.length > 1 || !same[0]) return { kind: 'ambiguous' };
  return { kind: 'found', episode: same[0] };
}

/** The UTC date of an ISO or RFC 822 time ("2026-12-22"), or undefined when it can't be read. */
function utcDay(when: string | undefined): string | undefined {
  if (!when) return undefined;
  const ms = Date.parse(when);
  return Number.isNaN(ms) ? undefined : new Date(ms).toISOString().slice(0, 10);
}

/**
 * The feed item whose title is `title`, or undefined when none is, or when more than one is (never a guess between them).
 * An item with no audio address can't be the answer, but it still counts toward "more than one": a twin with no audio makes
 * the title ambiguous all the same. The caller must pass items with no audio too (`keepWithoutAudio`), or a twin is not seen.
 */
export function episodeInFeed(episodes: readonly Episode[], title: string): Episode | undefined {
  const match = matchInFeed(episodes, { title });
  return match.kind === 'found' && match.episode.audioUrl ? match.episode : undefined;
}
