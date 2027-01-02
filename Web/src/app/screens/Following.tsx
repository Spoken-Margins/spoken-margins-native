import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { useRestoreFocus } from '../focus.ts';
import type { Episode, Margin, Show } from '../../shared/model.ts';
import { useData } from '../data.tsx';
import { minutes, shortDate } from '../format.ts';
import { ChevronIcon, CloseIcon, MoreIcon, PlayIcon, PlusIcon, RefreshIcon } from '../icons.tsx';
import { followedShows, isFollowed, onShowList, unfollowToast } from '../logic/follow-state.ts';
import { followingMatches, followingRows, libraryRows, type FollowingRow, type LibraryRow } from '../logic/library.ts';
import { followsAShow, inLibrary, libraryCountForShow } from '../logic/library-membership.ts';
import {
  isHolder,
  personIds,
  personInitial,
  personInLine,
  personMarginsLine,
  personName,
  personOf,
  personSummary,
  showLine,
  shownMargin,
  type Person,
} from '../logic/person-show.ts';
import { MESSAGES } from '../logic/messages.ts';
import { rowWords } from '../logic/arrival-card.ts';
import { checkedLabel, needsRelayLine } from '../logic/refresh.ts';
import { KeepsRoom } from '../KeepsRoom.tsx';
import { usePlayer } from '../player.tsx';
import { useFeedRefresh } from '../refresh.tsx';
import { followingMatchLine, lookToFollowLabel, noMatchLine, SEARCH_LABELS } from '../logic/search-words.ts';
import { SearchField, SearchStatus, useTabSearch } from '../search.tsx';
import { useUi } from '../ui.tsx';
import { StateTag } from './Library.tsx';
import { Artwork, FloatingProblem, ProblemLine, SuggestedShows, useFollowFeed } from './FollowParts.tsx';
import { useOnDemand } from '../on-demand.ts';

