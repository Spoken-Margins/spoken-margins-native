// A quote link on the web (#6376, Design screens 7, 8 and 10): the arrival that adds the episode and opens it paused at
// the AI's guess, the placement that asks our server to hear the quote in the listener's own copy, and the card, the
// scrubber's diamonds and the "Link notes" section Now Playing draws. The rules are in logic/quote-link.ts.
import { useCallback, useEffect, useRef, useState } from 'react';
import { useData } from '../data.tsx';
import { useRestoreFocus } from '../focus.ts';
import { forgetQuoteLaunch, type QuoteLaunch } from '../launch-link.ts';
import { findSameEpisode } from '../logic/import.ts';
import { episodeVoice } from '../logic/playability.ts';
import {
  diamonds,
  FIND_EXACT_WORDS,
  foundMove,
  initialCardState,
  keptLinkNotes,
  LINKED_EPISODE_TITLE,
  linkNoteRows,
  maySeekToFound,
  openAtMs,
  OPEN_IN_APP_WORDS,
  placementStep,
  QUOTE_REFUSAL_WORDS,
  QUOTE_REFUSED_TITLE,
  QUOTE_SHOW_ID,
  QUOTE_SHOW_TITLE,
  quoteEpisodeAddress,
  quoteEyebrow,
  quoteRequestBody,
  quoteRouteUrl,
  quoteShown,
  readQuoteAnswer,
  stateAfterAnswer,
  stateWords,
  type KeptLinkNotes,
  type QuoteAnswer,
  type QuoteCardState,
  type QuoteLink,
} from '../logic/quote-link.ts';
import { settingsAfterAnswer } from '../logic/relay-consent.ts';
import { usePlayer } from '../player.tsx';
import {
  currentQuoteArrival,
  dropLinkNotes,
  findExactSpot,
  keepLinkNotes,
  onFindExact,
  setQuoteArrival,
  setQuoteState,
  useKeptLinkNotes,
  useQuoteArrival,
  type QuoteArrival,
} from '../quote-session.ts';
import { RELAY_ORIGIN } from '../services.ts';
import { useUi } from '../ui.tsx';
import { formatClock } from '../../shared/clock.ts';
import type { Episode, Show } from '../../shared/model.ts';

/** How long the card waits for the player's copy to settle before it says "About here" (the pin gives up at 10 s). */
const COPY_WAIT_MS = 15_000;
/** The site's own address for a quote link: what the iPhone app opens as a universal link. */
const APP_LINK_BASE = 'https://spokenmargins.com/q';

/**
 * Runs a quote link from the page's launch: adds the episode, opens it paused on Now Playing's Now tab with the card,
 * and places the quote. Renders only the refused-link sheet.
 */
