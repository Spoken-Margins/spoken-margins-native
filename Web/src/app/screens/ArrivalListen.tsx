// The card a friend's browser shows for Margins on something it can't play (#5265): an article, a PDF, a book or a
// pasted text, or an episode or recording with no audio. It lists the sender's Margins with the source's words at each,
// plays them here on one tap (the source's words first, then the Margin), and gives one next step: the iPhone app,
// which plays them in place. On a link whose reply box takes answers, a sender's Margin heard to its end grows the answer
// row on its own row, as Now Playing's card does (#6054, #5802), and the friend answers in one panel and one tap. Every
// word comes from logic/arrival-card.ts and logic/answer-prompt.ts.
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { BubbleOffIcon, PlayIcon } from '../icons.tsx';
import { cardSounds, type CardSounds } from '../arrival-run-effects.ts';
import {
  CLIP_FAILED,
  NEXT_STEP_HEADING,
  cardMargins,
  cardName,
  cardWords,
  finishedLine,
  hearButton,
  hearOneLabel,
  hintLine,
  noMarginsLine,
  oneDoneLine,
  rowPlace,
  rowWords,
  runSteps,
  statusLine,
  waitingLine,
  welcomeLine,
  type CardMargin,
  type CardOrigin,
  type CardPhase,
} from '../logic/arrival-card.ts';
import { runMargins, type MarginRunProgress, type Stoppable } from '../logic/arrival-run.ts';
import { GET_APP_LINK, arrivalFacts, readingNote, readsAloud, senderName } from '../logic/arrival.ts';
import { webAddress } from '../logic/playability.ts';
import type { PacketRead } from '../ports.ts';
import { usePlayer } from '../player.tsx';
import { LeadInLine } from './MarginsTab.tsx';
import { QUIET_START, quietStartSpoken } from '../logic/quiet-listen.ts';
import { FriendHelpLink } from './FriendHelpLink.tsx';
import { FriendEndTastersOnDemand } from './FriendEndTastersOnDemand.tsx';
import { AnswerOfferRow, AppOffer, Pitch, SentCard } from './AnswerOffer.tsx';
import type { SendTo } from './AnswerSend.tsx';
import { CardAnswer } from './CardAnswer.tsx';
import { canRunApp, offerAfter, type OfferMoment } from '../logic/app-invite.ts';
import { linkSender, markAnswered, shouldOffer } from '../logic/answer-prompt.ts';
import { cardAnswerEpisode, cardBox, type CardBox } from '../logic/card-answer.ts';
import type { ReplyFetchOutcome } from '../logic/reply-box.ts';
import { answerAsFile, answerFileLabel, answerFitsBox, sendAnswer } from '../answer-send.ts';
import type { Margin } from '../../shared/model.ts';
import { browserStorage } from '../logic/position-mirror.ts';
import { capacitorBridge } from '../../sources/native-http.ts';

export interface ArrivalListenProps {
  read: PacketRead;
  origin: CardOrigin;
  /** Whether the card offers the iPhone app (not inside the Android app or on an Android browser). */
  iphoneStep: boolean;
  /** The link's expiry line, for a link; none for a file. */
  footer?: string;
  /** Where the report link goes, for a link. */
  reportHref?: string;
  /** Whether the way to the web Library shows from the start: the Library holds something, or this is a file. */
  libraryFirst: boolean;
  /**
   * For an episode or recording (timed Margins): stores the packet in the web Library, as the Play path does, and says
   * which stored Margin each of the packet's Margins became, so the card can mark the ones heard. Called once.
   */
  store?: () => { saved: Promise<void>; storedIds: ReadonlyMap<string, string>; episodeId?: string };
  /** Margin ids (the packet's) whose stored copy is already heard. */
  heardBefore: ReadonlySet<string>;
  /** Marks a stored Margin heard. */
  setHeard: (storedId: string) => Promise<void>;
  /** The way to the web Library: closes the card onto the Library once `saved` (when given) settles. */
  onLibrary: (saved?: Promise<void>) => void;
  /** For a link that offers opened marks (#5275): "When you open these Margins, Ana can see that you did." */
  notice?: ReactNode;
  /** A start control was tapped (Hear, the source, the way out): the link's opened mark goes (#5275, #5351). */
  onStart?: () => void;
  /**
   * For a link: its reply part, settled (an introduction link's counts as none, #4784). A box that takes answers brings
   * the answer row after each of the sender's Margins (#6054); none keeps the card as it was.
   */
  replyBox?: Promise<ReplyFetchOutcome>;
}