export function Following({
  onPlay,
  followOpen,
  setFollowOpen,
  followQuery,
  onLookFor,
}: {
  onPlay: () => void;
  followOpen: boolean;
  setFollowOpen: (open: boolean) => void;
  /** What the Follow sheet opens with, when it was opened from a search that found nothing. */
  followQuery?: string;
  onLookFor: (query: string) => void;
}) {
  const data = useData();
  const player = usePlayer();
  const [openShowId, setOpenShowId] = useState<string>();
  // The show the listener came back from, so focus lands on its row again, not at the top of the page.
  const [returnTo, setReturnTo] = useState<string>();
  const refresh = useFeedRefresh();
  // The line about the server comes or goes above the list with a check the listener asked for, or by their next visit: an
  // automatic check would push the list down under their finger (#7203).
  const [needs, setNeeds] = useState({ runs: refresh.listenerRuns, count: refresh.needsRelay });
  if (needs.runs !== refresh.listenerRuns) setNeeds({ runs: refresh.listenerRuns, count: refresh.needsRelay });
  const { query, setQuery } = useTabSearch('following');
  // Only followed shows (#4426): an unfollowed record stays stored but leaves Following.
  const followed = useMemo(() => followedShows(data.shows), [data.shows]);
  // A dismissed episode leaves its show's row and "N new", unless it is in the Library (#4426).
  const listed = useCallback((episode: Episode) => onShowList(episode, data.dismissed, (id) => inLibrary(id, data.library)), [data.dismissed, data.library]);
  // Rebuilt only when the stored shows change, not on every keystroke.
  const persons = useMemo(() => personIds(data.shows, data.margins), [data.shows, data.margins]);
  const newestFirst = useMemo(
    () => followingRows(followed, data.episodes, data.positions, listed, { ids: persons, margins: data.margins }),
    [followed, data.episodes, data.positions, listed, persons, data.margins],
  );
  // Only a feed can be checked, so with just friends here there is no refresh button and no "Checked" line (#6546).
  const checkable = followsAShow(data.shows);
  const searching = query.trim() !== '';
  const openShow = followed.find((s) => s.id === openShowId);
  // Newest first, as of the listener's last move here: a tab opened, a show followed or come back from, a search typed or a
  // check they asked for. A check that runs by itself puts "1 new" on a show's row and leaves the row in its place (#7203).
  const orderKey = [data.ready, refresh.listenerRuns, openShowId, query.trim(), followed.map((s) => s.id).sort()].join('|');
  const rows = useHeldOrder(newestFirst, orderKey);
  const knownEpisodes = useHeldEpisodes(data.episodes, orderKey).shown;
  const matches = useMemo(() => {
    const found = followingMatches(query, rows);
    return { ...found, episodes: found.episodes.filter((e) => knownEpisodes.has(e.id)) };
  }, [query, rows, knownEpisodes]);
  const episodeRows = useMemo(() => libraryRows(matches.episodes, data.shows, data.positions), [matches.episodes, data.shows, data.positions]);

  useEffect(() => {
    if (openShowId || !returnTo) return;
    const row = document.querySelector<HTMLElement>(`[data-show-id="${CSS.escape(returnTo)}"]`);
    (row ?? document.getElementById('following-title'))?.focus();
    setReturnTo(undefined);
  }, [openShowId, returnTo]);

  // A query ends when the list empties, so shows that come back aren't hidden by an old one. Above the early return, so hooks keep their order.
  useEffect(() => {
    if (data.ready && rows.length === 0 && query.trim() !== '') setQuery('');
  }, [data.ready, rows.length, query, setQuery]);

  if (openShow) {
    return (
      <ShowScreen
        show={openShow}
        onBack={() => {
          setReturnTo(openShow.id);
          setOpenShowId(undefined);
        }}
        onPlay={onPlay}
      />
    );
  }

  const showRow = (row: FollowingRow) => row.person ? personRow(row, row.person) : (
    <li key={row.show.id} className="row show-row">
      <button
        type="button"
        className="row-open"
        data-show-id={row.show.id}
        onClick={() => setOpenShowId(row.show.id)}
        aria-label={[
          `Open ${row.show.title}`,
          row.newCount > 0 ? `${row.newCount} new` : '',
          row.newest ? `latest ${shortDate(row.newest.publishedAt)}: ${row.newest.title}` : row.dismissedCount > 0 ? 'every episode dismissed' : 'no episodes yet',
        ]
          .filter(Boolean)
          .join(', ')}
      >
        <Artwork show={row.show} />
        <span className="row-main">
          <span className="row-title">{row.show.title}</span>
          {row.newest && <span className="row-sub">{row.newest.title}</span>}
          <span className="row-meta">
            {row.newCount > 0 && <span className="tag tag-outline">{row.newCount} new</span>}
            {row.newest ? `Latest ${shortDate(row.newest.publishedAt)}` : row.dismissedCount > 0 ? 'Every episode dismissed' : 'No episodes yet'}
            {/* The tag's room before it comes: on a narrow line it would wrap, and push the rows below (#7203). */}
            {row.newCount === 0 && <span className="tag tag-outline" style={{ visibility: 'hidden' }} aria-hidden="true" data-words="1 new" />}
          </span>
        </span>
        <span className="row-chevron" aria-hidden="true">
          <ChevronIcon />
        </span>
      </button>
      {row.newest && (
        <button
          type="button"
          className="icon-button play-newest"
          aria-label={`Play the newest episode of ${row.show.title} that can play`}
          onClick={() => {
            void player.openNewestPlayable(row.episodes);
            onPlay();
          }}
        >
          <PlayIcon size={20} />
        </button>
      )}
    </li>
  );

  const personRow = (row: FollowingRow, person: Person) => {
    const name = personName(row.show);
    const line = personMarginsLine(person.margins);
    const none = row.dismissedCount > 0 ? 'every episode dismissed' : 'no episodes yet';
    return (
      <li key={row.show.id} className="row show-row person-row">
        <button
          type="button"
          className="row-open"
          data-show-id={row.show.id}
          onClick={() => setOpenShowId(row.show.id)}
          aria-label={[`Open ${name}`, row.newest ? (line?.text ?? '') : '', row.newest ? `latest: ${row.newest.title}` : none].filter(Boolean).join(', ')}
        >
          <Artwork show={row.show} friend={personInitial(row.show)} />
          <span className="row-main">
            <span className="row-title">{name}</span>
            {row.newest && <span className="row-sub">{row.newest.title}</span>}
            {!row.newest ? (
              <span className="row-meta">{row.dismissedCount > 0 ? 'Every episode dismissed' : 'No episodes yet'}</span>
            ) : (
              line && <span className="row-meta">{line.isNew ? <span className="tag tag-outline">{line.text}</span> : line.text}</span>
            )}
          </span>
          <span className="row-chevron" aria-hidden="true">
            <ChevronIcon />
          </span>
        </button>
        {row.newest && (
          <button
            type="button"
            className="icon-button play-newest"
            aria-label={`Play the latest episode from ${name} that can play`}
            onClick={() => {
              void player.openNewestPlayable(row.episodes);
              onPlay();
            }}
          >
            <PlayIcon size={20} />
          </button>
        )}
      </li>
    );
  };

  // A search's matches: friends count as friends, and name the heading (#6546).
  const friendMatches = matches.shows.filter((row) => row.person).length;
  const matchHeading = friendMatches > 0 ? 'Shows and friends' : 'Shows';

  return (
    <div className="screen">
      <header className="screen-header">
        <h1 id="following-title" tabIndex={-1}>
          Following
        </h1>
        <div className="header-actions">
          {checkable && (
            <button
              type="button"
              className="icon-button"
              aria-label="Check for new episodes"
              disabled={refresh.checking}
              onClick={() => void refresh.refresh()}
            >
              <RefreshIcon />
            </button>
          )}
          <button type="button" className="icon-button" aria-label="Follow a show" onClick={() => setFollowOpen(true)}>
            <PlusIcon />
          </button>
        </div>
      </header>
      {rows.length > 0 && <SearchField label={SEARCH_LABELS.following} value={query} onChange={setQuery} />}
      {checkable && <RefreshNotes needs={needs.count} />}
      {rows.length > 0 && (
        <SearchStatus
          query={query}
          matchLine={matches.shows.length + matches.episodes.length > 0 ? followingMatchLine(matches.shows.length - friendMatches, matches.episodes.length, friendMatches) : undefined}
          noMatchLine={noMatchLine('following', query)}
        />
      )}
      {data.ready && rows.length === 0 ? (
        <div className="empty">
          <p>Follow a podcast or a Substack. Its newest episodes show up here, and you choose which ones go in your Library.</p>
          <button type="button" className="button button-primary" onClick={() => setFollowOpen(true)}>
            Follow a show
          </button>
          {!followOpen && <QuickAdd />}
        </div>
      ) : searching && matches.shows.length + matches.episodes.length === 0 ? (
        <div className="empty">
          <button type="button" className="button look-for" onClick={() => onLookFor(query.trim())}>
            {lookToFollowLabel(query)}
          </button>
        </div>
      ) : searching ? (
        <>
          {matches.shows.length > 0 && (
            <>
              <h2 className="section-heading">{matchHeading}</h2>
              <ul className="rows" aria-label={`${matchHeading} that match`}>
                {matches.shows.map(showRow)}
              </ul>
            </>
          )}
          {episodeRows.length > 0 && (
            <>
              <h2 className="section-heading">Episodes</h2>
              <ul className="rows" aria-label="Episodes that match, newest first">
                {episodeRows.map((row) => (
                  <FeedEpisodeRow
                    key={row.episode.id}
                    row={row}
                    kicker={showLine(row.show, row.episode, persons)}
                    onPlay={() => {
                      void player.open(row.episode.id);
                      onPlay();
                    }}
                  />
                ))}
              </ul>
            </>
          )}
        </>
      ) : (
        <ul className="rows" aria-label="Shows and friends you follow, newest first">
          {rows.map(showRow)}
        </ul>
      )}
      {/* Found by a check that ran by itself: under the list, where it pushes nothing, until the listener's next visit. */}
      {checkable && needs.count === 0 && refresh.needsRelay > 0 && <NeedsServer count={refresh.needsRelay} />}
      {followOpen && <FollowSheetOnDemand onClose={() => setFollowOpen(false)} onPlay={onPlay} initialQuery={followQuery} />}
    </div>
  );
}

