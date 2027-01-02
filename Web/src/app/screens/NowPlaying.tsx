import { Fragment, useEffect, useRef, useState, type CSSProperties, type ReactNode } from 'react';
import { LinkNotesSection, QuoteCard, QuoteDiamonds, QuoteOpenInApp } from './QuoteLink.tsx';
import { formatClock } from '../../shared/clock.ts';
import type { Episode, Margin, Show } from '../../shared/model.ts';
import { capacitorBridge } from '../../sources/native-http.ts';
import { useData } from '../data.tsx';
import { downloadFile } from '../download.ts';
import { useRestoreFocus } from '../focus.ts';
import { BackIcon, CloseIcon, DownIcon, DownloadIcon, ForwardIcon, MicIcon, PauseIcon, PenIcon, PlayIcon, ShareIcon, StopIcon } from '../icons.tsx';
import { withCopyLength } from '../logic/copy-length.ts';
import { LEAD_IN_SECONDS, arrivedLengthNote, cueFor, friendMargins, leading, marginSenderName, possessive, senderName } from '../logic/arrival.ts';
import { FriendEndTastersOnDemand } from './FriendEndTastersOnDemand.tsx';
import { landingOffer, type Landing } from '../logic/import.ts';
import { marginRows, nextMargin, opensOnMarginsTab, playQueue, startFor, unheardCount, type NextMargin, type Row } from '../logic/margins-control-center.ts';
import { nextSpeed, timelineFraction, timelinePosts } from '../logic/library.ts';
import {
  allPicked, candidateLabel, nowCard, replyBackOffer, sameMargins, savedFileNextStep, deliveryLine, shareCaption, selectAllLabel, selectAllTap, shareSelection,
  SHARE_LIST_CHANGED, SHARE_LIST_UNCHECKED, whyNotShared,
} from '../logic/reply-back.ts';
import { plainError } from '../logic/messages.ts';
import { choiceFor, hasReplyChoice, parentOf, replyRow, toggleReplying, withReplyChoice, type ReplyChoice } from '../logic/reply-choice.ts';
import { isStarred } from '../logic/star.ts';
import { answerLeft, canRunApp, offerAfter, type OfferMoment, type ShareEnd } from '../logic/app-invite.ts';
import { answerWords, linkSender, markAnswered, shouldOffer } from '../logic/answer-prompt.ts';
import { answerAsFile, answerFileLabel, answerFitsBox, sendAnswer, type AnswerSent, type ReadyBox } from '../answer-send.ts';
import { AnsweredCard, AppOffer, LaneAnswer, LevelWave, Pitch, RecordingClock, SentCard, sentParts } from './AnswerOffer.tsx';
import { ArrivedStatus, GuardedSwap, NowStatus, playingFacts } from './NowLane.tsx';
import { keepsLane, laneItem } from '../logic/now-status.ts';
import { AnswerFailure, AnswerNameField, WhoHears, useSendAnswer, type SendTo } from './AnswerSend.tsx';
import { browserStorage } from '../logic/position-mirror.ts';
import { personIds, showLine } from '../logic/person-show.ts';
import { SENDER_NAME_LIMIT, senderForPacket, senderNameHint, sendFile, sendRefusedNextStep } from '../logic/share-send.ts';
import { NotSavedError } from '../logic/storage.ts';
import { shareNativePacket } from '../logic/native-packets.ts';
import { answerRetryKey, postAnswer, type ReplyFailure } from '../logic/reply-box.ts';
import {
  KEEP_COPY_LABEL, REPLY_SEND_WORDS, everythingSent, failureLine, fileInsteadLabel, forgetTicks, isSent, replyCaption, sendToLabel, sendsThroughLink, sentLine,
  splitForLink,
  type FileFallback,
} from '../logic/reply-send.ts';
import { forgetReplyBox, useReplyBox } from '../reply-boxes.ts';
import { KeepsRoom } from '../KeepsRoom.tsx';
import { usePlayer } from '../player.tsx';
import type { RecordedVoice, VoiceRecording } from '../ports.ts';
import { services } from '../services.ts';
import { useUi } from '../ui.tsx';
import { voicePlaceholder } from '../../shared/placeholder.ts';
import { MarginsControlList, NextMarginPill } from './MarginsTab.tsx';
import { copyLength, inlineMarginClock, landingWithin, playsAfterOthers } from '../logic/margin-autoplay.ts';
import { secondListen, type SecondListen } from '../logic/quiet-listen.ts';
import { isPlaceholder, prefillOverPlaceholder, voiceMarginOnStop, withWords } from '../logic/voice-words.ts';
import { TranscriptionNote, useTranscription } from '../transcription.tsx';
import { MarginRow } from './Margins.tsx';

function newId(): string {
  return crypto.randomUUID ? crypto.randomUUID() : `${Date.now()}-${Math.random().toString(16).slice(2)}`;
}

/**
 * A file just opened here, and the browser wouldn't start it without a tap: the label of the one clear button that hears
 * it from the first Margin (#3039), drawn in the lane (#6682). It goes once it plays.
 */
function useLandingLabel(landing: Landing | undefined): string | undefined {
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
    length: copyLength(player.measuredDuration, player.time),
  });
  return landing && label ? label : undefined;
}