/** The answer panel's Margin, and where the run goes on after it: from the step it was on when the panel opened. */
type Answering = { kind: 'record' | 'write'; index: number; resume?: { from: number; only: boolean } };

/** Nothing about an answer from the card is stored: the card keeps no Library item for a text (answer-send.ts asks). */
const NOTHING_KEPT = { markSentThrough: () => Promise.resolve(), addSharedAs: () => Promise.resolve() };

type Run =
  | { state: 'ready' }
  | { state: 'playing'; index: number; phase: CardPhase; only: boolean }
  | { state: 'waiting'; index: number; only: boolean }
  /** `again`: the whole run ended, so the button reads "Hear them again"; a row's own Hear leaves it as it was. */
  | { state: 'finished'; line: string; again: boolean };

export function ArrivalListen(props: ArrivalListenProps) {
  const { read, origin, iphoneStep } = props;
  const player = usePlayer();
  const sender = read.sender;
  const who = senderName(sender);
  const address = webAddress(read.episode.pageUrl);
  const words = cardWords(read, who, origin, address !== undefined);
  const cards = useMemo(() => cardMargins(read, origin), [read, origin]);
  const steps = useMemo(() => runSteps(cards, words, read.episode.title, sender), [cards, words.noun, words.namedWords, read.episode.title, sender]);
  const facts = arrivalFacts(sender, cards.map((c) => c.margin), { noun: words.noun, place: words.place });
  const minutes = read.episode.durationSeconds ? Math.max(1, Math.round(read.episode.durationSeconds / 60)) : undefined;
  const subtitle = [read.episode.showTitle ?? read.episode.publisher, minutes ? `${minutes} min` : undefined].filter(Boolean).join(' · ');

  const [run, setRun] = useState<Run>({ state: 'ready' });
  // The one app card after the run (#5802), and its look at what the app does.
  const [appCard, setAppCard] = useState(false);
  const [pitch, setPitch] = useState(false);
  const [inApp] = useState(() => capacitorBridge() !== undefined);
  const [canGetApp] = useState(() => typeof navigator !== 'undefined' && canRunApp(navigator.userAgent));
  const [heard, setHeardIds] = useState<ReadonlySet<string>>(() => new Set(props.heardBefore));
  const [failed, setFailed] = useState<ReadonlySet<string>>(() => new Set());
  const [stored, setStored] = useState(false);
  const handle = useRef<Stoppable | undefined>(undefined);
  const runId = useRef(0);
  const element = useRef<HTMLAudioElement | undefined>(undefined);
  const sounds = useRef<CardSounds | undefined>(undefined);
  const storing = useRef<{ saved: Promise<void>; storedIds: ReadonlyMap<string, string>; episodeId?: string } | undefined>(undefined);
  const startedHere = useRef(new Set<string>());
  const primary = useRef<HTMLButtonElement>(null);
  const rowsRef = useRef<HTMLOListElement>(null);

  // The answer row, the panel and the Sent line (#6054). The run's progress reads them through refs, as it outlives renders.
  const [box, setBox] = useState<CardBox>();
  const [offer, setOffer] = useState<{ index: number; seq: number }>();
  const [answering, setAnswering] = useState<Answering>();
  const [sentIndex, setSentIndex] = useState<number>();
  const [appDue, setAppDue] = useState<OfferMoment>();
  const offerSeq = useRef(0);
  const sentTimer = useRef<number | undefined>(undefined);
  const answerSender = linkSender(box?.sender, cards.map((c) => c.margin));
  const answerWho = senderName(answerSender);
  const asking = useRef({ box, answerSender, answering, appCard, pitch });
  asking.current = { box, answerSender, answering, appCard, pitch };
  useEffect(() => {
    let live = true;
    void props.replyBox?.then(
      (outcome) => {
        if (live) setBox(cardBox(outcome, read));
      },
      () => undefined,
    );
    return () => {
      live = false;
    };
  }, [props.replyBox, read]);
  useEffect(() => () => window.clearTimeout(sentTimer.current), []);
  // A row up when the page hides goes; a hidden page gets none (shouldOffer).
  useEffect(() => {
    const onHide = () => {
      if (document.visibilityState === 'hidden') setOffer(undefined);
    };
    document.addEventListener('visibilitychange', onHide);
    return () => document.removeEventListener('visibilitychange', onHide);
  }, []);

  /** Whether the Margin of step `index`, just heard to its end, gets the answer row (logic/answer-prompt.ts). */
  const offersAfter = useCallback(
    (index: number): boolean => {
      const now = asking.current;
      const card = cards[index];
      if (!now.box || !card || now.answering || now.appCard || now.pitch) return false;
      return shouldOffer(
        {
          margin: card.margin,
          how: 'finished',
          sender: now.answerSender,
          episodeId: card.margin.episodeId,
          quiet: false,
          composing: false,
          // The run goes on to the next Margin on its own row: the row stays on this one (Design, "Around it").
          anotherPlaying: false,
          hidden: typeof document !== 'undefined' && document.visibilityState === 'hidden',
        },
        browserStorage(),
      );
    },
    [cards],
  );

  const soundsNow = useCallback((): CardSounds => {
    element.current ??= new Audio();
    sounds.current ??= cardSounds(element.current);
    return sounds.current;
  }, []);

  useEffect(() => {
    primary.current?.focus();
    return () => {
      runId.current += 1;
      handle.current?.stop();
    };
  }, []);

  /** Episode kinds keep their Margins in the web Library, as Keep did: stored once, on the first Hear or the Library. */
  const storeOnce = useCallback(() => {
    if (!props.store) return undefined;
    if (!storing.current) {
      storing.current = props.store();
      // Handled here so a failed write is never an unhandled rejection; the way to the Library still reports it.
      storing.current.saved.catch(() => undefined);
    }
    setStored(true);
    return storing.current;
  }, [props.store]);

  /** A Margin started sounding: "Heard" on its row, and on its stored copy once the write has landed. */
  const markHeard = useCallback(
    (card: CardMargin) => {
      const id = card.margin.id;
      startedHere.current.add(id);
      setHeardIds((h) => (h.has(id) ? h : new Set([...h, id])));
      const writes = storing.current;
      if (!writes) return;
      void writes.saved
        .then(() => {
          const storedId = writes.storedIds.get(id);
          if (storedId) return props.setHeard(storedId);
          return undefined;
        })
        .catch(() => undefined);
    },
    [props.setHeard],
  );

  const stop = useCallback(() => {
    runId.current += 1;
    handle.current?.stop();
    handle.current = undefined;
    setRun({ state: 'ready' });
  }, []);

  const start = useCallback(
    (from: number, only: boolean) => {
      handle.current?.stop();
      const mine = ++runId.current;
      const fx = soundsNow();
      // Inside the tap: the clip element and the voice are readied before anything is awaited.
      fx.prime();
      props.onStart?.();
      if (player.playing) player.pause();
      // Storing an episode's Margins never stops them playing here; a write that fails says so when the card closes.
      try {
        storeOnce();
      } catch {
        storing.current = undefined;
      }
      // A Hear the listener tapped is an explicit start (#5689): Margins kept quiet by "Article first, Margins later"
      // come back on, for the whole card and for each row alike.
      const storedEpisode = storing.current?.episodeId;
      if (storedEpisode) player.setQuiet(storedEpisode, false);
      const onProgress = (p: MarginRunProgress) => {
        if (mine !== runId.current) return;
        const card = cards[p.index];
        if (p.phase === 'context') setRun({ state: 'playing', index: p.index, phase: 'context', only });
        else if (p.phase === 'margin') {
          const m = card.margin;
          setRun({ state: 'playing', index: p.index, phase: m.voice ? 'voice' : readsAloud(m) ? 'written' : 'shown', only });
        } else if (p.phase === 'failed') setFailed((f) => new Set([...f, card.margin.id]));
        else if (p.phase === 'ended') {
          if (offersAfter(p.index)) setOffer({ index: p.index, seq: ++offerSeq.current });
        }
        else if (p.phase === 'blocked') {
          handle.current = undefined;
          setRun({ state: 'waiting', index: p.index, only });
        } else if (p.phase === 'done') {
          handle.current = undefined;
          const last = cards[p.index] ?? cards[cards.length - 1];
          const again = !only || cards.length === 1;
          // On a link whose box takes answers the card has its own answer row (#6054), so the line no longer says to
          // answer in the app; elsewhere it still does.
          const howToAnswer = iphoneStep && !asking.current.box;
          setRun({ state: 'finished', again, line: only ? oneDoneLine(p.index, cards.length, last, sender, howToAnswer) : finishedLine(last, sender, howToAnswer) });
          // The whole run heard: the one app card, once per browser (#5802), after any answer row or panel.
          if (!only) setAppDue((due) => due ?? 'last-margin');
          if (again) primary.current?.focus();
        }
      };
      handle.current = runMargins(steps, fx, onProgress, {
        startAt: from,
        only,
        onStarted: (index) => {
          if (mine === runId.current) markHeard(cards[index]);
        },
      });
    },
    [cards, steps, sender, iphoneStep, player, soundsNow, storeOnce, markHeard, offersAfter, props.onStart],
  );

  // The answer row, and the Margin being answered while the panel is open, are brought into view (#6054).
  const offeredIndex = offer?.index;
  const answeredIndex = answering?.index;
  useLayoutEffect(() => {
    const index = answeredIndex ?? offeredIndex;
    if (index === undefined) return;
    const row = rowsRef.current?.children[index] as HTMLElement | undefined;
    const target = answeredIndex === undefined ? row?.querySelector<HTMLElement>('.answer-offer') : row;
    target?.scrollIntoView?.({ block: answeredIndex === undefined ? 'nearest' : 'center' });
  }, [offeredIndex, answeredIndex]);

  const playingIndex = run.state === 'playing' ? run.index : undefined;
  // The row that is playing is scrolled into view.
  useLayoutEffect(() => {
    // An answer row showing keeps its place on screen: the run going on to the next row doesn't scroll it away.
    if (playingIndex === undefined || offeredIndex !== undefined) return;
    const row = rowsRef.current?.children[playingIndex] as HTMLElement | undefined;
    row?.scrollIntoView?.({ block: 'nearest' });
  }, [playingIndex]);

  // One ask at a time: the app card waits for the row, the panel and the Sent line (#5802), and for the run to finish.
  const runPlaying = run.state === 'playing';
  useEffect(() => {
    if (!appDue || offer || answering || sentIndex !== undefined || runPlaying) return;
    if (offerAfter(browserStorage(), { moment: appDue, inApp })) setAppCard(true);
    setAppDue(undefined);
  }, [appDue, offer, answering, sentIndex, runPlaying, inApp]);

  /** The row's mic or Aa: the run pauses where it is, and the panel opens on that Margin (Design, "Around it"). */
  const startAnswer = (kind: 'record' | 'write', index: number) => {
    if (answering) return;
    const resume = run.state === 'playing' || run.state === 'waiting' ? { from: run.index, only: run.only } : undefined;
    if (run.state === 'playing') stop();
    setOffer(undefined);
    setAnswering({ kind, index, ...(resume && { resume }) });
  };
  // The panel open now, read by its callbacks, which may run after a send's await: each closes it once.
  const answeringRef = useRef<Answering | undefined>(undefined);
  answeringRef.current = answering;
  /** Send or Cancel: the panel closes and the run goes on from where it paused, once. */
  const closeAnswer = () => {
    const was = answeringRef.current;
    if (!was) return;
    answeringRef.current = undefined;
    setAnswering(undefined);
    if (was.resume) start(was.resume.from, was.resume.only);
  };
  /** Inside the Send tap: the clip element and the voice are readied again, so the run may go on after the send's await. */
  const primeForResume = () => {
    if (answeringRef.current?.resume) soundsNow().prime();
  };
  const onAnswerSent = () => {
    markAnswered(browserStorage());
    setOffer(undefined);
    setSentIndex(answeringRef.current?.index);
    window.clearTimeout(sentTimer.current);
    sentTimer.current = window.setTimeout(() => {
      setSentIndex(undefined);
      setAppDue((due) => due ?? 'answer-sent');
    }, 4000);
  };
  const onAnswerFiled = () => {
    markAnswered(browserStorage());
    setOffer(undefined);
    setAppDue((due) => due ?? 'answer-sent');
  };
  const episodeFor = (margin: Margin) => cardAnswerEpisode(read, margin.episodeId);
  const sendTo: SendTo | undefined = box
    ? {
        who: answerWho,
        ...(box.box.audience && { audience: true }),
        fits: (m) => answerFitsBox(m, box),
        send: (m, name) => sendAnswer(NOTHING_KEPT, episodeFor(m), undefined, m, box, name),
        onSent: onAnswerSent,
        fileLabel: answerFileLabel(),
        asFile: (m, name) => answerAsFile(NOTHING_KEPT, episodeFor(m), undefined, m, name),
        onFiled: onAnswerFiled,
      }
    : undefined;

  const onPrimary = () => {
    if (run.state === 'playing') stop();
    else if (run.state === 'waiting') start(run.index, run.only);
    else start(0, false);
  };

  const status = (() => {
    if (run.state === 'playing') {
      const card = cards[run.index];
      return statusLine(run.phase, card, run.index, cards.length, words, sender);
    }
    if (run.state === 'waiting') return waitingLine(who);
    if (run.state === 'finished') return run.line;
    return undefined;
  })();
  const readingCard = run.state === 'playing' && run.phase === 'written' ? cards[run.index] : undefined;
  const primaryLabel = hearButton(who, run.state === 'playing' ? 'playing' : run.state === 'finished' && run.again ? 'finished' : 'ready');
  const showLibrary = props.libraryFirst || stored;
  const none = cards.length === 0;

  // "Article first, Margins later" (#5689): the article opens to be read on its own, and its Margins wait, off for this
  // listen, for this card's Hear or a later listen. Only for an article this browser can open.
  const quietFirst = words.noun === 'article' && address !== undefined && !none;
  const readFirst = () => {
    stop();
    props.onStart?.();
    let stored: ReturnType<typeof storeOnce>;
    try {
      stored = storeOnce();
    } catch {
      storing.current = undefined;
    }
    // Margins kept in the web Library stay quiet there until the article's end, a start, or the pill turns them on.
    if (stored?.episodeId) player.setQuiet(stored.episodeId, true);
  };

  const toLibrary = () => {
    stop();
    props.onStart?.();
    props.onLibrary(storeOnce()?.saved);
  };

  return (
    <div className="arrival arrival-preview arrival-listen" role="dialog" aria-modal="true" aria-labelledby="arrival-title" data-testid="arrival-listen">
      <div className="arrival-body">
        <p className="arrival-from">
          <span className="arrival-avatar" aria-hidden="true">
            {facts.initial}
          </span>
          <span>From {who}</span>
        </p>
        {props.notice}
        <h1 id="arrival-title" className="arrival-title">
          {read.episode.title}
        </h1>
        {subtitle && <p className="arrival-sub">{subtitle}</p>}
        {words.sourceLabel && address && (
          <p className="arrival-source">
            <a href={address} target="_blank" rel="noopener noreferrer" onClick={props.onStart}>
              {words.sourceLabel}
            </a>
          </p>
        )}
        <h2 className="arrival-welcome">{welcomeLine(who)}</h2>
        {none ? (
          <p className="arrival-text">{noMarginsLine(origin)}</p>
        ) : (
          <>
            <p className="arrival-count">{facts.countLine}</p>
            <p className="arrival-explain">{facts.explanation}</p>
            <div role="status" aria-live="polite" className="arrival-hint listen-status" data-testid="listen-status">
              <p>{status ?? hintLine(cards)}</p>
              {readingCard && <p className="listen-note">{readingNote(readingCard.margin)}</p>}
            </div>
            <ol className="listen-rows" ref={rowsRef}>
              {cards.map((card, index) => (
                <ListenRow
                  key={card.margin.id}
                  card={card}
                  sender={sender}
                  playing={playingIndex === index}
                  heard={heard.has(card.margin.id)}
                  failed={failed.has(card.margin.id)}
                  onHear={() => start(index, true)}
                  extra={
                    sentIndex === index ? (
                      <div className="listen-sent">
                        <SentCard who={answerWho} audience={box?.box.audience === true} />
                      </div>
                    ) : offer?.index === index && !answering ? (
                      <AnswerOfferRow
                        key={offer.seq}
                        who={answerWho}
                        onSpeak={() => startAnswer('record', index)}
                        onType={() => startAnswer('write', index)}
                        onLeave={() => setOffer(undefined)}
                      />
                    ) : undefined
                  }
                />
              ))}
            </ol>
            {iphoneStep && (
              <section className="listen-next" aria-labelledby="listen-next-title">
                <h2 id="listen-next-title">{NEXT_STEP_HEADING}</h2>
                <p>{words.nextStep}</p>
                <p>{words.again}</p>
                <p>
                  <a className="button arrival-play" href={GET_APP_LINK.href} target="_blank" rel="noopener noreferrer">
                    {GET_APP_LINK.text}
                  </a>
                </p>
              </section>
            )}
          </>
        )}
        {/* "A good part next" (#6490): once the whole run is heard (`again`: not after one row's Hear this one) and nothing is
            asked of the friend any more (#5802).
            Above the app card, which arrives at the same moment or later (so it never pushes this); while the card is up the
            section's room is held, so a first arrival after the card (one row's Hear, an answer, then Hear all) never pushes it. */}
        {!none && (
          <FriendEndTastersOnDemand
            show={run.state === 'finished' && run.again && !offer && !answering && sentIndex === undefined}
            seed={address ?? read.episode.title}
            itemUrl={address}
            keepRoom={appCard}
          />
        )}
        {appCard && (
          <AppOffer
            canGetApp={canGetApp}
            onSee={() => {
              setAppCard(false);
              setPitch(true);
            }}
            onDismiss={() => setAppCard(false)}
          />
        )}
        <footer className="arrival-foot">
          {props.footer && <p>{props.footer}</p>}
          {/* "Get help" at the friends page's can't-hear question, as the cards this one replaced had (#5268). */}
          <FriendHelpLink topic="cant-hear" />
          {props.reportHref && (
            <p>
              <a href={props.reportHref} target="_blank" rel="noopener noreferrer">
                Report this link
              </a>
            </p>
          )}
          {showLibrary ? (
            <p>
              <button type="button" className="link-button" onClick={toLibrary}>
                Go to your web Library
              </button>
            </p>
          ) : (
            // The card is modal, so it always keeps a way out (owner, 2026-11-26, #5355): with nothing in the web Library
            // yet, this button closes it onto the web app, as the old article card's button did.
            <p>
              <button type="button" className="link-button" onClick={toLibrary}>
                Open Spoken Margins
              </button>
            </p>
          )}
        </footer>
      </div>
      {answering && sendTo && cards[answering.index] ? (
        <div className="arrival-starts">
          <CardAnswer
            key={`${answering.index}-${answering.kind}`}
            kind={answering.kind}
            parent={cards[answering.index].margin}
            sendTo={sendTo}
            onClose={closeAnswer}
            onSendTap={primeForResume}
            onWriteInstead={() => setAnswering((a) => a && { ...a, kind: 'write' })}
          />
        </div>
      ) : !none && (
        <div className="arrival-starts">
          <button ref={primary} type="button" className="button button-primary arrival-play" onClick={onPrimary}>
            {run.state !== 'playing' && <PlayIcon size={22} />}
            {primaryLabel}
          </button>
          {quietFirst && (
            <a className="button arrival-play" href={address} target="_blank" rel="noopener noreferrer" aria-label={quietStartSpoken(who, 'article')} onClick={readFirst}>
              <BubbleOffIcon size={22} />
              {QUIET_START.article}
            </a>
          )}
        </div>
      )}
      {pitch && <Pitch who={who} canGetApp={canGetApp} onClose={() => setPitch(false)} />}
    </div>
  );
}

