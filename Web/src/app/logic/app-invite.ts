// The one card that offers the iPhone app, and a look at what it does, to a friend in a browser (#5802, replacing #4671's
// card after the first reply). Share links are shots on goal (owner, 2026-12-08): a friend who installs and finds their own
// use is the aim, so the card comes after the sender's last Margin, or after an answer is sent, whichever is first, not
// only after a reply. This is the decision alone, with no DOM, so `npm run test:web` covers it (app-invite.test.ts).
//
// It shows once per browser: the first time it shows counts as seen, so a reload or a second answer never brings it back.
// The key is new, so a friend who saw #4671's after-reply card still sees the pitch once. Where storage is blocked it can
// only be once per page, which the screen keeps.
import { GET_APP_LINK } from './arrival.ts';

/** The slice of `localStorage` this needs, so a test can hand it a map. */
export interface InviteStorage {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
}

export const APP_OFFER_KEY = 'spokenMargins.appOfferSeen';
/** #4671's key: kept only so its readers know the name; it no longer holds the card back. */
export const APP_INVITE_KEY = 'spokenMargins.appInviteSeen';

/**
 * How a share ended, in the screen's words: the sheet finished, the file downloaded, the answer went into the link's reply
 * box (#4675), the sheet closed, or the browser refused it.
 */
export type ShareEnd = 'shared' | 'saved' | 'sent' | 'cancelled' | 'refused';

/** Whether a share of a reply counts as an answer that left this browser. */
export function answerLeft(wasReply: boolean, outcome: ShareEnd): boolean {
  return wasReply && (outcome === 'shared' || outcome === 'saved' || outcome === 'sent');
}

/** What brings the card: the sender's last Margin heard to its end, or an answer sent. */
export type OfferMoment = 'last-margin' | 'answer-sent';

export interface OfferEvent {
  readonly moment: OfferMoment;
  /** Running inside the Android app (Capacitor), where an iPhone invitation makes no sense. */
  readonly inApp: boolean;
}

export const APP_OFFER_WORDS = Object.freeze({
  title: 'Leave Margins on your own podcasts and articles',
  see: 'See what it does',
  get: 'Get the app',
  dismiss: 'Not now',
  href: GET_APP_LINK.href,
  pitchLabel: 'What Spoken Margins does',
  pitchFrame: 'Four stories of Spoken Margins',
  close: 'Close',
  /** Under Get the app on the pitch: the join page says the same. */
  tapAgain: (who: string) => `After installing, open ${who}’s link again.`,
  noApp: 'Spoken Margins is for iPhone and iPad.',
});

function seen(storage: InviteStorage | undefined): boolean {
  try {
    return storage?.getItem(APP_OFFER_KEY) != null;
  } catch {
    return false;
  }
}

/** Remembers that the card was shown. Blocked storage is not an error: it just can't be remembered. */
export function markOfferSeen(storage: InviteStorage | undefined): void {
  try {
    storage?.setItem(APP_OFFER_KEY, '1');
  } catch {
    // Storage blocked or full: the screen still hides it for the rest of the page.
  }
}

/** Whether this moment shows the card. When it does, it is marked seen at once, so it never shows twice. */
export function offerAfter(storage: InviteStorage | undefined, event: OfferEvent): boolean {
  if (event.inApp) return false;
  if (seen(storage)) return false;
  markOfferSeen(storage);
  return true;
}

/**
 * Whether this device can run the app, from its user agent: an iPhone or iPad on iOS 26 or later, or a desktop (today's
 * rule: the join page explains the rest). Android and older iPhones get the pitch and no TestFlight link. An iPad that
 * reports itself as a Mac counts as a desktop, which the join page handles.
 *
 * Safari 26 freezes the OS number in its user agent at 18_6, so on iOS `Version/26` is the release when Safari sends it.
 * Other iOS browsers send no Version: an OS of 18 or later may be frozen, so it counts as able; an older one is real.
 */
export function canRunApp(userAgent: string): boolean {
  if (/Android/i.test(userAgent)) return false;
  const ios = /\b(?:iPhone|iPad|iPod)\b.*?\bOS (\d+)[_.]/.exec(userAgent);
  if (ios) {
    const os = Number(ios[1]);
    if (os >= 26) return true;
    if (os < 18) return false;
    const version = /\bVersion\/(\d+)/.exec(userAgent);
    return version ? Number(version[1]) >= 26 : true;
  }
  // Phones and tablets that are neither: no app for them.
  if (/Mobile|Tablet|Silk|KAIOS|BlackBerry|Windows Phone/i.test(userAgent)) return false;
  return true;
}
