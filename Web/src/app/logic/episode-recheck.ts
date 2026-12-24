// An episode whose audio address stopped answering, looked up once more (#6545, Design on the issue 2026-12-22). A
// publisher can move or rotate an episode's file inside the 30 days a share link lives; the page then reads the show's feed
// (or Apple's lookup) once, and plays the address it names now. This module holds only which source is asked and what each
// answer means for the screen; the player does the reading. Plain TypeScript, no DOM.
import type { Episode, Show } from '../../shared/model.ts';
import { appleEpisodeRef } from '../../sources/page-address.ts';

/** Where the episode is looked up: one source, the first the page has, never a second after it. */
export type RecheckSource = { kind: 'feed'; feedUrl: string } | { kind: 'apple'; pageUrl: string };

/**
 * The one source to ask, in the Design's order: the listener's followed show's feed (an episode filed under a show they
 * follow), the feed the friend's packet named (`sourceFeedUrl`), then Apple's public lookup for an Apple Podcasts episode
 * page. Undefined when the page has none of them: the episode stays unplayable as before, with no look-up.
 */
export function recheckSource(episode: Pick<Episode, 'showId' | 'sourceFeedUrl' | 'pageUrl' | 'audioOrigin'>, shows: readonly Pick<Show, 'id' | 'feedUrl' | 'kind'>[]): RecheckSource | undefined {
  // Only a podcast's own file moves in its feed; a Substack voice is found from the post's page, not here.
  if (episode.audioOrigin !== undefined && episode.audioOrigin !== 'podcast-enclosure') return undefined;
  const show = shows.find((s) => s.id === episode.showId);
  const followed = show && show.kind === 'podcast' ? httpFeed(show.feedUrl) : undefined;
  if (followed) return { kind: 'feed', feedUrl: followed };
  const named = httpFeed(episode.sourceFeedUrl);
  if (named) return { kind: 'feed', feedUrl: named };
  if (episode.pageUrl && appleEpisodeRef(episode.pageUrl)) return { kind: 'apple', pageUrl: episode.pageUrl };
  return undefined;
}

function httpFeed(raw: string | undefined): string | undefined {
  const value = raw?.trim();
  if (!value) return undefined;
  try {
    const url = new URL(value);
    return url.protocol === 'https:' || url.protocol === 'http:' ? url.href : undefined;
  } catch {
    return undefined;
  }
}

/**
 * What the look-up said: `found` with the address the source gives now; `not-listed` when the show's whole feed was read and
 * the episode isn't in it; `unsure` when the source answered but can't say (cut short, two items could be it, Apple doesn't
 * list it); `failed` when it couldn't be asked (offline, slow, refused, or our server needed and not allowed).
 */
export type RecheckLook = { kind: 'found'; audioUrl: string; durationSeconds?: number } | { kind: 'not-listed' } | { kind: 'unsure' } | { kind: 'failed' };

/**
 * What the player does with it:
 * - `switch`: play the new address from where it was (4a).
 * - `unplayable`: today's "can't play here" state, Play live so a tap retries (4b).
 * - `not-listed`: "The show no longer lists this episode.", Play and the scrubber faded (4c).
 */
export type RecheckStep = { kind: 'switch'; audioUrl: string } | { kind: 'unplayable' } | { kind: 'not-listed' };

export function recheckStep(look: RecheckLook, failedAddress: string | undefined): RecheckStep {
  switch (look.kind) {
    case 'found':
      // The same address the page just failed on would fail again: nothing to switch to.
      return sameAddress(look.audioUrl, failedAddress) ? { kind: 'unplayable' } : { kind: 'switch', audioUrl: look.audioUrl };
    case 'not-listed':
      return { kind: 'not-listed' };
    case 'unsure':
    case 'failed':
      return { kind: 'unplayable' };
  }
}

/**
 * What a tap on Play does with its look-up's answer (#6545, Design step 5). The tap looks once per failure; after that,
 * taps reload the old address, as before the look-up existed (Default 6: a retry can work after a reconnect).
 * - `switch`: a new address plays from where it was.
 * - `not-listed`: the whole feed was read without it (4c).
 * - `stay`: the read needed our server and it was refused: "Not now" to this tap's own pop-up, or the server off in
 *   Settings (a "Not now" kept from before counts). 4b stays as it is and nothing is said; their next tap reloads.
 * - `reload`: anything else (no new address, the feed or Apple unreadable, offline): the old address is asked again, as a
 *   tap always did.
 */
export type TapStep = { kind: 'switch'; audioUrl: string } | { kind: 'not-listed' } | { kind: 'stay' } | { kind: 'reload' };

export function tapStep(look: RecheckLook, failedAddress: string | undefined, declinedHere: boolean): TapStep {
  if (declinedHere) return { kind: 'stay' };
  const step = recheckStep(look, failedAddress);
  if (step.kind === 'switch' || step.kind === 'not-listed') return step;
  return { kind: 'reload' };
}

/** Two spellings of one address: an `http` enclosure is played as `https` (`playableAudioAddress`), so the scheme is not compared. */
export function sameAddress(a: string | undefined, b: string | undefined): boolean {
  if (a === undefined || b === undefined) return false;
  const key = (raw: string): string => {
    try {
      const url = new URL(raw.trim());
      url.protocol = 'https:';
      return url.href;
    } catch {
      return raw.trim();
    }
  };
  return key(a) === key(b);
}
