// The answer offer under a friend's Margin (#5802): when the link's sender's Margin ends by itself, their card grows a
// row, "Answer Maya", with Aa and a microphone, for 8 seconds while playback goes on. It teaches a first-time friend that
// they can answer, and stops once it has: two offers per browser, counted when seen, and none after any answer.
// This is the decision alone, with no DOM, so `npm run test:web` covers it (answer-prompt.test.ts).
import type { Margin } from '../../shared/model.ts';
import type { InviteStorage } from './app-invite.ts';
import { senderNameOrNone } from './reply-words.ts';

/** How long the row stays, and how long it must be on screen before it counts as one of the two. */
export const ANSWER_OFFER_MS = 8000;
export const ANSWER_OFFER_COUNTS_AFTER_MS = 3000;
/** How many offers a browser sees before it stops offering. */
export const ANSWER_OFFERS = 2;

export const ANSWER_OFFERS_KEY = 'spokenMargins.answerOffers';
export const ANSWERED_KEY = 'spokenMargins.answered';

/** How a friend's Margin stopped sounding: played to its end, skipped, stopped by a seek or a pause, or failed. */
export type MarginEnd = 'finished' | 'skipped' | 'stopped' | 'error';

export interface OfferState {
  /** The Margin that just ended, and how. */
  readonly margin: Margin;
  readonly how: MarginEnd;
  /** The link's sender (`linkSender`): only their Margins are offered, so the row and the panel name the same person. */
  readonly sender: string | undefined;
  /** The item open in the player now. */
  readonly episodeId: string | undefined;
  /** The open item's Margins are off for this listen (#5689). */
  readonly quiet: boolean;
  /** A composer (a Margin or an answer) is open. */
  readonly composing: boolean;
  /** Another Margin is sounding or held already. */
  readonly anotherPlaying: boolean;
  /** The page is hidden (another tab, the phone locked). */
  readonly hidden: boolean;
}

/** Spacing, case and Unicode form make no difference to a name: "Cole", " cole ", "Cole" typed with a decomposed accent. */
function sameName(a: string | undefined, b: string | undefined): boolean {
  const key = (name: string | undefined) => name?.normalize('NFC').replace(/\s+/gu, ' ').trim().toLocaleLowerCase();
  return key(a) === key(b);
}

/**
 * Who the link is from: the reply box's sender (the packet's, #4675), or with none named the one name every named friend
 * Margin carries. Two authors and no box name: no one, so only a Margin naming no one is the sender's.
 */
export function linkSender(boxSender: string | undefined, friends: readonly Margin[]): string | undefined {
  const named = senderNameOrNone(boxSender);
  if (named !== undefined) return named;
  const authors = friends.map((m) => senderNameOrNone(m.author)).filter((a): a is string => a !== undefined);
  return authors.length > 0 && authors.every((a) => sameName(a, authors[0])) ? authors[0] : undefined;
}

/** Whether a friend's Margin is the link sender's: its own author, or with a stand-in for a name, the sender's (#4107). */
export function isSendersMargin(margin: Margin, sender: string | undefined): boolean {
  return sameName(senderNameOrNone(margin.author) ?? sender, sender);
}

/** How many offers this browser has seen. Blocked or junk storage counts as none. */
export function offersSeen(storage: InviteStorage | undefined): number {
  try {
    const n = Number(storage?.getItem(ANSWER_OFFERS_KEY) ?? 0);
    return Number.isFinite(n) && n > 0 ? Math.floor(n) : 0;
  } catch {
    return 0;
  }
}

/** Whether this browser has ever answered (sent through a link, or shared or saved a reply file). */
export function hasAnswered(storage: InviteStorage | undefined): boolean {
  try {
    return storage?.getItem(ANSWERED_KEY) != null;
  } catch {
    return false;
  }
}

/** Counts one offer, once it has been on screen for `ANSWER_OFFER_COUNTS_AFTER_MS`. */
export function countOffer(storage: InviteStorage | undefined): void {
  try {
    storage?.setItem(ANSWER_OFFERS_KEY, String(offersSeen(storage) + 1));
  } catch {
    // Storage blocked: the page still shows no more than it would have.
  }
}

/** Remembers that this browser answered: no offer again. */
export function markAnswered(storage: InviteStorage | undefined): void {
  try {
    storage?.setItem(ANSWERED_KEY, '1');
  } catch {
    // Storage blocked.
  }
}

/**
 * Whether the Margin that just ended gets the answer row. Only a Margin of the link's sender (a friend's by that name, never the
 * listener's own or an introduction link's, whose Margins name no one to answer, #4784), heard to its end, on the item
 * open now, with nothing else asking for the screen (a composer, another Margin, a quiet listen), while the page shows,
 * and only while this browser has seen fewer than two and never answered.
 */
export function shouldOffer(state: OfferState, storage: InviteStorage | undefined): boolean {
  const { margin } = state;
  if (state.how !== 'finished') return false;
  if (!margin.author || margin.fromIntro === true) return false;
  // Another author's Margin in the same packet: the row would name them, and the answer would go to the sender.
  if (!isSendersMargin(margin, state.sender)) return false;
  if (state.episodeId === undefined || margin.episodeId !== state.episodeId) return false;
  if (state.quiet || state.composing || state.anotherPlaying || state.hidden) return false;
  if (hasAnswered(storage)) return false;
  return offersSeen(storage) < ANSWER_OFFERS;
}

/** Why a showing row goes before its 8 seconds: another Margin, a composer, Now Playing closing, the page hiding. */
export type OfferLeave = 'timeout' | 'another-margin' | 'composer' | 'closed' | 'hidden' | 'answered';

/** Whether a row that leaves now counts as seen: only after it had been on screen for 3 seconds. */
export function countsAsSeen(shownMs: number): boolean {
  return shownMs >= ANSWER_OFFER_COUNTS_AFTER_MS;
}

/** The row's words. `who` is the sender's name ("Maya", or "your friend" with none). */
export function answerWords(who: string): {
  title: string;
  typeLabel: string;
  speakLabel: string;
  announce: string;
  panelTitle: string;
  send: string;
  namePlaceholder: string;
} {
  const lead = who.startsWith('your friend') ? `Y${who.slice(1)}` : who;
  return {
    title: `Answer ${who}`,
    typeLabel: `Type an answer to ${who}`,
    speakLabel: `Answer ${who} out loud`,
    announce: `${lead}’s Margin ended. Answer ${who}: speak or type.`,
    panelTitle: `Answering ${who}`,
    send: `Send to ${who}`,
    namePlaceholder: `So ${who} knows it’s from you`,
  };
}
