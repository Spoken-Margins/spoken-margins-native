// What the web player's two kept places hold (#6682, Design on the issue 2026-12-22): the lane at the top of the bottom
// dock, and the one status line under Play. Both keep their room from the first frame, so nothing that arrives on its
// own (playback, a timer, async work) moves a button under the listener's finger (Cole, 2026-12-18: "never, ever have a
// button shift underneath someone's finger"). These functions only pick what each place says; the screens draw it.

/** What the lane can hold, in the order it wins: the first that applies is drawn. */
// Two changes from the Design's order (Defaults taken on #6682): Sent and Answer come right after a blocked clip, above
// Margins off, Hear without the episode and the landing offer, so an answer row's 8 s always runs on screen and "Sent to X"
// always shows. Each is short-lived and the item under it comes back when it goes.
// A file whose episode can't play offers Hear without the episode before the landing offer, whose Play would fail.
export const LANE_ORDER = ['blocked', 'sent', 'answer', 'off', 'unplayable', 'landing', 'skip', 'next', 'again', 'done'] as const;
export type LaneKind = (typeof LANE_ORDER)[number];

/**
 * - `off`: Margins off for this listen (#5689).
 * - `blocked`: the browser wouldn't start a friend's clip; "Play X's Margin".
 * - `landing`: a file just opened and waits for a tap (#3039).
 * - `unplayable`: the episode can't play here; "Hear without the episode" (#3356).
 * - `sent`: "Sent to X" after an answer (#5802).
 * - `answer`: the 8-second "Answer X" row (#5802).
 * - `skip`: a friend's Margin plays; "Skip Margin".
 * - `next`: "Next Margin in 0:30".
 * - `again`: the second listen's "Skip to … Margins" (#5637).
 * - `done`: "That was X's last Margin" (#5857).
 */
export type LaneFacts = Partial<Record<LaneKind, boolean>>;

export function laneItem(facts: LaneFacts): LaneKind | undefined {
  return LANE_ORDER.find((kind) => facts[kind] === true);
}

/**
 * Whether the lane's room is laid out: on an episode with at least one Margin, or with Margins off for this listen. An
 * episode with none loses no room; the listener's own first saved Margin brings it, which is their own act. A lane item
 * that turns up anyway (a landing file before its Margins are stored) still gets the room.
 */
export function keepsLane(marginCount: number, quiet: boolean, item: LaneKind | undefined): boolean {
  return marginCount > 0 || quiet || item !== undefined;
}

/** How the bold lead joins the words: a speaker glyph (a voice is playing), a colon, or a plain space. */
export type StatusJoin = 'speaker' | 'colon' | 'space';

/** One line: an optional bold lead, then the words. `kind` names which rule picked it. */
export interface StatusLine {
  readonly kind: 'unplayable' | 'playing' | 'waiting' | 'answer' | 'sent' | 'saved' | 'loading' | 'length' | 'idle';
  readonly lead?: string;
  readonly join?: StatusJoin;
  readonly text: string;
  /** The unplayable sentence carries its "Why?" help link. */
  readonly help?: boolean;
}

/** The Margin sounding now, as the line shows it. */
export interface PlayingFacts {
  /** "Web fixture", "Your friend", or "You" for the listener's own. */
  readonly who: string;
  /** The Margin's words, or '' for a spoken one with none written out. */
  readonly words: string;
  /** A written Margin read by this browser's voice: the line says so, so a synthetic voice never passes for the sender's. */
  readonly deviceVoice: boolean;
  /** A written Margin this browser can't read aloud: shown, not heard. */
  readonly shownOnly: boolean;
  /** While the voice reads the episode's words before it (#5265): that title leads instead. */
  readonly context?: string;
}

export interface StatusFacts {
  /** The episode can't play here (#3356): its sentence. */
  readonly unplayable?: string;
  readonly playing?: PlayingFacts;
  /** The browser wouldn't start the clip: whose ("Web fixture’s", "Your"), and the words. */
  readonly waiting?: { readonly whose: string; readonly words: string };
  /** The answer row is in the lane: whose Margin, its moment ("2:05") and words. */
  readonly answer?: { readonly who: string; readonly at: string; readonly words: string };
  /** An answer was sent: the Sent line's second sentence. */
  readonly sent?: string;
  /** The listener just saved a Margin (2026-11-06): what Share does with it. */
  readonly saved?: string;
  readonly loading?: boolean;
  /** The copy-length note (#4614). */
  readonly lengthNote?: string;
  /** Between Margins on an episode that has some. */
  readonly idle?: IdleFacts;
}