/**
 * `rows` in the order they had when `key` last changed; a row that wasn't there then goes last. A show that had nothing
 * keeps its short row until then too: its first episode would make the row taller.
 */
function useHeldOrder(rows: FollowingRow[], key: string): FollowingRow[] {
  const held = useRef<{ key: string; at: Map<string, number>; empty: Map<string, FollowingRow> } | undefined>(undefined);
  if (held.current?.key !== key) held.current = { key, at: new Map(rows.map((row, i) => [row.show.id, i])), empty: new Map(rows.filter((row) => !row.newest).map((row) => [row.show.id, row])) };
  const { at, empty } = held.current;
  return useMemo(
    () => rows.map((row) => empty.get(row.show.id) ?? row).sort((a, b) => (at.get(a.show.id) ?? Infinity) - (at.get(b.show.id) ?? Infinity) || 0),
    [rows, at, empty],
  );
}

/** The episodes that were here when `key` last changed: what a check since then added waits for the listener (#7203). */
function useHeldEpisodes(episodes: readonly Episode[], key: string): { shown: ReadonlySet<string> } {
  const held = useRef<{ key: string; shown: ReadonlySet<string> } | undefined>(undefined);
  if (held.current?.key !== key) held.current = { key, shown: new Set(episodes.map((e) => e.id)) };
  return held.current;
}