export function QuoteLinkArrival({ launch, onOpened }: { launch: QuoteLaunch; onOpened: () => void }) {
  const data = useData();
  const player = usePlayer();
  const { askRelay } = useUi();
  const [failure, setFailure] = useState<{ words: string; href: string }>();
  const started = useRef(false);

  // 1. Add the episode (or find the listener's own copy) and open it paused at the guess.
  useEffect(() => {
    if (started.current || !data.ready || launch.kind === 'none') return;
    started.current = true;
    if (launch.kind === 'refused') {
      setFailure({ words: QUOTE_REFUSAL_WORDS[launch.refusal], href: launch.href });
      return;
    }
    const { link, fragment } = launch;
    const address = quoteEpisodeAddress(link.episode, (url) => episodeVoice({ pageUrl: url }) !== 'none');
    const now = new Date().toISOString();
    const stored = findSameEpisode(address, data.episodes);
    let episode: Episode | undefined = stored;
    let show: Show | undefined;
    if (!episode) {
      if (!data.shows.some((s) => s.id === QUOTE_SHOW_ID)) {
        // A holder for episodes links added, unfollowed so it stays out of Following and refresh.
        show = { id: QUOTE_SHOW_ID, kind: 'podcast', title: QUOTE_SHOW_TITLE, feedUrl: '', followedAt: now, unfollowedAt: now };
      }
      episode = { id: `${QUOTE_SHOW_ID}#${link.episode}`, showId: QUOTE_SHOW_ID, title: LINKED_EPISODE_TITLE, ...address, ...('audioUrl' in address && { audioOrigin: 'podcast-enclosure' }) };
      void data.storeSearchEpisode(show, episode);
    }
    const opened = episode;
    void (async () => {
      const ok = await player.open(opened.id, { at: openAtMs(link) / 1_000, paused: true, episode: opened });
      if (!ok) {
        forgetQuoteLaunch();
        setFailure({ words: 'Couldn’t open this episode.', href: `${APP_LINK_BASE}#${fragment}` });
        return;
      }
      setQuoteArrival({ episodeId: opened.id, link, fragment, state: initialCardState(link) });
      onOpened();
    })();
  }, [data.ready, data.episodes, data.shows, data.storeSearchEpisode, launch, player, onOpened]);

  // 2. Place the quote once the player has pinned its copy.
  const arrival = useQuoteArrival();
  const asked = useRef<string | undefined>(undefined);
  const request = useRef<AbortController | undefined>(undefined);
  const pendingSeek = useRef<{ episodeId: string; seconds: number } | undefined>(undefined);
  const ask = useCallback(
    (current: QuoteArrival, url: string, copy: 'players' | 'servers') => {
      const quote = current.link.stops[0]?.quote;
      const guess = openAtMs(current.link);
      if (!quote || !RELAY_ORIGIN) {
        setQuoteState(current.episodeId, stateAfterAnswer({ placed: false, reason: 'unasked' }, guess));
        return;
      }
      request.current?.abort();
      const controller = new AbortController();
      request.current = controller;
      setQuoteState(current.episodeId, { kind: 'finding' });
      const durationSeconds = player.measuredLengthSeconds ?? player.episode?.durationSeconds;
      void (async () => {
        let answer: QuoteAnswer;
        try {
          const response = await fetch(quoteRouteUrl(RELAY_ORIGIN), {
            method: 'POST',
            headers: { 'content-type': 'application/json' },
            // Only the copy's address, the quote, the guess and the length: never a note.
            body: quoteRequestBody({ url, quote, atMs: guess, durationSeconds }),
            credentials: 'omit',
            signal: controller.signal,
          });
          let body: unknown;
          try {
            body = await response.json();
          } catch {
            body = undefined;
          }
          answer = readQuoteAnswer(response.status, body);
        } catch {
          if (controller.signal.aborted) return;
          answer = { placed: false, reason: 'offline' };
        }
        const stillFinding = () => {
          const still = currentQuoteArrival();
          return !controller.signal.aborted && still?.episodeId === current.episodeId && still.state?.kind === 'finding';
        };
        if (!stillFinding()) return;
        // A time in the server's own copy (a tracker the browser couldn't follow) holds only once the player plays that
        // copy: its dynamic ads may differ. The player moves first; if it can't, the card says "About here".
        const move = foundMove(answer, copy);
        let next: QuoteCardState = move.kind === 'about-here' ? { kind: 'about-here', atMs: guess } : { kind: 'found', startMs: move.startMs };
        if (move.kind === 'swap-then-seek') {
          const moved = await player.adoptCopy(current.episodeId, move.url, url);
          if (!stillFinding()) return;
          if (!moved) next = { kind: 'about-here', atMs: guess };
        }
        if (next.kind === 'found') pendingSeek.current = { episodeId: current.episodeId, seconds: next.startMs / 1_000 };
        setQuoteState(current.episodeId, next);
      })();
    },
    [player.measuredLengthSeconds, player.episode, player.adoptCopy],
  );

  useEffect(() => {
    if (!arrival || arrival.state?.kind !== 'finding') return;
    const settled = player.copySettled;
    if (!settled || settled.episodeId !== arrival.episodeId) return;
    const key = `${arrival.episodeId}|${settled.outcome.kind}`;
    if (asked.current === key) return;
    asked.current = key;
    const step = placementStep(settled.outcome, { relayAllowed: data.settings.relayAllowed, relayConfigured: RELAY_ORIGIN !== '' });
    const guess = openAtMs(arrival.link);
    if (step.kind === 'ask') ask(arrival, step.url, step.copy);
    else setQuoteState(arrival.episodeId, { kind: 'about-here', atMs: guess, ...(step.kind === 'offer-relay' && { offerRelay: true }) });
  }, [arrival, player.copySettled, data.settings.relayAllowed, ask]);

  // A copy that never settles (audio that isn't a podcast's, a pin that never answers) ends at "About here".
  const finding = arrival?.state?.kind === 'finding' ? arrival : undefined;
  useEffect(() => {
    if (!finding) return;
    const timer = setTimeout(() => {
      const still = currentQuoteArrival();
      if (still?.episodeId === finding.episodeId && still.state?.kind === 'finding' && asked.current?.startsWith(`${finding.episodeId}|`) !== true) {
        setQuoteState(finding.episodeId, { kind: 'about-here', atMs: openAtMs(finding.link) });
      }
    }, COPY_WAIT_MS);
    return () => clearTimeout(timer);
  }, [finding]);

  // Play pressed before the answer: stop waiting, "About here". Nothing jumps once the listener is listening.
  useEffect(() => {
    if (!player.playing || !finding || player.episode?.id !== finding.episodeId) return;
    request.current?.abort();
    setQuoteState(finding.episodeId, stateAfterAnswer('played', openAtMs(finding.link)));
  }, [player.playing, player.episode, finding]);

  // Found: move the cue there, only while still paused, and once the audio knows its length.
  useEffect(() => {
    const target = pendingSeek.current;
    if (!target || player.episode?.id !== target.episodeId || player.duration === undefined) return;
    pendingSeek.current = undefined;
    if (maySeekToFound(!player.playing)) player.seek(target.seconds);
  }, [arrival, player.duration, player.episode, player.playing, player]);

  // "Find the exact spot" (screen 8): the web's own relay consent; on yes, the server follows the hop itself.
  useEffect(() => {
    onFindExact(() => {
      const current = currentQuoteArrival();
      const settled = player.copySettled;
      if (!current || !settled || settled.outcome.kind !== 'blocked' || settled.episodeId !== current.episodeId) return;
      const original = settled.outcome.original;
      void (async () => {
        const yes = await askRelay(false);
        const changes = settingsAfterAnswer(data.settings, yes);
        if (changes.relayAsked !== undefined) await data.setSetting('relayAsked', changes.relayAsked);
        if (changes.relayAllowed !== undefined) await data.setSetting('relayAllowed', changes.relayAllowed);
        if (yes) ask(current, original, 'servers');
      })();
    });
    return () => onFindExact(undefined);
  }, [player.copySettled, askRelay, data, ask]);

  useEffect(() => () => request.current?.abort(), []);

  if (!failure) return null;
  return (
    <QuoteRefusedDialog
      words={failure.words}
      href={failure.href}
      onClose={() => {
        forgetQuoteLaunch();
        setFailure(undefined);
      }}
    />
  );
}

