import { useEffect, useLayoutEffect, useRef, useState, type CSSProperties } from 'react';
import { formatClock } from '../../shared/clock.ts';
import type { Episode, Margin, Show } from '../../shared/model.ts';
import { capacitorBridge } from '../../sources/native-http.ts';
import { useData } from '../data.tsx';
import { downloadFile } from '../download.ts';
import { useRestoreFocus } from '../focus.ts';
import { BackIcon, CloseIcon, DownIcon, DownloadIcon, ForwardIcon, MicIcon, PauseIcon, PenIcon, PlayIcon, ShareIcon, StopIcon } from '../icons.tsx';
import { withCopyLength } from '../logic/copy-length.ts';
import { arrivedLengthNote, cueFor, friendMargins, leading, marginSenderName, possessive, readingNote, readsAloud, senderName, speakingLine } from '../logic/arrival.ts';
import { contextTitle } from '../logic/arrival-card.ts';
import { landingOffer, type Landing } from '../logic/import.ts';
import { marginRows, nextMargin, opensOnMarginsTab, playQueue, startFor, unheardCount, type NextMargin, type Row } from '../logic/margins-control-center.ts';
import { nextSpeed, timelineFraction, timelinePosts } from '../logic/library.ts';
import {
  allPicked, candidateLabel, currentPicks, pickedFromList, pickedMargins, preselected, nowCard, replyBackOffer, savedFileNextStep, shareCaption, selectAllLabel, selectAllTap,
  starredPicks, starredShareList, whyNotShared,
} from '../logic/reply-back.ts';
import { plainError } from '../logic/messages.ts';
import { choiceFor, hasReplyChoice, parentOf, replyRow, toggleReplying, withReplyChoice, type ReplyChoice } from '../logic/reply-choice.ts';
import { isStarred } from '../logic/star.ts';
import { answerLeft, canRunApp, offerAfter, type OfferMoment, type ShareEnd } from '../logic/app-invite.ts';
import { answerWords, linkSender, markAnswered, shouldOffer } from '../logic/answer-prompt.ts';
import { answerAsFile, answerFileLabel, answerFitsBox, sendAnswer, type AnswerSent, type ReadyBox } from '../answer-send.ts';
import { AnswerCard, AnsweredCard, AppOffer, LevelWave, Pitch, SentCard } from './AnswerOffer.tsx';
import { browserStorage } from '../logic/position-mirror.ts';
import { SENDER_NAME_LIMIT, senderForPacket, senderNameHint, sendFile, sendRefusedNextStep } from '../logic/share-send.ts';
import { NotSavedError } from '../logic/storage.ts';
import { shareNativePacket } from '../logic/native-packets.ts';
import { postAnswer, type ReplyFailure } from '../logic/reply-box.ts';
import {
  REPLY_SEND_WORDS, everythingSent, failureLine, fileInsteadLabel, forgetTicks, isSent, replyCaption, sendToLabel, sendsThroughLink, sentLine,
  splitForLink, withoutSent,
  type FileFallback,
} from '../logic/reply-send.ts';
import { forgetReplyBox, useReplyBox } from '../reply-boxes.ts';
import { usePlayer } from '../player.tsx';
import type { RecordedVoice, VoiceRecording } from '../ports.ts';
import { services } from '../services.ts';
import { useUi } from '../ui.tsx';
import { voicePlaceholder } from '../../shared/placeholder.ts';
import { MarginsControlList, NextMarginPill } from './MarginsTab.tsx';
import { secondListen, type SecondListen } from '../logic/quiet-listen.ts';
import { isPlaceholder, prefillOverPlaceholder, voiceMarginOnStop, withWords } from '../logic/voice-words.ts';
import { TranscriptionNote, useTranscription } from '../transcription.tsx';
import { MarginRow } from './Margins.tsx';
import { FriendHelpLink } from './FriendHelpLink.tsx';

function newId(): string {
  return crypto.randomUUID ? crypto.randomUUID() : `${Date.now()}-${Math.random().toString(16).slice(2)}`;
}

/**
 * A file just opened here, and the browser wouldn't start it without a tap: one clear button to hear it from the
 * first Margin (#3039). It goes once it plays.
 */
function LandingOffer({ landing }: { landing?: Landing }) {
  const player = usePlayer();
  // The landing that has played: a new file's landing offers again.
  const [playedLanding, setPlayedLanding] = useState<Landing>();
  const playingLanding = Boolean(landing && player.playing && player.episode?.id === landing.episodeId);
  useEffect(() => {
    if (playingLanding) setPlayedLanding(landing);
  }, [playingLanding, landing]);
  const label = landingOffer(landing, {
    episodeId: player.episode?.id,
    playing: player.playing,
    played: playedLanding !== undefined && playedLanding === landing,
    marginArrived: player.arrived !== undefined,
    loading: player.loading,
  });
  if (!landing || !label) return null;
  return (
    <p className="landing-offer">
      <button
        type="button"
        className="button button-primary"
        onClick={() => {
          player.seek(landing.at);
          player.play();
        }}
      >
        <PlayIcon size={18} />
        {label}
      </button>
    </p>
  );
}

/**
 * A friend's Margin that has just come up in the episode (#3058): who is speaking and which of how many, then the
 * words of a written one, the words and a note for a spoken one. A written Margin is read aloud by this browser's own
 * voice, and the card says so, so a synthetic voice never passes for the sender's. When the browser wouldn't start the
 * spoken clip, the episode waits here with a Play for it.
 */
function ArrivedMargin({ margins }: { margins: readonly Margin[] }) {
  const player = usePlayer();
  const arrived = player.arrived;
  if (!arrived) return null;
  const { margin, blocked } = arrived;
  const words = margin.text ?? (margin.voice ? 'A spoken Margin' : '');
  const spoken = speakingLine(margin, margins, friendMargins(margins)[0]?.author);
  // While the voice reads the episode's words before it (a run without the episode, #5265), the card says so.
  const line = arrived.context ? { ...spoken, title: contextTitle(marginSenderName(margin, friendMargins(margins)[0]?.author), { noun: 'episode', namedWords: true }) } : spoken;
  const voiced = !arrived.context && readsAloud(margin) && typeof window !== 'undefined' && 'speechSynthesis' in window;
  // A friend's Margin only (the listener's own carry no author): the listener's copy may differ from the sender's (#4614).
  // Outside the status region, so a screen reader doesn't repeat it with every Margin.
  const lengthNote = arrivedLengthNote(margin, margins, player.measuredLengthSeconds);
  const head = (
    <p className="arrived-margin-head">
      <strong>{line.title}</strong>
      {line.position && <span> · {line.position}</span>}
    </p>
  );
  const text = (
    <p className="arrived-margin-text">
      {margin.author ? <strong>{margin.author}</strong> : null} {formatClock(margin.atSeconds)}: {words}
    </p>
  );
  // Playing: no card (Cole, 2026-12-04, #5801: "get rid of the massive card that says Ada is speaking 1 of 4"). The
  // floating Next Margin pill stays, the Margins tab shows the row, and a screen reader still hears who and what. A
  // written Margin still says the browser's voice reads it, so a synthetic voice never passes for the sender's.
  if (!blocked) {
    return (
      <>
        <div className="visually-hidden" role="status" data-testid="arrived-margin">
          {head}
          {text}
        </div>
        {/* The words of whatever plays, spoken or written, in one quiet line: no card (Cole, 2026-12-04: "when it's
            playing the margin, it doesn't show the margin text"). */}
        <p className="arrived-margin-note arrived-margin-quiet arrived-margin-words" data-testid="arrived-margin-shown">
          <strong>{line.title}</strong>
          {margin.text ? <>: {margin.text}</> : null}
        </p>
        {voiced && (
          <p className="arrived-margin-note arrived-margin-quiet" data-testid="arrived-margin-voice-note">
            {readingNote(margin)}
          </p>
        )}
        {lengthNote && (
          <p className="arrived-margin-note arrived-margin-quiet" data-testid="arrived-margin-length-note">
            {lengthNote}
          </p>
        )}
      </>
    );
  }
  // The browser wouldn't start the clip: the episode waits here, with a Play for it above the words (owner, 2026-11-18).
  return (
    <>
      <div className="arrived-margin" role="status" data-testid="arrived-margin">
        {head}
        <button type="button" className="button button-primary" onClick={player.playArrived}>
          <PlayIcon size={18} />
          Play {margin.author ? `${leading(possessive(senderName(margin.author)))}` : 'this'} Margin
        </button>
        {text}
        {voiced && <p className="arrived-margin-note">{readingNote(margin)}</p>}
      </div>
      {lengthNote && (
        <p className="arrived-margin-note" data-testid="arrived-margin-length-note">
          {lengthNote}
        </p>
      )}
    </>
  );
}

/**
 * What the Now page says between Margins (the countdown itself is the floating Next Margin pill, #5801). Older notes:
 * clear that there's a countdown to the friend's margins" and "obvious what the user can do to skip directly to the
 * margin"). The first Skip lands 20 seconds before it, so the episode's own lead-in is heard; inside the lead-in the
 * Skip goes straight to the Margin. After the last, it points at the Margin buttons below, which are how to answer.
 */