/** When the shows were last checked, and the one line about shows that need the server. */
function RefreshNotes({ needs }: { needs: number }) {
  const refresh = useFeedRefresh();
  // "Checked 3 minutes ago" moves on while the tab is open.
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 30_000);
    return () => window.clearInterval(timer);
  }, []);
  return (
    <div className="refresh-notes" style={{ display: 'grid', gap: 8, paddingBottom: 12 }}>
      <p className="muted" role="status" data-testid="refresh-status">
        <KeepsRoom words={['Checking for new episodes…', checkedLabel(new Date(now - 59 * 60_000).toISOString(), now)]}>
          {refresh.checking ? 'Checking for new episodes…' : checkedLabel(refresh.lastCheckedAt, now)}
        </KeepsRoom>
      </p>
      {needs > 0 && <NeedsServer count={needs} />}
    </div>
  );
}

/** The one line about shows only our server can read, with the way to say yes. */
function NeedsServer({ count }: { count: number }) {
  const refresh = useFeedRefresh();
  return (
    <p className="problem" data-testid="refresh-needs-relay" style={{ alignItems: 'center', flexWrap: 'wrap' }}>
      <span className="toast-mark" aria-hidden="true">i</span>
      <span style={{ flex: '1 1 14em' }}>
        {refresh.relayAvailable
          ? needsRelayLine(count)
          : `${needsRelayLine(count).replace(/\.$/, '')}, and this copy of the app has no server to use.`}
      </span>
      {refresh.relayAvailable && (
        <button type="button" className="button" disabled={refresh.checking} onClick={() => void refresh.allowRelay()}>
          Use the server
        </button>
      )}
    </p>
  );
}

