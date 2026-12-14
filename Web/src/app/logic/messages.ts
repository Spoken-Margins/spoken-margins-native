// What a listener reads when something fails (#2979, "every failure path a listener can hit shows a plain
// message"). The logic modules throw typed errors with technical detail; this turns each into one plain sentence
// that says what happened and what to do. Plain TypeScript, so `npm run test:web` covers it (messages.test.ts).
import { PacketError } from '../../packet/errors.ts';
import { NotAacError } from '../../packet/m4a.ts';
import { RecordingUnavailableError } from '../../packet/record.ts';
import { FeedParseError } from '../../sources/feed.ts';
import { PaidPostNoVoice, PostPageReadRefused, ReadHttpError, ReadTooLarge, RelayNotConfigured, RelayUnreachable } from '../../sources/read.ts';
import { SearchError } from '../../sources/search-error.ts';

export const MESSAGES = Object.freeze({
  feedGone: 'Nothing is at that feed address any more. Check the address, or search for the show by name.',
  // The app's refused sentence (#4176): a paid show's private RSS link that lapsed is the case a fresh link fixes, and
  // "try again later" covers a public feed that turns browsers away.
  feedRefused: 'The feed turned this link down. Try again later, or for a paid show, copy a fresh RSS link from the creator’s page.',
  feedSiteError: 'That feed’s site isn’t answering properly right now. Try again later.',
  notAFeed: 'That address isn’t a podcast or Substack feed. Feed addresses often end in /feed or .rss.',
  tooLarge: 'That feed is too large for the web app to read.',
  noRelay: 'This feed doesn’t let browsers read it, and this copy of the web app has no server to read it through.',
  relayBusy: 'Our server is busy reading other feeds. Try again in a minute.',
  relayLimit: 'Our server has read a lot of feeds for you this hour. Try again later.',
  relayOff: 'Reading feeds through our server isn’t available right now.',
  relayFailed: 'Our server couldn’t read that feed. Its site may be down, or the feed may not be a podcast or Substack feed.',
  // The usual case is a site that answered but doesn't let browsers read it, so "check you're online" would be wrong;
  // offline gets `offline` instead (plainError).
  relayUnreachable: 'This feed needs our server, and our server couldn’t be reached. Try again later.',
  offline: 'No connection. Check you’re online, then try again.',
  paidPost: 'This post is for paid subscribers. The web app reads posts without your Substack sign-in, so it can’t play this one.',
  newestSkipped: 'Its newest post can’t be played here, so this is the newest one that can.',
  // The newest item was an episode saved from a page the web can't play, not a post (#4767).
  newestEpisodeSkipped: 'Its newest episode can’t be played here, so this is the newest one that can.',
  noVoice: 'This post has no voice to play: neither the writer nor Substack offers one.',
  // An episode saved from an Apple Podcasts, Spotify or other page: the page was never a post, so "no voice" would blame the wrong thing (#4767).
  noWebAudio: 'The web app can’t find this episode’s audio from its page. The Spoken Margins app on iPhone can play it.',
  searchFailed: 'Search isn’t answering right now. Try again, or paste the show’s feed address.',
  micBlocked: 'The microphone is blocked for this site. Allow it in your browser’s site settings, then try again. Written Margins still work.',
  micMissing: 'No microphone was found. Connect one, then try again. Written Margins still work.',
  micBusy: 'Another app is using the microphone. Close it, then try again.',
  notAac: 'This browser recorded in a format the iPhone app can’t play, so the voice Margin wasn’t kept. Written Margins still work.',
  postNeedsTap: 'A post’s page is read only when you tap that post.',
});

function errorName(error: unknown): string | undefined {
  return typeof error === 'object' && error !== null && 'name' in error && typeof (error as { name: unknown }).name === 'string'
    ? (error as { name: string }).name
    : undefined;
}

/** True only when the browser says it has no network; node (tests) and unknown count as online. */
function isOffline(): boolean {
  const nav = (globalThis as { navigator?: { onLine?: unknown } }).navigator;
  return nav?.onLine === false;
}

function relayStatus(status: number, code: string | undefined): string {
  if (status === 429) return MESSAGES.relayLimit;
  // The relay answers 503 both when it is switched off and when it is busy; its body says which.
  if (status === 503) return code === 'disabled' ? MESSAGES.relayOff : MESSAGES.relayBusy;
  if (status === 403 || status === 404) return MESSAGES.relayOff;
  return MESSAGES.relayFailed;
}

/**
 * One plain sentence for any error a listener can meet. `microphone` says the error came from starting or stopping
 * a recording, where the browser's DOMException names (NotAllowedError and the rest) are about the microphone.
 */
export function plainError(error: unknown, context?: 'microphone'): string {
  if (error instanceof PacketError || error instanceof RecordingUnavailableError) return error.message;
  if (error instanceof NotAacError) return MESSAGES.notAac;
  if (error instanceof ReadHttpError) {
    if (error.via === 'relay') return relayStatus(error.status, error.code);
    if (error.status === 404 || error.status === 410) return MESSAGES.feedGone;
    if (error.status === 401 || error.status === 403) return MESSAGES.feedRefused;
    return MESSAGES.feedSiteError;
  }
  if (error instanceof FeedParseError) return MESSAGES.notAFeed;
  if (error instanceof ReadTooLarge) return MESSAGES.tooLarge;
  if (error instanceof RelayNotConfigured) return MESSAGES.noRelay;
  if (error instanceof RelayUnreachable) return isOffline() ? MESSAGES.offline : MESSAGES.relayUnreachable;
  if (error instanceof PaidPostNoVoice) return MESSAGES.paidPost;
  if (error instanceof PostPageReadRefused) return MESSAGES.postNeedsTap;
  if (error instanceof SearchError) return MESSAGES.searchFailed;
  const name = errorName(error);
  // What `fetch` throws with no network ("Failed to fetch" in Chrome, "Load failed" in Safari).
  if (name === 'TypeError' && /fetch|network|load failed/i.test(error instanceof Error ? error.message : '')) return MESSAGES.offline;
  if (context === 'microphone') {
    switch (name) {
      case 'NotAllowedError':
      case 'SecurityError':
      case 'PermissionDeniedError':
        return MESSAGES.micBlocked;
      case 'NotFoundError':
      case 'OverconstrainedError':
      case 'DevicesNotFoundError':
        return MESSAGES.micMissing;
      case 'NotReadableError':
      case 'TrackStartError':
        return MESSAGES.micBusy;
    }
  }
  return error instanceof Error ? error.message : String(error);
}