function MarginCue({ margins, saved }: { margins: readonly Margin[]; /** The listener just saved a Margin (2026-11-06 card). */ saved: boolean }) {
  const player = usePlayer();
  // The link carried a reply part (#4675): the saved card names "Send to <sender>".
  const replyState = useReplyBox(player.episode?.id);
  const sender = friendMargins(margins)[0]?.author;
  const told = cueFor(margins, player.time, sender, {
    failed: player.failed,
    heardWithoutEpisode: player.withoutEpisode === 'done',
    measuredLengthSeconds: player.measuredLengthSeconds,
  });
  // Off for this listen (#5689): no countdown and no "That was X's last Margin". An episode that can't play still says so.
  const cue = player.quiet && told && told.kind !== 'unplayable' && told.kind !== 'unplayable-done' ? undefined : told;
  // While this card says the episode can't play, the player shows no toast of its own for it (#3356).
  // A Margin card on top of it hides the sentence, unless the Margins are playing without the episode (it was said first).
  const sayingFailure = (cue?.kind === 'unplayable' || cue?.kind === 'unplayable-done') && (!player.arrived || player.withoutEpisode !== 'idle');
  const { registerFailureCard } = player;
  // A layout effect: the card and the player's notice are settled before the screen paints, so never both.
  useLayoutEffect(() => (sayingFailure ? registerFailureCard() : undefined), [sayingFailure, registerFailureCard]);
  if (player.arrived) return null;
  // After a save on a friend's item: what Share does with it, above the countdown (so Skip stays, #4092) and in place
  // of "That was X's last Margin", until a friend's Margin plays (2026-11-06).
  const shown = nowCard(margins, cue, saved, replyState.kind === 'ready' ? { sender: replyState.sender } : undefined);
  if (shown.saved !== undefined && shown.cue === undefined) {
    return (
      <section className="margin-cue" aria-label="Your Margin is saved" data-testid="margin-cue">
        <p className="margin-cue-line">
          <strong>{shown.saved}</strong>
        </p>
      </section>
    );
  }
  if (!cue) return null;
  if (cue.kind === 'unplayable' || cue.kind === 'unplayable-done') {
    // The episode can't play here (#3356): one sentence, and for the first, one button. No countdown, no Skip.
    return (
      <section className="margin-cue" aria-label={`${leading(possessive(cue.who))} Margins`} data-testid="margin-cue">
        <p className="margin-cue-line">
          <strong>{cue.sentence}</strong>
        </p>
        {cue.kind === 'unplayable' && (
          <button type="button" className="button button-primary margin-cue-skip" onClick={player.playWithoutEpisode}>
            <PlayIcon size={18} />
            {cue.button}
          </button>
        )}
        <FriendHelpLink topic="cant-hear" />
      </section>
    );
  }
  if (cue.kind === 'after-last') {
    return (
      <section className="margin-cue" aria-label={`${cue.lead}’s Margins`} data-testid="margin-cue">
        <p className="margin-cue-line">
          <strong>That was {cue.who}’s last Margin.</strong>
        </p>
      </section>
    );
  }
  // The countdown itself is the floating Next Margin pill now (Cole, 2026-12-04, #5801): no card, no second Skip.
  // What's left is the sentence after a save and the note that this copy runs differently from the sender's (#4614).
  if (shown.saved === undefined && !cue.lengthNote) return null;
  return (
    <section className="margin-cue" aria-label={shown.saved !== undefined ? 'Your Margin is saved' : `${leading(possessive(senderName(sender)))} Margins`} data-testid="margin-cue">
      {shown.saved !== undefined && (
        <p className="margin-cue-line">
          <strong>{shown.saved}</strong>
        </p>
      )}
      {cue.lengthNote && (
        <p className="margin-cue-note" data-testid="margin-cue-length-note">
          {cue.lengthNote}
        </p>
      )}
    </section>
  );
}

/** A composer's way to send what it made straight to the link's sender (#5802), on a link whose box takes answers. */
export interface SendTo {
  /** The sender's name ("Maya", or "your friend"). */
  who: string;
  /** Whether this Margin can go through the link (a reply only to a Margin from the link's own packet). */
  fits(margin: Pick<Margin, 'replyToId'>): boolean;
  send(margin: Margin, name: string | undefined): Promise<AnswerSent>;
  /** Called once an answer went: the Sent line, no more offers, then the app card. */
  onSent(margin: Margin): void;
  /** After a failed send: "Send as a file instead" (or this page's way to hand over a file), and what it does. */
  fileLabel: string;
  asFile(margin: Margin, name: string | undefined): Promise<ShareEnd>;
  /** Called once the file went: no more offers, then the app card, as a reply file from the Share section. */
  onFiled(): void;
}

/**
 * The answer offer, the Sent line and the app card for the item open now (#5802). Reads the player's last Margin end:
 * a sender's Margin heard to its end may get the row (logic/answer-prompt.ts), and their last one brings the app card,
 * which waits until no row, composer, Sent line or Margin is on screen (logic/app-invite.ts).
 */
