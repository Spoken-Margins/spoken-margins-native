// The app opened at a share link's own address (`<app>/l/<id>#<key>`, #3003). The link is read once, before the
// app renders, and the address bar and history get the app's own address back, so the key doesn't linger there
// and the tabs' `#` routing starts clean.
//
// The link is also kept in this history entry's state until the arrival is done (#5650). iPhone Safari reloads a tab
// on its own (after its storage process dies, or after a while in the background), and a reload of the cleaned address
// has no link: a first-time friend landed on an empty Library with the episode lost. `history.state` stays with this
// tab's entry across a reload, is never shown in the address bar, and is never sent anywhere; `forgetLaunchLink`
// clears it once the arrival has stored the Margins or the friend left it, so a later reload opens the app.
import { parseShareLink, type ParsedLink } from './logic/share-link.ts';

const LINK_PATH = /\/l\/[A-Za-z0-9_-]{1,64}\/?$/;
/** The field of `history.state` that holds the link's whole address, key included, while the arrival is open. */
export const KEPT_LINK = 'smArrivalLink';

function stateObject(): Record<string, unknown> {
  const state: unknown = window.history.state;
  return state !== null && typeof state === 'object' && !Array.isArray(state) ? { ...(state as Record<string, unknown>) } : {};
}

function read(href: string): ParsedLink {
  const parsed = parseShareLink(href);
  return parsed.kind === 'none' ? { kind: 'damaged' } : parsed;
}

export function takeLaunchLink(): ParsedLink {
  const here = new URL(window.location.href);
  if (LINK_PATH.test(here.pathname)) {
    window.history.replaceState({ ...stateObject(), [KEPT_LINK]: here.href }, '', `${here.pathname.replace(LINK_PATH, '/')}#library`);
    return read(here.href);
  }
  // A reload (or a return to this entry) while the arrival was still open: the same link again.
  const kept = stateObject()[KEPT_LINK];
  if (typeof kept !== 'string') return { kind: 'none' };
  let keptPath = '';
  try {
    keptPath = new URL(kept).pathname;
  } catch {
    // Not an address: dropped below.
  }
  if (!LINK_PATH.test(keptPath)) {
    forgetLaunchLink();
    return { kind: 'none' };
  }
  return read(kept);
}

/** The arrival is done: a reload from here on opens the app, not the arrival page again. */
export function forgetLaunchLink(): void {
  const state = stateObject();
  if (!(KEPT_LINK in state)) return;
  delete state[KEPT_LINK];
  window.history.replaceState(Object.keys(state).length ? state : null, '', window.location.href);
}
