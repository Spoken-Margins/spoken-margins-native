// Sending replies back to the friend who shared (#2168 phase 2, after the iPhone app's #3221). The rules mirror
// Packages/SessionKit/Sources/SessionKit/ReplyBack.swift (`ReplyBackOffer`): Share on an episode that holds a friend's
// Margins offers "Share replies with <friend>" (#3906), the listener's replies pre-picked and their other new Margins offered
// unpicked, and nothing the friend sent goes back. Plain TypeScript with no DOM, so `npm run test:web` covers it.
// One more difference (#3784): with no reply in the list, it starts the listener's Margins made since the page opened
// picked, because every Margin made before replies were recorded carries no link (`preselected`).
//
// What the web does differently from the app, because its store is smaller:
// - The app compares a Margin's `createdAt` with the layer's `importedAt` ("since you opened your friend's", Swift
//   :43-44, :56). The web stores no moment of opening. The closest equivalent is the earliest `createdAt` among the
//   friend's Margins on the episode, which is when the friend made them, so it is never later than the real opening.
//   A Margin the listener made after the friend's first one but before opening it can therefore be offered (unpicked).
// - The app finds the friend by the packet digest of a live imported layer (Swift :37-38, :52). The web has no layers;
//   a friend's Margin id is `packet:<digest>:<id>` (packet/read.ts packetMarginId), so the digests in those ids stand
//   for the layers, and a layer's label is its Margins' `author`.
// - The app skips deleted or non-item Margins (Swift :36, :50); every web Margin is live and anchored in time.
import type { Margin } from '../../shared/model.ts';
import { LIMITS } from '../../packet/format.ts';
import { TOO_MANY_MARGINS } from '../../packet/write.ts';
import { senderName, type MarginCue } from './arrival.ts';
import { canStar, isStarred } from './star.ts';
import { isSent, savedCardWithBox, withoutSent } from './reply-send.ts';

/** The link this item came from carried a reply part (#4675): the saved card says "Send to <sender>". `sender` is the link's sender's name, if any. */
export interface ReplyBoxSender {
  sender: string | undefined;
}

/** The legend and offer title on an introduction link, for replies and for new Margins alike (#4784, amendment 2026-11-21). */
export const INTRO_SHARE_TITLE = 'Share your Margins';

/** The caption under the Share list: what Share does. An introduction link says the Margins stay here and may go to anyone (#4784). */
export function shareCaption(offer: Pick<ReplyBackOffer, 'intro'> | undefined): string {
  return offer?.intro
    ? 'Your Margins stay in this browser. Share them as a file with anyone you like. They open it in Spoken Margins and hear each one at its moment.'
    : 'Share them as a file. Your friend opens it in Spoken Margins and hears each one at its moment.';
}

export interface ReplyBackOffer {
  /** The listener's replies to a friend's Margins. */
  replies: Margin[];
  /** The listener's other Margins made since the friend's: offered; picked at the start only if made since the page opened. */
  others: Margin[];
  /** Whose Margins the replies answer; with no replies, every friend on the episode. */
  friendLabels: string[];
  /** "Share replies with Ana" when a Margin answers a friend's, "Share your Margins with Ana" when none does (Swift `title`, #3906). */
  title: string;
  /**
   * True when every friend's Margin on the episode came in through an introduction link (#4784): the offer names no
   * one, its title is "Share your Margins", and the words around it say the Margins stay in this browser.
   */
  intro: boolean;
  /** Every Margin the list shows, in the order they were made (Swift :18). */
  candidates: Margin[];
}

const PACKET_ID = /^packet:([0-9a-f]{64}):/;

const digestOf = (id: string): string | undefined => PACKET_ID.exec(id)?.[1];

const time = (margin: Margin): number => {
  const ms = Date.parse(margin.createdAt);
  return Number.isNaN(ms) ? 0 : ms;
};

/** Swift :71-73 `madeBefore`: by creation time, then id. */
const madeBefore = (a: Margin, b: Margin): number => time(a) - time(b) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);

/**
 * Swift :76-83 `names`: none is "your friend", one is the name, two are "A and B", more are "A, B and 2 others".
 * The web's `senderName` is the app's `SharedPacketArrival.senderName` (a blank name reads "your friend").
 */