function useAnswerFlow(composerOpen: boolean) {
  const player = usePlayer();
  const data = useData();
  const episode = player.episode;
  const replyState = useReplyBox(episode?.id);
  const [offer, setOffer] = useState<{ margin: Margin; seq: number }>();
  const [sent, setSent] = useState<Margin>();
  const [appDue, setAppDue] = useState<OfferMoment>();
  const [appCard, setAppCard] = useState(false);
  const [pitch, setPitch] = useState(false);
  const [inApp] = useState(() => capacitorBridge() !== undefined);
  const [canGetApp] = useState(() => typeof navigator !== 'undefined' && canRunApp(navigator.userAgent));
  // An end that happened before Now Playing opened is not this visit's.
  const handled = useRef(player.lastEnded?.seq);
  const sentTimer = useRef<number | undefined>(undefined);
  useEffect(() => () => window.clearTimeout(sentTimer.current), []);
  const episodeId = episode?.id;
  const ended = player.lastEnded;
  const arrivedId = player.arrived?.margin.id;
  const friends = episodeId ? friendMargins(data.margins.filter((m) => m.episodeId === episodeId)) : [];
  const lastFriendId = friends[friends.length - 1]?.id;
  const box: ReadyBox | undefined = replyState.kind === 'ready' ? replyState : undefined;
  // One name for the row, the panel and the Sent line: the link's sender, whose Margins alone get the row.
  const sender = linkSender(box?.sender, friends);

  useEffect(() => {
    if (!ended || ended.seq === handled.current) return;
    handled.current = ended.seq;
    const { margin, how } = ended;
    const offered = shouldOffer(
      {
        margin,
        how,
        sender,
        episodeId,
        quiet: player.quiet,
        composing: composerOpen,
        // A written Margin's card stays up a while after its reading ends: that is this Margin, not another.
        anotherPlaying: arrivedId !== undefined && arrivedId !== margin.id,
        hidden: typeof document !== 'undefined' && document.visibilityState === 'hidden',
      },
      browserStorage(),
    );
    // One ask at a time: no row while the app card or its pitch is up.
    setOffer(offered && !appCard && !pitch ? { margin, seq: ended.seq } : undefined);
    // The sender's last Margin, heard to its end: the app card follows, answer or not.
    if (how === 'finished' && margin.author && margin.fromIntro !== true && margin.episodeId === episodeId && margin.id === lastFriendId) {
      setAppDue((due) => due ?? 'last-margin');
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [ended?.seq]);

  // The row leaves early: another Margin starts, a composer opens, the page hides, or another item opens.
  useEffect(() => {
    if (arrivedId !== undefined || composerOpen) setOffer(undefined);
  }, [arrivedId, composerOpen]);
  useEffect(() => {
    const onHide = () => {
      if (document.visibilityState === 'hidden') setOffer(undefined);
    };
    document.addEventListener('visibilitychange', onHide);
    return () => document.removeEventListener('visibilitychange', onHide);
  }, []);
  const shownOffer = offer && offer.margin.episodeId === episodeId ? offer : undefined;

  // One ask at a time: the card waits for the row, a composer, the Sent line and any Margin sounding.
  useEffect(() => {
    if (!appDue || shownOffer || composerOpen || sent || arrivedId !== undefined) return;
    if (offerAfter(browserStorage(), { moment: appDue, inApp })) setAppCard(true);
    setAppDue(undefined);
  }, [appDue, shownOffer, composerOpen, sent, arrivedId, inApp]);

  const onSent = (margin: Margin) => {
    markAnswered(browserStorage());
    setOffer(undefined);
    setSent(margin);
    window.clearTimeout(sentTimer.current);
    sentTimer.current = window.setTimeout(() => {
      setSent(undefined);
      setAppDue((due) => due ?? 'answer-sent');
    }, 4000);
  };
  /** An answer left through the Share section (a box send, or a reply file shared or saved). */
  const onShareAnswered = () => {
    markAnswered(browserStorage());
    setOffer(undefined);
    setAppDue((due) => due ?? 'answer-sent');
  };
  const who = senderName(sender);
  return { box, sender, offer: shownOffer, setOffer, sent, onSent, onShareAnswered, appCard, setAppCard, pitch, setPitch, canGetApp, who };
}

export function NowPlaying({
  onClose,
  landing,
  openOnNow = false,
}: {
  onClose: () => void;
  landing?: Landing;
  /** Opened by a start pressed on the arrival: open on Now, with the whole transport, not on Margins (#5801). */
  openOnNow?: boolean;
}) {
  const player = usePlayer();
  const data = useData();
  // How far Back and Forward jump: the listener's choice on Settings › Listening, 15 until they pick (#3576).
  const skipSeconds = data.settings.skipSeconds;
  // `reply`: the friend's Margin this Margin answers, and whether it still does (#4107). It lives here so it carries from
  // Record to "Write instead". `resume`: a friend's clip was stopped to record, so the episode carries on afterwards.
  // `answer`: opened from an answer row or a Reply (#5802): the item pauses where it is, and on a link whose box takes
  // answers the composer's main button is "Send to <sender>".
  const [composer, setComposer] = useState<{ kind: 'write' | 'record'; at: number; reply?: ReplyChoice; resume?: boolean; answer?: boolean; parent?: Margin } | null>(null);
  // Which composer just closed, so focus goes back to the button that opened it.
  const [closedKind, setClosedKind] = useState<'write' | 'record'>();
  const closeRef = useRef<HTMLButtonElement>(null);
  const writeRef = useRef<HTMLButtonElement>(null);
  const recordRef = useRef<HTMLButtonElement>(null);
  // The composer opens in the page while its buttons sit in the dock: bring it into view (#5801).
  const composerRef = useRef<HTMLDivElement>(null);
  const episode = player.episode;
  useRestoreFocus('.mini-open');
  // The track's width, so posts closer than one 44 px target share a post instead of covering each other.
  const [trackWidth, setTrackWidth] = useState(340);
  const scrubberRef = useRef<HTMLInputElement>(null);
  useEffect(() => {
    const el = scrubberRef.current;
    if (!el || typeof ResizeObserver === 'undefined') return;
    const observer = new ResizeObserver(() => setTrackWidth(el.clientWidth || 340));
    observer.observe(el);
    return () => observer.disconnect();
  }, [episode?.id]);

  useEffect(() => closeRef.current?.focus(), []);
  const composerKind = composer?.kind;
  useEffect(() => {
    if (composerKind) composerRef.current?.scrollIntoView?.({ block: 'nearest' });
  }, [composerKind]);
  useEffect(() => {
    if (!closedKind) return;
    (closedKind === 'write' ? writeRef : recordRef).current?.focus();
    setClosedKind(undefined);
  }, [closedKind]);
  // The listener's own Margins on this episode: a rise while a composer was open means a Margin was saved.
  const ownCount = () => data.margins.filter((m) => m.episodeId === episode?.id && !m.author).length;
  const ownAtOpen = useRef<number | undefined>(undefined);
  const composerOpen = composer !== null;
  // Checked after the render that closes the composer, so the saved Margin is already in `data.margins`.
  useEffect(() => {
    if (composerOpen) {
      ownAtOpen.current ??= ownCount();
      return;
    }
    if (ownAtOpen.current !== undefined && ownCount() > ownAtOpen.current) setSavedCard(true);
    ownAtOpen.current = undefined;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [composerOpen]);
  // The saved card stays until a friend's Margin plays (the player's `arrived`).
  const [savedCard, setSavedCard] = useState(false);
  const arrivedNow = player.arrived !== undefined;
  useEffect(() => {
    if (arrivedNow) setSavedCard(false);
  }, [arrivedNow]);
  // One control makes the Margin independent and back; each tap flips the state the last left, so a double tap ends where it began.
  const toggleReply = () => setComposer((c) => (c ? { ...c, reply: toggleReplying(c.reply) } : c));
  const closeComposer = (kind: 'write' | 'record') => () => {
    setComposer(null);
    setClosedKind(kind);
  };
  const flow = useAnswerFlow(composer !== null);
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !composer && !flow.pitch) onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [composer, onClose, flow.pitch]);

  // Which of the two tabs shows, per episode (part of #3216): an episode with a friend's Margin still unheard opens on
  // Margins, any other on Now. It is settled once, early, so hearing the last
  // unheard Margin doesn't move the listener off the tab they are on; after that only their own tap changes it.
  const [pinnedTab, setPinnedTab] = useState<{ episodeId: string; tab: PlaybackTab }>();

  if (!episode) return null;
  const show = data.shows.find((s) => s.id === episode.showId);
  const margins = data.margins.filter((m) => m.episodeId === episode.id).sort((a, b) => a.atSeconds - b.atSeconds);
  const rows = marginRows(margins);
  // Off for this listen, it opens on Now (#5689), and so it does after a start pressed on the arrival (#5801).
  let tab: PlaybackTab = opensOnMarginsTab(rows) && !player.quiet && !openOnNow ? 'margins' : 'now';
  if (pinnedTab?.episodeId === episode.id) tab = pinnedTab.tab;
  // Settled once the Margins are in, or once the episode plays (an episode with none, or an article's placed later).
  else if (margins.length > 0 || player.playing) setPinnedTab({ episodeId: episode.id, tab });
  const chooseTab = (next: PlaybackTab) => setPinnedTab({ episodeId: episode.id, tab: next });
  const autoplay = data.settings.marginAutoplay;
  const playheadMs = player.time * 1000;
  const next = nextMargin(playheadMs, rows, autoplay);
  // Every move here is a button the listener pressed: the row's Jump and the Next Margin pill. Nothing moves by itself.
  const startRow = (row: Row) => {
    const start = startFor(row, rows, autoplay, player.now() * 1000);
    if (start) player.startMargins(start.seekToMs / 1000, { atSeconds: start.atMs / 1000, queue: start.queue });
  };
  const pressNext = (pressed: NextMargin) =>
    player.startMargins(pressed.destinationMs / 1000, { atSeconds: pressed.marginTimeMs / 1000, queue: playQueue(rows, pressed.firstToPlayId, autoplay) });
  // With nothing ahead, the second listen (#5689): "Skip to Sam's Margins · 2 min", the arrival's unheard start.
  // Your own and heard Margins wait for the episode's end (#5794); within a second of it counts, as the audio stops there.
  const atEnd = player.duration !== undefined && player.duration > 0 && player.duration - player.time < 1;
  const again = !player.quiet && !next ? secondListen(rows, margins, autoplay, atEnd) : null;
  const pressAgain = (chosen: SecondListen) => player.startMargins(chosen.seekToMs / 1000, { atSeconds: chosen.atMs / 1000, queue: chosen.queue });
  const unheard = unheardCount(rows);
  const duration = player.duration;
  const remaining = duration ? Math.max(0, duration - player.time) : undefined;
  // A Margin begun while a friend's plays or shows, or within 20 seconds after, answers it (owner 2026-10-25, #473).
  // Record stops a playing friend clip first, so the microphone does not record it; Write lets it play on.
  const startComposer = (kind: 'write' | 'record') => {
    const reply = choiceFor(player.replyParent(episode.id, friendMargins(margins)));
    const resume = kind === 'record' && player.interruptForRecording().resume;
    setComposer({ kind, at: player.now(), ...(reply && { reply }), ...(resume && { resume }) });
  };
  // An answer to a friend's Margin (#4107, #5802): from the answer row's mic or Aa, or Reply on a row. The item pauses where
  // it is, with no jump back (owner, 2026-12-08: "Answering pauses the episode where the friend is"), and carries on after
  // Send or Cancel if it was playing. The answer sits at the Margin's moment and names it. A friend's clip that is playing
  // is cut first, as Record does, so the microphone doesn't record it.
  const startAnswer = (kind: 'write' | 'record', friend: Margin) => {
    if (composer) return;
    flow.setOffer(undefined);
    chooseTab('now');
    const resume = player.interruptForRecording().resume || player.playing;
    if (kind === 'write') player.pause();
    const reply = choiceFor(friend);
    setComposer({ kind, at: friend.atSeconds, answer: true, parent: friend, ...(reply && { reply }), ...(resume && { resume }) });
  };
  const replyFromRow = (friend: Margin) => startAnswer('record', friend);
  const box = flow.box;
  const sendTo: SendTo | undefined = box
    ? {
        who: flow.who,
        fits: (m) => answerFitsBox(m, box),
        send: (m, name) => sendAnswer(data, episode, show, m, box, name),
        onSent: flow.onSent,
        fileLabel: answerFileLabel(),
        asFile: (m, name) => answerAsFile(data, episode, show, m, name),
        onFiled: flow.onShareAnswered,
      }
    : undefined;
  // The answer row, or after a sent answer the Sent line, where the sender's Margin was (#5802). While the panel is open
  // on an answer, the answered Margin's card stays there, read-only.
  const answered = composer?.answer ? composer.parent : undefined;
  const answerSlot = flow.sent ? (
    <SentCard who={flow.who} />
  ) : answered ? (
    <AnsweredCard key={answered.id} margin={answered} who={marginSenderName(answered, flow.sender)} />
  ) : flow.offer && !composer ? (
    <AnswerCard
      key={flow.offer.seq}
      margin={flow.offer.margin}
      who={flow.who}
      onSpeak={() => flow.offer && startAnswer('record', flow.offer.margin)}
      onType={() => flow.offer && startAnswer('write', flow.offer.margin)}
      onLeave={() => flow.setOffer(undefined)}
    />
  ) : null;

  return (
    <div className={`now-playing np-on-${tab}${player.quiet ? ' np-quiet' : ''}`} role="dialog" aria-modal="true" aria-labelledby="np-title">
      <header className="np-header">
        <button ref={closeRef} type="button" className="icon-button" aria-label="Close Now Playing" onClick={onClose}>
          <DownIcon />
        </button>
        <span className="np-header-label">Now Playing</span>
        <span className="icon-button-spacer" />
      </header>

      {tab === 'margins' ? (
        <div className="np-body np-body-margins" id="np-panel" role="tabpanel" aria-labelledby="np-tab-margins">
          <p className="row-kicker">{show?.title}</p>
          <h2 id="np-title" className="np-title np-title-compact">
            {episode.title}
          </h2>
          <LandingOffer landing={landing} />
          <ArrivedMargin margins={margins} />
          {answerSlot}
          <MarginsControlList
            context="playback"
            rows={rows}
            margins={new Map(margins.map((m) => [m.id, m]))}
            playheadMs={playheadMs}
            playingId={player.arrived?.margin.id}
            autoplay={autoplay}
            onAutoplay={(choice) => void data.setSetting('marginAutoplay', choice)}
            onStart={startRow}
            onReply={replyFromRow}
          />
          {/* The library-wide list (every episode's Margins, opening a file or link, Export) stays its own tab. */}
          <p className="mc-all">
            <button
              type="button"
              className="button"
              onClick={() => {
                onClose();
                window.location.hash = 'margins';
              }}
            >
              All Margins and export
            </button>
          </p>
        </div>
      ) : (
      <div className="np-body" id="np-panel" role="tabpanel" aria-labelledby="np-tab-now">
        <p className="row-kicker">{show?.title}</p>
        <h2 id="np-title" className="np-title">
          {episode.title}
        </h2>

        <div className="timeline">
          {/* The posts are for pointing at. They stay out of the tab order and the screen reader's path,
              because "Margins in this episode" below lists the same Margins, each one a button that plays
              from its moment; reading both would say every Margin twice. */}
          {margins.length > 0 && (
            <div className="timeline-ticks" aria-hidden="true">
              {timelinePosts(margins, duration, 44 / Math.max(trackWidth, 44)).map((post) => (
                <button
                  key={post.margins[0].id}
                  type="button"
                  tabIndex={-1}
                  className={`tick${post.margins.length > 1 ? ' tick-shared' : ''}`}
                  data-at={post.atSeconds}
                  style={{ left: `${post.fraction * 100}%` }}
                  title={post.margins.map((m) => `${formatClock(m.atSeconds)} ${m.text ?? 'Voice Margin'}`).join('\n')}
                  onClick={() => player.seek(post.atSeconds)}
                />
              ))}
            </div>
          )}
          <input
            ref={scrubberRef}
            className="scrubber"
            type="range"
            min={0}
            max={duration ?? 0}
            step={1}
            value={Math.min(player.time, duration ?? player.time)}
            disabled={!duration}
            aria-label="Position"
            aria-valuetext={`${formatClock(player.time)} of ${formatClock(duration ?? 0)}`}
            style={{ '--fill': `${timelineFraction(player.time, duration) * 100}%` } as CSSProperties}
            onChange={(event) => player.seek(Number(event.target.value))}
          />
          <div className="timeline-times">
            <span data-testid="elapsed">{formatClock(player.time)}</span>
            <span>{remaining !== undefined ? `−${formatClock(remaining)}` : '−:−−'}</span>
          </div>
        </div>

        <div className="transport">
          {/* Speed sits on the right: on an iPhone the volume indicator slides in over the left edge (#3037). The
              spacer on the left keeps Play centred. */}
          <span className="speed-button-spacer" aria-hidden="true" />
          <button type="button" className="icon-button transport-skip" aria-label={`Back ${skipSeconds} seconds`} onClick={() => player.skip(-skipSeconds)}>
            <BackIcon seconds={skipSeconds} />
          </button>
          <button type="button" className="play-button" aria-label={player.playing ? 'Pause' : 'Play'} onClick={player.toggle}>
            {player.playing ? <PauseIcon size={30} /> : <PlayIcon size={30} />}
          </button>
          <button type="button" className="icon-button transport-skip" aria-label={`Forward ${skipSeconds} seconds`} onClick={() => player.skip(skipSeconds)}>
            <ForwardIcon seconds={skipSeconds} />
          </button>
          <button type="button" className="speed-button" aria-label={`Speed ${player.rate} times. Change speed`} onClick={() => player.setRate(nextSpeed(player.rate))}>
            {player.rate}×
          </button>
        </div>
        {player.loading && <p className="muted np-status">Loading audio…</p>}
        <LandingOffer landing={landing} />
        <MarginCue margins={margins} saved={savedCard} />
        <ArrivedMargin margins={margins} />
        {answerSlot}

        <section className="np-margins" aria-labelledby="np-margins-title">
          <h3 id="np-margins-title">Margins in this episode</h3>
          {margins.length === 0 ? (
            <p className="muted">None yet. A Margin sits at the moment you add it.</p>
          ) : (
            <>
              <ol className="margin-list">
                {margins.map((margin) => (
                  <MarginRow key={margin.id} margin={margin} compact parent={parentOf(margin, margins)} onReply={replyFromRow} replyDisabled={composer !== null} />
                ))}
              </ol>
              <ShareMargins key={episode.id} episode={episode} margins={margins} show={show} onAnswered={flow.onShareAnswered} />
            </>
          )}
        </section>
      </div>
      )}

      {/* The dock (owner's prototype v3): on Margins, where the episode is and Play/Pause, since the transport is on Now;
          on both, the switch between the two tabs. Next Margin floats just above the dock on both (Cole, 2026-12-04). */}
      <div className={`np-dock${composer ? ' np-dock-composing' : ''}`}>
        {/* Every composer opens here, in the dock's place, so its main button is never out of view (#5802). Not modal: the
            page above stays scrollable. The tabs and the pill wait until it closes. */}
        {composer && (
          <div ref={composerRef} className="np-composer np-panel">
            {composer.kind === 'write' ? (
              <WriteMargin
                at={composer.at}
                episodeId={episode.id}
                reply={composer.reply}
                onToggleReply={toggleReply}
                onDone={closeComposer('write')}
                answering={composer.answer === true}
                resumeAfterInterrupt={composer.resume === true}
                {...(sendTo && { sendTo })}
              />
            ) : (
              <RecordMargin
                at={composer.at}
                episodeId={episode.id}
                reply={composer.reply}
                onToggleReply={toggleReply}
                resumeAfterInterrupt={composer.resume === true}
                onDone={closeComposer('record')}
                onWriteInstead={() => setComposer({ kind: 'write', at: composer.at, ...(composer.reply && { reply: composer.reply }), ...(composer.answer && { answer: true }), ...(composer.parent && { parent: composer.parent }) })}
                answering={composer.answer === true}
                {...(sendTo && { sendTo })}
              />
            )}
          </div>
        )}
        {/* The one app card (#5802): above the pill, once, never with a row or a composer. */}
        {flow.appCard && !composer && (
          <AppOffer
            canGetApp={flow.canGetApp}
            onSee={() => {
              flow.setAppCard(false);
              flow.setPitch(true);
            }}
            onDismiss={() => flow.setAppCard(false)}
          />
        )}
        {/* One ask at a time: the pill hides while the answer row or the Sent line shows, and comes back after (#5802). */}
        {!composer && !flow.offer && !flow.sent && (
        <NextMarginPill
          next={next}
          quiet={player.quiet}
          again={again}
          onPress={pressNext}
          onQuiet={(on) => player.setQuiet(episode.id, on)}
          onAgain={pressAgain}
          onSkip={player.arrived && !player.arrived.blocked ? player.skipMargin : undefined}
        />
        )}
        {/* Making a Margin is one tap from anywhere on Now, as the tabs are (Cole, 2026-12-04, #5801). The composer opens
            in the page, under the transport. */}
        {tab === 'now' && !composer && (
          <div className="margin-actions np-dock-actions">
            <button ref={writeRef} type="button" className="button button-margin" onClick={() => startComposer('write')}>
              <PenIcon />
              Write a Margin
            </button>
            <button ref={recordRef} type="button" className="button button-margin" onClick={() => startComposer('record')}>
              <MicIcon />
              Record a Margin
            </button>
          </div>
        )}
        {tab === 'margins' && !composer && (
          <div className="mc-dock-line">
            <span className="mc-dock-time" data-testid="elapsed">
              {formatClock(player.time)}
              {duration ? ` / ${formatClock(duration)}` : ''}
            </span>
            {/* Back and forward beside Play/Pause, as on Now (Cole, 2026-12-04, #5801). */}
            <span className="mc-dock-transport">
              <button type="button" className="icon-button transport-skip" aria-label={`Back ${skipSeconds} seconds`} onClick={() => player.skip(-skipSeconds)}>
                <BackIcon seconds={skipSeconds} />
              </button>
            <button type="button" className="mc-dock-play" aria-label={player.playing ? 'Pause' : 'Play'} onClick={player.toggle}>
              {player.playing ? <PauseIcon size={24} /> : <PlayIcon size={24} />}
            </button>
              <button type="button" className="icon-button transport-skip" aria-label={`Forward ${skipSeconds} seconds`} onClick={() => player.skip(skipSeconds)}>
                <ForwardIcon seconds={skipSeconds} />
              </button>
            </span>
          </div>
        )}
        {!composer && (
        <div className="np-tabs" role="tablist" aria-label="Now Playing">
          <button type="button" role="tab" id="np-tab-now" aria-selected={tab === 'now'} aria-controls="np-panel" onClick={() => chooseTab('now')}>
            Now
          </button>
          <button type="button" role="tab" id="np-tab-margins" aria-selected={tab === 'margins'} aria-controls="np-panel" onClick={() => chooseTab('margins')}>
            Margins
            {unheard > 0 && (
              <span className="np-tab-count">
                {unheard}
                <span className="visually-hidden"> unheard</span>
              </span>
            )}
          </button>
        </div>
        )}
      </div>
      {flow.pitch && <Pitch who={flow.who} canGetApp={flow.canGetApp} onClose={() => flow.setPitch(false)} />}
    </div>
  );
}

type PlaybackTab = 'now' | 'margins';

/** When this page opened: a Margin made since is one the listener made while listening to the friend's (#3784). */
const PAGE_OPENED_AT = Date.now();

const PACKET_TYPE = 'application/vnd.spokenmargins.package+zip';

/** Whether this browser can hand a file to the system share sheet (Android, iPhone, some desktops). */
function canSendFiles(): boolean {
  try {
    return typeof navigator.canShare === 'function' && navigator.canShare({ files: [new File([], 'x.spokenmargins', { type: PACKET_TYPE })] });
  } catch {
    return false;
  }
}

/**
 * Shares this episode's Margins as a `.spokenmargins` file, which the iPhone app (and this web app) opens at each
 * Margin's moment. "Save as a file" works everywhere; "Send" uses the system share sheet where there is one.
 */
function ShareMargins({
  episode,
  margins,
  show,
  onAnswered,
}: {
  episode: Episode;
  margins: Margin[];
  show: Show | undefined;
  /** A reply left this browser (a box send, or a reply file shared or saved): no more answer offers, and the app card (#5802). */
  onAnswered: () => void;
}) {
  const { toast } = useUi();
  const data = useData();
  // The link this came from carried a reply part (#4675): Share leads with "Send to <sender>". Until its fetch settles (at
  // most 5 seconds) the section waits; with none, it is today's section.
  const replyState = useReplyBox(episode.id);
  // "Your name (optional)": what the friend sees on the file (#4107). Typed once and kept in this browser; empty signs nothing.
  const [typedName, setTypedName] = useState<string>();
  const name = typedName ?? data.settings.senderName;
  const keepName = async () => {
    const kept = senderForPacket(name) ?? '';
    if (kept !== data.settings.senderName) await data.setSetting('senderName', kept);
  };
  const [busy, setBusy] = useState(false);
  const [sendable] = useState(canSendFiles);
  // Inside the Android app (#3009) one button writes the file and opens Android's share sheet, which can also save it.
  const [bridge] = useState(() => capacitorBridge());
  // After a friend's Margins, Share offers "Share replies with <friend>" (#2168, as the app's #3221): the replies and the
  // Margins made since this page opened picked, older notes unpicked, the friend's own never listed. With no offer Share is as before.
  const offer = replyBackOffer(margins);
  // With no offer, a starred Margin of the listener's own turns Share into a list of their Margins, the starred ones picked (#4172).
  const starredList = starredShareList(margins);
  // The one list with a tick on each row, whichever of the two it is; none leaves Share as it was, every Margin written.
  const listed = offer ? offer.candidates : starredList;
  // Screen B (#4675) needs a reply offer: with none of the listener's own Margins there is nothing to answer with, and an
  // introduction link never carries a box. Every other case is today's section.
  const box = replyState.kind === 'ready' && offer && !offer.intro ? replyState : undefined;
  const boxSender = box?.sender;
  // The listener's own changes sit over the starting picks, so a reply made while this is open starts picked too.
  const [changed, setChanged] = useState<Readonly<Record<string, boolean>>>({});
  const firstPicks = offer ? preselected(offer, PAGE_OPENED_AT) : starredList ? starredPicks(starredList) : new Set<string>();
  // A Margin already sent back through a link starts unticked; a later one starts ticked as usual (#4675).
  const starting = box && listed ? withoutSent(firstPicks, listed) : firstPicks;
  const picked = currentPicks(listed ?? [], changed, starting);
  const toWrite = offer ? pickedMargins(offer, picked) : starredList ? pickedFromList(starredList, picked) : margins;
  const replyIds = new Set((offer?.replies ?? []).map((m) => m.id));
  // The sender's phone keeps an answer only when each reply in it answers a Margin from this link's packet (#4675,
  // ReplyBoxRecord.check): a reply to another link's or file's Margins goes only as a file, never through the box.
  const forBox = box ? splitForLink(toWrite, box.packetDigest) : undefined;
  // Greyed buttons say why (#3784), and point at the sentence so a screen reader reads it too.
  const whyNot = box && toWrite.length === 0 && listed && everythingSent(listed) ? REPLY_SEND_WORDS.allSent : whyNotShared(listed, toWrite.length);
  // Nothing ticked, or more ticked than the writer takes (#4093): the buttons are greyed, and the sentence says why.
  const blocked = whyNot !== undefined;
  // What to do with a saved file, kept on the panel: a toast is gone in six seconds.
  const [nextStep, setNextStep] = useState<string>();
  // The browser refused its share sheet (#4095): Send is replaced by the sentence and Save as a file.
  const [sendRefused, setSendRefused] = useState(false);
  // A reply that left counts as an answer: the app card (once per browser, Now Playing's dock) follows (#5802, was #4671).
  const offerApp = (outcome: ShareEnd) => {
    if (answerLeft(offer !== undefined, outcome)) onAnswered();
  };
  // "Send to <sender>" (#4675): the error row of the last try, whether the last try went, and a guard so a double tap
  // posts once (state alone lets a second tap in before the first re-renders).
  const [boxFailure, setBoxFailure] = useState<ReplyFailure>();
  const [sentToBox, setSentToBox] = useState(false);
  const [sendingToBox, setSendingToBox] = useState(false);
  const sendingRef = useRef(false);

  const sendToBox = async () => {
    if (!box || sendingRef.current) return;
    sendingRef.current = true;
    setBusy(true);
    setSendingToBox(true);
    setBoxFailure(undefined);
    setSentToBox(false);
    setNextStep(undefined);
    try {
      await keepName();
      // The same packet "Send as a file" writes, so the sender's phone opens it with the importer it already has.
      const through = forBox?.through ?? [];
      if (through.length === 0) return;
      const written = await services.packets.writePacket(episode, through, show, senderForPacket(name));
      const result = await postAnswer(box.box, written.bytes);
      if (result.kind === 'failed') {
        setBoxFailure(result.failure);
        // Kept for a reload no longer (#5419): the next visit shows today's section. This page keeps the line below.
        if (result.failure === 'ended') forgetReplyBox(episode.id, box.box.linkId);
        // The box can't take answers: Send goes, so focus moves to the file button that now leads.
        if (result.failure === 'ended') requestAnimationFrame(() => document.getElementById('share-save')?.focus());
        return;
      }
      // Marked after the server took it, so a reopened link shows what went. A mark that isn't kept has already said so.
      await data.markSentThrough(written.included, box.box.linkId).catch((error: unknown) => console.warn('Could not mark which Margins were sent.', error));
      // As a file send does, so an answer to an answer still threads (#4174).
      data.addSharedAs(written).catch((error: unknown) => console.warn('Could not keep which packet a Margin was shared in.', error));
      setChanged((current) => forgetTicks(current, written.included));
      setSentToBox(true);
      offerApp('sent');
      if (written.notice) toast(written.notice);
    } catch (error) {
      toast(`These Margins weren’t sent. ${plainError(error)}`, 'problem');
    } finally {
      sendingRef.current = false;
      setSendingToBox(false);
      setBusy(false);
    }
  };

  const share = async (how: 'save' | 'send') => {
    setBusy(true);
    setSentToBox(false);
    try {
      // The typed name goes on this file whether or not the browser could keep it; a failed save has already said so, and
      // never throws. It is awaited so a page closed or reloaded the moment the file lands still has the name (#4107).
      await keepName();
      const written = await services.packets.writePacket(episode, toWrite, show, senderForPacket(name));
      // Remember which Margin went out under which packet name, so a reply to it can be found later (#4174). Hidden, and
      // never a reason to hold the file back: if the browser can't save it, the link is simply missing.
      data.addSharedAs(written).catch((error: unknown) => console.warn('Could not keep which packet a Margin was shared in.', error));
      if (bridge) {
        if ((await shareNativePacket(bridge, written.bytes, written.fileName, episode.title)) === 'cancelled') return;
        const count = written.included.length === 1 ? '1 Margin' : `${written.included.length} Margins`;
        toast(`Shared ${count} as ${written.fileName}.${written.notice ? ` ${written.notice}` : ''}`);
        return;
      }
      const file = new File([written.bytes as BlobPart], written.fileName, { type: written.mimeType });
      if (how === 'send') {
        // The browser may refuse the sheet (#4095); then Send goes away and Save as a file says what to do instead.
        const outcome = await sendFile((data) => navigator.share(data), file, episode.title);
        offerApp(outcome);
        if (outcome === 'cancelled') return;
        if (outcome === 'refused') {
          // The sentence sits on the panel, whose status region announces it; the focused Send is about to go, so focus moves to Save.
          setSendRefused(true);
          setNextStep(sendRefusedNextStep(offer));
          requestAnimationFrame(() => document.getElementById('share-save')?.focus());
          return;
        }
      } else {
        downloadFile(file);
        offerApp('saved');
      }
      const count = written.included.length === 1 ? '1 Margin' : `${written.included.length} Margins`;
      const next = how === 'save' && offer ? savedFileNextStep(offer) : undefined;
      setNextStep(next);
      toast(`${how === 'save' ? 'Saved' : 'Shared'} ${count} as ${written.fileName}.${written.notice ? ` ${written.notice}` : ''}${next ? ` ${next}` : ''}`);
    } catch (error) {
      toast(`These Margins weren’t shared. ${plainError(error)}`, 'problem');
    } finally {
      setBusy(false);
    }
  };

  // The reply fetch hasn't settled (at most 5 seconds): draw nothing rather than a section that changes under the listener.
  if (replyState.kind === 'waiting') return null;

  return (
    <div className="share-margins">
      {listed && (
        <fieldset className="reply-back">
          <legend>{offer ? offer.title : 'Share Margins'}</legend>
          {/* One row needs no "all". The label says what the next tap does, so a double tap ends where it began (#4093). */}
          {listed.length > 1 && (
            <button
              type="button"
              className="button reply-back-all"
              disabled={busy}
              onClick={() => setChanged(selectAllTap(listed, changed, starting))}
            >
              {selectAllLabel(allPicked(listed, picked))}
            </button>
          )}
          <ul className="reply-back-list">
            {listed.map((margin) => (
              <li key={margin.id}>
                <label>
                  <input
                    type="checkbox"
                    checked={picked.has(margin.id)}
                    onChange={(event) => setChanged({ ...changed, [margin.id]: event.target.checked })}
                  />
                  <span className="margin-time">{formatClock(margin.atSeconds)}</span>
                  {replyIds.has(margin.id) && <span className="tag tag-quiet">Reply</span>}
                  {isStarred(margin) && <span className="tag tag-quiet">Starred</span>}
                  {box && isSent(margin) && <span className="tag tag-quiet">{REPLY_SEND_WORDS.sentTag}</span>}
                  {box && !sendsThroughLink(margin, box.packetDigest) && <span className="tag tag-quiet">{REPLY_SEND_WORDS.fileOnlyTag}</span>}
                  <span className="margin-text">{candidateLabel(margin, formatClock)}</span>
                </label>
              </li>
            ))}
          </ul>
        </fieldset>
      )}
      <div className="share-name">
        <label htmlFor="share-name">Your name (optional)</label>
        <input
          id="share-name"
          type="text"
          maxLength={SENDER_NAME_LIMIT}
          autoComplete="nickname"
          value={name}
          aria-describedby="share-name-hint"
          onChange={(event) => setTypedName(event.target.value)}
          onBlur={() => void keepName()}
        />
        <p id="share-name-hint" className="muted">{senderNameHint(offer?.friendLabels ?? [], offer?.intro)}</p>
      </div>
      {box ? (
        <ReplyBoxActions
          sender={boxSender}
          busy={busy}
          sending={sendingToBox}
          blocked={blocked}
          sendBlocked={(forBox?.through.length ?? 0) === 0}
          fileOnlyLine={forBox && forBox.fileOnly.length > 0 ? REPLY_SEND_WORDS.otherPacket : undefined}
          whyNot={whyNot}
          nextStep={nextStep}
          failure={boxFailure}
          sent={sentToBox}
          fallback={bridge ? 'native' : sendable && !sendRefused ? 'send' : 'save'}
          onSend={() => void sendToBox()}
          onFile={(how) => void share(how)}
        />
      ) : (
        <>
          <p className="muted">{shareCaption(offer)}</p>
          {/* The live region stays mounted and only its words change, so a screen reader announces them. */}
          <div role="status" id="share-why-not">
            {whyNot ? <p className="muted">{whyNot}</p> : nextStep ? <p className="muted">{nextStep}</p> : null}
          </div>
          <div className="share-actions">
            {bridge ? (
              <button type="button" className="button" disabled={busy || blocked} aria-describedby={whyNot ? 'share-why-not' : undefined} onClick={() => void share('send')}>
                <ShareIcon />
                Save or send
              </button>
            ) : (
              <button type="button" id="share-save" className="button" disabled={busy || blocked} aria-describedby={whyNot || nextStep ? 'share-why-not' : undefined} onClick={() => void share('save')}>
                <DownloadIcon />
                Save as a file
              </button>
            )}
            {!bridge && sendable && !sendRefused && (
              <button type="button" className="button" disabled={busy || blocked} aria-describedby={whyNot ? 'share-why-not' : undefined} onClick={() => void share('send')}>
                <ShareIcon />
                Send
              </button>
            )}
          </div>
        </>
      )}
    </div>
  );
}

/**
 * Screen B's caption, status line and buttons (#4675): "Send to <sender>" leads, and today's file button follows as a
 * text button under its "instead" name. A box that can't take answers hides Send and puts the file button first.
 */
function ReplyBoxActions({
  sender, busy, sending, blocked, sendBlocked, fileOnlyLine, whyNot, nextStep, failure, sent, fallback, onSend, onFile,
}: {
  sender: string | undefined;
  busy: boolean;
  sending: boolean;
  blocked: boolean;
  /** Nothing ticked can go through the link (every ticked row is a reply to another packet's Margin): Send is greyed. */
  sendBlocked: boolean;
  /** Some ticked rows can go only as a file: the line that says so, beside whatever else the status says. */
  fileOnlyLine: string | undefined;
  whyNot: string | undefined;
  nextStep: string | undefined;
  failure: ReplyFailure | undefined;
  sent: boolean;
  fallback: FileFallback;
  onSend: () => void;
  onFile: (how: 'save' | 'send') => void;
}) {
  const ended = failure === 'ended';
  const lead = failure ? failureLine(failure, sender) : sent ? sentLine(sender) : undefined;
  const tail = whyNot ?? nextStep;
  const fileOnly = whyNot ? undefined : fileOnlyLine;
  const described = lead || tail || fileOnly ? 'share-why-not' : undefined;
  return (
    <>
      <p className="muted">{replyCaption(sender)}</p>
      {/* The live region stays mounted and only its words change, so a screen reader announces them. */}
      <div role="status" id="share-why-not">
        {lead && <p className="muted">{lead}</p>}
        {tail && <p className="muted">{tail}</p>}
        {fileOnly && <p className="muted" id="share-file-only">{fileOnly}</p>}
      </div>
      <div className="share-actions">
        {!ended && (
          <button type="button" id="share-send-box" className="button button-primary" disabled={busy || blocked || sendBlocked} aria-describedby={described} onClick={onSend}>
            {sending ? REPLY_SEND_WORDS.sending : failure === 'retry' ? REPLY_SEND_WORDS.tryAgain : sendToLabel(sender)}
          </button>
        )}
        <button
          type="button"
          id="share-save"
          className={ended ? 'button button-primary' : 'button button-text'}
          disabled={busy || blocked}
          aria-describedby={described}
          onClick={() => onFile(fallback === 'save' ? 'save' : 'send')}
        >
          {fileInsteadLabel(fallback)}
        </button>
      </div>
    </>
  );
}

/**
 * The first line of a composer that answers a friend's Margin (#4107): whom it answers, with a × to make it independent;
 * after the ×, "Not a reply" and the button that puts it back. The words carry the state, so the arrow is decoration.
 * No row when the Margin answers nothing.
 */
function ReplyRow({ choice, onToggle }: { choice: ReplyChoice | undefined; onToggle: () => void }) {
  if (!choice) return null;
  const row = replyRow(choice);
  return (
    <div className="reply-row">
      <p className="reply-row-line" role="status">
        {row.replying ? (
          <>
            <span aria-hidden="true">↩ </span>
            {row.caption}
          </>
        ) : (
          row.line
        )}
      </p>
      {row.replying ? (
        <button type="button" className="icon-button" aria-label={row.stop} onClick={onToggle}>
          <CloseIcon />
        </button>
      ) : (
        <button type="button" className="button reply-row-resume" onClick={onToggle}>
          {row.resume}
        </button>
      )}
    </div>
  );
}

/**
 * Sending one answer from a composer (#5802): the name kept first, as the Share section keeps it, then the packet posted.
 * A double tap sends once. A failure leaves the answer saved here, and says what to do in `failureLine`'s words.
 */
function useSendAnswer(sendTo: SendTo | undefined, typedName: string | undefined) {
  const data = useData();
  const { toast } = useUi();
  const [sending, setSending] = useState(false);
  const [failure, setFailure] = useState<ReplyFailure>();
  const busy = useRef(false);
  /** The typed name is kept first, as the Share section keeps it, and goes on the packet. */
  const keptName = async (): Promise<string> => {
    const name = typedName ?? data.settings.senderName;
    const kept = senderForPacket(name) ?? '';
    if (kept !== data.settings.senderName) await data.setSetting('senderName', kept).catch(() => undefined);
    return name;
  };
  const send = async (margin: Margin): Promise<boolean> => {
    if (!sendTo || busy.current) return false;
    busy.current = true;
    setSending(true);
    setFailure(undefined);
    try {
      const name = await keptName();
      const result = await sendTo.send(margin, name);
      if (result.kind === 'failed') {
        setFailure(result.failure);
        return false;
      }
      if (result.notice) toast(result.notice);
      sendTo.onSent(margin);
      return true;
    } catch (error) {
      toast(`Your answer wasn’t sent. It is kept here. ${plainError(error)}`, 'problem');
      return false;
    } finally {
      busy.current = false;
      setSending(false);
    }
  };
  /** "Send as a file instead" after a failed send: true once the file was shared or saved; a closed sheet leaves the panel. */
  const sendAsFile = async (margin: Margin): Promise<boolean> => {
    if (!sendTo || busy.current) return false;
    busy.current = true;
    setSending(true);
    try {
      const outcome = await sendTo.asFile(margin, await keptName());
      if (outcome !== 'shared' && outcome !== 'saved') return false;
      sendTo.onFiled();
      return true;
    } catch (error) {
      toast(`Your answer wasn’t shared. It is kept here. ${plainError(error)}`, 'problem');
      return false;
    } finally {
      busy.current = false;
      setSending(false);
    }
  };
  return { sending, failure, send, sendAsFile };
}

/** "Your name (optional)", only while no name is kept: an unnamed answer reaches the sender as "A friend" (#5802). */
function AnswerNameField({ who, value, onChange }: { who: string; value: string; onChange: (value: string) => void }) {
  return (
    <div className="share-name answer-name">
      <label htmlFor="answer-name">Your name (optional)</label>
      <input
        id="answer-name"
        type="text"
        maxLength={SENDER_NAME_LIMIT}
        autoComplete="nickname"
        value={value}
        placeholder={answerWords(who).namePlaceholder}
        onChange={(event) => onChange(event.target.value)}
      />
    </div>
  );
}

/** The panel's line after a failed send: the answer is saved here, and the panel's file button sends it as a file. */
function AnswerFailure({ failure, who }: { failure: ReplyFailure | undefined; who: string }) {
  return (
    <div role="status" className="answer-failure">
      {failure && <p className="muted">{failureLine(failure, who.startsWith('your friend') ? undefined : who)} Your answer is saved here.</p>}
    </div>
  );
}

function WriteMargin({
  at,
  episodeId,
  reply,
  onToggleReply,
  onDone,
  answering = false,
  resumeAfterInterrupt = false,
  sendTo,
}: {
  at: number;
  episodeId: string;
  reply: ReplyChoice | undefined;
  onToggleReply: () => void;
  onDone: () => void;
  /** Opened from an answer row or Reply (#5802): the item was paused for it, and carries on after if it was playing. */
  answering?: boolean;
  resumeAfterInterrupt?: boolean;
  /** The link's box takes answers: an answer goes with one tap on "Send to <sender>". */
  sendTo?: SendTo;
}) {
  const data = useData();
  const player = usePlayer();
  const { toast } = useUi();
  const [text, setText] = useState('');
  const input = useRef<HTMLTextAreaElement>(null);
  useEffect(() => input.current?.focus(), []);
  // An answer sends with one tap when the link's box takes it (a reply to a Margin from the link's own packet).
  const oneTap = answering && sendTo !== undefined && sendTo.fits(withReplyChoice({ id: '', episodeId, atSeconds: at, createdAt: '' }, reply));
  const [typedName, setTypedName] = useState<string>();
  const sender = useSendAnswer(sendTo, typedName);
  // Saved once; a Try again after a failed send sends the same Margin, never a second copy.
  const savedRef = useRef<Margin | undefined>(undefined);
  const finish = () => {
    if (answering && resumeAfterInterrupt) player.play();
    onDone();
  };

  // A second tap before the first save lands would save a second copy: one save at a time.
  const saving = useRef(false);
  const save = async () => {
    const value = text.trim();
    if (!value || saving.current) return;
    saving.current = true;
    try {
      await saveOnce(value);
    } finally {
      saving.current = false;
    }
  };
  const saveOnce = async (value: string) => {
    if (savedRef.current) {
      if (await sender.send(savedRef.current)) finish();
      return;
    }
    // The Margin keeps the length of the copy it was made on, so a packet can say which copy its times belong to (#4175).
    const copyLength = player.episode?.id === episodeId ? player.measuredLengthSeconds : undefined;
    const margin = withCopyLength(withReplyChoice({ id: newId(), episodeId, atSeconds: at, createdAt: new Date().toISOString(), text: value }, reply), copyLength);
    try {
      await data.addMargin(margin);
      // Its landmark clips are cut from the copy playing, after the save and never in its way (#6017).
      player.recordLandmark(margin);
      if (oneTap) {
        savedRef.current = margin;
        if (await sender.send(margin)) finish();
        return;
      }
      toast(`Margin saved at ${formatClock(at)}.`);
      finish();
    } catch (error) {
      // A storage failure has already said what wasn't saved. The words stay in the box to try again.
      if (!(error instanceof NotSavedError)) toast(`The Margin wasn’t saved: ${plainError(error)}`, 'problem');
    }
  };
  const who = sendTo?.who ?? 'your friend';
  const fileInstead = async () => {
    if (savedRef.current && (await sender.sendAsFile(savedRef.current))) finish();
  };

  return (
    <form
      className="composer"
      onSubmit={(event) => {
        event.preventDefault();
        void save();
      }}
    >
      <ReplyRow choice={reply} onToggle={onToggleReply} />
      <label htmlFor="margin-text">{oneTap ? answerWords(who).panelTitle : `Your Margin at ${formatClock(at)}`}</label>
      <textarea
        id="margin-text"
        ref={input}
        rows={3}
        value={text}
        readOnly={savedRef.current !== undefined}
        onChange={(event) => setText(event.target.value)}
        onKeyDown={(event) => {
          if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) void save();
          if (event.key === 'Escape') finish();
        }}
      />
      {oneTap && !data.settings.senderName && savedRef.current === undefined && <AnswerNameField who={who} value={typedName ?? ''} onChange={setTypedName} />}
      {oneTap && <AnswerFailure failure={sender.failure} who={who} />}
      <div className="composer-actions">
        <button type="button" className="button" onClick={finish}>
          {savedRef.current ? 'Done' : 'Cancel'}
        </button>
        {oneTap && sender.failure && savedRef.current && (
          <button type="button" className="button" disabled={sender.sending} onClick={() => void fileInstead()}>
            {sendTo.fileLabel}
          </button>
        )}
        {!(oneTap && sender.failure === 'ended') && (
          <button type="submit" className="button button-primary" disabled={!text.trim() || sender.sending}>
            {!oneTap ? 'Save Margin' : sender.sending ? REPLY_SEND_WORDS.sending : sender.failure ? REPLY_SEND_WORDS.tryAgain : answerWords(who).send}
          </button>
        )}
      </div>
    </form>
  );
}

