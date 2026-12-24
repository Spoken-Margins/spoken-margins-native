// The Margins tab inside playback and the arrival preview's list (owner's prototype v3, part of #3216). What the list
// shows, in which order, which Margin is heard, where a start control goes and what Next Margin does are decided in
// logic/margins-control-center.ts, from the cases SessionKit also runs; this file only draws them.
//
// Owner rules this keeps: the player never moves the listener by itself (every jump here is a button the listener taps);
// unheard is a blue bar and dot (#56B4E9) with a spoken "Unheard", never bold or bigger, and heard rows are greyed with a
// check and the word "Heard", so no state rests on colour alone.
import { useLayoutEffect, useRef, useState } from 'react';
import { formatClock } from '../../shared/clock.ts';
import type { Margin } from '../../shared/model.ts';
import { useData } from '../data.tsx';
import { BubbleIcon, BubbleOffIcon, CheckIcon, CloseIcon, DownIcon, PlayIcon, SkipBackIcon, SkipIcon, StarIcon } from '../icons.tsx';
import {
  AUTOPLAY_CHOICES, CONSTANTS, LABELS, autoplayTitle, threads, type Autoplay, type NextMargin, type Row,
} from '../logic/margins-control-center.ts';
import { plainError } from '../logic/messages.ts';
import { AFTER_OTHERS_START, AFTER_OTHERS_WORDS, firesByItself } from '../logic/margin-autoplay.ts';
import { replyMarginName } from '../logic/reply-words.ts';
import type { SecondListen } from '../logic/quiet-listen.ts';
import { againParts } from '../logic/now-status.ts';
import { shownStar, starTapWrites } from '../logic/star.ts';
import { NotSavedError } from '../logic/storage.ts';
import { useUi } from '../ui.tsx';

export type MarginsFilter = 'all' | 'mine' | 'shared';
const FILTERS: Array<{ id: MarginsFilter; label: string }> = [
  { id: 'all', label: 'All' },
  { id: 'mine', label: 'Mine' },
  { id: 'shared', label: 'Shared' },
];

/** "You" for the listener's own Margin, the friend's name otherwise. */
export const displaySender = (sender: string): string => (sender === CONSTANTS.ownSender ? 'You' : sender);

const clock = (ms: number | null) => (ms === null ? '' : formatClock(ms / 1000));