export function friendNames(labels: readonly string[]): string {
  switch (labels.length) {
    case 0: return 'your friend';
    case 1: return labels[0];
    case 2: return `${labels[0]} and ${labels[1]}`;
    default: return `${labels[0]}, ${labels[1]} and ${labels.length - 2} other${labels.length === 3 ? '' : 's'}`;
  }
}

/** The friend's Margins fire by themselves and carry an author; the listener's own never do (arrival.ts friendMargins). */
const isFriends = (margin: Margin): boolean => !canStar(margin);

/**
 * The offer for an episode's Margins, or undefined when the listener has made no Margin since the friend's (Swift
 * :30-32, :61). `margins` are all of the episode's Margins, the friend's included; the friend's are never offered
 * (Swift :27-29).
 */
export function replyBackOffer(margins: readonly Margin[]): ReplyBackOffer | undefined {
  const friends = margins.filter(isFriends);
  if (friends.length === 0) return undefined;
  const firstOpen = Math.min(...friends.map(time));

  // One layer per packet; a friend's Margin whose id names no packet stands alone.
  // A layer is an introduction layer (#4784) when its first Margin came in through an introduction link.
  const layers = new Map<string, { author: string; intro: boolean }>();
  for (const friend of [...friends].sort(madeBefore)) {
    const key = digestOf(friend.id) ?? friend.id;
    if (!layers.has(key)) layers.set(key, { author: friend.author as string, intro: friend.fromIntro === true });
  }
  const introOnly = [...layers.values()].every((layer) => layer.intro);

  const replies: Margin[] = [];
  const others: Margin[] = [];
  const answered: string[] = [];
  for (const margin of margins.filter((m) => !isFriends(m)).sort(madeBefore)) {
    const parent = margin.replyToId ? digestOf(margin.replyToId) : undefined;
    if (parent !== undefined && layers.has(parent)) {
      // Swift :52-54: a reply stays on offer, and the layer it answers is named once, in the order replies come.
      replies.push(margin);
      if (!answered.includes(parent)) answered.push(parent);
    } else if (time(margin) >= firstOpen) {
      others.push(margin);
    }
  }
  if (replies.length === 0 && others.length === 0) return undefined;

  // Swift :58-65: a friend with no name is "your friend", never a label.
  // Introduction layers are never named (#4784). With a real friend on the episode too, the words name only the real
  // friend, and a reply to the introduction alone reads as the listener's own Margins.
  const realKeys = [...layers].filter(([, layer]) => !layer.intro).map(([key]) => key);
  const answeredReal = answered.filter((key) => realKeys.includes(key));
  const ordered = introOnly ? [] : answeredReal.length > 0 ? answeredReal : realKeys;
  const friendLabels: string[] = [];
  for (const key of ordered) {
    const name = senderName(layers.get(key)?.author);
    if (name !== 'your friend' && !friendLabels.includes(name)) friendLabels.push(name);
  }
  return {
    replies,
    others,
    friendLabels,
    intro: introOnly,
    title: introOnly ? INTRO_SHARE_TITLE : `${answeredReal.length > 0 ? 'Share replies with' : 'Share your Margins with'} ${friendNames(friendLabels)}`,
    candidates: [...replies, ...others].sort(madeBefore),
  };
}

/**
 * The Margins the listener starts with picked, by the app's rule (Swift :19 `isPreselected`, #4107): when the offer holds
 * at least one reply, only the replies. The composers now record the link, so a Margin made while listening that
 * answers the friend's is a reply, and one that does not (the listener made it independent, or began it long after) is
 * the listener's own note and starts unpicked, as in the app. With no reply at all, the Margins made at or after `since`,
 * the moment this page was opened, start picked: Margins made before replies carried a link, or with no friend's Margin
 * just heard, were made while listening to the friend's, and with replies only every box started unticked and Send was
 * greyed out with no reason (#3784). An older note, which `others` can hold because the web stores no moment of opening,
 * stays unpicked, so a private note is never ticked for the listener. Stars (#4172) follow the app's rule: replies decide
 * when there are any; with none, any starred Margin in the list means only the starred ones start picked.
 */
export function preselected(offer: ReplyBackOffer, since: number = Number.POSITIVE_INFINITY): Set<string> {
  const picked = new Set(offer.replies.map((m) => m.id));
  if (picked.size > 0) return picked;
  // The app's rule (#4172): with no reply in the list, any starred Margin means "only the starred ones".
  const starred = offer.others.filter(isStarred);
  if (starred.length > 0) return new Set(starred.map((m) => m.id));
  for (const margin of offer.others) if (time(margin) >= since) picked.add(margin.id);
  return picked;
}

