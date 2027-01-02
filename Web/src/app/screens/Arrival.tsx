// The page a share link opens (#2168, slice 4 of #3247): the friend's front door. It opens the sealed packet in this
// browser (the key is in the link's `#` part and never leaves it), shows who sent it, what it is and one Play, and
// that tap also starts the episode, so the browser allows sound. Then Now Playing takes over with the countdown to
// the sender's first Margin and a Skip. Every failure says what happened and one thing to do.
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { BubbleOffIcon, PlayIcon, SpeakerIcon } from '../icons.tsx';
import { LABELS, marginRows, playQueue, startFor, startWithUnheardMs, threads, firstToPlay, type Row } from '../logic/margins-control-center.ts';
import type { MarginStart } from '../player.tsx';
import { MarginsControlList } from './MarginsTab.tsx';
import { startWithUnheardLabel } from '../logic/arrival-start.ts';
import { QUIET_START, quietStartSpoken } from '../logic/quiet-listen.ts';
import { arrivalResumeAt, playHint } from '../logic/arrival-page.ts';
import { playableArticleMargins, ARRIVAL_WORDS, GET_APP_LINK, arrivalFacts, type ArrivalFacts } from '../logic/arrival.ts';
import { showIphoneStep } from '../logic/arrival-card.ts';
import { isMigrated, libraryEpisodes } from '../logic/library-membership.ts';
import { capacitorBridge } from '../../sources/native-http.ts';
import { ArrivalListen } from './ArrivalListen.tsx';
import * as cardAnswering from './CardAnswer.tsx';
import { clipsToCompare, placeImport, unnamedAuthorFor } from '../logic/import.ts';
import { previewMargins } from '../logic/preview-margins.ts';
import { learnVoiceKeys } from '../logic/voice-key.ts';
import { settleAppleEpisode } from '../logic/apple-arrival.ts';
import { playability, webAddress, withOwnedAudio, type VoiceLookup } from '../logic/playability.ts';
import { messageForFailure, messageForOpenedSettled, playCheckHandler, reportPlayCheck, type PlayCheckMessage } from '../play-check.ts';
import { placeMarginsOnAudio } from '../place-margins.ts';
import { plainError } from '../logic/messages.ts';
import { linkFooterText } from '../logic/link-footer.ts';
import { ShareLinkError, openSharedPacketWithExpiry, type ParsedLink, type ShareLinkFailure, type ShareLinkRef } from '../logic/share-link.ts';
import { FRIEND_HELP_WORDS } from '../logic/friend-help.ts';
import { friendHelpForFailure } from '../logic/friend-help-failure.ts';
import { FriendHelpLink } from './FriendHelpLink.tsx';
import { fetchReplyOutcome, type ReplyFetchOutcome } from '../logic/reply-box.ts';
import { fetchIntroMark, linkShareFetch } from '../logic/intro-link.ts';
import { senderNameOrNone } from '../logic/reply-words.ts';
import { trackReplyBox } from '../reply-boxes.ts';
import { NotSavedError } from '../logic/storage.ts';
import { forgetLaunchLink } from '../launch-link.ts';
import { dontTellLabel, inSenderCheck, mayOffer, openedNotice, openedSignaller, openedToken, postOpened, withSignalled } from '../logic/opened-signal.ts';
import { audioHostLine } from '../logic/audio-host.ts';
import { ToldNotice } from './ToldNotice.tsx';
import { useData } from '../data.tsx';
import type { PacketRead } from '../ports.ts';
import type { Episode } from '../../shared/model.ts';
import { usePlayer } from '../player.tsx';
import { RELAY_ORIGIN, services } from '../services.ts';
import { linkPacketWords } from '../logic/link-packet-words.ts';
import { primeSpeech } from '../speech.ts';
import { useUi } from '../ui.tsx';

type State =
  | { status: 'opening' }
  | { status: 'failed'; message: string; reason: ShareLinkFailure }
  | { status: 'ready'; read: PacketRead; facts: ArrivalFacts; expires?: string; lookup?: VoiceLookup; offersOpened: boolean };

/** How long an opened packet waits for the link's preview before the page shows, so the notice is usually there from the start. */
const INTRO_WAIT_MS = 300;

