// The one audio element and everything that drives it: open an episode (resuming where the listener left
// off), play, pause, skip, speed, seek, and the Media Session, so Android's lock screen and notification
// controls work. Positions are saved every few seconds while playing, and on pause, seek and leaving.
import { createContext, useCallback, useContext, useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import type { MarginEnd } from './logic/answer-prompt.ts';
import type { Episode, Margin, PlaybackPosition } from '../shared/model.ts';
import { useData, type DataApi } from './data.tsx';
import { LEAD_IN_SECONDS, friendMargins, readingIntro, readsAloud } from './logic/arrival.ts';
import { clipRejection, EPISODE_FAILED, EPISODE_NOT_LISTED, failureNoticeShown, nextFailure, type FailureEvent } from './logic/episode-failure.ts';
import { recheckSource, recheckStep, tapStep, type RecheckLook, type RecheckSource } from './logic/episode-recheck.ts';
import { looksPrivateFeedLink, relayOnFirstRead } from './logic/relay-consent.ts';
import { copyLength, CrossingClock, GoingBack, isRealEnd, landingWithin } from './logic/margin-autoplay.ts';
import { MarginTurns, endTurnWhenPlaying as endWhenPlaying, pauseUnderReading } from './logic/margin-turns.ts';
import { arrival, hearingOf, pendingStart, seekLeaves } from './logic/margins-control-center.ts';
import { crossing as crossingOutcome, end as endQuiet, isQuiet, start as startQuiet, type QuietEpisodes } from './logic/quiet-listen.ts';
import { MESSAGES, plainError } from './logic/messages.ts';
import { attemptToast, attemptWithoutAudio } from './logic/episode-voice-words.ts';
import { episodeVoice } from './logic/playability.ts';
import { personIds, personInLine } from './logic/person-show.ts';
import { newestPlayableMessage, playCandidates, playNewestAvailable, type PlayAttempt } from './logic/newest-playable.ts';
import { browserStorage, MIRROR_EVERY_MS, mirrorPosition } from './logic/position-mirror.ts';
import { NotSavedError } from './logic/storage.ts';
import { FINISHED_WITHIN_SECONDS } from './logic/library.ts';
import { services } from './services.ts';
import { PaidPostNoVoice } from '../sources/errors.ts';
import { ended, NOTHING_HEARD, replyForComposer, started, type ReplyMemory } from './logic/reply-memory.ts';
import { primeSpeech, readWrittenMargin, speakLine, tone, type Reading } from './speech.ts';
import { contextLine, contextText } from './logic/arrival-card.ts';
import { useRelay, useUi } from './ui.tsx';
import { seekOffset } from './logic/skip.ts';
import { isPodcastAudio, pinCopy, rangeReader, savesData, swapSource, type PinnedCopy } from './logic/pinned-copy.ts';
import { LINKED_EPISODE_TITLE, type CopyOutcome } from './logic/quote-link.ts';
import { placedTimes, placementRequests } from './logic/landmark-place.ts';
import type { PlacementProgress } from '../shared/landmark/placer.ts';
import { startAnchor, startStep, type StartAnchor } from './logic/margins-control-center.ts';
/** The landmark scan's heavy half, loaded only when a podcast is scanned and kept out of the offline shell (#6017). */
const landmarkRuntime = () => import('./landmark-runtime.ts');

const SAVE_EVERY_MS = 5000;
/** How long a written Margin stays on the screen after its moment. */
const WRITTEN_SHOWN_MS = 10_000;
/** The episode's volume while the browser's voice reads a friend's written Margin. */

/** A friend's Margin that has just come up in the episode. `blocked`: the browser would not start its clip. */
/** A Margin that stopped sounding (#5802), for the answer offer. */
export interface MarginEnded {
  margin: Margin;
  how: MarginEnd;
  seq: number;
}

export interface Arrived {
  margin: Margin;
  blocked: boolean;
  /** The browser's voice is reading the episode's words before this Margin, in a run without the episode (#5265). */
  context?: boolean;
}

/** What `open` takes besides the episode's id. */
export interface OpenOptions {
  at?: number;
  episode?: Episode;
  /**
   * Runs once, when the audio that was opened reports its length, with the episode and `durationSeconds` set to that
   * length. A Margin left on a post's words has only a percent of the way through, so it can be placed only on the
   * length of the voice that plays the post, and a Substack post's page often gives none (#4421).
   */
  placeMargins?: (episode: Episode, data: Pick<DataApi, 'margins' | 'addMargin'>) => Promise<void>;
  /**
   * A start the listener tapped on the arrival preview: these Margins play, in order, when playback reaches `atSeconds`,
   * the sender's time, which follows the Margin when placement finds it elsewhere in this copy (#6416). It ends quiet.
   */
  start?: MarginStart;
  /** "Episode first, Margins later" (#5689): this episode's Margins are off for this listen, from before it starts. */
  quiet?: boolean;
  /**
   * Opens cued at `at` without playing: nothing sounds until the listener presses Play. A quote link opens this way
   * (#6376): the card finds the passage first, and a link never plays by itself.
   */
  paused?: boolean;
}

/**
 * How pinning the loaded copy went (#6017), for the quote card's placement (#6376): which episode, and the address of
 * the copy the browser plays, or why it couldn't say. In memory only, like the pin itself.
 */
export interface CopySettled {
  episodeId: string;
  outcome: CopyOutcome;
}

/**
 * Margins the listener asked to hear (part of #3216): a row's start control, Next Margin, or an arrival button. They play,
 * in order, when playback reaches `atSeconds`, whatever Autoplay says; the player never moves there by itself.
 */
export interface MarginStart {
  atSeconds: number;
  queue: readonly string[];
  /** Plays where the listener is, without moving: a Margin with no time in this copy, tapped (the app's `.afterOthers`). */
  here?: boolean;
}

export interface PlayerApi {
  episode: Episode | undefined;
  playing: boolean;
  loading: boolean;
  time: number;
  /** The loaded copy's length as the browser reports it, with no fallback to the feed's. */
  measuredDuration: number | undefined;
  duration: number | undefined;
  /**
   * The length of the copy loaded now, in seconds: the first finite, positive length the audio reports for a load,
   * kept unchanged until the next load clears it, so a Margin made on this copy and the note on a friend's Margin never
   * renumber when the browser refines it. Never the stored length in `duration`, which can be a feed's or a packet's
   * (#4175, #4614).
   */
  measuredLengthSeconds: number | undefined;
  rate: number;
  /**
   * Opens an episode. `at` jumps to a moment (a Margin); otherwise it resumes where the listener left off. `episode`
   * is the episode itself, for one just stored that this render does not show yet (an opened Margin file). Resolves
   * true when the episode was loaded (or played), false when it couldn't be (and the listener was told why).
   */
  open(episodeId: string, options?: OpenOptions): Promise<boolean>;
  /** A show's play button: starts the newest of these (newest first) that can actually play, and says so if it isn't the first. */
  openNewestPlayable(newestFirst: readonly Episode[]): Promise<void>;
  /** The main Play/Pause button: pauses whatever is sounding (the episode or a friend's Margin), or carries it on. */
  toggle(): void;
  /**
   * Play, never Pause: for a button that means start (a landing offer, a Skip, carrying on after recording). It checks
   * what is sounding now rather than a render's `playing`, which can lag a clip that has just started (#4473).
   */
  play(): void;
  /** Pause, never Play: for a caller that needs quiet (recording, hearing a voice Margin on its own). */
  pause(): void;
  /**
   * A start control the listener tapped on the Margins tab (part of #3216): stops whatever Margin is sounding, moves to
   * `seekTo` and plays, and plays `start`'s Margins when playback reaches them.
   */
  startMargins(seekTo: number, start: MarginStart): void;
  /**
   * Whether the open episode's Margins are off for this listen (#5689, logic/quiet-listen.ts): crossing one plays
   * nothing and sounds no tone. A start the listener asks for (`startMargins`, an `open` with a start) and the episode's
   * end turn them back on.
   */
  quiet: boolean;
  /** Turns an episode's Margins off for this listen, or back on (the Next Margin pill). */
  setQuiet(episodeId: string, on: boolean): void;
  skip(seconds: number): void;
  seek(seconds: number): void;
  /**
   * Ends the friend's Margin that is sounding or held, as if it had finished: the next queued Margin plays, or the
   * episode carries on from where it was. Pause only holds a Margin; this is how to be done with it (#4473).
   */
  skipMargin(): void;
  setRate(rate: number): void;
  /** The current time, read straight from the audio element (for a Margin's anchor). */
  now(): number;
  /** The friend's Margin that last came up by itself (#3058), for Now Playing to show. */
  arrived: Arrived | undefined;
  /** Plays the arrived Margin's clip from a tap (when the browser blocked it), then the episode carries on. */
  playArrived(): void;
  /**
   * The friend's Margin that last stopped sounding, and how (#5802): played to its end, skipped, or failed. The answer
   * offer reads it. `seq` grows with each end, so the same Margin heard twice is two ends.
   */
  lastEnded: MarginEnded | undefined;
  /**
   * The friend's Margin that a Margin begun now on `episodeId` answers (#4107): the one playing or showing, or one that
   * ended under 20 seconds ago. Undefined when there is none, or it is not among `friends`.
   */
  replyParent(episodeId: string, friends: readonly Margin[]): Margin | undefined;
  /**
   * Recording must not capture a friend's clip: stops the one that is playing (or the voice reading a written one),
   * clears its card and drops the Margins queued behind it, which stay on the list and count as heard. Says whether the
   * episode should carry on once the composer closes. Does nothing, and says no, when nothing of a friend's is sounding.
   */
  interruptForRecording(): { resume: boolean };
  /** The episode failed to load (#3356): its address answered nothing playable, or the connection broke. One state. */
  failed: boolean;
  /**
   * The episode failed to load and its show's whole feed, read once more, no longer lists it (#6545): nothing can play it,
   * so Play, the skips, the speed and the scrubber take the faded look and ignore taps. Only ever with `failed`.
   */
  notListed: boolean;
  /** Plays the friend's Margins on their own, in order, while the episode can't play. `done`: all heard. */
  withoutEpisode: 'idle' | 'playing' | 'done';
  playWithoutEpisode(): void;
  /** The cue card calls this while it is on screen saying the episode failed; a failure then needs no toast. Returns the undo. */
  registerFailureCard(): () => void;
  /**
   * Records the landmark clips of the listener's own podcast Margin just saved (#6017), in the background, from the copy
   * playing now. Never blocks or fails the save; does nothing when the copy can't give them.
   */
  recordLandmark(margin: Margin): void;
  /** How the loaded podcast copy's pin went, once it settled (#6376); undefined until then and for other audio. */
  copySettled: CopySettled | undefined;
  /**
   * Moves the paused, loaded episode to another copy of it, `url`, at the same place (#6376): the copy the server placed
   * a quote in, when the browser couldn't follow the publisher's redirects to its own. True once that copy has loaded;
   * false when the episode isn't the loaded one, is playing, or the copy wouldn't load (the original then plays on,
   * still paused, where it was).
   */
  adoptCopy(episodeId: string, url: string, original: string): Promise<boolean>;
}

const PlayerContext = createContext<PlayerApi | null>(null);

/** A tenth of a second of silence, as a WAV address: what `primeClip` plays from a tap to ready the clip element. */
export const SILENCE_WAV = (() => {
  const samples = 800;
  const bytes = new Uint8Array(44 + samples);
  const view = new DataView(bytes.buffer);
  const text = (at: number, value: string) => [...value].forEach((c, i) => view.setUint8(at + i, c.charCodeAt(0)));
  text(0, 'RIFF');
  view.setUint32(4, 36 + samples, true);
  text(8, 'WAVEfmt ');
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true);
  view.setUint16(22, 1, true);
  view.setUint32(24, 8000, true);
  view.setUint32(28, 8000, true);
  view.setUint16(32, 1, true);
  view.setUint16(34, 8, true);
  text(36, 'data');
  view.setUint32(40, samples, true);
  bytes.fill(128, 44);
  return `data:audio/wav;base64,${btoa(String.fromCharCode(...bytes))}`;
})();

