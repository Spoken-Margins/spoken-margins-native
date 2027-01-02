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
  cardLabel,
  diamonds,
  FIND_EXACT_WORDS,
  foundMove,
  initialCardState,
  keptLinkNotes,
  LINKED_EPISODE_TITLE,
  linkNoteCount,
  linkNoteRows,
  linkNotesDigest,
  maySeekToFound,
  moreLine,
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
  type LinkNoteRow,
  type QuoteAnswer,
  type QuoteCardState,
  type QuoteLink,
} from '../logic/quote-link.ts';
import { settingsAfterAnswer } from '../logic/relay-consent.ts';
import { KeepsRoom } from '../KeepsRoom.tsx';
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
  type KeptEntry,
  type QuoteArrival,
} from '../quote-session.ts';
import { RELAY_ORIGIN } from '../services.ts';
import { useUi } from '../ui.tsx';
import type { Episode, Show } from '../../shared/model.ts';

/** How long the card waits for the player's copy to settle before it says "About here" (the pin gives up at 10 s). */
const COPY_WAIT_MS = 15_000;
/** How long the card waits for the server's answer before it says "About here" and offers Keep. */
const QUOTE_ANSWER_WAIT_MS = 20_000;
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
      // A server that never answers ends at "About here", as one that refuses does; Keep then shows.
      let timedOut = false;
      const timer = setTimeout(() => {
        timedOut = true;
        controller.abort();
      }, QUOTE_ANSWER_WAIT_MS);
      /** Aborted by a newer request, Play or leaving: not by the wait running out. */
      const cancelled = () => controller.signal.aborted && !timedOut;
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
          answer = timedOut ? { placed: false, reason: 'timeout' } : readQuoteAnswer(response.status, body);
        } catch {
          if (cancelled()) return;
          answer = { placed: false, reason: timedOut ? 'timeout' : 'offline' };
        } finally {
          clearTimeout(timer);
        }
        const stillFinding = () => {
          const still = currentQuoteArrival();
          return !cancelled() && still?.episodeId === current.episodeId && still.state?.kind === 'finding';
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

/** Every kind of thing the state line says, for its room: a start in the hours is the longest. */
const STATE_ROOM: readonly QuoteCardState[] = [{ kind: 'finding' }, { kind: 'about-here', atMs: 0 }, { kind: 'found', startMs: 36_000_000 }];

/** The card above the scrubber (screens 7 and 8), for the episode a quote link opened. */
export function QuoteCard({ episodeId }: { episodeId: string }) {
  const arrival = useQuoteArrival();
  const keptHere = useKeptLinkNotes(episodeId);
  const { toast } = useUi();
  if (!arrival || arrival.episodeId !== episodeId || !arrival.state) return null;
  const { link, state } = arrival;
  const first = link.stops[0];
  const digest = linkNotesDigest(link);
  // The same link's notes already on this episode: "Kept", inert. No notes to keep: no Keep (QuoteLinkCardState.keep).
  const alreadyKept = keptHere?.some((entry) => entry.digest === digest) === true;
  const count = linkNoteCount(link);
  const more = moreLine(link.stops);
  const close = () => {
    forgetQuoteLaunch();
    setQuoteArrival(undefined);
  };
  const keep = async () => {
    const notes: KeptLinkNotes = keptLinkNotes(link, state, new Date().toISOString());
    try {
      await keepLinkNotes(episodeId, digest, notes);
    } catch {
      toast('The link’s notes weren’t kept in this browser.', 'problem');
      return;
    }
    close();
    const kept = notes.stops.length;
    toast(`${kept} link ${kept === 1 ? 'note' : 'notes'} kept`, 'info', {
      label: 'Undo',
      run: () => dropLinkNotes(episodeId, digest).catch(() => toast('The link’s notes couldn’t be removed.', 'problem')),
    });
  };
  return (
    <section className="quote-card" data-testid="quote-card" aria-label={cardLabel(link, state)}>
      <div className="quote-card-top">
        <p className="quote-eyebrow">{quoteEyebrow(link.by)}</p>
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
        <KeepsRoom words={STATE_ROOM.map((s) => stateWords(s, first?.quote !== undefined))}>{stateWords(state, first?.quote !== undefined)}</KeepsRoom>
      </p>
      {more && (
        <p className="quote-more" data-testid="quote-more">
          <DiamondIcon />
          <span>{more}</span>
        </p>
      )}
      {/* Keep and "Find the exact spot" come when the finding ends, by itself: each one's place is kept from the start, so
          the scrubber and Play under the card stay where they are (#7203). */}
      {(count > 0 || alreadyKept || first?.quote) && (
        <div className="quote-actions">
          {alreadyKept ? (
            <span className="quote-keep quote-kept" data-testid="quote-kept">
              Kept
            </span>
          ) : count === 0 ? null : state.kind === 'finding' ? (
            <span className="quote-keep" style={{ visibility: 'hidden' }} aria-hidden="true" data-words="Keep" />
          ) : (
            <button type="button" className="quote-keep" aria-label="Keep the link’s notes on this episode" onClick={() => void keep()}>
              Keep
            </button>
          )}
          {state.kind === 'about-here' && state.offerRelay ? (
            <button type="button" className="button quote-find" onClick={findExactSpot}>
              {FIND_EXACT_WORDS}
            </button>
          ) : (
            first?.quote && <span className="button quote-find" style={{ visibility: 'hidden' }} aria-hidden="true" data-words={FIND_EXACT_WORDS} />
          )}
        </div>
      )}
    </section>
  );
}

/**
 * "Open in the Spoken Margins app ›" (screen 8): the same link on the site, which the app opens. It comes by itself, so it
 * is last on the page, where it pushes nothing (#7203).
 */
export function QuoteOpenInApp({ episodeId }: { episodeId: string }) {
  const arrival = useQuoteArrival();
  if (!arrival || arrival.episodeId !== episodeId || arrival.state?.kind !== 'about-here' || !arrival.state.offerRelay) return null;
  return (
    <p className="quote-open-app">
      <a href={`${APP_LINK_BASE}#${arrival.fragment}`}>{OPEN_IN_APP_WORDS}</a>
    </p>
  );
}

/**
 * Where the scrubber's diamonds sit: the open card's stops, then the notes of every other link kept on this episode.
 * `key` tells apart the same stop number from two links.
 */
function noteSets(arrival: QuoteArrival | undefined, kept: readonly KeptEntry[] | undefined, episodeId: string): Array<{ key: string; stops: QuoteLink['stops']; state: QuoteCardState | undefined }> {
  const open = arrival && arrival.episodeId === episodeId ? arrival : undefined;
  const openDigest = open ? linkNotesDigest(open.link) : undefined;
  const sets: Array<{ key: string; stops: QuoteLink['stops']; state: QuoteCardState | undefined }> = [];
  if (open && openDigest) sets.push({ key: openDigest, stops: open.link.stops, state: open.state });
  for (const entry of kept ?? []) {
    if (entry.digest === openDigest) continue;
    sets.push({ key: entry.digest, stops: entry.notes.stops, state: entry.notes.firstStartMs !== undefined ? { kind: 'found', startMs: entry.notes.firstStartMs } : undefined });
  }
  return sets;
}

/** Hollow diamonds on the scrubber, one per link note with a time. For pointing at only: the list below names them. */
export function QuoteDiamonds({ episodeId, duration }: { episodeId: string; duration: number | undefined }) {
  const arrival = useQuoteArrival();
  const kept = useKeptLinkNotes(episodeId);
  const sets = noteSets(arrival, kept, episodeId);
  // The length comes once the audio has loaded, by itself: until then the diamonds' line is there, empty, so the scrubber
  // and Play under it don't move (#7203).
  if (!duration) return sets.some((set) => diamonds(set.stops, set.state).length > 0) ? <div className="quote-diamonds" aria-hidden="true" /> : null;
  const marks = sets.flatMap((set) =>
    diamonds(set.stops, set.state).filter((d) => d.atSeconds <= duration).map((d) => ({ ...d, key: `${set.key}-${d.number}` })));
  if (marks.length === 0) return null;
  return (
    <div className="quote-diamonds" aria-hidden="true" data-testid="quote-diamonds">
      {marks.map((mark) => (
        <span key={mark.key} className="quote-diamond" data-at={mark.atSeconds} style={{ left: `${(mark.atSeconds / duration) * 100}%` }}>
          <DiamondIcon dashed={mark.dashed} />
        </span>
      ))}
    </div>
  );
}

/**
 * "Link notes", where Now Playing lists the episode's Margins: stops 2 to 5 while the card is open, and every kept stop
 * of every link kept on the episode (the open link's own once kept), in time order. A web address in a note stays plain
 * text.
 */
export function LinkNotesSection({ episodeId }: { episodeId: string }) {
  const arrival = useQuoteArrival();
  const kept = useKeptLinkNotes(episodeId);
  const open = arrival && arrival.episodeId === episodeId ? arrival : undefined;
  const openDigest = open ? linkNotesDigest(open.link) : undefined;
  // The open link, already kept (its card says "Kept"), lists as kept.
  const openIsKept = kept?.some((entry) => entry.digest === openDigest) === true;
  const rows: Array<LinkNoteRow & { key: string }> = [];
  if (open && openDigest && !openIsKept) rows.push(...linkNoteRows(open.link.stops).map((row) => ({ ...row, key: `${openDigest}-${row.number}` })));
  for (const entry of kept ?? []) {
    if (entry.digest === openDigest && !openIsKept) continue;
    const { stops, firstStartMs } = entry.notes;
    rows.push(...linkNoteRows(stops, { includeFirst: true, ...(firstStartMs !== undefined && { firstStartMs }) }).map((row) => ({ ...row, key: `${entry.digest}-${row.number}` })));
  }
  if (rows.length === 0) return null;
  // Time order; a note with no time after the timed ones, in the order kept.
  const ordered = rows.map((row, index) => ({ row, index })).sort((a, b) => (a.row.atMs ?? Infinity) - (b.row.atMs ?? Infinity) || a.index - b.index);
  return (
    <section className="link-notes" aria-labelledby="link-notes-title" data-testid="link-notes">
      <h3 id="link-notes-title">Link notes</h3>
      <ol className="link-notes-list">
        {ordered.map(({ row }) => (
          <li key={row.key} className="link-note">
            <DiamondIcon />
            <span className="link-note-when">{row.when ?? ''}</span>
            <span className="link-note-text">{row.text}</span>
          </li>
        ))}
      </ol>
    </section>
  );
}