/** Screen 10: the link is refused whole, or its episode won't load. The link shows as plain text, one OK. */
function QuoteRefusedDialog({ words, href, onClose }: { words: string; href: string; onClose: () => void }) {
  const ref = useRef<HTMLDialogElement>(null);
  useRestoreFocus();
  useEffect(() => {
    const dialog = ref.current;
    if (dialog && !dialog.open) dialog.showModal();
  }, []);
  return (
    <dialog ref={ref} className="dialog" aria-labelledby="quote-refused-title" data-testid="quote-refused" onCancel={onClose}>
      <h2 id="quote-refused-title">{QUOTE_REFUSED_TITLE}</h2>
      <p>{words}</p>
      <p className="muted quote-refused-link">{href}</p>
      <div className="dialog-actions">
        <button type="button" className="button button-primary" onClick={onClose}>
          OK
        </button>
      </div>
    </dialog>
  );
}

function StateGlyph({ state }: { state: QuoteCardState }) {
  if (state.kind === 'finding') {
    return (
      <span className="quote-wave" aria-hidden="true">
        <i />
        <i />
        <i />
        <i />
      </span>
    );
  }
  if (state.kind === 'found') {
    return (
      <svg className="quote-glyph" viewBox="0 0 24 24" width="24" height="24" aria-hidden="true">
        <circle cx="12" cy="12" r="11" fill="currentColor" />
        <path d="M7 12.5l3.2 3.2L17 9" fill="none" stroke="var(--surface)" strokeWidth="2.4" strokeLinecap="round" strokeLinejoin="round" />
      </svg>
    );
  }
  return (
    <svg className="quote-glyph quote-glyph-about" viewBox="0 0 24 24" width="24" height="24" aria-hidden="true">
      <circle cx="12" cy="12" r="10" fill="none" stroke="currentColor" strokeWidth="2.2" strokeDasharray="4 3.2" />
    </svg>
  );
}

