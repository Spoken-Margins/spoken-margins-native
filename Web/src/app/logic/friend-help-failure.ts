// Which help a link that wouldn't open offers. Only the share-link page asks, so this loads with it, outside the offline
// shell (#6873).
import type { FriendHelpTopic } from './friend-help.ts';
import type { ShareLinkFailure } from './share-link.ts';

/** The question a link that wouldn't open raises. Offline gets none: the page can't load, and the card says what to do. */
export function friendHelpForFailure(reason: ShareLinkFailure): FriendHelpTopic | null {
  return reason === 'offline' ? null : 'wont-open';
}