/**
 * The list Share shows when there is no reply offer but the listener has starred a Margin of their own on this episode
 * (#4172): all their own Margins, oldest first, the starred ones starting ticked (`starredPicks`). With nothing starred it is
 * undefined and Share is as before, no list. With an offer it is undefined too: the offer's list decides (`preselected`).
 * The friend's Margins are never in it, so they are never written.
 */
export function starredShareList(margins: readonly Margin[]): Margin[] | undefined {
  if (replyBackOffer(margins)) return undefined;
  const own = margins.filter(canStar);
  return own.some(isStarred) ? [...own].sort(madeBefore) : undefined;
}

/** The ticks `starredShareList` starts with: the starred Margins only. */
export function starredPicks(list: readonly Margin[]): Set<string> {
  return new Set(list.filter(isStarred).map((m) => m.id));
}

/** The Margins of a `starredShareList` to write for the picked ids, in the order the list shows them. */
export function pickedFromList(list: readonly Margin[], picked: ReadonlySet<string>): Margin[] {
  return list.filter((m) => picked.has(m.id));
}

/** A list Share shows with a tick on each row: the reply offer's, or the starred Margins' (#4172). With none, Share writes every Margin. */
export type SharedList = ReplyBackOffer | readonly Margin[];

/** Why Send and Save are greyed, in words. Undefined when something is picked. */
export function nothingPickedReason(offer: SharedList | undefined, toWriteCount: number, margins: readonly Margin[] = []): string | undefined {
  if (toWriteCount > 0) return undefined;
  if (offer) return 'Tick at least one Margin above to send it.';
  // Only a friend's Margins on the episode: say why nothing goes, in the app's words (#6183).
  return margins.some(isFriends) ? ONLY_FRIEND_MARGINS : 'There is nothing to share yet.';
}

/**
 * Why Share writes nothing when every Margin on the episode is a friend's: the iPhone app's
 * `ItemShareStart.onlyFriendMarginsMessage`, word for word (#6183).
 */
export const ONLY_FRIEND_MARGINS =
  'Share sends your own Margins, not the ones a friend sent you. Add a Margin of your own while you listen, then share it from here.';

/**
 * The Margins Share writes (#6183). Authorship decides before any pick: the offer's picks, the starred list's picks, or,
 * with neither, every Margin of the listener's own. A friend's Margin is never written, so a file never carries a
 * friend's voice under the listener's name (the packet has one sender for all its Margins).
 */
export function marginsToShare(
  margins: readonly Margin[],
  offer: ReplyBackOffer | undefined,
  starredList: readonly Margin[] | undefined,
  picked: ReadonlySet<string>,
): Margin[] {
  if (offer) return pickedMargins(offer, picked);
  if (starredList) return pickedFromList(starredList, picked);
  return margins.filter((m) => !isFriends(m));
}

/** The words on the button above the reply list: what the next tap does (#4093). */
export type SelectAllLabel = 'Select all' | 'Select none';

/** Whether every listed Margin is ticked. False for an empty list, which has no button. */
export function allPicked(candidates: readonly Margin[], picked: ReadonlySet<string>): boolean {
  return candidates.length > 0 && candidates.every((m) => picked.has(m.id));
}

/** "Select none" when everything listed is ticked, else "Select all": the label always says what the next tap does. */
export function selectAllLabel(everyPicked: boolean): SelectAllLabel {
  return everyPicked ? 'Select none' : 'Select all';
}

/**
 * The ticks the "Select all" / "Select none" button sets: every listed Margin to `value`, and nothing else. Only the
 * offer's candidates are passed, and the friend's own Margins are never among them (`replyBackOffer`).
 */
export function pickAll(candidates: readonly Margin[], value: boolean): Record<string, boolean> {
  return Object.fromEntries(candidates.map((m) => [m.id, value]));
}

/** The ticks the panel shows: the listener's own changes laid over the starting picks (#4093). */
export function currentPicks(
  candidates: readonly Margin[],
  changed: Readonly<Record<string, boolean>>,
  starting: ReadonlySet<string>,
): Set<string> {
  return new Set(candidates.map((m) => m.id).filter((id) => changed[id] ?? starting.has(id)));
}

/**
 * What a tap on "Select all" / "Select none" does to the listener's changes: the label says what the next tap does, so
 * it sets every listed Margin to the opposite of "all ticked" as the panel shows it now. The panel and its tests both
 * call this, so a double tap is two calls in order (#4319).
 */