function DiamondIcon({ dashed = false }: { dashed?: boolean }) {
  return (
    <svg className="quote-diamond-icon" viewBox="0 0 16 16" width="16" height="16" aria-hidden="true">
      <path d="M8 1.5L14.5 8 8 14.5 1.5 8z" fill="none" stroke="currentColor" strokeWidth="1.5" strokeDasharray={dashed ? '2.5 2' : undefined} />
    </svg>
  );
}

/** The card above the scrubber (screens 7 and 8), for the episode a quote link opened. */
export function QuoteCard({ episodeId }: { episodeId: string }) {
  const arrival = useQuoteArrival();
  const { toast } = useUi();
  if (!arrival || arrival.episodeId !== episodeId || !arrival.state) return null;
  const { link, state } = arrival;
  const first = link.stops[0];
  const spoken = state.kind === 'found'
    ? `Starts at ${formatClock(state.startMs / 1_000)}.`
    : state.kind === 'finding' ? 'Finding these words.' : 'About here. Couldn’t hear these words.';
  const close = () => {
    forgetQuoteLaunch();
    setQuoteArrival(undefined);
  };
  const keep = async () => {
    const notes: KeptLinkNotes = keptLinkNotes(link, state, new Date().toISOString());
    try {
      await keepLinkNotes(episodeId, notes);
    } catch {
      toast('The link’s notes weren’t kept in this browser.', 'problem');
      return;
    }
    close();
    const count = notes.stops.length;
    toast(`${count} link ${count === 1 ? 'note' : 'notes'} kept`, 'info', {
      label: 'Undo',
      run: () => dropLinkNotes(episodeId).catch(() => toast('The link’s notes couldn’t be removed.', 'problem')),
    });
  };
  return (
    <section
      className="quote-card"
      data-testid="quote-card"
      aria-label={first?.quote ? `Quote the link says is from ${link.by ?? 'someone'}: ${first.quote}. ${spoken}` : `Link note. ${spoken}`}
    >
      <div className="quote-card-top">
        <p className="quote-eyebrow">{quoteEyebrow(link.by)}</p>
        {state.kind !== 'finding' && (
          <button type="button" className="quote-keep" aria-label="Keep the link’s notes on this episode" onClick={() => void keep()}>
            Keep
          </button>
        )}
        <button type="button" className="quote-close" aria-label="Dismiss the link’s notes" onClick={close}>
          <span aria-hidden="true">✕</span>
        </button>
      </div>
      {first?.quote ? (
        <blockquote className="quote-text">{quoteShown(first.quote)}</blockquote>
      ) : null}
      {first?.note && <p className={first.quote ? 'quote-note' : 'quote-note quote-note-alone'}>{first.note}</p>}
      <p className={`quote-state quote-state-${state.kind}`} role="status" data-testid="quote-state">
        <StateGlyph state={state} />
        <span>{stateWords(state)}</span>
      </p>
      {state.kind === 'about-here' && state.offerRelay && (
        <button type="button" className="button quote-find" onClick={findExactSpot}>
          {FIND_EXACT_WORDS}
        </button>
      )}
    </section>
  );
}