function ShowScreen({ show, onBack, onPlay }: { show: Show; onBack: () => void; onPlay: () => void }) {
  const data = useData();
  const player = usePlayer();
  const { toast } = useUi();
  const heading = useRef<HTMLHeadingElement>(null);
  useEffect(() => heading.current?.focus(), []);
  const [unfollowing, setUnfollowing] = useState(false);
  const [dismissing, setDismissing] = useState<LibraryRow>();
  const [dismissedOpen, setDismissedOpen] = useState(false);
  // Each row's ⋯ by episode id, and the Dismissed episodes button: focus moves between them after a dismissal (#4426).
  const moreButtons = useRef(new Map<string, HTMLButtonElement>());
  const dismissedToggle = useRef<HTMLButtonElement>(null);
  // Focus to move once the change has been drawn.
  const afterRender = useRef<(() => void) | undefined>(undefined);
  useEffect(() => {
    const move = afterRender.current;
    if (!move) return;
    afterRender.current = undefined;
    requestAnimationFrame(move);
  });

  const all = libraryRows(data.episodes.filter((e) => e.showId === show.id), data.shows, data.positions);
  const inLib = (id: string) => inLibrary(id, data.library);
  const listed = all.filter((row) => onShowList(row.episode, data.dismissed, inLib));
  // Episodes a check adds while the list is open wait behind "Show": at the top they would push every row (#7203).
  const [asked, setAsked] = useState(0);
  const known = useHeldEpisodes(data.episodes, String(asked)).shown;
  const rows = listed.filter((row) => known.has(row.episode.id));
  const waiting = listed.length - rows.length;
  const [putAway, setPutAway] = useState(0);
  const dismissedRows = data.migrated ? all.filter((row) => !onShowList(row.episode, data.dismissed, inLib)) : [];
  const person = personIds([show], data.margins).has(show.id) ? personOf(show, rows.map((r) => r.episode), data.margins) : undefined;
  // A friend's episodes come in the order they were sent (#6546); a show's by date.
  if (person) {
    const order = new Map(person.episodes.map((e, i) => [e.id, i]));
    rows.sort((a, b) => order.get(a.episode.id)! - order.get(b.episode.id)!);
  }
  // The Margin under each row is chosen once per visit: one marked heard while the screen is open must not swap for a
  // longer one and move the buttons below it (#6478).
  const chosen = useRef(new Map<string, string>());
  const marginFor = (from: Person, episodeId: string): Margin | undefined => {
    const margin = from.margins.find((m) => m.id === chosen.current.get(episodeId)) ?? shownMargin(from, episodeId);
    if (margin) chosen.current.set(episodeId, margin.id);
    return margin;
  };
  const name = person ? personName(show) : show.title;
  const summary = person && personSummary(person);
  const listId = `dismissed-${show.id.replace(/[^A-Za-z0-9_-]/g, '_')}`;

  const play = (row: LibraryRow) => {
    void player.open(row.episode.id);
    onPlay();
  };
  const focusMore = (id: string) => () => moreButtons.current.get(id)?.focus();

  const unfollow = async () => {
    if (unfollowing) return;
    setUnfollowing(true);
    // Counted before the write, from what is stored now.
    const toastLine = unfollowToast({
      title: show.title,
      person: person && personInLine(show),
      shared: isHolder(show),
      migrated: data.migrated,
      inLibrary: libraryCountForShow(show.id, data.episodes, data.library, true),
      leaving: libraryCountForShow(show.id, data.episodes, data.library, false),
      hasMargins: data.margins.some((m) => all.some((row) => row.episode.id === m.episodeId)),
    });
    try {
      await data.unfollowShow(show.id);
    } catch {
      setUnfollowing(false); // Already shown: the show is still followed, and the problem says why.
      return;
    }
    // The row is already gone from this render, so focus falls back to the Following heading.
    onBack();
    const showId = show.id;
    const title = person ? personInLine(show) : show.title;
    toast(toastLine, 'info', {
      label: 'Undo',
      run: () =>
        data.undoUnfollow(showId).then(
          () => {
            toast(`Following ${title} again.`);
            requestAnimationFrame(() => document.querySelector<HTMLElement>(`[data-show-id="${CSS.escape(showId)}"]`)?.focus());
          },
          () => undefined, // Already shown; the show can still be followed from the Follow sheet.
        ),
    });
  };

  const dismiss = async (row: LibraryRow) => {
    const id = row.episode.id;
    const title = row.episode.title;
    const order = rows.map((r) => r.episode.id);
    let previous;
    try {
      previous = await data.dismissEpisode(id);
    } catch {
      setDismissing(undefined); // Already shown; the row stays.
      afterRender.current = focusMore(id);
      return;
    }
    setDismissing(undefined);
    afterRender.current = () => {
      const at = order.indexOf(id);
      const target =
        order.slice(at + 1).map((other) => moreButtons.current.get(other)).find(Boolean) ??
        order.slice(0, at).reverse().map((other) => moreButtons.current.get(other)).find(Boolean) ??
        dismissedToggle.current ??
        document.getElementById('show-title');
      target?.focus();
    };
    toast(`Dismissed “${title}”.`, 'info', {
      label: 'Undo',
      run: () =>
        data.undoDismiss(id, previous).then(
          () => {
            toast(`“${title}” is back in the list.`);
            requestAnimationFrame(focusMore(id));
          },
          () => undefined, // Already shown; it can still be brought back from Dismissed episodes.
        ),
    });
  };

  return (
    <div className="screen">
      <header className="screen-header screen-header-sub">
        <button type="button" className="back-button" onClick={onBack}>
          <span className="flip" aria-hidden="true">
            <ChevronIcon />
          </span>
          Following
        </button>
      </header>
      <div className="show-head">
        <Artwork show={show} friend={person && personInitial(show)} />
        <div>
          <h1 id="show-title" ref={heading} tabIndex={-1}>
            {name}
          </h1>
          {!person && show.author && <p className="muted">{show.author}</p>}
          {person ? summary && <p className="muted">{summary}</p> : <p className="muted">Following since {shortDate(show.followedAt)}</p>}
        </div>
      </div>
      <div className="show-actions">
        <button type="button" className="button" disabled={unfollowing} onClick={() => void unfollow()}>
          Unfollow
        </button>
      </div>
      {rows.length === 0 && dismissedRows.length > 0 ? (
        <p className="muted">You’ve dismissed every episode here.</p>
      ) : (
        <ul className="rows" aria-label={person ? `Episodes from ${name}` : `Episodes of ${show.title}`}>
          {rows.map((row) => (
            <FeedEpisodeRow
              key={row.episode.id}
              row={row}
              kicker={person && row.episode.showTitle}
              friend={person && { name, margins: person.margins.filter((m) => m.episodeId === row.episode.id), shown: marginFor(person, row.episode.id) }}
              onPlay={() => play(row)}
              onMore={data.migrated && !inLib(row.episode.id) ? () => setDismissing(row) : undefined}
              moreRef={(el) => {
                if (el) moreButtons.current.set(row.episode.id, el);
                else moreButtons.current.delete(row.episode.id);
              }}
            />
          ))}
        </ul>
      )}
      {dismissedRows.length > 0 && (
        <>
          <button
            ref={dismissedToggle}
            type="button"
            className="dismissed-toggle"
            aria-expanded={dismissedOpen}
            aria-controls={listId}
            onClick={() => setDismissedOpen((open) => !open)}
          >
            <span>Dismissed episodes ({dismissedRows.length})</span>
            <span className={`margin-group-chevron${dismissedOpen ? ' is-open' : ''}`} aria-hidden="true">
              <ChevronIcon />
            </span>
          </button>
          {dismissedOpen && (
            <ul id={listId} className="rows" aria-label={person ? `Dismissed episodes from ${name}` : `Dismissed episodes of ${show.title}`}>
              {dismissedRows.map((row) => (
                <FeedEpisodeRow
                  key={row.episode.id}
                  row={row}
                  kicker={person && row.episode.showTitle}
                  onPlay={() => play(row)}
                  trailing={
                    <BringBack
                      episodeId={row.episode.id}
                      title={row.episode.title}
                      onBack={() => {
                        afterRender.current = () => (dismissedToggle.current ?? moreButtons.current.get(row.episode.id))?.focus();
                      }}
                    />
                  }
                />
              ))}
            </ul>
          )}
        </>
      )}
      {waiting > putAway && (
        <div className="toasts held-episodes">
          <p className="toast toast-info toast-with-action" role="status">
            <span className="toast-mark" aria-hidden="true">
              i
            </span>
            <span>{waiting === 1 ? '1 new episode' : `${waiting} new episodes`}</span>
            <button
              type="button"
              className="toast-action"
              onClick={() => {
                setPutAway(0);
                setAsked((n) => n + 1);
                // The button goes with the note.
                heading.current?.focus();
              }}
            >
              Show
            </button>
            <button
              type="button"
              className="toast-dismiss"
              aria-label="Close"
              onClick={() => {
                setPutAway(waiting);
                heading.current?.focus();
              }}
            >
              <CloseIcon />
            </button>
          </p>
        </div>
      )}
      {dismissing && (
        <DismissSheet
          row={dismissing}
          onDismiss={() => dismiss(dismissing)}
          onCancel={() => {
            const id = dismissing.episode.id;
            setDismissing(undefined);
            afterRender.current = focusMore(id);
          }}
        />
      )}
    </div>
  );
}