/** The Autoplay control: one compact button, and a menu of the three choices under its title. */
export function AutoplayMenu({ autoplay, onChange }: { autoplay: Autoplay; onChange: (next: Autoplay) => void }) {
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    if (!open) return;
    const close = (event: Event) => {
      if (!box.current?.contains(event.target as Node)) setOpen(false);
    };
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') setOpen(false);
    };
    document.addEventListener('pointerdown', close);
    document.addEventListener('keydown', onKey);
    return () => {
      document.removeEventListener('pointerdown', close);
      document.removeEventListener('keydown', onKey);
    };
  }, [open]);
  // The button's short word is the first word of the menu's own label ("Unheard Margins" reads "Unheard").
  const short = autoplayTitle(autoplay).split(' ')[0];
  return (
    <div className="mc-autoplay" ref={box}>
      <button
        type="button"
        className="mc-autoplay-button"
        aria-haspopup="menu"
        aria-expanded={open}
        aria-label={`Autoplay: ${autoplayTitle(autoplay)}`}
        onClick={() => setOpen((o) => !o)}
      >
        Autoplay <b>{short}</b>
        <DownIcon />
      </button>
      {open && (
        <div className="mc-menu" role="menu" aria-label={LABELS.autoplayMenuTitle}>
          <p className="mc-menu-title">{LABELS.autoplayMenuTitle}</p>
          {AUTOPLAY_CHOICES.map((choice) => (
            <button
              key={choice}
              type="button"
              role="menuitemradio"
              aria-checked={autoplay === choice}
              onClick={() => {
                onChange(choice);
                setOpen(false);
              }}
            >
              <span className="mc-menu-check">{autoplay === choice && <CheckIcon size={18} />}</span>
              {autoplayTitle(choice)}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

/** The star on the listener's own Margin: flips at once, held until the stored Margin agrees (as MarginRow's does). */
function RowStar({ margin }: { margin: Margin }) {
  const data = useData();
  const { toast } = useUi();
  const [pending, setPending] = useState<boolean>();
  const writes = useRef(0);
  const starred = shownStar(pending, margin.starred === true);
  const flip = async () => {
    const next = starTapWrites(pending, margin.starred === true);
    setPending(next);
    writes.current += 1;
    try {
      await data.setStarred(margin.id, next);
    } catch (error) {
      if (!(error instanceof NotSavedError)) toast(`The star wasn’t kept: ${plainError(error)}`, 'problem');
    } finally {
      writes.current -= 1;
      if (writes.current === 0) setPending(undefined);
    }
  };
  return (
    <button type="button" className="mc-star" aria-label="Star for sharing" aria-pressed={starred} onClick={() => void flip()}>
      <StarIcon filled={starred} />
    </button>
  );
}

export interface ListProps {
  /** Arrival preview rows say "Start with this Margin"; the Margins tab's say "Jump to this Margin". */
  context: 'arrival' | 'playback';
  rows: readonly Row[];
  /** The stored Margins behind the rows, for the star (missing on the arrival preview of a packet not yet stored). */
  margins: ReadonlyMap<string, Margin>;
  playheadMs: number;
  /** The Margin sounding now, marked "Playing". */
  playingId?: string;
  autoplay: Autoplay;
  onAutoplay: (next: Autoplay) => void;
  onStart: (row: Row) => void;
  /** A friend's row gets Reply, as on Now's list (Cole, 2026-12-04): it opens the composer answering that Margin. */
  onReply?: (margin: Margin) => void;
}

/** The source's words a Margin follows, as "After “…”": on a Margins row and on the card a browser can't play (#5265). */
export function LeadInLine({ text }: { text: string }) {
  return (
    <p className="mc-leadin">
      <span className="mc-leadin-after">After</span> “{text}”
    </p>
  );
}

function MarginRowView({ row, parent, props }: { row: Row; parent: Row | undefined; props: ListProps }) {
  const [expanded, setExpanded] = useState(false);
  const [cut, setCut] = useState(false);
  const textRef = useRef<HTMLParagraphElement>(null);
  useLayoutEffect(() => {
    const el = textRef.current;
    // "See more" only where the two lines cut the words.
    if (el && !expanded) setCut(el.scrollHeight > el.clientHeight + 2);
  }, [row.words, expanded]);
  const playing = props.playingId === row.id;
  const own = row.hearing === 'yours';
  const stored = props.margins.get(row.id);
  const who = displaySender(row.sender);
  const state = playing ? 'playing' : row.hearing;
  const ahead = row.timeMs !== null && row.timeMs > props.playheadMs;
  return (
    <div className={`mc-row mc-${state}${row.depth > 0 ? ' mc-reply' : ''}`} role="group" aria-label={row.timeMs === null ? `${who}’s Margin, ${AFTER_OTHERS_WORDS.toLowerCase()}` : `${who}’s Margin at ${clock(row.timeMs)}`} data-testid="mc-row" data-margin-id={row.id}>
      {/* "to <name>" or "Plays after the others" takes too much of one line for the name to share it (#6864). */}
      <p className={`mc-head${row.depth > 1 || row.timeMs === null ? ' mc-long' : ''}`}>
        {state === 'unheard' && <span className="mc-dot" aria-hidden="true" />}
        <span className="mc-who">{who}</span>
        {row.depth > 1 && parent && <span className="mc-to">to {displaySender(parent.sender)}</span>}
        {/* No time in this copy: it plays when the episode ends, after the others (as the app says it). */}
        <span>{row.timeMs === null ? AFTER_OTHERS_WORDS : clock(row.timeMs)}</span>
        {/* Always there: at very large text it is a line of its own, held whether or not it says anything (#6864). */}
        <span className="mc-state">
          {state === 'playing' && <span className="mc-playtag">Playing</span>}
          {state === 'heard' && (
            <span className="mc-heardtag">
              <CheckIcon size={14} /> Heard
            </span>
          )}
        </span>
        {state === 'unheard' && <span className="visually-hidden">Unheard</span>}
        <span className="mc-spacer" />
        {own && stored && <RowStar margin={stored} />}
      </p>
      {row.note && <p className="mc-note">{row.note}</p>}
      {row.depth === 0 && row.leadIn && <LeadInLine text={row.leadIn} />}
      {row.words === null ? (
        <p className="mc-placeholder">No transcript yet</p>
      ) : (
        <p ref={textRef} className={`mc-text${expanded ? ' is-expanded' : ''}`}>
          {row.words}
        </p>
      )}
      <div className="mc-acts">
        {row.words !== null && (cut || expanded) && (
          <button type="button" className="mc-more" aria-expanded={expanded} onClick={() => setExpanded((e) => !e)}>
            {expanded ? 'See less' : 'See more'}
          </button>
        )}
        {props.onReply && !own && stored && firesByItself(stored) && (
          <button type="button" className="mc-reply-button" aria-label={replyMarginName(row.timeMs === null ? { author: stored.author, atSeconds: Number.NaN } : stored)} onClick={() => props.onReply?.(stored)} data-testid="mc-reply">
            Reply
          </button>
        )}
        {/* A Margin with no time (after the others) plays where the listener is when tapped, as in the app. While its
            Margin plays, the start keeps its room, hidden and out of reach, so Reply beside it never moves (#6682). */}
        {(row.startHereMs !== null || row.timeMs === null) && (
          <button
            type="button"
            className="mc-start"
            // Hidden this way, it can't be tapped, focused or read, and its room stays.
            style={playing ? { visibility: 'hidden' } : undefined}
            onClick={() => props.onStart(row)}
          >
            {props.context === 'arrival' || row.timeMs === null ? <PlayIcon size={18} /> : ahead ? <SkipIcon /> : <SkipBackIcon />}
            {row.timeMs === null ? AFTER_OTHERS_START : LABELS.rowStart[props.context]}
          </button>
        )}
      </div>
    </div>
  );
}

/** The filters, the Autoplay menu and the threaded list. */
export function MarginsControlList(props: ListProps) {
  const [filter, setFilter] = useState<MarginsFilter>('all');
  const all = threads(props.rows);
  const shown = all.filter((thread) =>
    filter === 'all' ? true : filter === 'mine' ? thread.some((r) => r.hearing === 'yours') : thread.some((r) => r.hearing !== 'yours'),
  );
  const byId = new Map(props.rows.map((r) => [r.id, r]));
  return (
    <div className="mc-list">
      <div className="mc-controls">
        <div className="mc-filter" role="group" aria-label="Show">
          {FILTERS.map(({ id, label }) => (
            <button key={id} type="button" aria-pressed={filter === id} onClick={() => setFilter(id)}>
              {filter === id && <CheckIcon size={16} />}
              {label}
            </button>
          ))}
        </div>
        <AutoplayMenu autoplay={props.autoplay} onChange={props.onAutoplay} />
      </div>
      {shown.length === 0 && <p className="mc-empty">{all.length === 0 ? 'No Margins yet.' : 'No Margins in this filter.'}</p>}
      {shown.map((thread) => (
        <div key={thread[0].id} className="mc-thread">
          <MarginRowView row={thread[0]} parent={undefined} props={props} />
          {thread.length > 1 && (
            <div className="mc-replies">
              {thread.slice(1).map((row) => (
                <MarginRowView key={row.id} row={row} parent={row.parentId ? byId.get(row.parentId) : undefined} props={props} />
              ))}
            </div>
          )}
        </div>
      ))}
    </div>
  );
}

/**
 * The floating Next Margin pill, which also says the Margins' state (#5689). By priority:
 * 1. Off for this listen: "Margins off" with the struck bubble; a tap turns them on. Shown whatever is ahead.
 * 2. A Margin ahead: a leading bubble segment that turns them off for this listen, then Next Margin and the countdown.
 * 3. Nothing ahead and a second listen can start: "Skip to Sam's Margins · 2 min", filled; it rises in.
 * Otherwise hidden.
 */
export function NextMarginPill({
  next,
  quiet = false,
  again = null,
  onPress,
  onQuiet = () => undefined,
  onAgain = () => undefined,
  onSkip,
  done,
  onHideDone = () => undefined,
}: {
  next: NextMargin | null;
  /** Every one of the sender's Margins was heard and the last is behind (#5857): "That was X's last Margin", tap to hide. */
  done?: { who: string };
  onHideDone?: () => void;
  quiet?: boolean;
  /** A friend's Margin is playing: the pill is how to be done with it and carry on from here (#4473, #5801). */
  onSkip?: () => void;
  again?: SecondListen | null;
  onPress: (next: NextMargin) => void;
  onQuiet?: (on: boolean) => void;
  onAgain?: (again: SecondListen) => void;
}) {
  if (quiet) {
    return (
      <div className="mc-pill mc-pill-off" data-testid="margins-pill">
        <button type="button" className="mc-pill-main" aria-label="Margins off for this listen. Tap to turn them on." onClick={() => onQuiet(false)} data-testid="margins-off">
          <BubbleOffIcon size={20} />
          Margins off
        </button>
      </div>
    );
  }
  if (onSkip) {
    return (
      <div className="mc-pill" data-testid="margins-pill">
        <button type="button" className="mc-next" aria-label="Skip this Margin" onClick={onSkip} data-testid="skip-margin">
          <SkipIcon />
          Skip Margin
        </button>
      </div>
    );
  }
  if (next) {
    return (
      <div className="mc-pill" data-testid="margins-pill">
        {/* No on/off switch here (Cole, 2026-12-04, #5801: "completely unclear"): Margins on or off is set once, on the
            arrival ("Margins later"), and "Margins off" above turns them back on. */}
        <button type="button" className="mc-next" aria-label={`Next Margin, in ${next.countdown}`} onClick={() => onPress(next)} data-testid="next-margin">
          <SkipIcon />
          Next Margin in <span className="mc-next-clock">{next.countdown}</span>
        </button>
      </div>
    );
  }
  if (done && !again) {
    return (
      <div className="mc-pill mc-pill-done" data-testid="margins-pill">
        {/* One button, like "Margins off": a label beside a separate ✕ was the two-part shape Cole called unclear (#5801). */}
        <button type="button" className="mc-pill-main" aria-label={`That was ${done.who}’s last Margin. Tap to hide.`} onClick={onHideDone} data-testid="margins-done">
          <BubbleIcon size={20} />
          {/* A long name gives way, never "last Margin": the name alone shrinks and ends in "…". */}
          <span className="mc-done-words">
            <span className="mc-done-fixed">That was{'\u00a0'}</span>
            <span className="mc-done-who">{done.who}</span>
            <span className="mc-done-fixed">’s last Margin</span>
          </span>
          <CloseIcon />
        </button>
      </div>
    );
  }
  if (again) {
    const parts = againParts(again.whose, again.minutes);
    return (
      <div className="mc-pill mc-pill-again" data-testid="margins-pill">
        <button type="button" className="mc-pill-main" aria-label={again.label} onClick={() => onAgain(again)} data-testid="skip-to-margins">
          <BubbleIcon size={20} />
          {/* One line: a long name alone gives way with "…", in one span with "’s Margins" (#6682). */}
          <span className="mc-done-words">
            <span className="mc-done-fixed">{parts.before.replace(/ $/, '\u00a0')}</span>
            {parts.name !== undefined && <span className="mc-done-who">{parts.name}</span>}
            <span className="mc-done-fixed">{parts.after}</span>
          </span>
        </button>
      </div>
    );
  }
  return null;
}