/** "Open in the Spoken Margins app ›", under the notes on screen 8: the same link on the site, which the app opens. */
export function QuoteOpenInApp({ episodeId }: { episodeId: string }) {
  const arrival = useQuoteArrival();
  if (!arrival || arrival.episodeId !== episodeId || arrival.state?.kind !== 'about-here' || !arrival.state.offerRelay) return null;
  return (
    <p className="quote-open-app">
      <a href={`${APP_LINK_BASE}#${arrival.fragment}`}>{OPEN_IN_APP_WORDS}</a>
    </p>
  );
}

/** Where the scrubber's diamonds sit: the open card's stops, or the notes kept on this episode. */
function noteStops(arrival: QuoteArrival | undefined, kept: KeptLinkNotes | undefined, episodeId: string): { stops: QuoteLink['stops']; state: QuoteCardState | undefined } | undefined {
  if (arrival && arrival.episodeId === episodeId) return { stops: arrival.link.stops, state: arrival.state };
  if (kept) return { stops: kept.stops, state: kept.firstStartMs !== undefined ? { kind: 'found', startMs: kept.firstStartMs } : undefined };
  return undefined;
}

/** Hollow diamonds on the scrubber, one per link note with a time. For pointing at only: the list below names them. */
export function QuoteDiamonds({ episodeId, duration }: { episodeId: string; duration: number | undefined }) {
  const arrival = useQuoteArrival();
  const kept = useKeptLinkNotes(episodeId);
  const notes = noteStops(arrival, kept, episodeId);
  if (!notes || !duration) return null;
  const marks = diamonds(notes.stops, notes.state).filter((d) => d.atSeconds <= duration);
  if (marks.length === 0) return null;
  return (
    <div className="quote-diamonds" aria-hidden="true" data-testid="quote-diamonds">
      {marks.map((mark) => (
        <span key={mark.number} className="quote-diamond" data-at={mark.atSeconds} style={{ left: `${(mark.atSeconds / duration) * 100}%` }}>
          <DiamondIcon dashed={mark.dashed} />
        </span>
      ))}
    </div>
  );
}

/**
 * "Link notes", where Now Playing lists the episode's Margins: stops 2 to 5 while the card is open, every kept stop
 * after Keep. A web address in a note stays plain text.
 */
export function LinkNotesSection({ episodeId }: { episodeId: string }) {
  const arrival = useQuoteArrival();
  const kept = useKeptLinkNotes(episodeId);
  const open = arrival && arrival.episodeId === episodeId ? arrival : undefined;
  const rows = open
    ? linkNoteRows(open.link.stops)
    : kept
      ? linkNoteRows(kept.stops, { includeFirst: true, ...(kept.firstStartMs !== undefined && { firstStartMs: kept.firstStartMs }) })
      : [];
  if (rows.length === 0) return null;
  return (
    <section className="link-notes" aria-labelledby="link-notes-title" data-testid="link-notes">
      <h3 id="link-notes-title">Link notes</h3>
      <ol className="link-notes-list">
        {rows.map((row) => (
          <li key={row.number} className="link-note">
            <DiamondIcon />
            <span className="link-note-when">{row.when ?? ''}</span>
            <span className="link-note-text">{row.text}</span>
          </li>
        ))}
      </ol>
    </section>
  );
}
