// The web player's two kept places (#6682, Design on the issue 2026-12-22): the lane at the top of the bottom dock and
// the one status line under Play. Their room is laid out from the first frame, so what arrives in them on its own never
// moves a button (Cole, 2026-12-18: "never, ever have a button shift underneath someone's finger"). What each says is
// picked in logic/now-status.ts.
import { useEffect, useLayoutEffect, useRef, useState, type MouseEvent, type ReactNode } from 'react';
import type { Margin } from '../../shared/model.ts';
import { SpeakerIcon } from '../icons.tsx';
import { contextTitle } from '../logic/arrival-card.ts';
import { friendMargins, marginSenderName, readsAloud, speakingLine } from '../logic/arrival.ts';
import { copyLength, inlineMarginClock } from '../logic/margin-autoplay.ts';
import { SWAP_GUARD_MS, insideSwapGuard, statusLine, type StatusFacts } from '../logic/now-status.ts';
import { usePlayer } from '../player.tsx';
import { FriendHelpLink } from './FriendHelpLink.tsx';

/**
 * A place whose control can change by itself (the lane; the dock while the app card comes and goes). For 500 ms after
 * its `swapKey` changes, a tap, a key press or a switch press on it does nothing: a click handler checks the time, so
 * a thumb already on its way down lands on nothing new. `aria-disabled` says so while it lasts. The first render is
 * not a swap: what was there when the page opened is the listener's to tap at once.
 */
export function GuardedSwap({ swapKey, className, children, testId }: { swapKey: string; className?: string; children: ReactNode; testId?: string }) {
  const swappedAt = useRef<number | undefined>(undefined);
  const firstKey = useRef(swapKey);
  const [settling, setSettling] = useState(false);
  useLayoutEffect(() => {
    if (swappedAt.current === undefined && swapKey === firstKey.current) return;
    swappedAt.current = performance.now();
    setSettling(true);
    const done = window.setTimeout(() => setSettling(false), SWAP_GUARD_MS);
    return () => window.clearTimeout(done);
  }, [swapKey]);
  const guard = (event: MouseEvent) => {
    if (!insideSwapGuard(performance.now(), swappedAt.current)) return;
    event.preventDefault();
    event.stopPropagation();
  };
  return (
    <div className={className} role="group" aria-disabled={settling || undefined} data-settling={settling || undefined} onClickCapture={guard} data-testid={testId}>
      {children}
    </div>
  );
}

/**
 * The hidden status a screen reader hears when a friend's Margin comes up (#3058): who, which of how many, the moment
 * and the words. The visible words are the status line's.
 */
export function ArrivedStatus({ margins }: { margins: readonly Margin[] }) {
  const player = usePlayer();
  const arrived = player.arrived;
  if (!arrived) return null;
  const { margin } = arrived;
  const words = margin.text ?? (margin.voice ? 'A spoken Margin' : '');
  const line = speakingLine(margin, margins, friendMargins(margins)[0]?.author);
  return (
    <div className="visually-hidden" role="status" data-testid="arrived-margin">
      <p>
        <strong>{arrived.blocked ? `${line.title}, waiting for Play` : line.title}</strong>
        {line.position && <span> · {line.position}</span>}
      </p>
      <p>
        {margin.author ? <strong>{margin.author}</strong> : null} {inlineMarginClock(margin, copyLength(player.measuredDuration, player.time))}: {words}
      </p>
    </div>
  );
}

/** What the playing Margin gives the status line: whose, the words, and whether a voice is this browser's. */
export function playingFacts(margins: readonly Margin[], arrived: { margin: Margin; context?: unknown }): StatusFacts['playing'] {
  const { margin } = arrived;
  const sender = friendMargins(margins)[0]?.author;
  const who = margin.author ? marginSenderName(margin, sender).replace(/^your friend/, 'Your friend') : 'You';
  const canSpeak = typeof window !== 'undefined' && 'speechSynthesis' in window;
  const written = readsAloud(margin);
  return {
    who,
    words: margin.text ?? '',
    deviceVoice: written && canSpeak && margin.author !== undefined,
    shownOnly: written && !canSpeak,
    ...(arrived.context ? { context: contextTitle(marginSenderName(margin, sender), { noun: 'episode', namedWords: true }) } : {}),
  };
}

/**
 * The one line under Play. Its room is always there (one line of text, which grows with the browser's text zoom); what
 * fills it is `statusLine`'s pick. A friend's Margin's copy-length note moves here once the Margin ends. While it says the
 * episode can't play, the player shows no toast of its own for it (#3356).
 */
export function NowStatus({ facts, arrivedNote, sayingFailure }: { facts: Omit<StatusFacts, 'lengthNote'> & { cueNote?: string }; arrivedNote?: string; sayingFailure: boolean }) {
  const player = usePlayer();
  const { registerFailureCard } = player;
  // A layout effect: the line and the player's notice are settled before the screen paints, so never both.
  useLayoutEffect(() => (sayingFailure ? registerFailureCard() : undefined), [sayingFailure, registerFailureCard]);
  // The last friend's Margin's length note, kept for after it ends.
  const [lastNote, setLastNote] = useState<string>();
  useEffect(() => {
    if (arrivedNote !== undefined) setLastNote(arrivedNote);
  }, [arrivedNote]);
  const { cueNote, ...rest } = facts;
  const lengthNote = cueNote ?? lastNote;
  const line = statusLine({ ...rest, ...(lengthNote !== undefined && { lengthNote }) });
  return (
    <p className="now-status" data-testid="now-status" data-kind={line?.kind ?? 'empty'}>
      <span className="now-status-words">
        {line?.lead !== undefined && <strong>{line.lead}</strong>}
        {line?.lead !== undefined && line.join === 'speaker' && (
          <span className="now-status-glyph">
            <SpeakerIcon size={16} />
          </span>
        )}
        {line?.lead !== undefined && line.join === 'colon' && line.text !== '' && ': '}
        {line?.lead !== undefined && line.join === 'space' && ' '}
        {line?.text}
      </span>
      {/* Outside the words, so "…" never swallows it. */}
      {line?.help && <FriendHelpLink topic="cant-hear" inline />}
    </p>
  );
}