export interface IdleFacts {
  /** The friend's Margins on this episode, and the sender's name; 0 on the listener's own episode. */
  readonly friendCount: number;
  readonly sender: string;
  readonly ownCount: number;
  /** Where the next Margin sits ("2:05"), when one is ahead and Margins are on. */
  readonly nextAt?: string;
  /** The same count the Margins tab's badge shows (`unheardCount(rows)`), so they never disagree. */
  readonly unheard: number;
  readonly quiet: boolean;
}

/** The line under Play, by the Design's order: the first that applies wins. Undefined: an empty line (its room stays). */
export function statusLine(facts: StatusFacts): StatusLine | undefined {
  if (facts.unplayable !== undefined) return { kind: 'unplayable', text: facts.unplayable, help: true };
  const playing = facts.playing;
  if (playing) {
    if (playing.context !== undefined) return { kind: 'playing', lead: playing.context, join: 'speaker', text: '' };
    if (playing.shownOnly) return { kind: 'playing', lead: playing.who, join: 'colon', text: playing.words };
    const words = playing.deviceVoice ? `(your device’s voice) ${playing.words}` : playing.words;
    return { kind: 'playing', lead: playing.who, join: 'speaker', text: words };
  }
  if (facts.waiting) return { kind: 'waiting', lead: `${facts.waiting.whose} Margin is waiting`, join: 'colon', text: facts.waiting.words };
  if (facts.answer) return { kind: 'answer', lead: facts.answer.who, join: 'space', text: `${facts.answer.at}: ${facts.answer.words}` };
  if (facts.sent !== undefined) return { kind: 'sent', text: facts.sent };
  if (facts.saved !== undefined) return { kind: 'saved', text: facts.saved };
  if (facts.loading) return { kind: 'loading', text: 'Loading audio…' };
  if (facts.lengthNote !== undefined) return { kind: 'length', text: facts.lengthNote };
  if (facts.idle) {
    const text = idleText(facts.idle);
    if (text) return { kind: 'idle', text };
  }
  return undefined;
}

/** "2 Margins from Web fixture · next at 2:05", "· 1 not heard yet", "· all heard"; "2 of your Margins · next at 2:05". */
export function idleText(idle: IdleFacts): string | undefined {
  const { friendCount, ownCount } = idle;
  if (friendCount === 0 && ownCount === 0) return undefined;
  const head =
    friendCount > 0
      ? `${friendCount} ${friendCount === 1 ? 'Margin' : 'Margins'} from ${idle.sender}`
      : ownCount === 1
        ? 'Your Margin'
        : `${ownCount} of your Margins`;
  if (idle.quiet) return `${head} · off for this listen`;
  if (idle.nextAt !== undefined) return `${head} · next at ${idle.nextAt}`;
  if (friendCount === 0) return head;
  return idle.unheard > 0 ? `${head} · ${idle.unheard} not heard yet` : `${head} · all heard`;
}

/** How long a control that came into the lane or dock by itself ignores a tap (Design, default 5: a moving thumb). */
export const SWAP_GUARD_MS = 500;

/** Whether a tap at `now` lands inside the guard after a swap at `swappedAt` (both in ms on one clock). */
export function insideSwapGuard(now: number, swappedAt: number | undefined): boolean {
  return swappedAt !== undefined && now - swappedAt >= 0 && now - swappedAt < SWAP_GUARD_MS;
}

/**
 * The second listen's label split so the name alone gives way with "…": "Skip to " + "Ben (synthetic test)" +
 * "’s Margins · 1 min". Without a name ("the", "your"), nothing truncates.
 */
export function againParts(whose: string, minutes: number): { before: string; name?: string; after: string } {
  const tail = `Margins · ${minutes} min`;
  if (whose.endsWith('’s')) return { before: 'Skip to ', name: whose.slice(0, -2), after: `’s ${tail}` };
  return { before: `Skip to ${whose} `, after: tail };
}