function RecordMargin({
  at,
  episodeId,
  reply,
  onToggleReply,
  resumeAfterInterrupt,
  onDone,
  onWriteInstead,
  answering = false,
  sendTo,
}: {
  at: number;
  episodeId: string;
  /** The friend's Margin this one answers, and whether it still does (#4107). Changing it after Stop updates the saved Margin. */
  reply: ReplyChoice | undefined;
  onToggleReply: () => void;
  /** A friend's clip was stopped to record: the episode was paused by it, and carries on after the composer closes. */
  resumeAfterInterrupt: boolean;
  onDone: () => void;
  /** When the microphone fails, the same moment can still get a written Margin. */
  onWriteInstead: () => void;
  /** Opened from an answer row or Reply (#5802). */
  answering?: boolean;
  /**
   * The link's box takes answers (#5802): an answer stops and sends with one tap on "Send to <sender>", with no Saved card;
   * the listener's own Margin gets "Send to <sender>" beside Done once saved.
   */
  sendTo?: SendTo;
}) {
  const data = useData();
  const player = usePlayer();
  const { toast } = useUi();
  // The length of the copy playing now, read where the Margin is built (the save runs after the recording stops).
  const copyLengthRef = useRef<number | undefined>(undefined);
  copyLengthRef.current = player.episode?.id === episodeId ? player.measuredLengthSeconds : undefined;
  const [recording, setRecording] = useState<VoiceRecording | null>(null);
  const [elapsed, setElapsed] = useState(0);
  const [problem, setProblem] = useState<string>();
  const [recorded, setRecorded] = useState<RecordedVoice>();
  // When the recording stopped: the Margin's createdAt, and the day its placeholder words name (#3025).
  const [recordedAt, setRecordedAt] = useState<Date>();
  const title = data.episodes.find((e) => e.id === episodeId)?.title;
  // The same words the packet writer gives a voice Margin saved without any, so what the listener sees is what's sent.
  const placeholder = recordedAt ? voicePlaceholder({ atSeconds: at, ...(title !== undefined && { title }), recordedAt }) : '';
  const placeholderRef = useRef(placeholder);
  placeholderRef.current = placeholder;
  const [words, setWords] = useState('');
  // Whether the listener has typed in the words box since the recording stopped: the transcript never overwrites that.
  const edited = useRef(false);
  const wordsRef = useRef(words);
  wordsRef.current = words;
  const [prefilled, setPrefilled] = useState(false);
  const [suggestion, setSuggestion] = useState<string>();
  // Stop saves the Margin (#3038). `saved` is what is stored now; the words box then updates it.
  const [saving, setSaving] = useState<'saving' | 'saved' | 'not-saved'>('saving');
  const saved = useRef<Margin | undefined>(undefined);
  const marginId = useRef(newId());
  // Every write for this Margin runs in order, so an Undo can't land before the save it undoes.
  const writes = useRef<Promise<unknown>>(Promise.resolve());
  const wordsTimer = useRef<number | undefined>(undefined);
  const showingPlaceholder = recorded !== undefined && isPlaceholder(words, placeholder);
  const oneTap = answering && sendTo !== undefined && sendTo.fits(withReplyChoice({ id: '', episodeId, atSeconds: at, createdAt: '' }, reply));
  const [typedName, setTypedName] = useState<string>();
  const sender = useSendAnswer(sendTo, typedName);
  // One-tap answer: stopping, then sending. `sendFailed` keeps the panel open on the saved answer with Try again.
  const [oneTapPhase, setOneTapPhase] = useState<'recording' | 'sending' | 'failed'>('recording');

  /** Puts the box's words on the saved Margin, when they change it. */
  const storeWords = (value: string) => {
    window.clearTimeout(wordsTimer.current);
    wordsTimer.current = undefined;
    writes.current = writes.current.then(async () => {
      const current = saved.current;
      if (!current) return;
      const next = withWords(current, value, placeholderRef.current);
      if (!next) return;
      saved.current = next;
      try {
        await data.addMargin(next);
      } catch (error) {
        saved.current = current;
        if (!(error instanceof NotSavedError)) toast(`The words weren’t saved: ${plainError(error)}`, 'problem');
      }
    });
    return writes.current;
  };
  const storeWordsRef = useRef(storeWords);
  storeWordsRef.current = storeWords;

  // The × and "Reply to Cole" (#4107). Until Stop there is no Margin to change; after it, a change goes on the saved
  // Margin through the same queue as its words, so it lands after the save it follows.
  const replyRef = useRef(reply);
  replyRef.current = reply;
  const replying = reply?.replying;
  useEffect(() => {
    writes.current = writes.current.then(async () => {
      const current = saved.current;
      if (!current || hasReplyChoice(current, replyRef.current)) return;
      const next = withReplyChoice(current, replyRef.current);
      saved.current = next;
      try {
        await data.addMargin(next);
      } catch (error) {
        saved.current = current;
        if (!(error instanceof NotSavedError)) toast(`The reply wasn’t updated: ${plainError(error)}`, 'problem');
      }
    });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [replying]);

  const transcription = useTranscription(recorded?.blob, (transcript) => {
    const result = prefillOverPlaceholder(wordsRef.current, edited.current, transcript, placeholderRef.current);
    if (result.words !== wordsRef.current) {
      setWords(result.words);
      setPrefilled(true);
      void storeWordsRef.current(result.words);
    }
    setSuggestion(result.suggestion);
  });
  const resumeAfter = useRef(false);
  const started = useRef(false);
  const live = useRef<VoiceRecording | null>(null);
  const gone = useRef(false);

  useEffect(() => {
    if (started.current) return;
    started.current = true;
    // The episode pauses while you speak, so the Margin records your voice, not the show.
    resumeAfter.current = player.playing || resumeAfterInterrupt;
    player.pause();
    services.recorder
      .start()
      .then((r) => {
        if (gone.current) {
          r.cancel();
          return;
        }
        live.current = r;
        setRecording(r);
      })
      .catch((error: unknown) => setProblem(`Recording didn’t start. ${plainError(error, 'microphone')}`));
  }, [player, resumeAfterInterrupt]);

  // Leaving Now Playing mid-recording throws the recording away and frees the microphone. Leaving after Stop keeps
  // the saved Margin, with whatever was typed in the words box.
  useEffect(() => {
    gone.current = false;
    return () => {
      gone.current = true;
      live.current?.cancel();
      if (wordsTimer.current !== undefined) void storeWordsRef.current(wordsRef.current);
    };
  }, []);

  useEffect(() => {
    if (!recording) return;
    const begun = Date.now();
    const timer = window.setInterval(() => setElapsed((Date.now() - begun) / 1000), 250);
    return () => window.clearInterval(timer);
  }, [recording]);

  const resume = () => {
    if (resumeAfter.current) player.play();
    resumeAfter.current = false;
  };

  const close = () => {
    setRecording(null);
    resume();
    onDone();
  };

  const cancel = () => {
    live.current = null;
    recording?.cancel();
    close();
  };

  /** Saves the recording as a new Margin, with the box's words if they are the listener's or a transcript's. */
  const saveNew = (voice: RecordedVoice, stoppedAt: Date) => {
    setSaving('saving');
    writes.current = writes.current.then(async () => {
      const bare = withCopyLength(
        withReplyChoice(voiceMarginOnStop({ id: marginId.current, episodeId, atSeconds: at, recordedAt: stoppedAt, voice }), replyRef.current),
        copyLengthRef.current,
      );
      const margin = withWords(bare, wordsRef.current, placeholderRef.current) ?? bare;
      try {
        await data.addMargin(margin);
        saved.current = margin;
        // Its landmark clips are cut from the copy playing, after the save and never in its way (#6017).
        player.recordLandmark(margin);
        setSaving('saved');
        // The episode carries on: the Margin is kept, and the words can be changed while it plays.
        resume();
      } catch (error) {
        // The recording stays here, so the listener can free space or back up and then save it again.
        setSaving('not-saved');
        if (!(error instanceof NotSavedError)) toast(`The voice Margin wasn’t saved: ${plainError(error)}`, 'problem');
      }
    });
  };

  const stop = async () => {
    if (!recording) return;
    live.current = null;
    try {
      const voice = await recording.stop();
      const stoppedAt = new Date();
      setRecordedAt(stoppedAt);
      const initial = voicePlaceholder({ atSeconds: at, ...(title !== undefined && { title }), recordedAt: stoppedAt });
      placeholderRef.current = initial;
      // The words box starts with the placeholder; a transcript or the listener's own words replace it.
      if (!edited.current && wordsRef.current === '') {
        wordsRef.current = initial;
        setWords(initial);
      }
      setRecorded(voice);
      setRecording(null);
      saveNew(voice, stoppedAt);
    } catch (error) {
      setRecording(null);
      setProblem(plainError(error, 'microphone'));
    }
  };

  /** "Send to <sender>" while recording an answer (#5802): stop, save, send, close. A failure keeps the saved answer here. */
  const stopAndSend = async () => {
    if (!recording) return;
    live.current = null;
    setOneTapPhase('sending');
    let voice: RecordedVoice;
    try {
      voice = await recording.stop();
    } catch (error) {
      setRecording(null);
      setProblem(plainError(error, 'microphone'));
      return;
    }
    setRecording(null);
    const stoppedAt = new Date();
    const margin = withCopyLength(
      withReplyChoice(voiceMarginOnStop({ id: marginId.current, episodeId, atSeconds: at, recordedAt: stoppedAt, voice }), replyRef.current),
      copyLengthRef.current,
    );
    try {
      await data.addMargin(margin);
      saved.current = margin;
      player.recordLandmark(margin);
    } catch (error) {
      if (!(error instanceof NotSavedError)) toast(`Your answer wasn’t saved: ${plainError(error)}`, 'problem');
      // Not saved: the ordinary saved card offers to save it again.
      setRecordedAt(stoppedAt);
      setRecorded(voice);
      setSaving('not-saved');
      setOneTapPhase('recording');
      return;
    }
    if (await sender.send(margin)) close();
    else setOneTapPhase('failed');
  };

  /** "Send as a file instead" after a failed one-tap send: the saved answer as a file, then the panel closes. */
  const fileInstead = async () => {
    const current = saved.current;
    if (current && (await sender.sendAsFile(current))) close();
  };

  const retrySend = async () => {
    const current = saved.current;
    if (!current) return;
    setOneTapPhase('sending');
    if (await sender.send(current)) close();
    else setOneTapPhase('failed');
  };

  const done = async () => {
    await storeWords(wordsRef.current);
    close();
  };

  /** "Send to <sender>" beside Done on the listener's own saved Margin, on a link whose box takes answers (#5802). */
  const sendSaved = async () => {
    await storeWords(wordsRef.current);
    const current = saved.current;
    if (current && (await sender.send(current))) close();
  };

  const undo = async () => {
    window.clearTimeout(wordsTimer.current);
    wordsTimer.current = undefined;
    // A recording that couldn't be saved is only thrown away.
    if (saving === 'not-saved') {
      close();
      return;
    }
    let removed = false;
    writes.current = writes.current.then(async () => {
      const current = saved.current;
      if (!current) {
        removed = true;
        return;
      }
      try {
        await data.deleteMargin(current.id);
        saved.current = undefined;
        removed = true;
      } catch (error) {
        if (!(error instanceof NotSavedError)) toast(`The voice Margin wasn’t removed: ${plainError(error)}`, 'problem');
      }
    });
    await writes.current;
    if (!removed) return;
    toast(`Voice Margin at ${formatClock(at)} removed.`);
    close();
  };

  if (problem) {
    return (
      <div className="composer composer-recording" aria-live="polite">
        <ReplyRow choice={reply} onToggle={onToggleReply} />
        <p className="problem" role="alert">
          <span className="toast-mark" aria-hidden="true">!</span>
          {problem}
        </p>
        <div className="composer-actions">
          <button type="button" className="button" onClick={close}>
            Close
          </button>
          <button
            type="button"
            className="button button-primary"
            onClick={() => {
              if (resumeAfter.current) player.play();
              onWriteInstead();
            }}
          >
            Write it instead
          </button>
        </div>
      </div>
    );
  }

  if (oneTap && oneTapPhase !== 'recording') {
    // The answer is saved; it is going, or it didn't go (#5802). No Saved card, words box or transcription offer.
    return (
      <div className="composer composer-recording composer-answer">
        <ReplyRow choice={reply} onToggle={onToggleReply} />
        <p className="recording-line">{oneTapPhase === 'sending' ? REPLY_SEND_WORDS.sending : answerWords(sendTo.who).panelTitle}</p>
        <AnswerFailure failure={oneTapPhase === 'failed' ? sender.failure : undefined} who={sendTo.who} />
        {oneTapPhase === 'failed' && (
          <div className="composer-actions">
            <button type="button" className="button" onClick={close}>
              Done
            </button>
            <button type="button" className="button" disabled={sender.sending} onClick={() => void fileInstead()}>
              {sendTo.fileLabel}
            </button>
            {sender.failure !== 'ended' && (
              <button type="button" className="button button-primary" onClick={() => void retrySend()}>
                {REPLY_SEND_WORDS.tryAgain}
              </button>
            )}
          </div>
        )}
      </div>
    );
  }

  if (recorded) {
    // On a link whose box takes it, the saved Margin can go to the sender from here too (#5802).
    const canSendSaved = sendTo !== undefined && saving === 'saved' && saved.current !== undefined && sendTo.fits(saved.current);
    // Stop has saved the Margin (#3038). The iPhone app shares a voice Margin only with words, so the box starts with
    // placeholder words (#3025), shown muted; a transcript (transcription on) or the listener's own words replace
    // them, and each change goes on the saved Margin. Undo takes the Margin away again.
    return (
      <form
        className="composer"
        onSubmit={(event) => {
          event.preventDefault();
          if (saving === 'not-saved') saveNew(recorded, recordedAt ?? new Date());
          else void done();
        }}
      >
        <ReplyRow choice={reply} onToggle={onToggleReply} />
        <p className="saved-line" role="status" data-testid="voice-saved">
          {saving === 'saved' && (
            <>
              <span className="tag tag-status">Saved</span> Voice Margin at {formatClock(at)}.
            </>
          )}
          {saving === 'saving' && 'Saving your voice Margin…'}
          {saving === 'not-saved' && (
            <>
              <span className="tag tag-quiet">Not saved</span> Your recording is still here. Try again.
            </>
          )}
        </p>
        <label htmlFor="voice-words">Words to go with your voice Margin at {formatClock(at)}</label>
        <p className="muted composer-hint" id="voice-words-hint">
          {showingPlaceholder ? (
            <>
              <span className="placeholder-tag">Placeholder</span> Replace with your own words. Friends read them alongside your voice.
            </>
          ) : (
            'Friends read these alongside your voice. Changes are kept as you type.'
          )}
        </p>
        <textarea
          id="voice-words"
          aria-describedby="voice-words-hint"
          rows={2}
          value={words}
          placeholder={placeholder}
          className={showingPlaceholder ? 'words-placeholder' : undefined}
          data-placeholder={showingPlaceholder ? 'true' : undefined}
          onFocus={(event) => {
            // One tap and typing replaces the placeholder whole; the listener can still click to edit it instead.
            if (isPlaceholder(event.target.value, placeholder) && event.target.value) event.target.select();
          }}
          onChange={(event) => {
            edited.current = true;
            setWords(event.target.value);
            const value = event.target.value;
            window.clearTimeout(wordsTimer.current);
            wordsTimer.current = window.setTimeout(() => void storeWordsRef.current(value), 700);
          }}
          onBlur={() => {
            if (wordsTimer.current !== undefined) void storeWords(wordsRef.current);
          }}
        />
        <TranscriptionNote
          transcription={transcription}
          prefilled={prefilled}
          {...(suggestion !== undefined && { suggestion })}
          onUseSuggestion={() => {
            if (suggestion) {
              setWords(suggestion);
              void storeWords(suggestion);
            }
            setSuggestion(undefined);
            setPrefilled(true);
          }}
        />
        {canSendSaved && <AnswerFailure failure={sender.failure} who={sendTo.who} />}
        <div className="composer-actions">
          <button type="button" className="button" disabled={saving === 'saving' || sender.sending} onClick={() => void undo()}>
            {saving === 'not-saved' ? 'Discard' : 'Undo'}
          </button>
          <button type="submit" className={canSendSaved ? 'button' : 'button button-primary'} disabled={saving === 'saving' || sender.sending}>
            {saving === 'not-saved' ? 'Save Margin' : 'Done'}
          </button>
          {canSendSaved && sender.failure !== 'ended' && (
            <button type="button" className="button button-primary" disabled={sender.sending} onClick={() => void sendSaved()}>
              {sender.sending ? REPLY_SEND_WORDS.sending : sender.failure ? REPLY_SEND_WORDS.tryAgain : answerWords(sendTo.who).send}
            </button>
          )}
        </div>
      </form>
    );
  }

  return (
    <div className="composer composer-recording">
      {/* Announced once when recording starts; the running clock is not a live region, so a screen
          reader isn't interrupted every second. */}
      <ReplyRow choice={reply} onToggle={onToggleReply} />
      <p className="recording-line" role="status">
        <span className="rec-dot" aria-hidden="true" />
        {recording ? (oneTap ? answerWords(sendTo.who).panelTitle : 'Recording') : 'Starting the microphone…'}
        {recording && (
          <span className="recording-clock" aria-hidden="true">
            {formatClock(elapsed)} so far
          </span>
        )}
      </p>
      {/* An answer shows the microphone's level as it records (#5802); own Margins keep today's panel. */}
      {answering && recording && <LevelWave level={recording.level} />}
      {oneTap ? (
        !data.settings.senderName && <AnswerNameField who={sendTo.who} value={typedName ?? ''} onChange={setTypedName} />
      ) : (
        <p className="muted">Your Margin goes at {formatClock(at)} in the episode. Stop saves it.</p>
      )}
      <div className="composer-actions">
        <button type="button" className="button" onClick={cancel}>
          Cancel
        </button>
        {oneTap ? (
          <button type="button" className="button button-primary" disabled={!recording} onClick={() => void stopAndSend()}>
            {answerWords(sendTo.who).send}
          </button>
        ) : (
          <button type="button" className="button button-primary" disabled={!recording} onClick={() => void stop()}>
            <StopIcon />
            Stop and save
          </button>
        )}
      </div>
    </div>
  );
}

export function MiniPlayer({ onOpen }: { onOpen: () => void }) {
  const player = usePlayer();
  if (!player.episode) return null;
  return (
    <div className="mini-player">
      <span className="mini-progress" aria-hidden="true">
        <span style={{ width: `${timelineFraction(player.time, player.duration) * 100}%` }} />
      </span>
      <button type="button" className="mini-open" onClick={onOpen} aria-label={`Open Now Playing: ${player.episode.title}`}>
        <span className="mini-title">{player.episode.title}</span>
        <span className="mini-time">{formatClock(player.time)}</span>
      </button>
      <button type="button" className="icon-button" aria-label={player.playing ? 'Pause' : 'Play'} onClick={player.toggle}>
        {player.playing ? <PauseIcon /> : <PlayIcon />}
      </button>
    </div>
  );
}
