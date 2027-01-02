// The answer offer, the Sent line and the one app card a friend meets in the browser (#5802; Design on the issue,
// 2026-12-09). When the sender's Margin ends by itself, their card grows a row, "Answer Maya", with Aa and a microphone,
// for 8 seconds while playback goes on; after an answer, the same card says "Sent to Maya"; after the sender's last Margin
// or a sent answer, whichever is first, one card offers the app and a look at what it does. One ask at a time: the card
// waits while a row or a composer shows. The decisions are in logic/answer-prompt.ts and logic/app-invite.ts.
import { useEffect, useRef, useState, type FocusEvent, type PointerEvent } from 'react';
import { formatClock } from '../../shared/clock.ts';
import type { Margin } from '../../shared/model.ts';
import { BubbleIcon, CheckIcon, CloseIcon, MicIcon } from '../icons.tsx';
import { ANSWER_OFFER_COUNTS_AFTER_MS, ANSWER_OFFER_MS, answerWords, countOffer, countsAsSeen } from '../logic/answer-prompt.ts';
import { APP_OFFER_WORDS } from '../logic/app-invite.ts';
import { browserStorage } from '../logic/position-mirror.ts';
import { sentLine } from '../logic/reply-send.ts';
import { copyLength, inlineMarginClock } from '../logic/margin-autoplay.ts';
import { usePlayer } from '../player.tsx';
import { closingOnEscape } from '../frame-escape.ts';
import { Layer } from '../Layer.tsx';

function prefersReducedMotion(): boolean {
  return typeof window !== 'undefined' && typeof window.matchMedia === 'function' && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
}

/**
 * The answer row in Now Playing's lane (#6682): "Answer Maya" with Aa and a microphone in a 48 px capsule at the top of
 * the dock, where the pill was, so it pushes nothing and covers nothing. The sender's words are on the status line under
 * Play. On the Margins tab, where there is no status line, the title adds the Margin's moment ("Answer Maya · 2:05").
 */
export function LaneAnswer({
  margin,
  who,
  withMoment,
  onSpeak,
  onType,
  onLeave,
}: {
  margin: Margin;
  /** The sender's name ("Maya", or "your friend"). */
  who: string;
  withMoment: boolean;
  onSpeak: () => void;
  onType: () => void;
  /** The 8 seconds ran out. */
  onLeave: () => void;
}) {
  const player = usePlayer();
  const words = answerWords(who);
  return (
    <section className="answer-lane" aria-label={words.title} data-testid="answer-card" data-counts-after={ANSWER_OFFER_COUNTS_AFTER_MS}>
      <AnswerOfferRow who={who} suffix={withMoment ? ` · ${inlineMarginClock(margin, copyLength(player.measuredDuration, player.time))}` : undefined} onSpeak={onSpeak} onType={onType} onLeave={onLeave} />
    </section>
  );
}

/**
 * The answer row itself, "Answer Maya" with Aa and a microphone, and its draining bar: in the sender's card in Now
 * Playing, and on the sender's row of the listen-here card (#6054). The 8 seconds stop while a finger, the pointer or
 * focus is in the row; it counts as one of the browser's two offers once at least half of it has been on screen for 3 s.
 */