/** Words for a link that wouldn't open. A cut-off link and an unopenable key read the same: the friend re-copies it. */
function failureWords(error: unknown): string {
  if (error instanceof ShareLinkError) {
    switch (error.reason) {
      case 'damaged':
        return ARRIVAL_WORDS.cutOff;
      case 'expired':
        return ARRIVAL_WORDS.expired;
      case 'withdrawn':
        return ARRIVAL_WORDS.withdrawn;
      case 'off':
        return ARRIVAL_WORDS.off;
      case 'offline':
        return ARRIVAL_WORDS.offline;
      default:
        return ARRIVAL_WORDS.server;
    }
  }
  return linkPacketWords(error) ?? ARRIVAL_WORDS.unreadable;
}

/** The first sentence is the heading; what to do is the rest. */
function splitSentence(message: string): { head: string; rest: string } {
  const at = message.indexOf('. ');
  return at === -1 ? { head: message, rest: '' } : { head: message.slice(0, at + 1), rest: message.slice(at + 2) };
}

/**
 * The link server is not the web app's own host in production (the app is at app.spokenmargins.com, the links at
 * spokenmargins.com), so the packet is read from the server this build was made for; with none set, from the address the
 * page was opened at, as the local stub does.
 */
function serverFor<T extends { origin: string }>(link: T): T {
  return RELAY_ORIGIN ? { ...link, origin: RELAY_ORIGIN } : link;
}