export function selectAllTap(
  candidates: readonly Margin[],
  changed: Readonly<Record<string, boolean>>,
  starting: ReadonlySet<string>,
): Record<string, boolean> {
  return { ...changed, ...pickAll(candidates, !allPicked(candidates, currentPicks(candidates, changed, starting))) };
}

/** The writer's limit, said before the tap: undefined up to `LIMITS.margins` ticked. */
export function tooManyReason(pickedCount: number): string | undefined {
  return pickedCount > LIMITS.margins ? TOO_MANY_MARGINS : undefined;
}

/**
 * Why Send and Save are greyed, in words: nothing ticked, or too many ticked. The too-many sentence is said only where
 * a list lets the listener untick (an offer); with no list the writer's own error toast stays the only notice.
 */
export function whyNotShared(offer: SharedList | undefined, toWriteCount: number, margins: readonly Margin[] = []): string | undefined {
  return nothingPickedReason(offer, toWriteCount, margins) ?? (offer ? tooManyReason(toWriteCount) : undefined);
}

/**
 * What to say after the file is saved, when it is saved and not handed to a share sheet: the file goes nowhere until
 * the listener sends it. With a friend's Margins on the episode it names them (#3784). Whether it arrived is
 * `deliveryLine`'s to say.
 */
export function savedFileNextStep(offer: ReplyBackOffer): string | undefined {
  if (offer.intro) return undefined; // an introduction link names no one to send it to (#4784): today's toast says enough
  return `Send this file to ${friendNames(offer.friendLabels)} in a message.`;
}

/**
 * What to say once a file holding an answer has been saved or handed on (#3902): nothing here can see it arrive, and the
 * friend's app may offer "Tell <name> you got it" (`ReplyReceipt`). "Newer versions", because a friend on an older build
 * has no button, so hearing nothing must not read as a reply that failed or was ignored. `written` is the ids the file
 * holds; with no answer to a friend's Margin among them there is no line. An introduction link names no one (#4784).
 * On an `audience` link (one creator, many listeners, #6012) there is no friend to hear back from, so no line either.
 */
export function deliveryLine(margins: readonly Margin[], written: readonly string[], audience = false): string | undefined {
  if (audience) return undefined;
  const friends = new Map<string, string>();
  for (const friend of margins.filter((m) => isFriends(m) && m.fromIntro !== true)) {
    const key = digestOf(friend.id) ?? friend.id;
    if (!friends.has(key)) friends.set(key, senderName(friend.author));
  }
  const ids = new Set(written);
  const answered: string[] = [];
  for (const margin of margins.filter((m) => ids.has(m.id) && !isFriends(m)).sort(madeBefore)) {
    const parent = margin.replyToId ? digestOf(margin.replyToId) : undefined;
    const name = parent === undefined ? undefined : friends.get(parent);
    if (name !== undefined && !answered.includes(name)) answered.push(name);
  }
  if (answered.length === 0) return undefined;
  const named = answered.filter((name) => name !== 'your friend');
  const whom = friendNames(named);
  const many = named.length > 1;
  return `Spoken Margins can’t see when ${whom} ${many ? 'open' : 'opens'} it. Newer versions of the app give ${many ? 'them' : whom} a button to tell you it arrived.`;
}

/** One row of the reply list: the Margin's words, or "Voice Margin" with its length only when it has one. */
export function candidateLabel(margin: Margin, clock: (seconds: number) => string): string {
  if (margin.text) return margin.text;
  const seconds = margin.voice?.durationSeconds ?? 0;
  return seconds > 0 ? `Voice Margin, ${clock(seconds)}` : 'Voice Margin';
}

/**
 * The Margins to write for the picked ids, in the order they were made. Nothing outside the offer can go: a friend's
 * Margin never travels back, whatever ids are passed.
 */
/**
 * What the Share section lists, ticks and would write for `margins`: the reply offer or the starred list, with the
 * listener's own tick changes over the starting picks. `boxKept` says the link's reply box is ready (#4675). One
 * function, so a tap can ask what the Margins the store holds now would send (#7286).
 */