/** A dismissed episode's Bring back (#4426): puts it back in its show's list. */
function BringBack({ episodeId, title, onBack }: { episodeId: string; title: string; onBack: () => void }) {
  const data = useData();
  const { toast } = useUi();
  const [writing, setWriting] = useState(false);
  return (
    <button
      type="button"
      className="button library-add"
      aria-label={`Bring back ${title}`}
      disabled={writing}
      onClick={() => {
        setWriting(true);
        data.bringBack(episodeId).then(
          () => {
            onBack();
            toast(`“${title}” is back in the list.`);
          },
          () => setWriting(false), // Already shown; the row stays.
        );
      }}
    >
      Bring back
    </button>
  );
}

/**
 * Dismiss asks nothing more than this (Undo covers a slip, #4426). Escape and Cancel close it with no change. While the
 * write runs, Dismiss is disabled and the sheet stays open. The show screen moves focus itself when it closes.
 */
function DismissSheet({ row, onDismiss, onCancel }: { row: LibraryRow; onDismiss: () => Promise<void>; onCancel: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const first = useRef<HTMLButtonElement>(null);
  const [writing, setWriting] = useState(false);
  // The show screen puts focus on the row's More, or Bring back, itself; this only catches a close that leaves it on the
  // page body (#6582).
  useRestoreFocus('#following-title');
  useEffect(() => {
    const d = dialog.current;
    if (d && !d.open) d.showModal();
    first.current?.focus();
  }, []);
  return (
    <dialog
      ref={dialog}
      className="sheet"
      aria-labelledby="dismiss-title"
      onCancel={(event) => {
        event.preventDefault();
        if (!writing) onCancel();
      }}
    >
      <h2 id="dismiss-title" className="remove-sheet-title">
        {row.episode.title}
      </h2>
      <p className="muted">It leaves this list and the new count. Nothing is deleted.</p>
      <div className="remove-sheet-actions">
        <button
          ref={first}
          type="button"
          className="button button-primary"
          disabled={writing}
          onClick={() => {
            setWriting(true);
            void onDismiss();
          }}
        >
          Dismiss
        </button>
        <button type="button" className="button" disabled={writing} onClick={onCancel}>
          Cancel
        </button>
      </div>
    </dialog>
  );
}

/**
 * One stored episode of a followed show: play it, and, once the store is migrated, Add it to the Library (#4425). The
 * show screen and the Episodes section of a Following search draw it alike; `kicker` is the show's title in the latter.
 * It has no current-episode state, as the show screen's rows never had. On a friend's screen `friend` carries their
 * Margins on the episode, one of which sits under the row and plays it too (#6546).
 */
function FeedEpisodeRow({
  row,
  onPlay,
  kicker,
  onMore,
  moreRef,
  trailing,
  friend,
}: {
  row: LibraryRow;
  onPlay: () => void;
  kicker?: string;
  /** The ⋯ that opens Dismiss (#4426), on a show screen row not in the Library. */
  onMore?: () => void;
  moreRef?: (el: HTMLButtonElement | null) => void;
  /** Drawn instead of Add (the Dismissed episodes list's Bring back). */
  trailing?: ReactNode;
  friend?: { name: string; margins: Margin[]; shown: Margin | undefined };
}) {
  const data = useData();
  const unheard = friend && row.state === 'new' ? personMarginsLine(friend.margins) : undefined;
  const margin = friend?.shown;
  const words = margin && rowWords(margin);
  return (
    <li className={data.migrated || margin ? 'show-episode' : undefined}>
      <button type="button" className="row episode-row" onClick={onPlay}>
        <span className="row-play" aria-hidden="true">
          <PlayIcon size={20} />
        </span>
        <span className="row-main">
          {kicker && <span className="row-kicker">{kicker}</span>}
          <span className="row-title">{row.episode.title}</span>
          <span className="row-meta">
            {/* "2 new Margins" takes the place of "New" only: Resume at and Played stay (#6546). */}
            {unheard?.isNew ? <span className="tag tag-outline">{unheard.text}</span> : <StateTag row={row} />}
            {[shortDate(row.episode.publishedAt), minutes(row.episode.durationSeconds)].filter(Boolean).join(', ')}
          </span>
        </span>
      </button>
      {trailing ?? (data.migrated && <LibraryControl episodeId={row.episode.id} title={row.episode.title} />)}
      {onMore && (
        <button type="button" className="icon-button" aria-label={`More for ${row.episode.title}`} aria-haspopup="dialog" ref={moreRef} onClick={onMore}>
          <MoreIcon />
        </button>
      )}
      {friend && words && (
        <button
          type="button"
          className="person-margin"
          onClick={onPlay}
          aria-label={`Play ${row.episode.title}. ${friend.name}’s Margin: ${words.words ? `“${words.words}”` : words.voiceLine}`}
        >
          <span>{words.words ?? words.voiceLine}</span>
        </button>
      )}
    </li>
  );
}

/** The show screen's Add, or the words "In Library" once the episode is in (#4425). Only drawn once the store is migrated. */
function LibraryControl({ episodeId, title }: { episodeId: string; title: string }) {
  const data = useData();
  const { toast } = useUi();
  const [writing, setWriting] = useState(false);
  if (inLibrary(episodeId, data.library)) return <span className="library-state muted">In Library</span>;
  return (
    <button
      type="button"
      className="button library-add"
      aria-label={`Add ${title} to your Library`}
      disabled={writing}
      onClick={() => {
        setWriting(true);
        data.addToLibrary(episodeId).then(
          () => toast(`Added “${title}” to your Library.`),
          () => setWriting(false), // Already shown, and the button goes back to Add.
        );
      }}
    >
      Add
    </button>
  );
}

/** The suggested shows on the empty Following screen (#3610), with the way a failed follow is told. */
function QuickAdd() {
  const data = useData();
  // The empty screen is replaced by the list of shows, taking the tapped button with it, so focus goes to the heading.
  const { busy, problem, setProblem, followFeed } = useFollowFeed(() => document.getElementById('following-title')?.focus());
  return (
    // One box, so the floating problem takes no gap of the screen's own.
    <div className="quick-add">
      {problem && (
        <FloatingProblem
          problem={problem}
          onClose={() => {
            setProblem(undefined);
            document.getElementById('following-title')?.focus();
          }}
        />
      )}
      <SuggestedShows busy={busy} followedFeedUrls={followedShows(data.shows).map((s) => s.feedUrl)} onFollow={(feedUrl) => void followFeed(feedUrl)} />
    </div>
  );
}

const loadFollowSheet = () => import('./FollowSheet.tsx');

/**
 * The Follow sheet's contents load when it opens, outside the offline shell (#6248): searching and following both need
 * the network. The sheet itself opens at once, from the shell, so Escape and Close work while the contents load; before,
 * nothing was drawn until they arrived, and an Escape in that time was lost and the sheet then opened anyway (the hosted
 * focus-return failure on #6263). Offline it says so, and the next open tries again.
 */
function FollowSheetOnDemand(props: { onClose: () => void; onPlay: () => void; initialQuery?: string }) {
  const sheet = useOnDemand(loadFollowSheet);
  return (
    <FollowSheetFrame onClose={props.onClose} loading={sheet.status === 'loading'}>
      {sheet.status === 'ready' && <sheet.module.FollowSheetBody {...props} />}
      {sheet.status === 'failed' && <ProblemLine problem={MESSAGES.offline} />}
    </FollowSheetFrame>
  );
}

/** The sheet's one dialog, heading and Close, from the tap until it closes, whatever its contents are doing. */
function FollowSheetFrame({ onClose, loading, children }: { onClose: () => void; loading: boolean; children: ReactNode }) {
  const dialog = useRef<HTMLDialogElement>(null);
  useRestoreFocus('#following-title');
  useEffect(() => {
    const d = dialog.current;
    if (d && !d.open) d.showModal();
  }, []);
  return (
    <dialog ref={dialog} className="sheet sheet-top" aria-labelledby="follow-title" aria-busy={loading} onCancel={onClose}>
      <header className="sheet-header">
        <h2 id="follow-title">Find a show or episode</h2>
        <button type="button" className="icon-button" aria-label="Close" onClick={onClose}>
          <CloseIcon />
        </button>
      </header>
      {children}
    </dialog>
  );
}