export function Arrival({ link, onDone }: { link: ParsedLink; onDone: (playing: boolean) => void }) {
  const data = useData();
  const player = usePlayer();
  const { toast } = useUi();
  const [state, setState] = useState<State>({ status: 'opening' });
  const [busy, setBusy] = useState(false);
  const started = useRef(false);
  const playRef = useRef<HTMLButtonElement>(null);
  const noticeRoom = useRef(false);
  const dataRef = useRef(data);
  dataRef.current = data;
  // The link's reply part (#4675), fetched beside the packet and never waited on: the Share section reads it once it settles.
  const replyFetch = useRef<Promise<ReplyFetchOutcome>>(undefined);
  // The link's sealed preview (#4784), fetched beside it: an introduction link names no one in Share and takes no answers.
  const introFetch = useRef<Promise<boolean>>(undefined);
  // What the listen-here card's answer row reads (#6054): the reply part, none on an introduction link. Made once, when the
  // card first draws; it starts no request of its own.
  const cardReply = useRef<Promise<ReplyFetchOutcome>>(undefined);

  // Inside the sender's hidden check (#4454) this says the page is running; anywhere else it does nothing.
  const announced = useRef(false);
  useEffect(() => {
    if (announced.current) return;
    announced.current = true;
    reportPlayCheck({ type: 'started' });
  }, []);

  // Open the packet once storage is ready (so the episode can match the listener's own copy).
  useEffect(() => {
    if (started.current || !data.ready) return;
    started.current = true;
    if (link.kind !== 'link') {
      // A cut-off link can't open on a reload either, and this card has no way into the app (#5650).
      forgetLaunchLink();
      setState({ status: 'failed', message: ARRIVAL_WORDS.cutOff, reason: 'damaged' });
      reportPlayCheck({ type: 'failed', reason: 'link-broken' });
      return;
    }
    // Not inside the sender's hidden check (#4454), which shares nothing back.
    if (!playCheckHandler()) {
      replyFetch.current = fetchReplyOutcome(serverFor(link.link));
      introFetch.current = fetchIntroMark(serverFor(link.link));
    }
    void (async () => {
      let message: PlayCheckMessage | undefined;
      let opened: PacketRead | undefined;
      try {
        const { bytes, expires, offersOpened } = await openSharedPacketWithExpiry(serverFor(link.link));
        const packet = await services.packets.readPacket(bytes, 'shared.spokenmargins');
        // An Apple Podcasts episode page with no audio address: Apple's lookup finds its audio now, so Play starts at once.
        // Not inside the sender's hidden check, which reads only through the app (`messageForOpenedSettled`).
        const { read, lookup } = playCheckHandler()
          ? { read: packet, lookup: undefined }
          : await settleAppleEpisode(packet, (pageUrl) =>
              services.sources.findAppleEpisodeAudio(pageUrl, { relayAllowed: data.settings.relayAllowed, title: packet.episode.title }),
            );
        // The notice under "From Ana" waits for the preview (#4784). The two were asked for together, so a moment's wait
        // usually has the page's first look right; a later answer finds the notice's room already kept (#7203).
        if (offersOpened && introFetch.current) {
          const settled = introFetch.current.catch(() => false).then(setIntro);
          await Promise.race([settled, new Promise((done) => setTimeout(done, INTRO_WAIT_MS))]);
        }
        setState({
          status: 'ready',
          read,
          facts: arrivalFacts(read.sender, [...read.margins, ...playableArticleMargins(read)]),
          ...(expires === undefined ? {} : { expires }),
          ...(lookup && { lookup }),
          offersOpened,
        });
        opened = packet;
        message = undefined;
      } catch (error) {
        const reason = error instanceof ShareLinkError ? error.reason : 'other';
        // A reload retries an offline or server failure; an expired, switched-off or damaged link stays dead, and this
        // card has no way into the app, so a reload must open the app instead (#5650).
        if (reason === 'damaged' || reason === 'expired' || reason === 'withdrawn' || reason === 'off') forgetLaunchLink();
        setState({ status: 'failed', message: failureWords(error), reason });
        message = messageForFailure(error);
      }
      // After the try, so nothing about the sender's check can turn a link that opened into the failed card. Inside the
      // app's check it may read the post's voice and the audio's start through the app; anywhere else it reads nothing.
      reportPlayCheck(message ?? (opened ? await messageForOpenedSettled(opened) : { type: 'failed', reason: 'server' }));
    })();
  }, [data.ready, link]);

  const failedRef = useRef<HTMLHeadingElement>(null);
  const heading = state.status === 'ready' ? `From ${state.facts.who}` : state.status === 'failed' ? splitSentence(state.message).head : 'Opening the Margins…';
  useEffect(() => {
    document.title = `${heading} · Spoken Margins`;
  }, [heading]);
  useEffect(() => {
    if (state.status === 'ready') playRef.current?.focus();
    // A failure is announced by moving focus to its sentence.
    if (state.status === 'failed') failedRef.current?.focus();
  }, [state.status]);

  /**
   * Places the packet's Margins and starts storing them. Not async: the caller must reach `player.open` in the same
   * call stack as the friend's tap, before anything is awaited, or Safari refuses to start the sound.
   */
  const store = useCallback((read: PacketRead) => {
    const current = dataRef.current;
    const placed = placeImport(read, current.shows, current.episodes, undefined, current.margins, { unnamedAuthor: unnamedAuthorFor('link') });
    const saved = (async () => {
      if (placed.show) await current.follow(placed.show, [placed.episode]);
      else if (placed.newEpisode) await current.updateEpisode(placed.episode);
      for (const margin of placed.margins) await current.addMargin(margin);
      await current.addToLibrary(placed.episode.id, { quiet: true });
    })();
    if (replyFetch.current) {
      // On an introduction link the Margins are marked once stored, before the Share section draws (#4784).
      const markIntro = async () => {
        await saved;
        await dataRef.current.markFromIntro(placed.margins.map((m) => m.id));
      };
      const share = linkShareFetch(replyFetch.current, introFetch.current ?? Promise.resolve(false), markIntro);
      trackReplyBox(placed.episode.id, share, senderNameOrNone(read.sender), read.contentDigest);
    }
    return { placed, saved };
  }, []);

  const finish = useCallback(
    async (saved: Promise<void>, playing: boolean) => {
      try {
        await saved;
        // Stored: a reload from here on opens the app, not this page again (#5650). Not stored: a reload brings the
        // link back, so the friend can try again.
        forgetLaunchLink();
      } catch (error) {
        if (!(error instanceof NotSavedError)) toast(`These Margins weren’t saved. ${plainError(error)}`, 'problem');
      }
      onDone(playing);
    },
    [onDone, toast],
  );

  // Opened marks (#5275). The first start control tells the server this link was opened, unless the server offered no
  // marks, the listener turned it off, this browser already told it, or this is the sender's hidden check.
  const offeredRef = useRef(false);
  offeredRef.current = state.status === 'ready' && state.offersOpened;
  // The introduction mark (#4784): undefined until the preview fetch settles. Nobody reads an introduction link's opens,
  // so neither the notice nor the mark goes until the page knows this is a conversation link.
  const [intro, setIntro] = useState<boolean | undefined>(undefined);
  const introRef = useRef<boolean | undefined>(undefined);
  introRef.current = intro;
  useEffect(() => {
    if (state.status !== 'ready') return;
    let live = true;
    const pending = introFetch.current ?? Promise.resolve(false);
    void pending.catch(() => false).then((mark) => {
      if (live) setIntro(mark);
    });
    return () => {
      live = false;
    };
  }, [state.status]);
  // The packet's voice clips and the ones stored on its episode are learned as soon as the packet is read, so the preview
  // and the store (which can't wait: it runs in the friend's tap) tell a friend's clip from one already here (#6184).
  const [, setClipsLearned] = useState(0);
  const readyRead = state.status === 'ready' ? state.read : undefined;
  useEffect(() => {
    if (!readyRead) return;
    let live = true;
    void learnVoiceKeys(clipsToCompare(readyRead, data.episodes, data.margins)).then(() => {
      if (live) setClipsLearned((n) => n + 1);
    });
    return () => {
      live = false;
    };
  }, [readyRead, data.episodes, data.margins]);
  // The episode as it was placed when the card first drew (#7211): the card names its audio's host, and Play asks that
  // address, even if a feed refresh behind the card changes the stored copy.
  const named = useRef<Episode>(undefined);
  const [tapped, setTapped] = useState(false);
  const [toldNot, setToldNot] = useState(false);
  const sendOpened = useMemo(() => {
    if (link.kind !== 'link') return () => Promise.resolve();
    const { id, key } = link.link;
    return openedSignaller({
      gate: () => ({
        offered: offeredRef.current,
        receiptsOn: dataRef.current.settings.openedReceipts,
        signalled: dataRef.current.settings.openedSignalled,
        id,
        probe: inSenderCheck(),
        intro: introRef.current,
      }),
      token: () => openedToken(key, id),
      post: (token) => postOpened(serverFor(link.link).origin, id, token),
      remember: (signalledId) => dataRef.current.setSetting('openedSignalled', withSignalled(dataRef.current.settings.openedSignalled, signalledId, new Date())),
    });
  }, [link]);
  /** A start control was tapped: the notice goes, and the mark is sent after the sound has started. */
  const opened = useCallback(() => {
    setTapped(true);
    void sendOpened();
  }, [sendOpened]);

  const play = useCallback(
    (read: PacketRead, at?: number, start?: MarginStart, quiet?: boolean) => {
      setBusy(true);
      try {
        primeSpeech();
        const current = dataRef.current;
        const { placed, saved } = store(read);
        const shown = named.current;
        const episode = shown ? { ...placed.episode, audioUrl: shown.audioUrl, audioOrigin: shown.audioOrigin } : placed.episode;
        // Started inside the tap, before any wait: a browser lets sound start only from the friend's own tap. Now
        // Playing opens as soon as the Margins are stored; it shows "Loading audio…" while the episode buffers.
        // A Margin on the article's words has no time of its own: the player places it on the voice once the audio says how long it is (#4421).
        const placeMargins = placeMarginsOnAudio(placed, saved);
        void player.open(placed.episode.id, {
          at: at ?? arrivalResumeAt(read, current.episodes, current.positions) ?? 0,
          episode,
          ...(placeMargins && { placeMargins }),
          ...(start && { start }),
          ...(quiet && { quiet }),
        });
        void finish(saved, true);
        opened();
      } catch (error) {
        setBusy(false);
        toast(`This couldn’t be opened. ${plainError(error)}`, 'problem');
      }
    },
    [finish, opened, player, store, toast],
  );

  // The report form lives on the link server's page, never on the app's host, and the address carries no key (#3355).
  const reportable = link.kind === 'link' ? serverFor(link.link) : link.kind === 'damaged' ? link.reportable && serverFor(link.reportable) : undefined;
  const reportHref = reportable ? `${reportable.origin}/l/${reportable.id}?report` : undefined;

  if (state.status === 'opening') {
    return (
      <div className="arrival" role="dialog" aria-modal="true" aria-label="Opening the Margins">
        <div className="arrival-body">
          <p className="arrival-brand">Spoken Margins</p>
          <p role="status" className="arrival-status">
            Opening the Margins…
          </p>
        </div>
      </div>
    );
  }

  if (state.status === 'failed') {
    const { head, rest } = splitSentence(state.message);
    const helpTopic = friendHelpForFailure(state.reason);
    return (
      <div className="arrival" role="dialog" aria-modal="true" aria-labelledby="arrival-title" data-testid="arrival-failed">
        <div className="arrival-body arrival-centered">
          <p className="arrival-brand">Spoken Margins</p>
          <h1 id="arrival-title" className="arrival-title" ref={failedRef} tabIndex={-1}>
            {head}
          </h1>
          {rest && <p className="arrival-text">{rest}</p>}
          {helpTopic && <FriendHelpLink topic={helpTopic} />}
          {state.message === ARRIVAL_WORDS.cutOff && reportHref && (
            <p className="arrival-foot">
              <a href={reportHref} target="_blank" rel="noopener noreferrer">
                Report this link
              </a>
            </p>
          )}
        </div>
      </div>
    );
  }

  const { facts, expires, lookup } = state;
  const who = facts.who;
  // What the browser can do with this packet is one function's answer, so the sender's check says the same (#4454).
  // A Substack post has no audio address yet: its voice is looked up when the friend taps Play, as for a pasted link.
  const verdict = playability(state.read, lookup);
  // An episode with no audio that the listener's own web Library holds with audio plays on their copy (#5265).
  const owned = verdict.verdict === 'cannot' && verdict.reason === 'no-episode-audio' ? withOwnedAudio(state.read, data.episodes) : undefined;
  const read = owned && playability(owned).verdict === 'plays' ? owned : state.read;
  const episode = read.episode;
  const can = read === state.read ? verdict : playability(read);
  const offerOpened =
    link.kind === 'link' &&
    mayOffer({ offered: state.offersOpened, receiptsOn: data.settings.openedReceipts, signalled: data.settings.openedSignalled, id: link.link.id, probe: inSenderCheck(), intro });
  const dontTell = () => {
    setToldNot(true);
    void data.setSetting('openedReceipts', false);
  };
  // Its room is kept from the page's first look until the friend leaves, so neither its arrival nor its going moves a
  // button (#7203). An introduction link known from the start keeps none.
  noticeRoom.current ||=
    link.kind === 'link' && intro !== true &&
    mayOffer({ offered: state.offersOpened, receiptsOn: data.settings.openedReceipts, signalled: data.settings.openedSignalled, id: link.link.id, probe: inSenderCheck(), intro: false });
  const noticeKept = noticeRoom.current ? (
    <p className="arrival-opened arrival-opened-room" aria-hidden="true">
      <i data-words={openedNotice(who)} /> <i className="arrival-dont-tell" data-words={dontTellLabel(who)} />
    </p>
  ) : null;
  const playsHere = !(can.verdict === 'cannot' && (can.reason === 'article' || can.reason === 'no-episode-audio'));
  if (playsHere) named.current ??= placeImport(read, data.shows, data.episodes, undefined, data.margins, { unnamedAuthor: unnamedAuthorFor('link') }).episode;
  const hostLine = playsHere && named.current ? audioHostLine(named.current) : undefined;
  const hostRow = hostLine && (
    <p className="arrival-sub arrival-host">
      <SpeakerIcon size={18} />
      <span>{hostLine}</span>
    </p>
  );
  // After Don't tell the two lines stay for the rest of the arrival, so a start tap never moves anything under them.
  const notice = toldNot ? (
    <ToldNotice who={who} initial={facts.initial} hostSees={hostLine !== undefined} />
  ) : tapped ? noticeKept : offerOpened ? (
    <p className="arrival-opened" data-testid="arrival-opened">
      {openedNotice(who)}{' '}
      <button type="button" className="arrival-dont-tell" onClick={dontTell}>
        {dontTellLabel(who)}
      </button>
    </p>
  ) : noticeKept;
  // The card's marks for an introduction link are its own business (the Margins stored by a Hear are marked by `store`).
  const cardReplyNow = (): Promise<ReplyFetchOutcome> | undefined => {
    if (!cardReply.current && replyFetch.current) {
      cardReply.current = linkShareFetch(replyFetch.current, introFetch.current ?? Promise.resolve(false), () => Promise.resolve());
    }
    return cardReply.current;
  };
  // Margins on something the browser can't play are heard on the listen-here card (#5265).
  if (!playsHere) {
    const held = read.margins.length > 0 ? previewMargins(read, data.shows, data.episodes, data.margins, unnamedAuthorFor('link')) : [];
    return (
      <ArrivalListen
        read={read}
        origin="link"
        iphoneStep={showIphoneStep(capacitorBridge() !== undefined, navigator.userAgent)}
        footer={linkFooterText(expires)}
        {...(reportHref && { reportHref })}
        libraryFirst={libraryEpisodes(data.episodes, data.library, isMigrated(data.settings)).length > 0}
        heardBefore={new Set(read.margins.filter((_, i) => held[i]?.heard).map((m) => m.id))}
        setHeard={data.setHeard}
        {...(read.margins.length > 0 && {
          store: () => {
            const { placed, saved } = store(read);
            // `held` lines up with the packet's timed Margins: each one, or the copy already stored for it.
            return { saved, storedIds: new Map(read.margins.map((m, i) => [m.id, placed.held[i]?.id ?? m.id])), episodeId: placed.episode.id };
          },
        })}
        onLibrary={(saved) => void finish(saved ?? Promise.resolve(), false)}
        notice={notice}
        onStart={opened}
        {...(cardReplyNow() && { reply: { box: cardReplyNow()!, answering: cardAnswering } })}
      />
    );
  }
  const articleAddress = webAddress(episode.pageUrl);
  const minutes = episode.durationSeconds ? Math.max(1, Math.round(episode.durationSeconds / 60)) : undefined;
  const subtitle = [episode.showTitle, minutes ? `${minutes} min` : undefined].filter(Boolean).join(' · ');
  const title = episode.title;
  // The arrival preview (part of #3216): the friend's Margins listed before anything plays, each with its own start, and
  // two starts pinned at the bottom. A packet with only an article's rough places keeps its one Play.
  const preview = read.margins.length > 0;
  const autoplay = data.settings.marginAutoplay;
  const rows = preview ? marginRows(previewMargins(read, data.shows, data.episodes, data.margins, unnamedAuthorFor('link'))) : [];
  const unheardAt = preview ? startWithUnheardMs(rows) : null;
  const startRow = (row: Row) => {
    const start = startFor(row, rows, autoplay, 0);
    if (start) play(read, start.seekToMs / 1000, { atSeconds: start.atMs / 1000, queue: start.queue });
  };
  const unheardThread = unheardAt === null ? undefined : threads(rows).find((t) => t[0].startHereMs === unheardAt && t.some((r) => r.hearing === 'unheard'));
  const unheardMarginMs = unheardThread?.[0].timeMs ?? null;
  const startWithUnheard = () => {
    if (unheardAt === null) return;
    const thread = unheardThread;
    const first = thread && firstToPlay(thread, 'unheard');
    if (!thread || !first || thread[0].timeMs === null) return;
    play(read, unheardAt / 1000, { atSeconds: thread[0].timeMs / 1000, queue: playQueue(rows, first.id, autoplay === 'none' ? 'none' : 'unheard') });
  };

  if (preview) {
    return (
      <div className="arrival arrival-preview" role="dialog" aria-modal="true" aria-labelledby="arrival-title" data-testid="arrival">
        <div className="arrival-body">
          <p className="arrival-from">
            <span className="arrival-avatar" aria-hidden="true">
              {facts.initial}
            </span>
            <span>From {who}</span>
          </p>
          {notice}
          <h1 id="arrival-title" className="arrival-title">
            {title}
          </h1>
          {subtitle && <p className="arrival-sub">{subtitle}</p>}
          {hostRow}
          <h2 className="arrival-welcome">Welcome. {who} left these Margins for you.</h2>
          <p className="arrival-count">{facts.countLine}</p>
          <p className="arrival-explain">{facts.explanation}</p>
          <MarginsControlList
            context="arrival"
            rows={rows}
            margins={new Map()}
            playheadMs={0}
            autoplay={autoplay}
            onAutoplay={(choice) => void data.setSetting('marginAutoplay', choice)}
            onStart={(row) => (busy ? undefined : startRow(row))}
          />
          <footer className="arrival-foot">
            <p>{linkFooterText(expires)}</p>
            {reportHref && (
              <p>
                <a href={reportHref} target="_blank" rel="noopener noreferrer">
                  Report this link
                </a>
              </p>
            )}
            <p>
              <a href={GET_APP_LINK.href} target="_blank" rel="noopener noreferrer">
                {GET_APP_LINK.text}
              </a>
            </p>
            <FriendHelpLink text={FRIEND_HELP_WORDS.footer} />
          </footer>
        </div>
        <div className="arrival-starts">
          {unheardAt !== null && (
            <button ref={playRef} type="button" className="button button-primary arrival-play" disabled={busy} onClick={startWithUnheard}>
              <PlayIcon size={22} />
              {unheardMarginMs === null ? LABELS.startWithUnheard : startWithUnheardLabel(rows, unheardMarginMs)}
            </button>
          )}
          {unheardAt === null ? (
            <button ref={playRef} type="button" className="button button-primary arrival-play" disabled={busy} onClick={() => play(read, 0)}>
              {LABELS.startFromBeginning}
            </button>
          ) : null}
          {/* Side by side under the suggested start, in short words (Cole, 2026-12-04, #5801). Their spoken names keep
              the full words, and each contains the words shown. */}
          <div className="arrival-starts-pair">
            {unheardAt !== null && (
              <button type="button" className="button arrival-play" disabled={busy} aria-label={LABELS.startFromBeginning} onClick={() => play(read, 0)}>
                From the beginning
              </button>
            )}
            {/* A whole first listen with the Margins off (#5689): from the beginning, as the start above. */}
            <button type="button" className="button arrival-play" disabled={busy} aria-label={quietStartSpoken(who)} onClick={() => play(read, 0, undefined, true)}>
              <BubbleOffIcon size={22} />
              Margins later
            </button>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="arrival" role="dialog" aria-modal="true" aria-labelledby="arrival-title" data-testid="arrival">
      <div className="arrival-body">
        <p className="arrival-from">
          <span className="arrival-avatar" aria-hidden="true">
            {facts.initial}
          </span>
          <span>From {who}</span>
        </p>
        {notice}
        <h1 id="arrival-title" className="arrival-title">
          {title}
        </h1>
        {subtitle && <p className="arrival-sub">{subtitle}</p>}
        {hostRow}
        <p className="arrival-count">{facts.countLine}</p>
        <p className="arrival-explain">{facts.explanation}</p>
        <button ref={playRef} type="button" className="button button-primary arrival-play" disabled={busy} onClick={() => play(read)}>
          <PlayIcon size={22} />
          Play
        </button>
        {/* A whole first listen with the Margins off (#5689): from where Play starts. Only when there are Margins to keep quiet. */}
        {read.margins.length > 0 && (
          <button type="button" className="button arrival-play arrival-quiet" disabled={busy} aria-label={quietStartSpoken(who)} onClick={() => play(read, undefined, undefined, true)}>
            <BubbleOffIcon size={22} />
            {QUIET_START.episode}
          </button>
        )}
        <p className="arrival-hint">{playHint(who, arrivalResumeAt(read, data.episodes, data.positions))}</p>
        {/* A post whose voice can't be found (a paid post, none offered) leaves the friend the article itself (#4421). */}
        {read.margins.length === 0 && articleAddress && (
          <p className="arrival-hint">
            <a href={articleAddress} target="_blank" rel="noopener noreferrer" onClick={opened}>
              Open the article
            </a>
          </p>
        )}
        <footer className="arrival-foot">
          <p>{linkFooterText(expires)}</p>
          {reportHref && (
            <p>
              <a href={reportHref} target="_blank" rel="noopener noreferrer">
                Report this link
              </a>
            </p>
          )}
          <p>
            <a href={GET_APP_LINK.href} target="_blank" rel="noopener noreferrer">
              {GET_APP_LINK.text}
            </a>
          </p>
          <FriendHelpLink text={FRIEND_HELP_WORDS.footer} />
        </footer>
      </div>
    </div>
  );
}