function ListenRow({ card, sender, playing, heard, failed, onHear, extra }: {
  card: CardMargin;
  sender: string | undefined;
  playing: boolean;
  heard: boolean;
  failed: boolean;
  onHear: () => void;
  /** Under the row's buttons: the answer row after the sender's Margin ended, or the Sent line after an answer (#6054). */
  extra?: ReactNode;
}) {
  const [expanded, setExpanded] = useState(false);
  const [cut, setCut] = useState(false);
  const textRef = useRef<HTMLParagraphElement>(null);
  const { words, voiceLine } = rowWords(card.margin);
  useLayoutEffect(() => {
    const el = textRef.current;
    if (el && !expanded) setCut(el.scrollHeight > el.clientHeight + 2);
  }, [words, expanded]);
  const name = cardName(card, sender);
  const place = rowPlace(card);
  const state = playing ? 'playing' : heard ? 'heard' : 'unheard';
  return (
    <li className={`mc-row mc-${state}`} data-testid="listen-row" aria-label={`${name}’s Margin${place ? ` ${place}` : ''}`}>
      <p className="mc-head">
        <span className="mc-who">{name}</span>
        {place && <span>{place}</span>}
        <span className="mc-state">
          {playing && <span className="mc-playtag">Playing</span>}
          {!playing && heard && <span className="mc-heardtag">Heard</span>}
        </span>
      </p>
      {card.context && <LeadInLine text={card.context} />}
      {words === null ? (
        <p className="mc-text">{voiceLine}</p>
      ) : (
        <>
          <p ref={textRef} className={`mc-text${expanded ? ' is-expanded' : ''}`}>
            {words}
          </p>
          {voiceLine && <p className="listen-voice">{voiceLine}</p>}
        </>
      )}
      {failed && <p className="listen-failed">{CLIP_FAILED}</p>}
      <div className="mc-acts">
        {words !== null && (cut || expanded) && (
          <button type="button" className="mc-more" aria-expanded={expanded} onClick={() => setExpanded((e) => !e)}>
            {expanded ? 'See less' : 'See more'}
          </button>
        )}
        <button type="button" className="mc-start" aria-label={hearOneLabel(card, sender)} onClick={onHear}>
          <PlayIcon size={18} />
          Hear this one
        </button>
      </div>
      {extra}
    </li>
  );
}