/** Takes a finished or stopped clip's handlers off the shared clip element, so the next clip's events are its own. */
function detachClip(element: HTMLAudioElement): void {
  element.onended = null;
  element.onerror = null;
  element.onplay = null;
  element.onpause = null;
}

export function PlayerProvider({ children }: { children: ReactNode }) {
  const data = useData();
  const { toast, notice } = useUi();
  const relay = useRelay();
  const audioRef = useRef<HTMLAudioElement>(null);
  const [episodeId, setEpisodeId] = useState<string>();
  // Whether the episode's own element is playing. `playing`, below, is what the listener hears (#4473).
  const [episodePlaying, setPlaying] = useState(false);
  // Whether a friend's Margin is sounding on its own: a clip, or the voice reading a written one while the episode can't
  // play. A written Margin read over the episode needs no flag of its own: the episode plays (turned down) under it.
  const [marginPlaying, setMarginPlaying] = useState(false);
  // A friend's written Margin being read aloud holds the episode where it is, as a voice Margin does (decisions
  // 2026-11-10, #3247). 'paused' is the listener's Pause during the reading. Read over a playing episode, Margins close
  // together queued behind each other while the episode ran on, at 1.5x most of all (Cole, 2026-12-04).
  const readingHold = useRef<'sounding' | 'paused' | undefined>(undefined);
  // One play state for whatever is sounding, so the main button, the mini player and the lock screen show Pause while a
  // friend's Margin plays, and Pause pauses it (#4473).
  const playing = episodePlaying || marginPlaying;
  const [loading, setLoading] = useState(false);
  const [time, setTime] = useState(0);
  const [mediaDuration, setMediaDuration] = useState<number>();
  const [measuredLengthSeconds, setMeasuredLengthSeconds] = useState<number>();
  const lastSave = useRef(0);
  const lastMirror = useRef(0);
  const pendingSeek = useRef<number | undefined>(undefined);
  // Whether `pendingSeek` is a place the page was asked to open at, not the listener's own saved one.
  const askedSeek = useRef(false);
  // The seek that puts a loaded source at `pendingSeek` is the page's own, not the listener's: a new copy of the same
  // episode (#6017) landing a little short of where it was is not going back over a friend's Margin there (#5714).
  const restoringSeek = useRef(false);
  // Margins waiting for the loaded audio's length, to be placed on it (OpenOptions.placeMargins).
  const placement = useRef<{ id: string; episode: Episode; place: NonNullable<OpenOptions['placeMargins']> } | undefined>(undefined);
  const [arrived, setArrived] = useState<Arrived>();
  // The last friend's Margin to stop sounding, and how (#5802).
  const [lastEnded, setLastEnded] = useState<MarginEnded>();
  const endSeq = useRef(0);
  const noteEnded = useCallback((margin: Margin, how: MarginEnd) => {
    if (!margin.author) return;
    setLastEnded({ margin, how, seq: ++endSeq.current });
  }, []);
  // The exact copy loaded now (#6017): the address it plays from and its length in bytes. In memory for this load only,
  // never stored, logged or shared. `fellBack` once the pinned address failed and the original plays instead.
  const copy = useRef<(PinnedCopy & { episodeId: string; original: string; fellBack: boolean }) | undefined>(undefined);
  // Bumped for each copy loaded, so the landmark placement runs once per copy; and for each open, so a slow pin never
  // loads an episode the listener has since left.
  const [copyKey, setCopyKey] = useState(0);
  const [copySettled, setCopySettled] = useState<CopySettled>();
  const openToken = useRef(0);
  // Whether the episode failed to load, as a ref (events must see it at once) and as state (the screen shows it).
  const failedRef = useRef(false);
  const [failed, setFailed] = useState(false);
  // How many cue cards are on screen saying the episode failed, and whether the listener closed the notice for this failure.
  const [failureCards, setFailureCards] = useState(0);
  const [noticeClosed, setNoticeClosed] = useState(false);
  // An episode whose address failed is looked up once more before the failure is said (#6545): once per load by itself,
  // once more after each tap on Play. `recheck` is the look-up running now; `moved` the new address, stored only once it plays.
  const recheckLeft = useRef<'auto' | 'tap' | 'spent'>('auto');
  // A tap on Play has looked this failure up already (#6545): later taps reload the old address, as a tap always did.
  const tapLooked = useRef(false);
  const rechecking = useRef(false);
  // Which load a look-up's answer is for: bumped each time the player's source changes to another episode, never by an
  // open that stops before it loads anything, so a look-up's answer for the loaded episode is never dropped by mistake.
  const loadSeq = useRef(0);
  // The load was opened paused (a quote link, #6376): its failure is not the listener's Play, so nothing is looked up by
  // itself, and a found address never starts playing on its own.
  const openedPaused = useRef(false);
  const moved = useRef<{ episodeId: string; audioUrl: string } | undefined>(undefined);
  // The episode as it was opened: a friend's link opens it before its record is stored (Arrival's `store`), and a 404 can
  // come back before that write lands.
  const openedEpisode = useRef<Episode | undefined>(undefined);
  const episodeNow = (id: string): Episode | undefined =>
    dataRef.current.episodes.find((e) => e.id === id) ?? (openedEpisode.current?.id === id ? openedEpisode.current : undefined);
  const notListedRef = useRef(false);
  const [notListed, setNotListed] = useState(false);
  const [withoutEpisode, setWithoutEpisode] = useState<'idle' | 'playing' | 'done'>('idle');
  // Which run of the Margins-without-the-episode is current; a new one, or leaving, ends the old one.
  const runId = useRef(0);
  // Where playback last was, for spotting a Margin's moment being crossed.
  const crossing = useRef(new CrossingClock());
  // The stretches the listener went back over, whose friend's Margins play again though heard (#5688).
  const goingBack = useRef(new GoingBack());
  // What to do after a blocked clip is played from the tap (the rest of a run of Margins without the episode).
  const blockedDone = useRef<(() => void) | undefined>(undefined);
  // `end` finishes the clip as if it had played out: what comes next (a queued Margin, the episode) follows.
  const clip = useRef<{ element: HTMLAudioElement; url: string; end: () => void } | null>(null);
  // Margins that come up together take turns: each begins when the one before it is done (part of #3216). `beginTurn`,
  // below, begins one; `turnDone` ends a written one's turn early, for Skip.
  const beginTurnRef = useRef<(margin: Margin, done: () => void) => void>(() => undefined);
  const turns = useRef(new MarginTurns<Margin>((margin, done) => beginTurnRef.current(margin, done)));
  const turnDone = useRef<(() => void) | undefined>(undefined);
  // The voice reading a friend's written Margin aloud, while it does.
  const reading = useRef<Reading | undefined>(undefined);
  // Margins that have come up since the last seek. A browser may resume the episode a hair before the moment it paused
  // at, which would cross the same Margin again; a seek (the listener rewinding over it) lets it fire again.
  const comeUp = useRef(new Set<string>());
  // The episode ended and has not played or moved since: a Margin's turn at the end leaves it there, since playing an
  // ended element starts it over, and a written Margin's turn may end although the episode is paused.
  const stayPut = useRef(false);
  // Whether the episode was playing when it stopped (a pause at the end comes just before `ended`), and the longest
  // length this load has known: together they tell the real end from a cut-off download or a seek onto the end (isRealEnd).
  const wasPlaying = useRef(false);
  const longestLength = useRef<number | undefined>(undefined);
  // The last friend's Margin heard, so a Margin begun while it sounds or just after answers it (#4107; reply-memory.ts).
  const replyMemory = useRef<ReplyMemory>(NOTHING_HEARD);
  const shownTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  // The Margins the listener last asked to hear, waiting for playback to reach them (MarginStart), and where that tap
  // moved to: any other seek leaves it behind (startSurvivesSeek).
  // `anchor` is its first Margin and that Margin's moment at the tap, so the start follows placement (startStep, #6416).
  // A start on the sender's times (`onSenderTimes`) whose Margin wasn't stored yet at the tap finds it later (startAnchor).
  const pendingStartRef = useRef<(MarginStart & { episodeId: string; seekTo: number; anchor?: StartAnchor; onSenderTimes?: boolean }) | undefined>(undefined);
  /**
   * The first Margin a start plays, at its moment as the start was tapped for it: the sender's for a start from the
   * arrival (`OpenOptions.start`, built on the packet's times), the moment this copy has now for one tapped in Now
   * Playing (`startMargins`, built on the Margins as placed).
   */
  const anchorFor = useCallback(
    (start: MarginStart, episodeId: string, onSenderTimes: boolean): StartAnchor | undefined => startAnchor(start.queue, dataRef.current.margins, episodeId, onSenderTimes),
    [],
  );
  const dataRef = useRef(data);
  dataRef.current = data;
  // Which episodes are quiet (#5689). Once changed here, this copy is what counts for the rest of the page: the stored
  // setting follows it, and a start tapped on the arrival must find its episode quiet at once, before the write settles.
  const [quietHere, setQuietHere] = useState<QuietEpisodes>();
  const quietEpisodes = quietHere ?? data.settings.quietEpisodeIds;
  const quietRef = useRef(quietEpisodes);
  quietRef.current = quietEpisodes;
  const setQuiet = useCallback((id: string, on: boolean) => {
    const current = quietRef.current;
    const next = on ? startQuiet(current, id, Date.now()) : endQuiet(current, id);
    if (next === current) return;
    // A start already under way (a Margin the listener asked to hear when playback reaches it) gives way too: off
    // means nothing plays at a Margin (#5689).
    if (on && pendingStartRef.current?.episodeId === id) pendingStartRef.current = undefined;
    quietRef.current = next;
    setQuietHere(next);
    void dataRef.current.setSetting('quietEpisodeIds', next);
  }, []);

  const episode = data.episodes.find((e) => e.id === episodeId);
  const duration = mediaDuration ?? episode?.durationSeconds;
  // Only what the browser measured says a Margin is past the end: a feed's or a packet's length is rounded.
  const measuredDuration = mediaDuration;
  const rate = data.settings.playbackRate;

  // The episode the audio element holds right now. A ref, so a save never files one episode's time
  // under the next one's id while React catches up.
  const loadedId = useRef<string | undefined>(undefined);

  // The place now, or nothing while an episode is loading or has none (a place filed then would be 0 or another episode's).
  const placeNow = useCallback((): PlaybackPosition | undefined => {
    const audio = audioRef.current;
    const id = loadedId.current;
    if (!audio || !id || !audio.src || !Number.isFinite(audio.currentTime) || pendingSeek.current !== undefined) return undefined;
    return { episodeId: id, seconds: audio.currentTime, updatedAt: new Date().toISOString() };
  }, []);

  // Writes the place to localStorage, which finishes before the page can go (#4096). Never waits on anything.
  const remember = useCallback(() => {
    const place = placeNow();
    if (!place) return;
    lastMirror.current = Date.now();
    mirrorPosition(browserStorage(), place);
  }, [placeNow]);

  /** The first finite, positive length this load reports is the copy's length; later refinements don't change it (#4175). */
  const keepFirstLength = useCallback((seconds: number) => {
    if (Number.isFinite(seconds) && seconds > 0) setMeasuredLengthSeconds((kept) => kept ?? seconds);
  }, []);

  /** Hands the waiting article Margins the length of the audio that just loaded, once. */
  const placeWhenLengthKnown = useCallback(
    (audio: HTMLAudioElement) => {
      const waiting = placement.current;
      if (!waiting || waiting.id !== loadedId.current || !Number.isFinite(audio.duration) || audio.duration <= 0) return;
      placement.current = undefined;
      waiting.place({ ...waiting.episode, durationSeconds: audio.duration }, dataRef.current).catch((error: unknown) => {
        // A write that failed has already said what wasn't saved.
        if (!(error instanceof NotSavedError)) toast(`The Margins on this post weren’t saved. ${plainError(error)}`, 'problem');
      });
    },
    [toast],
  );

  const save = useCallback(() => {
    const place = placeNow();
    if (!place) return;
    const now = Date.now();
    lastSave.current = now;
    lastMirror.current = now;
    // First the synchronous copy: an IndexedDB write begun while the page unloads may not commit (#4096).
    mirrorPosition(browserStorage(), place);
    void dataRef.current.savePosition(place);
  }, [placeNow]);

  const stopReading = useCallback(() => {
    const current = reading.current;
    reading.current = undefined;
    // The hold goes first, so a cancel that ends the reading at once doesn't restart the episode: whoever stopped the
    // reading (a skip, a seek, Record) says what the episode does next.
    if (readingHold.current) {
      readingHold.current = undefined;
      setMarginPlaying(false);
    }
    current?.cancel();
  }, []);

  /** A written Margin finished being read: the episode it held carries on, unless the listener paused the reading. */
  const releaseReadingHold = useCallback(() => {
    const hold = readingHold.current;
    readingHold.current = undefined;
    if (!hold) return;
    setMarginPlaying(false);
    if (hold === 'sounding' && !stayPut.current) void audioRef.current?.play().catch(() => undefined);
  }, []);

  /** Drops the Margin taking its turn and those waiting: called before a reading stops, whose end would begin the next. */
  const clearTurns = useCallback(() => {
    turns.current.clear();
    turnDone.current = undefined;
  }, []);

  /** Ends a written Margin's turn, but only while the episode plays: Pause holds the Margins waiting their turn. */
  const endTurnWhenPlaying = useCallback((done: () => void) => {
    endWhenPlaying(
      { current: () => turnDone.current === done, paused: () => (audioRef.current?.paused ?? false) && !stayPut.current, done },
      (check) => setTimeout(check, 500),
    );
  }, []);

  const stopClip = useCallback(() => {
    runId.current++;
    setWithoutEpisode((w) => (w === 'playing' ? 'idle' : w));
    clearTurns();
    stopReading();
    setMarginPlaying(false);
    const current = clip.current;
    clip.current = null;
    if (!current) return;
    detachClip(current.element);
    current.element.pause();
    URL.revokeObjectURL(current.url);
  }, [stopReading, clearTurns]);

  /**
   * The one element every friend's clip plays in (#4472). Safari, and every browser on an iPhone, lets page code start
   * an element's sound only from a tap, unless that element has already played from one. A new element per clip was
   * refused whenever its Margin came up more than a moment after the last tap: after "Skip to just before", 20 s of
   * lead-in later. `primeClip` plays it once, silently, from the listener's tap, so it may play every clip after.
   */
  const clipElement = useRef<HTMLAudioElement | undefined>(undefined);
  const clipPrimed = useRef(false);
  const clipPlayer = useCallback((): HTMLAudioElement => {
    clipElement.current ??= new Audio();
    return clipElement.current;
  }, []);

  /** Called inside the listener's taps (Play, Pause, Skip, a seek, opening an item): readies the clip element once. */
  const primeClip = useCallback(() => {
    if (clipPrimed.current || clip.current || typeof Audio === 'undefined') return;
    const element = clipPlayer();
    // The voice that reads a written Margin has the same rule; the arrival page's Play readied it, other ways in didn't.
    primeSpeech();
    try {
      element.src = SILENCE_WAV;
      const started = element.play();
      clipPrimed.current = true;
      // A refusal here means this tap didn't count; the next one tries again. The silence ends by itself.
      void started?.catch?.(() => {
        if (!clip.current) clipPrimed.current = false;
      });
    } catch {
      // Nothing to ready.
    }
  }, [clipPlayer]);

  /** A friend's Margin started sounding: it is heard from now on (part of #3216). Reading its words never does this. */
  const markHeard = useCallback((margin: Margin) => {
    if (!margin.author) return;
    dataRef.current.setHeard(margin.id).catch(() => undefined);
  }, []);

  /** Plays a voice Margin's clip with the episode paused, then `onDone`, or with none the episode resumes. */
  const playClip = useCallback((margin: Margin, onDone?: () => void) => {
    const audio = audioRef.current;
    if (!audio || !margin.voice) return;
    audio.pause();
    clearTimeout(shownTimer.current);
    setArrived({ margin, blocked: false });
    const url = URL.createObjectURL(margin.voice.blob);
    const element = clipPlayer();
    const previous = clip.current;
    if (previous) URL.revokeObjectURL(previous.url);
    const mine = { element, url, end: () => undefined as void };
    clip.current = mine;
    detachClip(element);
    element.src = url;
    // A friend's voice plays at the episode's speed (Cole, 2026-12-04, #5801). Loading a source resets `playbackRate` to
    // `defaultPlaybackRate`, so both are set, after `src`.
    applyRate(element, dataRef.current.settings.playbackRate);
    const finish = () => {
      if (clip.current !== mine) return;
      clip.current = null;
      detachClip(element);
      setMarginPlaying(false);
      URL.revokeObjectURL(url);
      // Nothing is speaking once the clip has ended: the card goes, so the countdown, or "That was X's last Margin",
      // shows again (#3797). A next Margin, in its turn or in a run without the episode, sets its own card.
      setArrived((a) => (a?.margin.id === margin.id ? undefined : a));
      if (onDone) onDone();
      else if (!stayPut.current) void audio.play().catch(() => undefined);
    };
    mine.end = () => {
      element.pause();
      if (clip.current === mine) noteEnded(margin, 'skipped');
      finish();
    };
    // How it ended goes first, in the same render as the card going, so the answer offer sees it before a next Margin.
    element.onended = () => {
      if (clip.current === mine) noteEnded(margin, 'finished');
      finish();
    };
    element.onerror = () => {
      if (clip.current === mine) noteEnded(margin, 'error');
      finish();
    };
    // The clip's own play and pause are the play state while it is the thing sounding (#4473). Said at once, too, so
    // the button doesn't flash Play between the episode pausing and the clip starting.
    element.onplay = () => {
      setMarginPlaying(clip.current === mine);
      // Listening to any part of a friend's Margin marks it heard (part of #3216).
      if (clip.current === mine) markHeard(margin);
    };
    element.onpause = () => {
      if (clip.current === mine && !element.ended) setMarginPlaying(false);
    };
    setMarginPlaying(true);
    element.play().catch((error: unknown) => {
      if (clip.current !== mine) return;
      setMarginPlaying(false);
      const meaning = clipRejection(error instanceof DOMException ? error.name : undefined);
      // Paused before it had loaded (a Pause tapped as it came up): it holds, with its card, until Play (#4473).
      if (meaning === 'held') return;
      if (meaning === 'wait-for-tap') {
        // The browser won't start the clip without a tap: the episode stays paused at the Margin, with a Play. A run
        // of Margins without the episode carries on with the rest from that tap.
        clip.current = null;
        detachClip(element);
        URL.revokeObjectURL(url);
        blockedDone.current = onDone;
        setArrived({ margin, blocked: true });
        return;
      }
      noteEnded(margin, 'error');
      finish();
    });
  }, [clipPlayer, markHeard, noteEnded]);

  /** One Margin's turn in the episode: a spoken one plays with the episode paused, a written one appears and is read over it. */
  const beginTurn = useCallback(
    (margin: Margin, done: () => void) => {
      const audio = audioRef.current;
      if (margin.voice) {
        playClip(margin, () => {
          // The episode carries on first, then the next turn begins: a written Margin next sees it playing and holds it
          // for its reading, and a voice Margin next pauses it again (audit on 45c2fe4, #5821). Not when it stays put (stayPut).
          if (!stayPut.current) void audio?.play().catch(() => undefined);
          done();
        });
        return;
      }
      turnDone.current = done;
      setArrived({ margin, blocked: false });
      clearTimeout(shownTimer.current);
      // Whether the voice took it: one shown and not read ends with its time on screen (a skip clears this timer).
      let readAloud = false;
      shownTimer.current = setTimeout(() => {
        if (!readAloud) noteEnded(margin, 'finished');
        setArrived((a) => (a?.margin.id === margin.id ? undefined : a));
      }, WRITTEN_SHOWN_MS);
      // A tone, then "Cole wrote:" and the words in this browser's own voice, with the episode turned down. Not when the
      // sender asked that it not be read aloud (#3445): the words stay up, and nothing else changes.
      const reads = readsAloud(margin);
      // An episode that stays put (stayPut: ended, or a tap while paused) is held too, so Pause and Play act on the
      // reading; Play on an ended episode would start it over.
      if (reads && audio && (!audio.paused || stayPut.current)) {
        readingHold.current = 'sounding';
        setMarginPlaying(true);
        audio.pause();
      }
      const heard = reads
        ? readWrittenMargin(readingIntro(margin), margin.text ?? '', {
            onStart: () => markHeard(margin),
            onEnd: (ended) => {
              // Read to its end, not stopped (a skip or a seek takes the reading away first).
              if (reading.current === heard && !ended?.paused) noteEnded(margin, 'finished');
              if (reading.current === heard) reading.current = undefined;
              releaseReadingHold();
              endTurnWhenPlaying(done);
            },
          })
        : undefined;
      readAloud = heard !== undefined;
      // No voice after all: nothing will end the hold, so the episode carries on and the words show for their time.
      if (reads && !heard) releaseReadingHold();
      reading.current = heard;
      // Shown and not read (asked not to be, or this browser has no voice): its turn is its time on screen.
      if (!heard) setTimeout(() => endTurnWhenPlaying(done), WRITTEN_SHOWN_MS);
    },
    [playClip, markHeard, endTurnWhenPlaying, releaseReadingHold, noteEnded],
  );
  beginTurnRef.current = beginTurn;

  /** Margins whose moment playback just reached, or that the listener started: each takes its turn. */
  const fire = useCallback((due: Margin[]) => turns.current.add(due), []);

  /** Feeds the one failure state an event; shows the problem only when this event is the one that made it fail. */
  const apply = useCallback(
    (event: FailureEvent) => {
      const was = failedRef.current;
      const step = nextFailure(was, event);
      failedRef.current = step.failed;
      setFailed(step.failed);
      if (!step.failed) {
        setWithoutEpisode((w) => (w === 'playing' ? w : 'idle'));
        notListedRef.current = false;
        setNotListed(false);
      }
      if (step.failed && !was) {
        setLoading(false);
        setPlaying(false);
        setNoticeClosed(false);
      }
    },
    [],
  );

  // The problem sentence: the cue card renders it while it is on screen; otherwise this notice does. It is derived from
  // the state now, in a layout effect so the screen never paints both, and it holds no memory of when the failure came.
  const noticeShown = failureNoticeShown({ failed, cardsShowing: failureCards, closed: noticeClosed });
  useLayoutEffect(() => {
    notice('episode-failed', noticeShown ? (notListed ? EPISODE_NOT_LISTED : EPISODE_FAILED) : undefined, () => setNoticeClosed(true));
  }, [noticeShown, notListed, notice]);

  const registerFailureCard = useCallback(() => {
    setFailureCards((n) => n + 1);
    return () => setFailureCards((n) => n - 1);
  }, []);

  // Set below, once the look-up's helpers exist; `failLoad` needs it before then.
  const recheckRef = useRef<(id: string, source: RecheckSource, mode: 'auto' | 'tap', event: FailureEvent, reloadOnTap?: () => void) => void>(() => undefined);

  /**
   * An event that may make the loaded episode fail. The first failure of a load is held while the episode is looked up once
   * more (#6545): Play keeps its loading ring, and nothing is said until the look-up ends. A second event of the same
   * failure (the `error` event and the rejected `play()` both come) is the same one, while it is looked up.
   */
  const failLoad = useCallback(
    (event: FailureEvent) => {
      if (rechecking.current) return;
      const becomesFailed = !failedRef.current && nextFailure(false, event).failed;
      const id = loadedId.current;
      const episode = id === undefined ? undefined : episodeNow(id);
      const mode = recheckLeft.current;
      const source = becomesFailed && episode && mode !== 'spent' ? recheckSource(episode, dataRef.current.shows) : undefined;
      if (!id || !source || mode === 'spent' || (mode === 'auto' && openedPaused.current)) {
        apply(event);
        return;
      }
      recheckLeft.current = 'spent';
      recheckRef.current(id, source, mode, event);
    },
    [apply],
  );

  /** A `play()` that was refused or failed: a failed source is the one failure; a refused autoplay is just a wait. */
  const onPlayRejected = useCallback(
    (error: unknown) => {
      const name = error instanceof DOMException ? error.name : undefined;
      // Autoplay refused (a Margin file opened with no tap to play): it waits at its moment, paused, for Play.
      if (name === 'NotAllowedError') setLoading(false);
      failLoad({ kind: 'play-rejected', name });
    },
    [failLoad],
  );

  /** Asks the element to load the failed episode again, where it was, and play. */
  const reload = useCallback(
    (audio: HTMLAudioElement) => {
      apply({ kind: 'retry' });
      const at = Number.isFinite(audio.currentTime) && audio.currentTime > 0 ? audio.currentTime : undefined;
      pendingSeek.current = at;
      askedSeek.current = false;
      setLoading(true);
      // A reload asks for the file again, and a dynamic-ad podcast can answer with another copy: measure it afresh (#4175).
      setMeasuredLengthSeconds(undefined);
      longestLength.current = undefined;
      audio.load();
      void audio.play().catch(onPlayRejected);
    },
    [apply, onPlayRejected],
  );

  /**
   * A tap on Play on a failed episode (#6545, Design step 5): the first tap of a failure looks the episode up again, through
   * the consent pop-up if the read needs our server, and `tapStep` says what follows (a new address, not listed, "Not now"
   * leaves 4b, else the old address is asked again). Every later tap of that failure reloads the old address, as before.
   * The failure sentence and the lane's button stay while it looks, so nothing appears and vanishes.
   */
  const retry = useCallback(
    (audio: HTMLAudioElement) => {
      // Nothing can play an episode its show no longer lists; and a look-up already running answers this tap.
      if (notListedRef.current || rechecking.current) return;
      openedPaused.current = false;
      recheckLeft.current = 'spent';
      const id = loadedId.current;
      const episode = id === undefined ? undefined : episodeNow(id);
      const source = episode && !tapLooked.current ? recheckSource(episode, dataRef.current.shows) : undefined;
      tapLooked.current = true;
      if (!id || !source) {
        reload(audio);
        return;
      }
      recheckRef.current(id, source, 'tap', { kind: 'media-error' }, () => reload(audio));
    },
    // `episodeNow` reads refs only.
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [reload],
  );

  // Whether a run of Margins without the episode is going, for the look-up's switch (#6545), which must not start the
  // episode under it.
  const runningAlone = useRef(false);
  runningAlone.current = withoutEpisode === 'playing';

  /**
   * The friend's Margins, one after the other, with no episode: a voice Margin from its blob, a written one read aloud.
   * `only`: just these (a Margin the listener tapped while the episode was looked up again, #6545).
   */
  const runWithoutEpisode = useCallback((only?: readonly string[]) => {
    const friends = friendMargins(dataRef.current.margins.filter((m) => m.episodeId === loadedId.current));
    const list = only ? only.flatMap((id) => friends.filter((m) => m.id === id)) : friends;
    if (list.length === 0) return;
    stopClip();
    const run = ++runId.current;
    // The steps whose context line has been said, so a Margin is announced once.
    const said = new Set<number>();
    setWithoutEpisode('playing');
    clearTimeout(shownTimer.current);
    const step = (index: number): void => {
      if (run !== runId.current) return;
      const margin = list[index];
      if (!margin) {
        setArrived(undefined);
        // A tapped Margin heard on its own is not "all of them heard" (#6545).
        setWithoutEpisode(only ? 'idle' : 'done');
        return;
      }
      const next = () => step(index + 1);
      // Pause in a browser that can't hold speech (Chrome on Android) stops the voice instead (#5355). The run then waits
      // here: Play says this Margin's line again, and Skip moves on, as with a held voice; nothing else starts.
      const holdHere = (): Reading => {
        let live = true;
        const held: Reading = {
          cancel() {
            if (!live) return;
            live = false;
            if (run === runId.current) next();
          },
          pause() {},
          resume() {
            if (!live) return;
            live = false;
            if (reading.current === held) reading.current = undefined;
            if (run === runId.current) step(index);
          },
        };
        return held;
      };
      // The episode's words before it first, in the browser's voice, by the card's own rule (#5265): stored Margins carry
      // the words before them, or the time. The pinned card already shows the coming Margin while it speaks.
      const title = dataRef.current.episodes.find((e) => e.id === margin.episodeId)?.title ?? '';
      const context = contextLine(
        { margin, time: margin.atSeconds, ...(contextText(undefined, margin.leadIn) !== undefined && { context: contextText(undefined, margin.leadIn) }) },
        { noun: 'episode', namedWords: true },
        title,
        margin.author,
      );
      if (context !== undefined && !said.has(index)) {
        said.add(index);
        setArrived({ margin, blocked: false, context: true });
        const line = speakLine(context, {
          onEnd: (ended) => {
            if (run !== runId.current) return;
            if (ended?.paused && reading.current === line) {
              said.delete(index);
              reading.current = holdHere();
              setMarginPlaying(false);
              return;
            }
            // Skip this Margin while its context is read clears the reading first: then the run moves past the Margin.
            const skipped = reading.current !== line;
            if (!skipped) reading.current = undefined;
            setMarginPlaying(false);
            step(skipped ? index + 1 : index);
          },
        });
        if (line) {
          reading.current = line;
          // Pause holds the line, as it holds a reading (#4473).
          setMarginPlaying(true);
          return;
        }
      }
      if (margin.voice) {
        // The same clip path as a Margin that comes up in the episode: a refused clip waits for a tap, then carries on.
        playClip(margin, next);
      } else {
        setArrived({ margin, blocked: false });
        // Not read aloud (#3445): the words show for the usual time, then the run moves on, as with no voice.
        const heard = readsAloud(margin) ? readWrittenMargin(readingIntro(margin), margin.text ?? '', {
          onStart: () => markHeard(margin),
          onEnd: (ended) => {
            if (run !== runId.current) return;
            if (ended?.paused && reading.current === heard) {
              reading.current = holdHere();
              setMarginPlaying(false);
              return;
            }
            if (reading.current === heard) {
              reading.current = undefined;
              noteEnded(margin, 'finished');
            }
            setMarginPlaying(false);
            next();
          },
        }) : undefined;
        reading.current = heard;
        // With no episode under it, the voice is what is sounding: Pause holds it (#4473).
        if (heard) setMarginPlaying(true);
        // A browser with no voice leaves the words up for the usual time, then moves on.
        if (!heard) {
          shownTimer.current = setTimeout(() => {
            if (run !== runId.current) return;
            noteEnded(margin, 'finished');
            next();
          }, WRITTEN_SHOWN_MS);
        }
      }
    };
    step(0);
  }, [stopClip, playClip, markHeard, noteEnded]);
  const playWithoutEpisode = useCallback(() => runWithoutEpisode(), [runWithoutEpisode]);

  // One effect on `arrived` tells the memory every start and end, whichever path set or cleared it: a clip ending, a
  // written card's timer, the voice finishing, another Margin, a seek away or a new episode. A clip the browser blocked
  // has not started (`blocked`) until the listener plays it.
  // The context line read before a Margin (#5265) is the episode's words, not the Margin: the Margin hasn't started (#5355).
  const sounding = arrived && !arrived.blocked && !arrived.context ? arrived.margin : undefined;
  const soundingId = sounding?.id;
  const soundingEpisode = sounding?.episodeId;
  useEffect(() => {
    replyMemory.current = soundingId === undefined || soundingEpisode === undefined
      ? ended(replyMemory.current, Date.now())
      : started(replyMemory.current, soundingId, soundingEpisode);
  }, [soundingId, soundingEpisode]);

  const replyParent = useCallback(
    (id: string, friends: readonly Margin[]) => replyForComposer(replyMemory.current, id, Date.now(), friends),
    [],
  );

  const interruptForRecording = useCallback((): { resume: boolean } => {
    if (!arrived || arrived.blocked || (!clip.current && !reading.current)) {
      // Nothing sounding, but Margins may be waiting their turn behind a shown one: none may start into the microphone.
      clearTurns();
      return { resume: false };
    }
    // Read before `stopClip`, which ends the run of Margins without the episode: that run has no episode to resume.
    const resume = withoutEpisode !== 'playing';
    stopClip();
    clearTimeout(shownTimer.current);
    setArrived(undefined);
    return { resume };
  }, [arrived, withoutEpisode, stopClip, clearTurns]);

  const playArrived = useCallback(() => {
    const margin = arrived?.margin;
    const done = blockedDone.current;
    blockedDone.current = undefined;
    if (margin) playClip(margin, done);
  }, [arrived, playClip]);

  // A podcast plays from the address the publisher resolves to now, so the landmark clips are recorded from, and the
  // friend's Margins placed on, the copy the listener hears (#6017). The original address is already playing (the tap
  // started it); once the publisher names the final address the element moves to it at the same moment, which an element
  // the tap has started may do without a new gesture. Any failure leaves the original playing, as before.
  const pinLoadedCopy = useCallback(async (id: string, token: number, original: string) => {
    const pinned = await pinCopy(original, (url, init) => fetch(url, init));
    const audio = audioRef.current;
    // A look-up may have moved the episode to a new address meanwhile (#6545): this pin is of the old one.
    if (!audio || token !== openToken.current || loadedId.current !== id || (copy.current?.episodeId === id && copy.current.original !== original)) return;
    // A publisher that answered with no redirect names the original as the copy when it said the length; an answer the
    // browser wasn't allowed to read is `blocked`; nothing else says which copy plays (#6376).
    const outcome: CopyOutcome = pinned.blocked
      ? { kind: 'blocked', original }
      : pinned.pinned || pinned.totalBytes !== undefined ? { kind: 'copy', url: pinned.playUrl } : { kind: 'failed' };
    setCopySettled({ episodeId: id, outcome });
    if (!pinned.pinned && pinned.totalBytes === undefined) return;
    copy.current = { ...pinned, episodeId: id, original, fellBack: false };
    if (pinned.pinned) {
      const wasPlaying = !audio.paused;
      if (pendingSeek.current === undefined && Number.isFinite(audio.currentTime) && audio.currentTime > 0) {
        pendingSeek.current = audio.currentTime;
        askedSeek.current = false;
      }
      // The new copy's length is measured again: its ads may make it another length.
      setMeasuredLengthSeconds(undefined);
      longestLength.current = undefined;
      swapSource(audio, pinned.playUrl, dataRef.current.settings.playbackRate);
      if (wasPlaying) void audio.play().catch(onPlayRejected);
    }
    setCopyKey((k) => k + 1);
  }, [onPlayRejected]);

  /**
   * The look-up after a failed load (#6545, Design steps 3 to 5): the show's feed (or Apple's lookup) is asked once where
   * the episode is now. A new address plays from where it was; the same one, or no answer, is the failure as before; a feed
   * read whole that no longer has it is "The show no longer lists this episode." By itself our server is used only when the
   * listener already allowed it (no pop-up); after a tap on Play the pop-up may ask, and "Not now" says nothing more.
   */
  recheckRef.current = (id, source, mode, event, reloadOnTap) => {
    const audio = audioRef.current;
    const episode = episodeNow(id);
    if (!audio || !episode) {
      apply(event);
      return;
    }
    const load = loadSeq.current;
    const failedAddress = copy.current?.episodeId === id ? copy.current.original : episode.audioUrl;
    rechecking.current = true;
    setPlaying(false);
    setLoading(true);
    const link = source.kind === 'feed' ? source.feedUrl : undefined;
    const ask = (relayAllowed: boolean) => services.sources.recheckEpisodeAudio(source, episode, { relayAllowed });
    const settings = dataRef.current.settings;
    let declinedHere = false;
    const onDeclined = () => {
      declinedHere = true;
    };
    const looking: Promise<RecheckLook> =
      mode === 'tap'
        ? relay(ask, link === undefined ? { onDeclined } : { link, onDeclined })
        : ask(relayOnFirstRead(settings, link !== undefined && looksPrivateFeedLink(link)));
    void looking
      .catch((): RecheckLook => ({ kind: 'failed' }))
      .then((look) => {
        // The listener opened something else meanwhile: this answer is for an episode no longer loaded (whose open
        // cleared the look-up already).
        if (load !== loadSeq.current || loadedId.current !== id) return;
        rechecking.current = false;
        // One decision per mode, each a pure function (episode-recheck.ts); every branch but a switch or a reload ends the
        // loading ring here, as nothing else will (the episode may already be failed, so `apply` keeps it).
        const step = mode === 'tap' ? tapStep(look, failedAddress, declinedHere) : recheckStep(look, failedAddress);
        if (step.kind === 'switch') {
          // The new address plays from where it was (as a time, Default 8), and is placed again (#6017). It is stored only
          // once it plays; if it fails too, this load has had its look-up and the failure is said.
          // Where it is now: a scrub made while it was looked up counts (`seek` keeps it), else where it failed.
          const at = pendingSeek.current ?? (Number.isFinite(audio.currentTime) && audio.currentTime > 0 ? audio.currentTime : undefined);
          moved.current = { episodeId: id, audioUrl: step.audioUrl };
          // Found from a tap on a failed episode: the failure ends here, so a refused start leaves it paused, not failed.
          if (failedRef.current) apply({ kind: 'retry' });
          copy.current = { playUrl: step.audioUrl, pinned: false, episodeId: id, original: step.audioUrl, fellBack: false };
          setCopyKey((k) => k + 1);
          setCopySettled(undefined);
          dataRef.current.setPlacedTimes(new Map());
          pendingSeek.current = at;
          setMeasuredLengthSeconds(undefined);
          swapSource(audio, step.audioUrl, dataRef.current.settings.playbackRate);
          // A friend's Margin sounding on its own (a clip, a reading, a tapped Margin's run) keeps the episode held: Play
          // carries it on once the listener is done with it.
          if (!openedPaused.current && !clip.current && !readingHold.current && !reading.current && runningAlone.current !== true) void audio.play().catch(onPlayRejected);
          else setLoading(false);
          if (isPodcastAudio(episode)) void pinLoadedCopy(id, openToken.current, step.audioUrl);
          return;
        }
        if (step.kind === 'reload' && reloadOnTap) {
          reloadOnTap();
          return;
        }
        setLoading(false);
        // "Not now" to this tap's own pop-up: 4b stays as it stands, nothing on screen comes and goes (#6478).
        if (step.kind === 'stay') return;
        if (step.kind === 'not-listed') {
          notListedRef.current = true;
          setNotListed(true);
        }
        apply(event);
      });
  };

  /** Opens an episode and says how it went. `paid` and `no-voice` are left for the caller to tell the listener. */
  const attemptOpen = useCallback(
    async (id: string, options: OpenOptions = {}): Promise<PlayAttempt> => {
      const audio = audioRef.current;
      let target = options.episode?.id === id ? options.episode : dataRef.current.episodes.find((e) => e.id === id);
      if (!audio || !target) return 'stopped';
      if (id === loadedId.current && audio.src) {
        // The same episode again (a second tap, a Margin's start): a pin still on its way lands on this load, which it
        // pins. Dropping it left the copy unpinned for the whole load, so nothing was recorded or placed (#6017).
        // Already loaded: its length is known (or arrives with the metadata), so the Margins are placed all the same.
        placement.current = options.placeMargins ? { id, episode: target, place: options.placeMargins } : undefined;
        placeWhenLengthKnown(audio);
        // Looking the episode up after a failed load (#6545): Play's taps wait for the answer; a start's Margins play on
        // their own now, and the address found later starts at their place.
        if (rechecking.current) {
          if (options.at !== undefined) pendingSeek.current = Math.max(0, options.at);
          if (options.start) runWithoutEpisode(options.start.queue);
          return 'played';
        }
        if (failedRef.current) {
          retry(audio);
          return 'played';
        }
        const to = options.at === undefined ? undefined : landingWithin(options.at, audio.duration, LEAD_IN_SECONDS);
        pendingStartRef.current = options.start && { ...options.start, episodeId: id, seekTo: to ?? audio.currentTime, anchor: anchorFor(options.start, id, true), onSenderTimes: true };
        if (to !== undefined) {
          // Still loading: the length, and so whether this is past the end, is not known until the metadata.
          if (!Number.isFinite(audio.duration)) {
            pendingSeek.current = to;
            askedSeek.current = true;
          }
          audio.currentTime = to;
        }
        // Playing it again leaves a written Margin's reading behind, so the episode is never held by a reading Pause can't reach.
        if (readingHold.current) stopReading();
        if (options.paused) {
          if (!audio.paused) audio.pause();
          void dataRef.current.addToLibrary(id, { quiet: true });
          return 'played';
        }
        const starting = audio.play().catch(() => undefined);
        // After play() has started, never before: an await ahead of it loses the tap's gesture (Safari). #4425
        void dataRef.current.addToLibrary(id, { quiet: true });
        await starting;
        return 'played';
      }
      // Another episode leaves a pin still on its way behind (#6017).
      const token = ++openToken.current;
      save();
      stopClip();
      setArrived(undefined);
      setCopySettled(undefined);
      if (episodeVoice(target) === 'post-lookup' && target.pageUrl) {
        // A Substack post: its voice is looked up now, because the listener tapped it (owner, 2026-10-21).
        setLoading(true);
        try {
          const pageUrl = target.pageUrl;
          const voice = await relay((relayAllowed) => services.sources.findPostVoice(pageUrl, { relayAllowed, reason: 'listener-tap' }));
          if (voice) {
            target = { ...target, ...voice };
            await dataRef.current.updateEpisode(target);
          }
        } catch (error) {
          if (error instanceof PaidPostNoVoice) return 'paid';
          // The relay pop-up's "Not now", a dead page: one message, not a second "no voice" on top of it. A
          // storage failure has already shown its own. A page's sentences, not a feed's (#6558).
          if (!(error instanceof NotSavedError)) toast(plainError(error, 'page'), 'problem');
          return 'stopped';
        } finally {
          setLoading(false);
        }
      }
      if (episodeVoice(target) === 'apple-lookup' && target.pageUrl) {
        // An Apple Podcasts episode page with no audio address: Apple's public lookup names that episode's audio. It is
        // asked on the listener's tap (or when they opened the link), never in the background (#4783).
        setLoading(true);
        try {
          const pageUrl = target.pageUrl;
          const title = target.title;
          // The show's feed is read only when Apple's lookup doesn't list the episode, and through the server only with the listener's OK.
          const found = await relay((relayAllowed) => services.sources.findAppleEpisodeAudio(pageUrl, { relayAllowed, title }));
          if (found) {
            // The packet's own length is the edition its Margins were made on; Apple's only fills a length it lacks.
            target = { ...target, audioUrl: found.audioUrl, audioOrigin: found.audioOrigin, durationSeconds: target.durationSeconds ?? found.durationSeconds };
            // An episode a quote link added carries a stand-in title until Apple names it (#6376).
            if (target.title === LINKED_EPISODE_TITLE && found.title) target = { ...target, title: found.title };
            await dataRef.current.updateEpisode(target);
          }
        } catch (error) {
          // A dead connection or a refusal says so once (it is not "no audio"); a storage failure has already shown its own.
          if (!(error instanceof NotSavedError)) toast(plainError(error), 'problem');
          return 'stopped';
        } finally {
          setLoading(false);
        }
      }
      if (!target.audioUrl) return attemptWithoutAudio(episodeVoice(target));
      // The original address starts playing at once, on the tap: an await before play() loses the tap's gesture in
      // Safari (#4425). The pin follows in the background (below).
      const pinnedCopy: PinnedCopy = { playUrl: target.audioUrl, pinned: false };
      const resume = dataRef.current.positions.find((p) => p.episodeId === id)?.seconds;
      const finished = target.durationSeconds && resume && resume >= target.durationSeconds - FINISHED_WITHIN_SECONDS;
      pendingSeek.current = options.at ?? (finished ? 0 : resume);
      askedSeek.current = options.at !== undefined;
      crossing.current.reset();
      // Opening it before where it was left (a finished episode starts again; "Start from the beginning") is going back.
      goingBack.current.clear();
      goingBack.current.wentBack(resume, pendingSeek.current ?? 0);
      loadedId.current = id;
      stayPut.current = false;
      wasPlaying.current = false;
      pendingStartRef.current = options.start && { ...options.start, episodeId: id, seekTo: pendingSeek.current ?? 0, anchor: anchorFor(options.start, id, true), onSenderTimes: true };
      // Margins on the post's words are placed on the audio's own length, which only the audio can say (#4421).
      placement.current = options.placeMargins ? { id, episode: target, place: options.placeMargins } : undefined;
      apply({ kind: 'source-changed' });
      recheckLeft.current = 'auto';
      tapLooked.current = false;
      rechecking.current = false;
      loadSeq.current++;
      openedPaused.current = options.paused === true;
      moved.current = undefined;
      openedEpisode.current = target;
      setEpisodeId(id);
      setMediaDuration(undefined);
      setMeasuredLengthSeconds(undefined);
      longestLength.current = undefined;
      setTime(pendingSeek.current ?? 0);
      copy.current = { ...pinnedCopy, episodeId: id, original: target.audioUrl, fellBack: false };
      setCopyKey((k) => k + 1);
      dataRef.current.setPlacedTimes(new Map());
      audio.src = pinnedCopy.playUrl;
      audio.playbackRate = dataRef.current.settings.playbackRate;
      // Opened paused (a quote link, #6376): the element loads its length and waits at `at` for the listener's Play.
      const starting = options.paused ? Promise.resolve() : audio.play().catch(onPlayRejected);
      if (!options.paused) setLoading(true);
      void dataRef.current.addToLibrary(id, { quiet: true });
      if (isPodcastAudio(target)) void pinLoadedCopy(id, token, target.audioUrl);
      await starting;
      return 'played';
    },
    [relay, save, toast, stopClip, stopReading, apply, retry, onPlayRejected, placeWhenLengthKnown, pinLoadedCopy, anchorFor, runWithoutEpisode],
  );

  const open = useCallback(
    async (id: string, options: OpenOptions = {}) => {
      primeClip();
      // Before the audio loads, so nothing of this episode fires or opens on its Margins in between.
      if (options.quiet) setQuiet(id, true);
      else if (options.start) setQuiet(id, false);
      const result = await attemptOpen(id, options);
      const words = attemptToast(result);
      if (words) toast(words, 'problem');
      return result === 'played';
    },
    [attemptOpen, toast, primeClip, setQuiet],
  );

  const openNewestPlayable = useCallback(
    async (newestFirst: readonly Episode[]) => {
      primeClip();
      const result = await playNewestAvailable(playCandidates(newestFirst), (episode) => attemptOpen(episode.id));
      const message = newestPlayableMessage(result);
      if (message) toast(message.text, message.tone);
    },
    [attemptOpen, toast, primeClip],
  );

  // Read by the play controls between renders: whether a run's voice is sounding, and the card on screen.
  const marginPlayingRef = useRef(marginPlaying);
  marginPlayingRef.current = marginPlaying;
  const arrivedRef = useRef(arrived);
  arrivedRef.current = arrived;

  /**
   * Whether anything is sounding now (#4473): a friend's clip, the voice reading a written Margin in a run without the
   * episode, or the episode (with a written Margin read over it, turned down).
   */
  const anythingSounding = useCallback((): boolean => {
    const current = clip.current;
    if (current) return !current.element.paused;
    if (readingHold.current) return readingHold.current === 'sounding';
    // Over a failed episode, or a run of Margins on their own while it is held (#6545): the Margins are what sounds.
    if (failedRef.current || runningAlone.current) return marginPlayingRef.current;
    return audioRef.current ? !audioRef.current.paused : false;
  }, []);

  /** Pause: holds whatever is sounding where it is, so Play carries it on (#4473). */
  const pauseSound = useCallback(() => {
    const current = clip.current;
    if (current) {
      // The friend's clip holds; its card stays up, as the Margin is still being heard.
      current.element.pause();
      return;
    }
    if (readingHold.current === 'sounding') {
      // The episode is already held for the reading: only the voice stops, and Play carries it on. Marked first: a
      // browser that can't hold speech ends the reading inside pause(), and that end must not restart the episode.
      readingHold.current = 'paused';
      setMarginPlaying(false);
      reading.current?.pause();
      return;
    }
    pauseUnderReading({ episode: () => audioRef.current?.pause(), reading: () => reading.current?.pause() });
    if (failedRef.current || runningAlone.current) setMarginPlaying(false);
  }, []);

  /** Play: carries on what was paused: the friend's clip, the voice reading a written Margin, then the episode. */
  const resumeSound = useCallback(() => {
    const audio = audioRef.current;
    if (!audio || !audio.src) return;
    const current = clip.current;
    if (current) {
      void current.element.play().catch(() => undefined);
      return;
    }
    // A run of Margins on their own while the episode is held (#6545), paused on a written one: only the voice carries on.
    if (runningAlone.current && reading.current) {
      reading.current.resume();
      setMarginPlaying(true);
      return;
    }
    // Looking the episode up after a failed load (#6545): Play's taps wait for the answer.
    if (rechecking.current) return;
    if (failedRef.current) {
      // A run of the Margins without the episode, paused on a written one: its voice carries on.
      if (reading.current) {
        reading.current.resume();
        setMarginPlaying(true);
        return;
      }
      // An episode its show no longer lists has nothing to retry (#6545): Play is faded and its tap does nothing.
      if (notListedRef.current) return;
      // A tap on Play after the episode failed is a retry.
      stopClip();
      setArrived(undefined);
      retry(audio);
      return;
    }
    if (arrivedRef.current?.blocked) {
      // A clip the browser wouldn't start: the main Play goes on with the episode and drops the card (and the Margins
      // queued behind it), so the reply memory sees the end (#4107). The card's own Play is how to hear the clip.
      stopClip();
      setArrived((a) => (a?.blocked ? undefined : a));
    }
    if (readingHold.current === 'paused' && reading.current) {
      // A written Margin paused mid-reading: the voice carries on, and the episode waits for it to finish.
      reading.current.resume();
      readingHold.current = 'sounding';
      setMarginPlaying(true);
      return;
    }
    reading.current?.resume();
    void audio.play().catch(() => undefined);
  }, [stopClip, retry]);

  const toggle = useCallback(() => {
    primeClip();
    if (anythingSounding()) pauseSound();
    else resumeSound();
  }, [anythingSounding, pauseSound, resumeSound, primeClip]);

  const play = useCallback(() => {
    primeClip();
    if (!anythingSounding()) resumeSound();
  }, [anythingSounding, resumeSound, primeClip]);

  const pause = useCallback(() => {
    if (anythingSounding()) pauseSound();
  }, [anythingSounding, pauseSound]);

  /**
   * Done with the friend's Margin that is sounding or held (#4473): a clip ends as if it had played out, so the next
   * queued Margin or the episode follows; a written one that is being read stops being read and its card goes.
   */
  const skipMargin = useCallback(() => {
    primeClip();
    const current = clip.current;
    if (current) {
      current.end();
      return;
    }
    clearTimeout(shownTimer.current);
    const audio = audioRef.current;
    // This written Margin's turn, taken first: the stopped reading may end it itself and begin the next, whose card and
    // turn must stay. A reading stopped before its tone ended doesn't end it, so it is ended here.
    const done = turnDone.current;
    setArrived((a) => (a?.blocked ? a : undefined));
    // Skipping a written Margin being read carries the episode on from where it held (paused, it stays paused).
    const held = readingHold.current === 'sounding';
    if (reading.current) stopReading();
    if (held && !stayPut.current) void audio?.play().catch(() => undefined);
    done?.();
  }, [primeClip, stopReading]);

  const seek = useCallback((seconds: number) => {
    const audio = audioRef.current;
    if (!audio || !audio.src) return;
    // A Skip or a scrub is the listener's tap: the clip element is readied in it, for the Margin coming up (#4472).
    primeClip();
    // Moving to another place leaves the friend's Margin behind: it stops, and the episode plays from the new place
    // if the Margin was sounding (a Margin held by Pause leaves the episode held too). Otherwise the clip and the
    // episode would sound together, with controls for only the clip (#4473).
    const current = clip.current;
    let resume = false;
    if (!failedRef.current && (current || reading.current)) {
      resume = current ? !current.element.paused : readingHold.current ? readingHold.current === 'sounding' : !audio.paused;
      stopClip();
      clearTimeout(shownTimer.current);
      audio.volume = 1;
      setArrived((a) => (a?.blocked ? a : undefined));
    }
    const max = Number.isFinite(audio.duration) ? audio.duration : Number.POSITIVE_INFINITY;
    // While a failed load is looked up (#6545) the scrub is kept for the address it finds.
    if (rechecking.current) pendingSeek.current = Math.max(0, seconds);
    audio.currentTime = Math.min(Math.max(0, seconds), max);
    setTime(audio.currentTime);
    if (resume) void audio.play().catch(() => undefined);
    // The scrub itself is the place, even if the page goes before the browser reports the seek finished (#4096).
    remember();
  }, [remember, primeClip, stopClip]);

  const skip = useCallback((seconds: number) => seek((audioRef.current?.currentTime ?? 0) + seconds), [seek]);

  const startMargins = useCallback(
    (seekTo: number, start: MarginStart) => {
      const audio = audioRef.current;
      const id = loadedId.current;
      if (!audio || !audio.src || !id) return;
      // Read before the clip below stops: a friend's voice sounding over a held episode still counts as listening.
      const sounding = anythingSounding();
      // A start the listener asked for turns this episode's Margins back on (#5689).
      setQuiet(id, false);
      // The episode is being looked up again after a failed load (#6545): the tapped Margins play on their own now, as
      // over a failed episode, and the address found later starts at their place.
      if (rechecking.current) {
        pendingSeek.current = Math.max(0, seekTo);
        setTime(pendingSeek.current);
        runWithoutEpisode(start.queue);
        return;
      }
      // The listener chose where to go: whatever Margin is sounding stops, as a scrub would leave it.
      if (clip.current || reading.current) {
        stopClip();
        clearTimeout(shownTimer.current);
        setArrived(undefined);
      }
      if (start.here) {
        // A Margin with no time in this copy, tapped: it plays where the listener is, and nothing moves (the app's
        // `.afterOthers`). Playing, the episode pauses for it and carries on, as at any Margin. Paused or ended, it stays
        // where it is after (stayPut): playing an ended episode would start it over.
        // A failed episode has nothing to carry on: the Margin plays on its own, as below.
        if (sounding && !audio.ended && !failedRef.current) {
          pendingStartRef.current = { ...start, episodeId: id, atSeconds: audio.currentTime, seekTo: audio.currentTime };
          if (audio.paused) play();
          return;
        }
        pendingStartRef.current = undefined;
        stayPut.current = true;
        const queued = start.queue.flatMap((queuedId) => dataRef.current.margins.filter((m) => m.id === queuedId && m.episodeId === id));
        for (const m of queued) comeUp.current.add(m.id);
        fire(queued);
        return;
      }
      seek(seekTo);
      // Where the seek landed, clamped to the episode: the seek event that follows is this tap's own.
      pendingStartRef.current = { ...start, episodeId: id, seekTo: audio.currentTime, anchor: anchorFor(start, id, false) };
      play();
    },
    [seek, play, stopClip, setQuiet, anchorFor, runWithoutEpisode, fire, anythingSounding],
  );

  const setRate = useCallback((value: number) => {
    if (audioRef.current) audioRef.current.playbackRate = value;
    if (clip.current) applyRate(clip.current.element, value);
    void dataRef.current.setSetting('playbackRate', value);
  }, []);

  const now = useCallback(() => audioRef.current?.currentTime ?? 0, []);

  // Save when the page is hidden or closed: the last few seconds would otherwise be lost.
  useEffect(() => {
    const onHide = () => {
      if (document.visibilityState === 'hidden') save();
    };
    document.addEventListener('visibilitychange', onHide);
    window.addEventListener('pagehide', save);
    return () => {
      document.removeEventListener('visibilitychange', onHide);
      window.removeEventListener('pagehide', save);
    };
  }, [save]);

  // Media Session: lock screen and notification controls.
  useEffect(() => {
    if (!('mediaSession' in navigator) || !episode) return;
    const show = data.shows.find((s) => s.id === episode.showId);
    // A friend's holder is not the episode's show (#6546): the lock screen says who sent it and the show, when known.
    const friend = show && personIds([show], data.margins).has(show.id) ? `From ${personInLine(show)}` : undefined;
    navigator.mediaSession.metadata = new MediaMetadata({
      title: episode.title,
      artist: friend ?? show?.author ?? show?.title ?? '',
      album: friend ? (episode.showTitle ?? '') : (show?.title ?? ''),
      artwork: show?.artworkUrl ? [{ src: show.artworkUrl, sizes: '600x600' }] : [navigator.onLine ? { src: './icons/icon-512.png', sizes: '512x512', type: 'image/png' } : { src: './icons/icon-192.png', sizes: '192x192', type: 'image/png' }], // the shell keeps only the small one (#6873)
    });
    const handlers: Array<[MediaSessionAction, MediaSessionActionHandler]> = [
      // The lock screen's Play and Pause act on whatever is sounding, as the main button does (#4473).
      ['play', resumeSound],
      ['pause', pauseSound],
      // The listener's length is read when the action fires, so a change on Settings needs no new handlers (#3576).
      ['seekbackward', (d) => skip(-seekOffset(d, dataRef.current.settings.skipSeconds))],
      ['seekforward', (d) => skip(seekOffset(d, dataRef.current.settings.skipSeconds))],
      ['seekto', (d) => d.seekTime !== undefined && seek(d.seekTime)],
    ];
    for (const [action, handler] of handlers) {
      try {
        navigator.mediaSession.setActionHandler(action, handler);
      } catch {
        // Not every browser supports every action.
      }
    }
  }, [episode, data.shows, data.margins, skip, seek, resumeSound, pauseSound]);

  useEffect(() => {
    if (!('mediaSession' in navigator)) return;
    navigator.mediaSession.playbackState = episode ? (playing ? 'playing' : 'paused') : 'none';
    if (episode && duration && Number.isFinite(duration) && time <= duration) {
      try {
        navigator.mediaSession.setPositionState({ duration, playbackRate: rate, position: time });
      } catch {
        // Ignore a state the browser rejects.
      }
    }
  }, [episode, playing, duration, rate, time]);

  const quiet = episode !== undefined && isQuiet({ quietEpisodeIds: quietEpisodes }, episode.id, Date.now());
  // The friend's Margins on the loaded episode that carry landmark clips, as a key: placement runs again only when this
  // set changes or a new copy loads, never because a Margin was marked heard.
  const landmarkKey = data.margins
    .filter((m) => m.episodeId === episodeId && m.author && m.landmark)
    .map((m) => m.id)
    .sort()
    .join('\n');

  // What placement found and searched on each copy this page has played, so coming back to it goes on from there.
  const placementProgress = useRef(new Map<string, PlacementProgress>());

  // Places the friend's podcast Margins on the copy playing now, in the background (#6017). Each placed Margin plays at
  // its placed time; the rest keep the sender's. Leaving the episode, or another copy, stops it.
  useEffect(() => {
    const loaded = copy.current;
    if (!landmarkKey || !loaded || loaded.episodeId !== episodeId || loaded.totalBytes === undefined) return undefined;
    if (savesData(typeof navigator === 'undefined' ? undefined : (navigator as Navigator & { connection?: { saveData?: boolean } }))) return undefined;
    const requests = placementRequests(dataRef.current.margins.filter((m) => m.episodeId === loaded.episodeId));
    if (requests.length === 0) return undefined;
    const controller = new AbortController();
    const { totalBytes, playUrl } = loaded;
    const found = new Map<string, number>();
    const copyOfBytes = `${totalBytes} ${playUrl}`;
    landmarkRuntime()
      .then(({ placeMargins, newProgress, decodeAt8k, DEFAULT_BYTE_BUDGET }) => {
        const progress = placementProgress.current.get(copyOfBytes) ?? newProgress();
        placementProgress.current.set(copyOfBytes, progress);
        // What an earlier scan of this copy found holds at once, before this one reads anything.
        for (const [marginId, at] of progress.found) found.set(marginId, at.listenerMediaTimeMs / 1000);
        if (found.size > 0 && !controller.signal.aborted && copy.current === loaded) dataRef.current.setPlacedTimes(new Map(found));
        return placeMargins(requests, {
      progress,
      totalBytes,
      fetch: rangeReader(playUrl, totalBytes, (url, init) => fetch(url, init), controller.signal),
      decode: decodeAt8k,
      byteBudget: DEFAULT_BYTE_BUDGET,
      signal: controller.signal,
      // Each Margin plays at its place as soon as it is found, first to last, not only once the whole scan ends.
      onPlaced: (marginId, listenerMediaTimeMs) => {
        if (controller.signal.aborted || copy.current !== loaded) return;
        found.set(marginId, listenerMediaTimeMs / 1000);
        dataRef.current.setPlacedTimes(new Map(found));
      },
    });
      })
      .then((report) => {
        if (controller.signal.aborted || copy.current !== loaded) return;
        dataRef.current.setPlacedTimes(placedTimes(report.outcomes));
      })
      .catch(() => undefined);
    return () => controller.abort();
  }, [copyKey, episodeId, landmarkKey]);

  // A copy `adoptCopy` moved to while paused: if it won't load, the original comes back paused, never playing.
  const adoptedWhilePaused = useRef(false);
  const adoptCopy = useCallback((id: string, url: string, original: string): Promise<boolean> => {
    const audio = audioRef.current;
    if (!audio || loadedId.current !== id || !audio.src || !audio.paused) return Promise.resolve(false);
    return new Promise<boolean>((resolve) => {
      const done = (ok: boolean) => {
        audio.removeEventListener('loadedmetadata', loaded);
        audio.removeEventListener('error', failed);
        // On an error onError reads the mark first (it was added to the element before this listener) and clears it.
        if (ok) adoptedWhilePaused.current = false;
        resolve(ok && loadedId.current === id);
      };
      const loaded = () => done(true);
      const failed = () => done(false);
      audio.addEventListener('loadedmetadata', loaded);
      audio.addEventListener('error', failed);
      adoptedWhilePaused.current = true;
      // Pinned, so a copy that won't load falls back to the original once (onError), at the place it was.
      copy.current = { playUrl: url, pinned: true, episodeId: id, original, fellBack: false };
      if (pendingSeek.current === undefined && Number.isFinite(audio.currentTime)) {
        pendingSeek.current = audio.currentTime;
        askedSeek.current = false;
      }
      // The new copy's length is measured again: its ads may make it another length.
      setMeasuredLengthSeconds(undefined);
      longestLength.current = undefined;
      swapSource(audio, url, dataRef.current.settings.playbackRate);
      setCopyKey((k) => k + 1);
    });
  }, []);

  const recordLandmark = useCallback((margin: Margin) => {
    const loaded = copy.current;
    if (margin.author || !loaded || loaded.episodeId !== margin.episodeId || loaded.totalBytes === undefined) return;
    if (savesData(typeof navigator === 'undefined' ? undefined : (navigator as Navigator & { connection?: { saveData?: boolean } }))) return;
    const { totalBytes, playUrl } = loaded;
    void landmarkRuntime()
      .then(({ recordLandmark: recordClips, decodeAt8k }) => recordClips(margin.atSeconds, {
        totalBytes,
        fetch: rangeReader(playUrl, totalBytes, (url, init) => fetch(url, init)),
        decode: decodeAt8k,
      }))
      .then((landmark) => (landmark ? dataRef.current.setLandmark(margin.id, margin.atSeconds, landmark) : undefined))
      // A clip that couldn't be kept leaves the Margin as it was saved: it plays at its time, as before.
      .catch(() => undefined);
  }, []);

  /**
   * What playback reaching a place plays: a time update while playing (`playing`), or the episode's end (`ended`), which
   * also crosses what is left up to the end and plays the Margins with no time in this copy, after the others (the
   * app's `.afterOthers`, #4347; CrossingClock.ended).
   */
  const reachMargins = (audio: HTMLAudioElement, how: 'playing' | 'ended') => {
    const id = loadedId.current;
    if (!id) return;
    const episodeMargins = dataRef.current.margins.filter((m) => m.episodeId === id);
    // Margins the listener asked to hear play when playback reaches them, whatever Autoplay says (part of #3216).
    const asked = pendingStartRef.current;
    let started: Margin[] = [];
    if (asked && asked.episodeId === id) {
      // A link's first open stores the friend's Margins after the tap: the anchor is found once they are (#6416).
      const anchor = asked.anchor ?? (asked.onSenderTimes ? startAnchor(asked.queue, episodeMargins, asked.episodeId, true) : undefined);
      if (anchor && !asked.anchor) pendingStartRef.current = { ...asked, anchor };
      // Where placement has its first Margin now, which may not be where it was at the tap (#6416).
      const anchorNow = anchor && episodeMargins.find((m) => m.id === anchor.id)?.atSeconds;
      const step = startStep(asked.atSeconds, anchor, anchorNow, audio.currentTime);
      // At the end nothing is left to wait for: a start still waiting (its Margin at the very end, or past this copy's end) plays now.
      const plays = step === 'play' || (how === 'ended' && step === 'wait');
      if (step !== 'wait' || how === 'ended') pendingStartRef.current = undefined;
      if (plays) {
        started = asked.queue.flatMap((queued) => episodeMargins.filter((m) => m.id === queued));
        for (const m of started) comeUp.current.add(m.id);
      }
    }
    // Every Margin's moment counts; the Margins tab's Autoplay says which play and which get a tone (part of #3216).
    const left = episodeMargins.filter((m) => !comeUp.current.has(m.id));
    const due =
      how === 'ended'
        ? // The length reported now, as the rows read it: isRealEnd has already ruled out a cut-off download.
          crossing.current.ended(left, audio.currentTime, () => true, copyLength(audio.duration, audio.currentTime) ?? audio.currentTime)
        : crossing.current.update(left, audio.currentTime, () => true, audio.duration);
    for (const m of due) comeUp.current.add(m.id);
    // Off for this listen (#5689): a crossed Margin is marked as come up, but nothing fires and no tone sounds.
    const autoplay = dataRef.current.settings.marginAutoplay;
    // Going back over a friend's Margin plays it again under "unheard" Autoplay (#5688), unless off for this listen.
    const again = goingBack.current;
    const outcome = crossingOutcome({
      quiet: isQuiet({ quietEpisodeIds: quietRef.current }, id, Date.now()),
      started,
      due,
      plays: (m) => arrival({ hearing: hearingOf(m) }, autoplay) === 'plays' || (autoplay === 'unheard' && again.replays(m)),
    });
    for (const m of outcome.fire) if (!started.includes(m)) again.played(m);
    if (outcome.fire.length > 0) fire(outcome.fire);
    else if (outcome.tone) void tone();
  };

  const api = useMemo<PlayerApi>(
    () => ({ episode, playing, loading, time, duration, measuredDuration, measuredLengthSeconds, rate, open, openNewestPlayable, toggle, play, pause, startMargins, quiet, setQuiet, skip, seek, skipMargin, setRate, now, arrived, playArrived, lastEnded, replyParent, interruptForRecording, failed, notListed, withoutEpisode, playWithoutEpisode, registerFailureCard, recordLandmark, copySettled, adoptCopy }),
    [episode, playing, loading, time, duration, measuredDuration, measuredLengthSeconds, rate, open, openNewestPlayable, toggle, play, pause, startMargins, quiet, setQuiet, skip, seek, skipMargin, setRate, now, arrived, playArrived, lastEnded, replyParent, interruptForRecording, failed, notListed, withoutEpisode, playWithoutEpisode, registerFailureCard, recordLandmark, copySettled, adoptCopy],
  );

  return (
    <PlayerContext.Provider value={api}>
      {children}
      <audio
        ref={audioRef}
        preload="metadata"
        data-testid="audio"
        onLoadedMetadata={(event) => {
          const audio = event.currentTarget;
          if (Number.isFinite(audio.duration)) setMediaDuration(audio.duration);
          if (Number.isFinite(audio.duration) && audio.duration > 0) longestLength.current = Math.max(longestLength.current ?? 0, audio.duration);
          keepFirstLength(audio.duration);
          placeWhenLengthKnown(audio);
          if (pendingSeek.current !== undefined) {
            restoringSeek.current = true;
            // A place the page was asked to open at, past this copy's end, is only known to be once the length is (#6556).
            const to = askedSeek.current ? landingWithin(pendingSeek.current, audio.duration, LEAD_IN_SECONDS) : pendingSeek.current;
            audio.currentTime = Math.min(to, Number.isFinite(audio.duration) ? audio.duration : to);
            pendingSeek.current = undefined;
            askedSeek.current = false;
          }
        }}
        onDurationChange={(event) => {
          const d = event.currentTarget.duration;
          if (Number.isFinite(d) && d > 0) longestLength.current = Math.max(longestLength.current ?? 0, d);
          if (Number.isFinite(d)) setMediaDuration(d);
          keepFirstLength(d);
          placeWhenLengthKnown(event.currentTarget);
        }}
        onSeeking={(event) => {
          stayPut.current = false;
          const restoring = restoringSeek.current;
          const asked = pendingStartRef.current;
          const leaves = seekLeaves({ restoring, landedAt: event.currentTarget.currentTime }, asked);
          // Moving leaves the Margins waiting their turn behind; cleared first, so the reading's end begins none of them.
          // Putting a new copy back where it was (#6017) moves nothing the listener hears, so it leaves them be (#6405).
          if (leaves.margins) {
            clearTurns();
            stopReading();
          }
          if (leaves.start) pendingStartRef.current = undefined;
          // Opening an episode says itself what it went back over (open, above); a source swap goes back over nothing.
          if (restoring) restoringSeek.current = false;
          else goingBack.current.wentBack(crossing.current.position, event.currentTarget.currentTime);
          crossing.current.seeking(event.currentTarget.currentTime);
          comeUp.current.clear();
        }}
        onPlaying={(event) => {
          stayPut.current = false;
          wasPlaying.current = true;
          apply({ kind: 'playing' });
          // It plays: a later failure (mid-listen) gets its own look-up, by itself, never the pop-up a tap may bring.
          recheckLeft.current = 'auto';
          tapLooked.current = false;
          openedPaused.current = false;
          // A moved address that plays is the episode's address from now on, so a reload plays it (#6545).
          const move = moved.current;
          if (move && move.episodeId === loadedId.current && copy.current?.original === move.audioUrl) {
            moved.current = undefined;
            const stored = episodeNow(move.episodeId);
            if (stored && stored.audioUrl !== move.audioUrl) void dataRef.current.updateEpisode({ ...stored, audioUrl: move.audioUrl }).catch(() => undefined);
          }
          crossing.current.playing(event.currentTarget.currentTime);
          setPlaying(true);
          setLoading(false);
        }}
        onPause={(event) => {
          // The pause that comes with the end is still "was playing" for `ended`, which follows it. So is a pause for a
          // Margin in the last moments: the browser can report it before the end it could not stop.
          const audio = event.currentTarget;
          const forMargin = clip.current !== null || readingHold.current !== undefined;
          const atEnd = isRealEnd({ at: audio.currentTime, longest: longestLength.current, duration: audio.duration, wasPlaying: true });
          if (!audio.ended && !(forMargin && atEnd)) wasPlaying.current = false;
          setPlaying(false);
          save();
        }}
        onWaiting={() => setLoading(true)}
        onCanPlay={() => setLoading(false)}
        onSeeked={save}
        onEnded={(event) => {
          setPlaying(false);
          save();
          const audio = event.currentTarget;
          // Only the real end (the app's 100%): what is left to the end, then the Margins that play after the others.
          // Their turns leave the episode where it ended; playing it again would start it over (stayPut). A download cut
          // off early, or a seek onto the end while paused, plays none of them.
          stayPut.current = true;
          if (isRealEnd({ at: audio.currentTime, longest: longestLength.current, duration: audio.duration, wasPlaying: wasPlaying.current })) reachMargins(audio, 'ended');
          wasPlaying.current = false;
          // The episode's end ends a quiet listen: the second listen ("Skip to …'s Margins") has its Margins on (#5689).
          if (loadedId.current) setQuiet(loadedId.current, false);
        }}
        onError={(event) => {
          const audio = event.currentTarget;
          const loaded = copy.current;
          if (loaded && loaded.pinned && !loaded.fellBack && loaded.episodeId === loadedId.current) {
            // The resolved address wouldn't play: the original address plays instead, once, as it did before (#6017).
            // Its copy may differ, so nothing is placed or recorded on it.
            copy.current = { playUrl: loaded.original, pinned: false, episodeId: loaded.episodeId, original: loaded.original, fellBack: true };
            setCopyKey((k) => k + 1);
            dataRef.current.setPlacedTimes(new Map());
            if (pendingSeek.current === undefined && Number.isFinite(audio.currentTime) && audio.currentTime > 0) {
              pendingSeek.current = audio.currentTime;
              askedSeek.current = false;
            }
            setMeasuredLengthSeconds(undefined);
            longestLength.current = undefined;
            swapSource(audio, loaded.original, dataRef.current.settings.playbackRate);
            // A friend's Margin holding the episode (a reading, a voice clip) starts it again when it ends (#6405). A copy a
            // quote link moved to while paused (adoptCopy) comes back paused.
            const keepPaused = adoptedWhilePaused.current;
            adoptedWhilePaused.current = false;
            if (!keepPaused && !readingHold.current && !clip.current) void audio.play().catch(onPlayRejected);
            return;
          }
          setLoading(false);
          if (loadedId.current) failLoad({ kind: 'media-error' });
        }}
        onTimeUpdate={(event) => {
          const audio = event.currentTarget;
          setTime(audio.currentTime);
          if (!audio.paused && !audio.seeking && loadedId.current) {
            reachMargins(audio, 'playing');
          }
          const now = Date.now();
          if (now - lastSave.current > SAVE_EVERY_MS) save();
          else if (now - lastMirror.current > MIRROR_EVERY_MS) remember();
        }}
      />
    </PlayerContext.Provider>
  );
}

export function usePlayer(): PlayerApi {
  const api = useContext(PlayerContext);
  if (!api) throw new Error('usePlayer outside PlayerProvider');
  return api;
}

/** A clip's speed: `defaultPlaybackRate` survives a new source, `playbackRate` takes effect now. Pitch is kept (the default). */
function applyRate(element: HTMLMediaElement, rate: number): void {
  element.defaultPlaybackRate = rate;
  element.playbackRate = rate;
}