/**
 * The answer offer, the Sent line and the app card for the item open now (#5802). Reads the player's last Margin end:
 * a sender's Margin heard to its end may get the row (logic/answer-prompt.ts), and their last one brings the app card,
 * which waits until no row, composer, Sent line or Margin is on screen (logic/app-invite.ts).
 */
function useAnswerFlow(composerOpen: boolean, onMargins = false) {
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
    if (!appDue || shownOffer || composerOpen || sent || arrivedId !== undefined || onMargins) return;
    if (offerAfter(browserStorage(), { moment: appDue, inApp })) setAppCard(true);
    setAppDue(undefined);
  }, [appDue, shownOffer, composerOpen, sent, arrivedId, inApp, onMargins]);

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
  // `appDue`: the app card is owed but not yet up, so the pill's "last Margin" status doesn't flash in before it (#5857).
  return { box, sender, offer: shownOffer, setOffer, sent, onSent, onShareAnswered, appCard, appDue: appDue !== undefined, setAppCard, pitch, setPitch, canGetApp, who };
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
  // Which of the two tabs shows, per episode (part of #3216): an episode with a friend's Margin still unheard opens on
  // Margins, any other on Now. It is settled once, early, so hearing the last
  // unheard Margin doesn't move the listener off the tab they are on; after that only their own tap changes it.
  const [pinnedTab, setPinnedTab] = useState<{ episodeId: string; tab: PlaybackTab }>();
  // The app card waits while the listener is on Margins: it takes Now's dock room (#6682).
  const flow = useAnswerFlow(composer !== null, pinnedTab?.episodeId === player.episode?.id && pinnedTab?.tab === 'margins');
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !composer && !flow.pitch) onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [composer, onClose, flow.pitch]);

  // "That was X's last Margin" in the pill, hidden by a tap for this episode while the player stays open (#5857).
  const [doneHiddenFor, setDoneHiddenFor] = useState<string>();
  const playRef = useRef<HTMLButtonElement>(null);
  const landingLabel = useLandingLabel(landing);
  // The page's end keeps room for the dock as it is drawn (its lane, its rows and the text size), plus 16 px (#6682).
  const [dock, setDock] = useState<HTMLDivElement | null>(null);
  const [dockHeight, setDockHeight] = useState<number>();
  useEffect(() => {
    if (!dock || typeof ResizeObserver === 'undefined') return;
    const observer = new ResizeObserver(() => setDockHeight(dock.getBoundingClientRect().height));
    observer.observe(dock);
    return () => observer.disconnect();
  }, [dock]);

  if (!episode) return null;
  const show = data.shows.find((s) => s.id === episode.showId);
  const persons = personIds(show ? [show] : [], data.margins);
  const margins = data.margins.filter((m) => m.episodeId === episode.id).sort((a, b) => a.atSeconds - b.atSeconds);
  const rows = marginRows(margins, copyLength(player.measuredDuration, player.time));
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
    if (start) player.startMargins(start.seekToMs / 1000, { atSeconds: start.atMs / 1000, queue: start.queue, ...(start.here && { here: true }) });
  };
  const pressNext = (pressed: NextMargin) =>
    player.startMargins(pressed.destinationMs / 1000, { atSeconds: pressed.marginTimeMs / 1000, queue: playQueue(rows, pressed.firstToPlayId, autoplay) });
  // With nothing ahead, the second listen (#5689): "Skip to Sam's Margins · 2 min", the arrival's unheard start.
  // Your own and heard Margins wait for the episode's end (#5794); within a second of it counts, as the audio stops there.
  const atEnd = player.duration !== undefined && player.duration > 0 && player.duration - player.time < 1;
  const again = !player.quiet && !next ? secondListen(rows, margins, autoplay, atEnd) : null;
  // After the sender's last Margin, once every one was heard (#5857): the pill says so, after the answer row and the app
  // card (one ask at a time), and never in place of the saved card (Cole, 2026-11-06).
  const cueNow = cueFor(margins, player.time, friendMargins(margins)[0]?.author, {
    failed: player.failed,
    notListed: player.notListed,
    heardWithoutEpisode: player.withoutEpisode === 'done',
    measuredLengthSeconds: player.measuredLengthSeconds,
    copyLengthSeconds: copyLength(player.measuredDuration, player.time),
  });
  const done =
    cueNow?.kind === 'after-last' &&
    !again &&
    !player.quiet &&
    !player.arrived &&
    !next &&
    !flow.appCard &&
    !flow.appDue &&
    !flow.pitch &&
    doneHiddenFor !== episode.id &&
    nowCard(margins, cueNow, savedCard, flow.box ? { sender: flow.box.sender } : undefined).saved === undefined
      ? { who: cueNow.who }
      : undefined;
  const pressAgain = (chosen: SecondListen) =>
    player.startMargins(chosen.seekToMs / 1000, { atSeconds: chosen.atMs / 1000, queue: chosen.queue, ...(chosen.here && { here: true }) });
  const unheard = unheardCount(rows);
  const duration = player.duration;
  // The show no longer lists the episode (#6545): Play, the skips, the speed and the scrubber fade where they stand and
  // ignore taps, since nothing can play it. Nothing moves; the lane keeps "Hear <sender>'s Margins".
  const gone = player.notListed;
  const goneClass = gone ? ' is-gone' : '';
  // Play stays live while the friend's Margins play over the missing episode, so the listener can pause them (#6545).
  const playGone = gone && !player.playing && player.withoutEpisode !== 'playing';
  const playGoneClass = playGone ? ' is-gone' : '';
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
    // A Margin with no time in this copy is answered at the nearest end of it, so the answer has a place here (#6556).
    const length = copyLength(player.measuredDuration, player.time);
    const at = playsAfterOthers(friend, length) ? Math.min(Math.max(0, friend.atSeconds || 0), length ?? 0) : friend.atSeconds;
    setComposer({ kind, at, answer: true, parent: friend, ...(reply && { reply }), ...(resume && { resume }) });
  };
  const replyFromRow = (friend: Margin) => startAnswer('record', friend);
  const box = flow.box;
  const sendTo: SendTo | undefined = box
    ? {
        who: flow.who,
        ...(box.box.audience && { audience: true }),
        fits: (m) => answerFitsBox(m, box),
        send: (m, name) => sendAnswer(data, episode, show, m, box, name),
        held: async (m, how) => {
          const stored = await data.readEpisodeMargins(episode.id).catch((error: unknown) => {
            console.warn('Could not read this episode’s Margins again.', error);
            return undefined;
          });
          if (!stored) return { margin: m };
          const now = stored.find((other) => other.id === m.id);
          if (!now) return { stale: 'This Margin was deleted, so it wasn’t sent.' };
          return how === 'send' && now.sentThrough === box.box.linkId ? { stale: 'This Margin has already been sent.' } : { margin: now };
        },
        onSent: flow.onSent,
        fileLabel: answerFileLabel(),
        asFile: (m, name) => answerAsFile(data, episode, show, m, name),
        onFiled: flow.onShareAnswered,
      }
    : undefined;
  // While the panel is open on an answer, the answered Margin's card stays in the page, read-only (#5802).
  const answered = composer?.answer ? composer.parent : undefined;
  // What can stand in the lane (#6682), each in the place the pill had; the first that applies wins (logic/now-status.ts).
  const arrived = player.arrived;
  const cue = player.quiet && cueNow && cueNow.kind !== 'unplayable' && cueNow.kind !== 'unplayable-done' ? undefined : cueNow;
  const unplayableCue = cue?.kind === 'unplayable' || cue?.kind === 'unplayable-done' ? cue : undefined;
  // A Margin playing on top of the failure hides the sentence, unless the Margins are playing without the episode.
  const sayingFailure = unplayableCue !== undefined && (!arrived || player.withoutEpisode !== 'idle');
  const offer = flow.offer && !composer ? flow.offer : undefined;
  const laneKind = laneItem({
    off: player.quiet,
    blocked: arrived?.blocked === true,
    landing: landingLabel !== undefined,
    // While a Margin plays without the episode its Skip is the lane's, as the old card hid itself then.
    unplayable: cue?.kind === 'unplayable' && !arrived,
    sent: flow.sent !== undefined,
    answer: offer !== undefined,
    skip: arrived !== undefined && !arrived.blocked,
    next: next !== null,
    again: again !== null,
    done: done !== undefined,
  });
  const lane = (() => {
    switch (laneKind) {
      case 'blocked':
        return (
          <button type="button" className="button button-primary lane-button" onClick={player.playArrived}>
            <PlayIcon size={18} />
            <span>Play {arrived?.margin.author ? leading(possessive(senderName(arrived.margin.author))) : 'this'} Margin</span>
          </button>
        );
      case 'landing':
        return (
          <button
            type="button"
            className="button button-primary lane-button"
            onClick={() => {
              if (landing) player.seek(landingWithin(landing.at, player.measuredDuration, LEAD_IN_SECONDS));
              player.play();
            }}
          >
            <PlayIcon size={18} />
            <span>{landingLabel}</span>
          </button>
        );
      case 'unplayable':
        return cue?.kind === 'unplayable' ? (
          <button type="button" className="button button-primary lane-button" onClick={player.playWithoutEpisode}>
            <PlayIcon size={18} />
            <span>{cue.button}</span>
          </button>
        ) : null;
      case 'sent':
        return <SentCard who={flow.who} audience={box?.box.audience === true} lane />;
      case 'answer':
        return offer ? (
          <LaneAnswer
            key={offer.seq}
            margin={offer.margin}
            who={flow.who}
            withMoment={tab === 'margins'}
            onSpeak={() => startAnswer('record', offer.margin)}
            onType={() => startAnswer('write', offer.margin)}
            onLeave={() => flow.setOffer(undefined)}
          />
        ) : null;
      case undefined:
        return null;
      default:
        return (
          <NextMarginPill
            next={laneKind === 'next' ? next : null}
            quiet={laneKind === 'off'}
            again={laneKind === 'again' ? again : null}
            onPress={pressNext}
            onQuiet={(on) => player.setQuiet(episode.id, on)}
            onAgain={pressAgain}
            onSkip={laneKind === 'skip' ? player.skipMargin : undefined}
            done={laneKind === 'done' ? done : undefined}
            onHideDone={() => {
              setDoneHiddenFor(episode.id);
              playRef.current?.focus();
            }}
          />
        );
    }
  })();
  const keepLane = keepsLane(margins.length, player.quiet, laneKind);
  // The app card takes the lane's and Write/Record's room on Now while it is up; due on Margins, it waits for Now (#6682).
  const appCardShown = flow.appCard && !composer && tab === 'now';
  // After a save on a friend's item: what Share does with it, until a friend's Margin plays (2026-11-06).
  const savedSentence = nowCard(margins, cue, savedCard, box ? { sender: box.sender } : undefined).saved;
  const sent = flow.sent ? sentParts(flow.who, box?.box.audience === true) : undefined;
  const sender = friendMargins(margins)[0]?.author;
  const ownMargins = margins.filter((m) => !m.author).length;
  const statusFacts = {
    // While the Margins play without the episode, each one's words take the line (a written one not read aloud is only
    // seen there); the sentence is back between them. The player's own toast stays off either way.
    ...(sayingFailure && unplayableCue && !arrived && { unplayable: unplayableCue.sentence }),
    ...(arrived && !arrived.blocked && { playing: playingFacts(margins, arrived) }),
    ...(arrived?.blocked && {
      waiting: {
        whose: arrived.margin.author ? leading(possessive(marginSenderName(arrived.margin, sender))) : 'Your',
        words: arrived.margin.text ?? 'A spoken Margin',
      },
    }),
    ...(offer && {
      answer: { who: leading(flow.who), at: inlineMarginClock(offer.margin, copyLength(player.measuredDuration, player.time)), words: offer.margin.text ?? 'A spoken Margin' },
    }),
    ...(sent && { sent: sent.rest }),
    ...(savedSentence !== undefined && { saved: savedSentence }),
    loading: player.loading,
    ...(cue?.kind === 'countdown' && cue.lengthNote !== undefined && { cueNote: cue.lengthNote }),
    idle: {
      friendCount: margins.length - ownMargins,
      sender: senderName(sender),
      ownCount: ownMargins,
      ...(next && !player.quiet && { nextAt: formatClock(next.marginTimeMs / 1000) }),
      unheard,
      quiet: player.quiet,
    },
  };
  const arrivedNote = arrived && !arrived.blocked ? arrivedLengthNote(arrived.margin, player.measuredLengthSeconds) : undefined;

  return (
    <div
      className={`now-playing np-on-${tab}${player.quiet ? ' np-quiet' : ''}`}
      role="dialog"
      aria-modal="true"
      aria-labelledby="np-title"
      style={dockHeight !== undefined ? ({ '--np-dock-h': `${Math.round(dockHeight)}px` } as CSSProperties) : undefined}
    >
      <header className="np-header">
        <button ref={closeRef} type="button" className="icon-button" aria-label="Close Now Playing" onClick={onClose}>
          <DownIcon />
        </button>
        <span className="np-header-label">Now Playing</span>
        <span className="icon-button-spacer" />
      </header>

      {tab === 'margins' ? (
        <div className="np-body np-body-margins" id="np-panel" role="tabpanel" aria-labelledby="np-tab-margins">
          <p className="row-kicker">{showLine(show, episode, persons)}</p>
          <h2 id="np-title" className="np-title np-title-compact">
            {episode.title}
          </h2>
          {/* What plays, what waits and the answer row are in the dock's lane (#6682); a screen reader still hears who. */}
          <ArrivedStatus margins={margins} />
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
        <p className="row-kicker">{showLine(show, episode, persons)}</p>
        <h2 id="np-title" className="np-title">
          {episode.title}
        </h2>

        {/* A quote link's card sits above the scrubber, where the listener looks first (#6376, screens 7 and 8). */}
        <QuoteCard episodeId={episode.id} />

        <div className={`timeline${goneClass}`}>
          <QuoteDiamonds episodeId={episode.id} duration={duration} />
          {/* The posts are for pointing at. They stay out of the tab order and the screen reader's path,
              because "Margins in this episode" below lists the same Margins, each one a button that plays
              from its moment; reading both would say every Margin twice. */}
          {margins.length > 0 && (
            <div className="timeline-ticks" aria-hidden="true">
              {/* A Margin that plays after the others has no place on the track (as in the app, which gives it no time). */}
              {timelinePosts(margins.filter((m) => !playsAfterOthers(m, copyLength(player.measuredDuration, player.time))), duration, 24 / Math.max(trackWidth - 22, 24)).map((post, p, posts) => {
                const end = post.fractions[post.fractions.length - 1];
                const span = end - post.fraction;
                const count = post.margins.length;
                const playing = post.margins.some((m) => m.id === arrived?.margin.id);
                // 22 px either side of the group, but never past halfway to its neighbour's nearest mark, so no
                // target covers another's marks.
                const before = p > 0 ? (posts[p - 1].fractions[posts[p - 1].fractions.length - 1] + post.fraction) / 2 : undefined;
                const after = p + 1 < posts.length ? (end + posts[p + 1].fraction) / 2 : undefined;
                const from = before === undefined ? `calc(${post.fraction * 100}% - 22px)` : `max(${post.fraction * 100}% - 22px, ${before * 100}%)`;
                const to = after === undefined ? `calc(${end * 100}% + 22px)` : `min(${end * 100}% + 22px, ${after * 100}%)`;
                const seek = (atSeconds: number) => {
                  if (!gone) player.seek(atSeconds);
                };
                return (
                  <Fragment key={post.margins[0].id}>
                    <button
                      type="button"
                      tabIndex={-1}
                      className="tick"
                      data-at={post.atSeconds}
                      style={{ left: from, right: `calc(100% - ${to})` }}
                      title={post.margins.map((m) => `${formatClock(m.atSeconds)} ${m.text ?? 'Voice Margin'}`).join('\n')}
                      onClick={(event) => {
                        // A tap goes to the mark nearest the finger. One on the number (the top 18 px of the row), or
                        // a click with no pointer, goes to the group's first.
                        const row = event.currentTarget.parentElement!.getBoundingClientRect();
                        const at = (event.clientX - row.left) / row.width;
                        const nearest = post.fractions.reduce((best, f, i) => (Math.abs(f - at) < Math.abs(post.fractions[best] - at) ? i : best), 0);
                        const first = event.detail === 0 || (count > 1 && event.clientY < row.top + 18);
                        seek(post.margins[first ? 0 : nearest].atSeconds);
                      }}
                    />
                    {/* One mark for every Margin, each at its own moment (#4094). */}
                    {post.margins.map((m, i) => (
                      <span
                        key={m.id}
                        className={`tick-mark${count > 1 ? ' tick-mark-grouped' : ''}${arrived?.margin.id === m.id ? ' tick-playing' : ''}`}
                        data-at={m.atSeconds}
                        style={{ left: `${post.fractions[i] * 100}%` }}
                      />
                    ))}
                    {count > 1 && (
                      <>
                        {/* A line joins the group's marks, so it is plain which ones the number counts. */}
                        <span className="tick-span" style={{ left: `${post.fraction * 100}%`, width: `${span * 100}%` }} />
                        <span className={`tick-count${playing ? ' tick-count-playing' : ''}`} style={{ left: `${(post.fraction + span / 2) * 100}%` }}>
                          {count}
                        </span>
                      </>
                    )}
                  </Fragment>
                );
              })}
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
            aria-disabled={gone || undefined}
            aria-label="Position"
            aria-valuetext={`${formatClock(player.time)} of ${formatClock(duration ?? 0)}`}
            style={{ '--fill': `${timelineFraction(player.time, duration) * 100}%` } as CSSProperties}
            onChange={(event) => {
              if (!gone) player.seek(Number(event.target.value));
            }}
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
          <button type="button" className={`icon-button transport-skip${goneClass}`} aria-disabled={gone || undefined} aria-label={`Back ${skipSeconds} seconds`} onClick={() => !gone && player.skip(-skipSeconds)}>
            <BackIcon seconds={skipSeconds} />
          </button>
          <button
            ref={playRef}
            type="button"
            className={`play-button${player.loading ? ' is-loading' : ''}${playGoneClass}`}
            aria-label={player.playing ? 'Pause' : 'Play'}
            aria-busy={player.loading || undefined}
            aria-disabled={playGone || undefined}
            onClick={() => !playGone && player.toggle()}
          >
            {player.playing ? <PauseIcon size={30} /> : <PlayIcon size={30} />}
          </button>
          <button type="button" className={`icon-button transport-skip${goneClass}`} aria-disabled={gone || undefined} aria-label={`Forward ${skipSeconds} seconds`} onClick={() => !gone && player.skip(skipSeconds)}>
            <ForwardIcon seconds={skipSeconds} />
          </button>
          <button type="button" className={`speed-button${goneClass}`} aria-disabled={gone || undefined} aria-label={`Speed ${player.rate} times. Change speed`} onClick={() => !gone && player.setRate(nextSpeed(player.rate))}>
            {player.rate}×
          </button>
        </div>
        {/* One line whose room is always there (#6682): the words of whatever is happening, so nothing below moves. */}
        <NowStatus key={episode.id} facts={statusFacts} arrivedNote={arrivedNote} sayingFailure={sayingFailure} />
        <ArrivedStatus margins={margins} />
        {answered && <AnsweredCard key={answered.id} margin={answered} who={marginSenderName(answered, flow.sender)} />}

        <LinkNotesSection episodeId={episode.id} />

        <section className="np-margins" aria-labelledby="np-margins-title">
          <h3 id="np-margins-title">Margins in this episode</h3>
          {margins.length === 0 ? (
            <p className="muted">None yet. A Margin sits at the moment you add it.</p>
          ) : (
            <>
              <ol className="margin-list">
                {margins.map((margin) => (
                  <MarginRow
                    key={margin.id}
                    margin={margin}
                    compact
                    parent={parentOf(margin, margins)}
                    onReply={replyFromRow}
                    replyDisabled={composer !== null}
                    playing={arrived !== undefined && !arrived.blocked && arrived.margin.id === margin.id}
                  />
                ))}
              </ol>
            </>
          )}
          <ShareStoredMargins key={episode.id} episode={episode} margins={margins} show={show} onAnswered={flow.onShareAnswered}>
            <QuoteOpenInApp episodeId={episode.id} />
          </ShareStoredMargins>
        </section>
        {/* "A good part next" (#6490): a friend's episode heard to its end, none of their Margins unheard (those come first,
            as the second listen offers them) and nothing asked of them any more (#5802). Not while a Margin sounds: one
            that ends the episode counts as heard when it starts, and its answer offer follows it. Last on the page, so
            its arrival moves nothing. */}
        {friendMargins(margins).length > 0 && (
          <FriendEndTastersOnDemand
            show={atEnd && !arrivedNow && unheard === 0 && !flow.offer && !flow.sent && !composer}
            seed={episode.pageUrl ?? episode.audioUrl ?? episode.title}
            itemUrl={episode.pageUrl}
          />
        )}
      </div>
      )}

      {/* The dock (owner's prototype v3): on Margins, where the episode is and Play/Pause, since the transport is on Now;
          on both, the switch between the two tabs. Its first row is the lane (#6682), whose height is always there: Next
          Margin, the answer row and the rest take turns in it, so nothing that arrives by itself moves a button. */}
      <div ref={setDock} className={`np-dock${composer ? ' np-dock-composing' : ''}`}>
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
        {/* The lane and the rows under it. A control that came into either by itself ignores a tap for 500 ms. */}
        {!composer && (
          <GuardedSwap swapKey={flow.appCard ? 'app-card' : 'rows'} className="np-dock-swap">
            {keepLane && (
              <GuardedSwap swapKey={laneKind ?? 'empty'} className="np-lane" testId="np-lane">
                <div className="np-lane-item" data-lane={laneKind ?? 'empty'} inert={appCardShown}>
                  {lane}
                </div>
              </GuardedSwap>
            )}
            {tab === 'now' && (
              <div className="margin-actions np-dock-actions" inert={appCardShown}>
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
            {tab === 'margins' && (
              <div className="mc-dock-line">
                <span className="mc-dock-time" data-testid="elapsed">
                  {formatClock(player.time)}
                  {duration ? ` / ${formatClock(duration)}` : ''}
                </span>
                {/* Back and forward beside Play/Pause, as on Now (Cole, 2026-12-04, #5801). */}
                <span className="mc-dock-transport">
                  <button type="button" className={`icon-button transport-skip${goneClass}`} aria-disabled={gone || undefined} aria-label={`Back ${skipSeconds} seconds`} onClick={() => !gone && player.skip(-skipSeconds)}>
                    <BackIcon seconds={skipSeconds} />
                  </button>
                <button ref={playRef} type="button" className={`mc-dock-play${playGoneClass}`} aria-disabled={playGone || undefined} aria-label={player.playing ? 'Pause' : 'Play'} onClick={() => !playGone && player.toggle()}>
                  {player.playing ? <PauseIcon size={24} /> : <PlayIcon size={24} />}
                </button>
                  <button type="button" className={`icon-button transport-skip${goneClass}`} aria-disabled={gone || undefined} aria-label={`Forward ${skipSeconds} seconds`} onClick={() => !gone && player.skip(skipSeconds)}>
                    <ForwardIcon seconds={skipSeconds} />
                  </button>
                </span>
              </div>
            )}
            {/* The one app card (#5802), in the lane's and Write/Record's room on Now, so the dock never grows. */}
            {appCardShown && (
              <AppOffer
                compact
                canGetApp={flow.canGetApp}
                onSee={() => {
                  flow.setAppCard(false);
                  flow.setPitch(true);
                }}
                onDismiss={() => flow.setAppCard(false)}
              />
            )}
          </GuardedSwap>
        )}
        {/* Said once when the status turns on: the pill's button is no live region (#5857). */}
        <div role="status" className="visually-hidden" data-testid="margins-done-said">
          {laneKind === 'done' && done && !composer ? `That was ${done.who}’s last Margin.` : ''}
        </div>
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
 * Share lists the Margins the store holds when it opens, not only the ones this tab read when it loaded (#7286). It is
 * drawn once they are read, so no button of its own moves. Where the store can't be read, it lists what the tab holds,
 * and a tap on Send or Save says so.
 */
function ShareStoredMargins({ children, ...props }: Parameters<typeof ShareMargins>[0] & { children: ReactNode }) {
  const { readEpisodeMargins } = useData();
  const [read, setRead] = useState(false);
  const episodeId = props.episode.id;
  useEffect(() => {
    let left = false;
    readEpisodeMargins(episodeId)
      .catch((error: unknown) => console.warn('Could not read this episode’s Margins again.', error))
      .finally(() => {
        if (!left) setRead(true);
      });
    return () => {
      left = true;
    };
  }, [episodeId, readEpisodeMargins]);
  // What sits under Share waits with it, so no link there is drawn and then pushed down.
  if (!read) return null;
  return (
    <>
      {props.margins.length > 0 && <ShareMargins {...props} />}
      {children}
    </>
  );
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
  // The listener's own changes sit over the starting picks, so a reply made while this is open starts picked too.
  const [changed, setChanged] = useState<Readonly<Record<string, boolean>>>({});
  // After a friend's Margins, Share offers "Share replies with <friend>" (#2168, as the app's #3221): the replies and the
  // Margins made since this page opened picked, older notes unpicked, the friend's own never listed. With no offer Share is as before.
  const { offer, listed, boxed, starting, picked, toWrite, starredList } = shareSelection(margins, changed, PAGE_OPENED_AT, replyState.kind === 'ready');
  const box = boxed && replyState.kind === 'ready' ? replyState : undefined;
  const boxSender = box?.sender;
  const replyIds = new Set((offer?.replies ?? []).map((m) => m.id));
  // The sender's phone keeps an answer only when each reply in it answers a Margin from this link's packet (#4675,
  // ReplyBoxRecord.check): a reply to another link's or file's Margins goes only as a file, never through the box.
  const forBox = box ? splitForLink(toWrite, box.packetDigest) : undefined;
  // Greyed buttons say why (#3784), and point at the sentence so a screen reader reads it too.
  const whyNot = box && toWrite.length === 0 && listed && everythingSent(listed) ? REPLY_SEND_WORDS.allSent : whyNotShared(listed, toWrite.length, margins);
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
  // Focus goes to the file button once it is drawn and enabled again; a frame asked for at the failure could come first.
  const focusFile = useRef(false);
  useEffect(() => {
    if (busy || !focusFile.current) return;
    focusFile.current = false;
    document.getElementById('share-save')?.focus();
  }, [busy]);

  // What a tap writes, read from the store at that moment (#7286): another tab may have added, sent or starred a Margin
  // since the list was drawn. When that changes which Margins would go, nothing goes: the list is redrawn and says so.
  // Where the store can't be read, what this tab holds goes, and the listener is told.
  const storedToWrite = async (): Promise<Margin[] | undefined> => {
    const stored = await data.readEpisodeMargins(episode.id).catch((error: unknown) => {
      console.warn('Could not read this episode’s Margins again.', error);
      return undefined;
    });
    if (!stored) {
      toast(SHARE_LIST_UNCHECKED);
      return toWrite;
    }
    const now = shareSelection([...stored].sort((a, b) => a.atSeconds - b.atSeconds), changed, PAGE_OPENED_AT, replyState.kind === 'ready').toWrite;
    if (sameMargins(now, toWrite)) return now;
    setNextStep(SHARE_LIST_CHANGED);
    toast(SHARE_LIST_CHANGED);
    return undefined;
  };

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
      const stored = await storedToWrite();
      if (!stored || !box) return;
      const through = splitForLink(stored, box.packetDigest).through;
      if (through.length === 0) return;
      const written = await services.packets.writePacket(episode, through, show, senderForPacket(name));
      // "Try again" with the same ticks and name sends the first try's sealed bytes, so it is never kept twice (#6538).
      const result = await postAnswer(box.box, written.bytes, undefined, undefined, answerRetryKey(through, name));
      if (result.kind === 'failed') {
        setBoxFailure(result.failure);
        // Kept for a reload no longer (#5419): the next visit shows today's section. This page keeps the line below.
        if (result.failure === 'ended') forgetReplyBox(episode.id, box.box.linkId);
        // The box can't take answers: Send goes, so focus moves to the file button that now leads.
        if (result.failure === 'ended') focusFile.current = true;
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
      const stored = await storedToWrite();
      if (!stored || stored.length === 0) return;
      const written = await services.packets.writePacket(episode, stored, show, senderForPacket(name));
      // Remember which Margin went out under which packet name, so a reply to it can be found later (#4174). Hidden, and
      // never a reason to hold the file back: if the browser can't save it, the link is simply missing.
      data.addSharedAs(written).catch((error: unknown) => console.warn('Could not keep which packet a Margin was shared in.', error));
      const delivery = deliveryLine(margins, written.included, box?.box.audience === true);
      if (bridge) {
        if ((await shareNativePacket(bridge, written.bytes, written.fileName, episode.title)) === 'cancelled') return;
        const count = written.included.length === 1 ? '1 Margin' : `${written.included.length} Margins`;
        setNextStep(delivery);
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
          focusFile.current = true;
          return;
        }
      } else {
        downloadFile(file);
        offerApp('saved');
      }
      const count = written.included.length === 1 ? '1 Margin' : `${written.included.length} Margins`;
      const next = how === 'save' && offer ? savedFileNextStep(offer) : undefined;
      // The delivery line stays on the panel only: with it, the toast covered a small phone at large text (#3902).
      setNextStep([next, delivery].filter(Boolean).join(' ') || undefined);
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
          audience={box.box.audience === true}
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
  sender, audience, busy, sending, blocked, sendBlocked, fileOnlyLine, whyNot, nextStep, failure, sent, fallback, onSend, onFile,
}: {
  sender: string | undefined;
  /** The link went to many listeners (#6012): the words say Spoken Margins passes answers on. */
  audience: boolean;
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
  const lead = failure ? failureLine(failure, sender, audience) : sent ? sentLine(sender, audience) : undefined;
  const tail = whyNot ?? nextStep;
  const fileOnly = whyNot ? undefined : fileOnlyLine;
  const described = lead || tail || fileOnly ? 'share-why-not' : undefined;
  return (
    <>
      <p className="muted">{replyCaption(sender, audience)}</p>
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
          {ended && audience ? KEEP_COPY_LABEL : fileInsteadLabel(fallback)}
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
  const player = usePlayer();
  if (!choice) return null;
  const row = replyRow(choice, copyLength(player.measuredDuration, player.time));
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
      {oneTap && <WhoHears sendTo={sendTo} />}
      {oneTap && <AnswerFailure failure={sender.failure} who={who} audience={sendTo?.audience} />}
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

  // A change after Stop goes on the stored record (#7286): a Margin deleted in another tab is not written back.
  const changeSaved = async (id: string, change: (margin: Margin) => Margin | undefined) => {
    if (await data.changeSavedMargin(id, change)) return;
    saved.current = undefined;
    toast('This Margin was deleted in another tab, so the change wasn’t kept.', 'problem');
  };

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
        await changeSaved(next.id, (m) => withWords(m, value, placeholderRef.current));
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
      const choice = replyRef.current;
      saved.current = withReplyChoice(current, choice);
      try {
        await changeSaved(current.id, (m) => (hasReplyChoice(m, choice) ? undefined : withReplyChoice(m, choice)));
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
        <AnswerFailure failure={oneTapPhase === 'failed' ? sender.failure : undefined} who={sendTo.who} audience={sendTo.audience} />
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
    // Its button is there, off, while the Margin is still being saved: arriving later it would move Undo and Done (#7203).
    const sendsSaved = sendTo !== undefined && saving !== 'not-saved' && sendTo.fits(saved.current ?? withReplyChoice({ id: '', episodeId, atSeconds: at, createdAt: '' }, reply));
    const canSendSaved = sendsSaved && saving === 'saved' && saved.current !== undefined;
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
        {/* First, because the panel grows upward: what it says by itself pushes nothing under it (#7203). */}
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
        {canSendSaved && <AnswerFailure failure={sender.failure} who={sendTo.who} audience={sendTo.audience} />}
        <div className="composer-actions">
          <button type="button" className="button" disabled={saving === 'saving' || sender.sending} onClick={() => void undo()}>
            {saving === 'not-saved' ? 'Discard' : 'Undo'}
          </button>
          <button type="submit" className={sendsSaved ? 'button' : 'button button-primary'} disabled={saving === 'saving' || sender.sending}>
            {saving === 'not-saved' ? 'Save Margin' : 'Done'}
          </button>
          {sendsSaved && (
            <button
              type="button"
              className="button button-primary"
              style={{ visibility: sender.failure === 'ended' ? 'hidden' : undefined }}
              disabled={!canSendSaved || sender.sending}
              onClick={() => void sendSaved()}
            >
              <KeepsRoom words={[REPLY_SEND_WORDS.sending, REPLY_SEND_WORDS.tryAgain, answerWords(sendTo.who).send]}>
                {sender.sending ? REPLY_SEND_WORDS.sending : sender.failure ? REPLY_SEND_WORDS.tryAgain : answerWords(sendTo.who).send}
              </KeepsRoom>
            </button>
          )}
        </div>
      </form>
    );
  }

  const recordingTitle = oneTap ? answerWords(sendTo.who).panelTitle : 'Recording';
  return (
    <div className="composer composer-recording">
      {/* Announced once when recording starts; the running clock is not a live region, so a screen
          reader isn't interrupted every second. */}
      <ReplyRow choice={reply} onToggle={onToggleReply} />
      <p className="recording-line" role="status">
        <span className="rec-dot" aria-hidden="true" />
        <KeepsRoom words={['Starting the microphone…', recordingTitle]}>{recording ? recordingTitle : 'Starting the microphone…'}</KeepsRoom>
        <RecordingClock seconds={recording ? elapsed : undefined} />
      </p>
      {/* An answer shows the microphone's level as it records (#5802); own Margins keep today's panel. */}
      {answering && <LevelWave level={recording?.level} />}
      {oneTap ? (
        <>
          {!data.settings.senderName && <AnswerNameField who={sendTo.who} value={typedName ?? ''} onChange={setTypedName} />}
          <WhoHears sendTo={sendTo} />
        </>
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
  const miniGone = player.notListed && !player.playing && player.withoutEpisode !== 'playing';
  return (
    <div className="mini-player">
      <span className="mini-progress" aria-hidden="true">
        <span style={{ width: `${timelineFraction(player.time, player.duration) * 100}%` }} />
      </span>
      <button type="button" className="mini-open" onClick={onOpen} aria-label={`Open Now Playing: ${player.episode.title}`}>
        <span className="mini-title">{player.episode.title}</span>
        <span className="mini-time">{formatClock(player.time)}</span>
      </button>
      <button
        type="button"
        className={`icon-button${miniGone ? ' is-gone' : ''}`}
        aria-disabled={miniGone || undefined}
        aria-label={player.playing ? 'Pause' : 'Play'}
        onClick={() => !miniGone && player.toggle()}
      >
        {player.playing ? <PauseIcon /> : <PlayIcon />}
      </button>
    </div>
  );
}