export function AnswerOfferRow({
  who,
  suffix,
  onSpeak,
  onType,
  onLeave,
  onClose,
}: {
  who: string;
  /** Said after the title: " · 2:05" in the lane on the Margins tab, which Margin it answers on the listen-here card. */
  suffix?: string;
  onSpeak: () => void;
  onType: () => void;
  onLeave: () => void;
  /** Puts the row away before its 8 seconds, where it floats over the page (#7203). */
  onClose?: () => void;
}) {
  const words = answerWords(who);
  const ref = useRef<HTMLDivElement>(null);
  const [held, setHeld] = useState(false);
  const left = useRef(ANSWER_OFFER_MS);
  const [shownLeft, setShownLeft] = useState(ANSWER_OFFER_MS);
  const visibleMs = useRef(0);
  const counted = useRef(false);
  const [onScreen, setOnScreen] = useState(true);
  const reduced = prefersReducedMotion();
  // The page around it re-renders with every clock tick, so its callback is read from a ref: a new one never restarts the clock.
  const onLeaveRef = useRef(onLeave);
  onLeaveRef.current = onLeave;

  // On screen: at least half of the row, while the page shows. A browser with no IntersectionObserver counts it seen.
  useEffect(() => {
    const el = ref.current;
    if (!el || typeof IntersectionObserver === 'undefined') return;
    const observer = new IntersectionObserver((entries) => setOnScreen(entries.some((e) => e.intersectionRatio >= 0.5)), { threshold: [0, 0.5, 1] });
    observer.observe(el);
    return () => observer.disconnect();
  }, []);

  // The clock: runs while not held; counts the offer once it has been seen for 3 s.
  useEffect(() => {
    if (held) return;
    let last = Date.now();
    const tick = window.setInterval(() => {
      const now = Date.now();
      const step = now - last;
      last = now;
      left.current -= step;
      setShownLeft(Math.max(0, left.current));
      if (onScreen && document.visibilityState !== 'hidden') visibleMs.current += step;
      if (!counted.current && countsAsSeen(visibleMs.current)) {
        counted.current = true;
        countOffer(browserStorage());
      }
      if (left.current <= 0) {
        window.clearInterval(tick);
        onLeaveRef.current();
      }
    }, 250);
    return () => window.clearInterval(tick);
  }, [held, onScreen]);

  // Held: the bar stops where it is.
  const fraction = shownLeft / ANSWER_OFFER_MS;
  const hold = () => setHeld(true);
  const release = (event: FocusEvent | PointerEvent) => {
    if ('relatedTarget' in event && event.relatedTarget instanceof Node && ref.current?.contains(event.relatedTarget)) return;
    setHeld(false);
  };
  return (
    <div ref={ref} className="answer-offer">
      {/* Announced once, politely; focus stays where it was. */}
      <p className="visually-hidden" role="status">
        {words.announce}
      </p>
      <div className="answer-row" onPointerEnter={hold} onPointerLeave={release} onFocus={hold} onBlur={release} data-testid="answer-row">
        <span className="answer-row-title">
          {words.title}
          {suffix}
        </span>
        <span className="answer-row-buttons">
          <button type="button" className="answer-type" aria-label={words.typeLabel} onClick={onType}>
            Aa
          </button>
          <button type="button" className="answer-speak" aria-label={words.speakLabel} onClick={onSpeak}>
            <MicIcon />
          </button>
          {onClose && (
            <button type="button" className="icon-button" aria-label={`Close ${words.title}`} onClick={onClose}>
              <CloseIcon />
            </button>
          )}
        </span>
      </div>
      {!reduced && <span className="answer-drain" style={{ width: `${fraction * 100}%` }} aria-hidden="true" />}
    </div>
  );
}

/**
 * While the panel is open on an answer: the answered Margin's card, scrolled to the top of the page above the panel and
 * read-only (Design, the panel: no Hear, which would play over the recording, and no Reply), so the friend sees what they
 * are answering while they speak or type.
 */
export function AnsweredCard({ margin, who }: { margin: Margin; who: string }) {
  const player = usePlayer();
  const ref = useRef<HTMLElement>(null);
  // A block body: Chromium's scrollIntoView may return a promise, which React would take for the effect's cleanup.
  useEffect(() => {
    ref.current?.scrollIntoView?.({ block: 'start' });
  }, [margin.id]);
  const name = who.startsWith('your friend') ? 'Your friend' : who;
  return (
    <section ref={ref} className="answer-card answer-card-still answer-card-answered" aria-label={`${name}’s Margin, being answered`} data-testid="answered-card">
      <p className="answer-card-words">
        <strong>{name}</strong> {inlineMarginClock(margin, copyLength(player.measuredDuration, player.time))}: {margin.text ?? 'A spoken Margin'}
      </p>
    </section>
  );
}

/** How many bars the wave shows, and how often it reads the microphone. */
const WAVE_BARS = 28;
const WAVE_EVERY_MS = 80;

/**
 * The voice answer's level wave (#5802): coral bars, 30 pt tall, the newest at the right, from the recording's own level
 * (packet/level-meter.ts), flat until the microphone has started. Under Reduce Motion it is one still bar. It is decoration: the clock and the words say it records.
 */
export function LevelWave({ level }: { level: (() => number) | undefined }) {
  const reduced = prefersReducedMotion();
  const [bars, setBars] = useState<number[]>(() => Array<number>(WAVE_BARS).fill(0));
  useEffect(() => {
    if (reduced || !level) return;
    const tick = window.setInterval(() => setBars((b) => [...b.slice(1), level()]), WAVE_EVERY_MS);
    return () => window.clearInterval(tick);
  }, [level, reduced]);
  if (reduced) return <span className="level-wave level-wave-still" aria-hidden="true" data-testid="level-wave" />;
  return (
    <span className="level-wave" aria-hidden="true" data-testid="level-wave">
      {bars.map((v, i) => (
        <span key={i} className="level-bar" style={{ height: `${Math.max(2, Math.round(v * 30))}px` }} />
      ))}
    </span>
  );
}

/** "0:12 so far", beside the recording's words. Its room is kept while the microphone starts, so it pushes nothing (#7203). */
export function RecordingClock({ seconds }: { seconds: number | undefined }) {
  return (
    <span className="recording-clock" style={{ visibility: seconds === undefined ? 'hidden' : undefined }} aria-hidden="true">
      {formatClock(seconds ?? 0)} so far
    </span>
  );
}