export function shareSelection(margins: readonly Margin[], changed: Readonly<Record<string, boolean>>, openedAt: number, boxKept: boolean) {
  const offer = replyBackOffer(margins);
  // With no offer, a starred Margin of the listener's own turns Share into a list of their Margins, the starred ones picked (#4172).
  const starredList = starredShareList(margins);
  // The one list with a tick on each row, whichever of the two it is; none leaves Share as it was, every Margin written.
  const listed = offer ? offer.candidates : starredList;
  // Screen B (#4675) needs a reply offer: with none of the listener's own Margins there is nothing to answer with, and an
  // introduction link never carries a box. Every other case is today's section.
  const boxed = boxKept && offer !== undefined && !offer.intro;
  const firstPicks = offer ? preselected(offer, openedAt) : starredList ? starredPicks(starredList) : new Set<string>();
  // A Margin already sent back through a link starts unticked; a later one starts ticked as usual (#4675).
  const starting = boxed && listed ? withoutSent(firstPicks, listed) : firstPicks;
  const picked = currentPicks(listed ?? [], changed, starting);
  // Only the listener's own Margins are ever written (#6183): with no list, a friend's are left out, never signed as theirs.
  const toWrite = marginsToShare(margins, offer, starredList, picked);
  return { offer, starredList, listed, boxed, starting, picked, toWrite };
}

/**
 * Whether two writes would hold the same Margins, in any order, none of them sent since: a row ticked by hand stays
 * ticked when another tab sends it, and the listener should see "Sent" before it goes again.
 */
export const sameMargins = (a: readonly Margin[], b: readonly Margin[]): boolean =>
  a.length === b.length && a.every((m) => b.some((other) => other.id === m.id && other.sentThrough === m.sentThrough));

/** Said at a tap when the store holds other Margins than the list showed: nothing was sent, and the list is now right. */
export const SHARE_LIST_CHANGED = 'Your Margins changed in another tab, so nothing was sent. Check the list, then tap again.';

/** Said at a tap when the store can't be read: what is shared is what this tab holds. */
export const SHARE_LIST_UNCHECKED = 'This browser couldn’t check for changes made in other tabs.';

export function pickedMargins(offer: ReplyBackOffer, picked: ReadonlySet<string>): Margin[] {
  return offer.candidates.filter((m) => picked.has(m.id));
}

/**
 * The card after the listener saves a Margin on an item a friend sent: what Share will do with it. The owner approved
 * the words on 2026-11-06: "Your Margin is saved. Share sends it to {sender}. You pick which of your Margins go."
 * It shows only where there is a reply-back offer (a friend's Margins and one of the listener's), so an item of the
 * listener's own gets nothing. It replaces the "That was X's last Margin" card but never the countdown (`nowCard`), until
 * a friend's Margin plays (the screen clears it then); an episode that can't play keeps its own card. No button: Share is on the screen.
 * Once all of them went through the link's reply box it is gone (#6851).
 */
export function savedMarginCard(
  margins: readonly Margin[], cue: MarginCue | undefined, box?: ReplyBoxSender,
): { sentence: string } | undefined {
  if (cue && (cue.kind === 'unplayable' || cue.kind === 'unplayable-done')) return undefined;
  const offer = replyBackOffer(margins);
  // Every Margin it offers has already gone back through a link's reply box (#6851): nothing is left to tell them to send.
  if (!offer || offer.candidates.every(isSent)) return undefined;
  if (offer.intro) return { sentence: 'Your Margin is saved in this browser. It stays here unless you share it.' };
  // The link carried a reply part (#4675): Share's primary button is "Send to <sender>", so the card names that.
  if (box) return { sentence: savedCardWithBox(box.sender) };
  return { sentence: `Your Margin is saved. Share sends it to ${friendNames(offer.friendLabels)}. You pick which of your Margins go.` };
}

/**
 * What the Now Playing card shows (#4092). After a save, the saved sentence sits on top of the countdown instead of
 * replacing it, so Skip does not go missing until a friend's Margin plays: the web has no transport Next button, the
 * card's Skip is its only jump. The sentence still replaces "That was X's last Margin" (nothing is left to skip to), and
 * an episode that can't play keeps its own card alone.
 */
export function nowCard(
  margins: readonly Margin[], cue: MarginCue | undefined, saved: boolean, box?: ReplyBoxSender,
): { saved?: string; cue?: MarginCue } {
  const sentence = saved ? savedMarginCard(margins, cue, box)?.sentence : undefined;
  if (sentence === undefined) return { cue };
  if (cue?.kind === 'countdown') return { saved: sentence, cue };
  return { saved: sentence };
}