/** The Sent line's two sentences: "Sent to Maya." and what happens next. */
export function sentParts(who: string, audience: boolean): { first: string; rest: string } {
  const line = sentLine(who.startsWith('your friend') ? undefined : who, audience);
  const [first, ...rest] = line.split('. ');
  return { first: `${first}.`, rest: rest.join('. ') };
}

/**
 * After a sent answer: the same card reads "Sent to Maya" for 4 s, in a polite live region. In Now Playing's lane
 * (`lane`, #6682) only the first sentence shows, as "✓ Sent to Maya"; the second is on the status line.
 */
export function SentCard({ who, audience = false, lane = false, onClose }: { who: string; audience?: boolean; lane?: boolean; /** Puts it away sooner, where it floats over the page (#7203). */ onClose?: () => void }) {
  const { first, rest } = sentParts(who, audience);
  if (lane) {
    return (
      <section className="answer-lane answer-lane-sent" aria-label={`Sent to ${who}`} data-testid="answer-sent">
        <p className="answer-sent-line" role="status">
          <CheckIcon />
          <span>
            <strong>{first.replace(/\.$/, '')}</strong>
            <span className="visually-hidden">. {rest}</span>
          </span>
        </p>
      </section>
    );
  }
  return (
    <section className="answer-card answer-card-sent" aria-label={`Sent to ${who}`} data-testid="answer-sent">
      <p className="answer-sent-line" role="status">
        <CheckIcon />
        <span>
          <strong>{first}</strong> {rest}
        </span>
      </p>
      {onClose && (
        <button type="button" className="icon-button" aria-label="Close" onClick={onClose}>
          <CloseIcon />
        </button>
      )}
    </section>
  );
}

/**
 * The one app card: "Leave Margins on your own podcasts and articles", See what it does and Get the app. Get the app shows
 * only where the app can run; elsewhere See what it does fills the row. × hides it; it is already seen.
 */
export function AppOffer({
  canGetApp,
  onSee,
  onDismiss,
  compact = false,
}: {
  canGetApp: boolean;
  onSee: () => void;
  onDismiss: () => void;
  /** In Now Playing's dock, in the room of the lane and Write/Record (#6682): sized so the dock never grows. */
  compact?: boolean;
}) {
  const words = APP_OFFER_WORDS;
  return (
    <section className={`app-offer${compact ? ' app-offer-compact' : ''}`} aria-labelledby="app-offer-title" data-testid="app-offer">
      <span className="app-offer-glyph" aria-hidden="true">
        <BubbleIcon />
      </span>
      <h3 id="app-offer-title">{words.title}</h3>
      <button type="button" className="icon-button app-offer-close" aria-label={words.dismiss} onClick={onDismiss}>
        <CloseIcon />
      </button>
      <div className="app-offer-actions">
        <button type="button" className="button app-offer-see" onClick={onSee}>
          {words.see}
        </button>
        {canGetApp && (
          // The card stays until × or a button: the join page opens in a new tab, and the card is gone on the way back.
          <a className="button button-primary" href={words.href} target="_blank" rel="noopener noreferrer" onClick={onDismiss}>
            {words.get}
          </a>
        )}
      </div>
    </section>
  );
}

/**
 * See what it does: the four wordless ink animations the owner approved (Design/ink-journeys/index.html), as they are, in
 * a sandboxed frame, with Get the app pinned under them. Playback goes on underneath. Loaded only when opened.
 */
export function Pitch({ who, canGetApp, onClose }: { who: string; canGetApp: boolean; onClose: () => void }) {
  const words = APP_OFFER_WORDS;
  const [page, setPage] = useState<string>();
  const closeRef = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    let live = true;
    void import('../../../../Design/ink-journeys/index.html?raw').then((m: { default: string }) => {
      if (live) setPage(m.default);
    });
    return () => {
      live = false;
    };
  }, []);
  // Its opener, the app card, hides in the same tap, so focus comes back to the episode's Play on Now Playing (either
  // tab) or the friend's arrival (#6582).
  return (
    <Layer className="pitch" label={words.pitchLabel} testId="pitch" onClose={onClose} initialFocus={closeRef} returnTo=".play-button, .mc-dock-play, .arrival-starts .arrival-play">
      <button ref={closeRef} type="button" className="icon-button pitch-close" aria-label={words.close} onClick={onClose}>
        <CloseIcon />
      </button>
      {page !== undefined ? <iframe className="pitch-frame" title={words.pitchFrame} sandbox="allow-scripts" srcDoc={closingOnEscape(page)} /> : <div className="pitch-frame" />}
      <div className="pitch-foot">
        {canGetApp ? (
          <>
            <a className="button button-primary pitch-get" href={words.href} target="_blank" rel="noopener noreferrer">
              {words.get}
            </a>
            <p className="muted">{words.tapAgain(who)}</p>
          </>
        ) : (
          <p className="muted">{words.noApp}</p>
        )}
      </div>
    </Layer>
  );
}
