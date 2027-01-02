import { useEffect, useMemo, useRef, useState } from 'react';
import { formatClock } from '../../shared/clock.ts';
import type { Margin } from '../../shared/model.ts';
import { useData } from '../data.tsx';
import { ChevronIcon, StarIcon } from '../icons.tsx';
import { shortDate } from '../format.ts';
import { useMarginFilePicker, type OpenFile, type OpenShareLink } from '../import.tsx';
import { parseShareLink } from '../logic/share-link.ts';
import { marginGroups, marginMatches, newestMarginId, startsCollapsed } from '../logic/library.ts';
import { personIds, showLine, showSearchTexts } from '../logic/person-show.ts';
import { threadedRows } from '../logic/margin-threads.ts';
import { plainError } from '../logic/messages.ts';
import { AFTER_OTHERS_WORDS, copyLength, firesByItself, marginClock, playsAfterOthers } from '../logic/margin-autoplay.ts';
import { parentOf, resumeReplying, stopReplying } from '../logic/reply-choice.ts';
import { replyMarginName, replyTo, rowLine, STOP_REPLYING } from '../logic/reply-words.ts';
import { canStar, isStarred, shownStar, starTapWrites } from '../logic/star.ts';
import { NotSavedError } from '../logic/storage.ts';
import { groupCountLine, marginsMatchLine, noMatchLine, SEARCH_LABELS } from '../logic/search-words.ts';
import { usePlayer } from '../player.tsx';
import { linkHome } from '../services.ts';
import { SearchField, SearchStatus, useMarginFolds, useTabSearch } from '../search.tsx';
import { useUi } from '../ui.tsx';
import { VoiceButton } from '../voice.tsx';

export function Margins({ onPlay, onOpenFile, onOpenLink }: { onPlay: () => void; onOpenFile: OpenFile; onOpenLink: OpenShareLink }) {
  const data = useData();
  const picker = useMarginFilePicker(onOpenFile);
  const [linkOpen, setLinkOpen] = useState(false);
  const [linkText, setLinkText] = useState('');
  const [opening, setOpening] = useState(false);
  const groups = useMemo(() => marginGroups(data.margins, data.episodes), [data.margins, data.episodes]);
  // The listener's own taps on a group's title; a group never tapped follows `startsCollapsed`. Taps made while a search is on
  // are kept apart, so clearing the search brings back the folding it found. Both live above the tabs (#4427).
  const { toggled, setToggled, searchToggled, setSearchToggled } = useMarginFolds();
  const { query, setQuery } = useTabSearch('margins');
  const searching = query.trim() !== '';
  const newestId = newestMarginId(data.margins);
  const persons = useMemo(() => personIds(data.shows, data.margins), [data.shows, data.margins]);
  const showOf = (showId: string | undefined) => data.shows.find((s) => s.id === showId);
  const found = useMemo(
    () =>
      marginMatches(query, groups, (showId, episode) => {
        const show = data.shows.find((s) => s.id === showId);
        // A show matches on its title only, as before; a friend on their name and the real show too (#6546).
        return show && persons.has(show.id) ? showSearchTexts(show, episode, persons) : show?.title;
      }),
    [query, groups, data.shows, persons],
  );
  // A query ends when the last Margin goes, so Margins that come back aren't hidden by an old one.
  useEffect(() => {
    if (data.ready && groups.length === 0 && query.trim() !== '') setQuery('');
  }, [data.ready, groups.length, query, setQuery]);
  const shownMargins = found.reduce((n, match) => n + match.margins.length, 0);

  return (
    <div className="screen">
      <header className="screen-header">
        <h1 id="margins-title" tabIndex={-1}>
          Margins
        </h1>
        <div className="header-actions">
          <button type="button" className="button" onClick={picker.choose}>
            Open a Margin file
          </button>
          <button type="button" className="button" aria-expanded={linkOpen} aria-controls="open-link" onClick={() => setLinkOpen((open) => !open)}>
            Open a link
          </button>
        </div>
        {picker.input}
      </header>
      {linkOpen && (
        <form
          id="open-link"
          className="open-link"
          onSubmit={(event) => {
            event.preventDefault();
            setOpening(true);
            void onOpenLink(parseShareLink(linkText, linkHome())).finally(() => {
              setOpening(false);
              setLinkText('');
              setLinkOpen(false);
            });
          }}
        >
          <label htmlFor="share-link-text">A friend’s Spoken Margins link</label>
          <div className="open-link-row">
            <input
              id="share-link-text"
              type="text"
              inputMode="url"
              autoComplete="off"
              spellCheck={false}
              placeholder="https://…/l/…"
              value={linkText}
              onChange={(event) => setLinkText(event.target.value)}
            />
            <button type="submit" className="button button-primary" disabled={opening || !linkText.trim()}>
              {opening ? 'Opening…' : 'Open'}
            </button>
          </div>
        </form>
      )}
      {groups.length > 0 && <SearchField label={SEARCH_LABELS.margins} value={query} onChange={setQuery} />}
      {groups.length > 0 && (
        <SearchStatus query={query} matchLine={found.length > 0 ? marginsMatchLine(shownMargins, found.length) : undefined} noMatchLine={noMatchLine('margins', query)} />
      )}
      {data.ready && groups.length === 0 ? (
        <div className="empty">
          <p>Margins you write or record while listening appear here, the newest at the top. Tap one to hear its moment.</p>
          <p>A friend’s Margins arrive as a file ending in .spokenmargins. Open it here, or drop it on this page.</p>
        </div>
      ) : (
        found.map(({ group, margins: shown }, shownIndex) => {
          // While searching, every group shown starts open, whatever its folded state was; its own search-time taps win.
          const collapsed = searching ? searchToggled[group.episodeId] ?? false : toggled[group.episodeId] ?? startsCollapsed(shownIndex, groups.length);
          const listId = `margin-list-${group.episodeId.replace(/[^A-Za-z0-9_-]/g, '_')}`;
          const count = groupCountLine(shown.length, group.margins.length);
          return (
            // Not labelled regions: one landmark per episode would bury the four tabs in a long list.
            // Headings are the way through. The newest Margin carries its own "Newest" tag, so the group
            // doesn't repeat it. A group's title is a button that folds its Margins away, with their count (#4423).
            <section key={group.episodeId} className="margin-group">
              <h2 className="margin-group-header">
                <button
                  type="button"
                  className="margin-group-toggle"
                  aria-expanded={!collapsed}
                  aria-controls={listId}
                  onClick={() => (searching ? setSearchToggled : setToggled)((current) => ({ ...current, [group.episodeId]: !collapsed }))}
                >
                  <span className="margin-group-title">
                    <span className="row-kicker">{showLine(showOf(group.episode?.showId), group.episode, persons) ?? 'Unfollowed show'}</span>
                    <span className="group-title">{group.episode?.title ?? 'An episode no longer in your Library'}</span>
                    <span className="row-meta">{count}</span>
                  </span>
                  <span className={`margin-group-chevron${collapsed ? '' : ' is-open'}`} aria-hidden="true">
                    <ChevronIcon />
                  </span>
                </button>
              </h2>
              <ol id={listId} className="margin-list" hidden={collapsed}>
                {threadedRows(shown, data.margins).map(({ margin, indented, line }) => (
                  <MarginRow key={margin.id} margin={margin} parent={parentOf(margin, data.margins)} newest={margin.id === newestId} onPlay={onPlay} indented={indented} threadLine={line} />
                ))}
              </ol>
            </section>
          );
        })
      )}
    </div>
  );
}

/**
 * One Margin in a list. The listener's own Margins that are, or were, replies say whom they answer, with a button that
 * stops the reply and puts it back (#4107, B5). A friend's row gets a "Reply" button when the list passes `onReply`
 * (Now Playing's does; the Margins tab stays a list to play from). `parent` is the Margin a reply answers, found by the
 * caller among all the Margins. The listener's own Margins end with a star: "Star for sharing", which Share starts ticked
 * (#4172). It is the last control, after the Reply buttons. On the Margins screen a reply sits under the Margin it answers
 * (`indented`), and a friend's reply says which on a first line (`threadLine`, #4174).
 */
export function MarginRow({
  margin,
  newest,
  onPlay,
  compact,
  parent,
  onReply,
  replyDisabled,
  indented,
  threadLine,
  playing = false,
}: {
  margin: Margin;
  /** The Margin sounding now, on Now's list (#6682): the row takes the playing fill, colour only, and says "Playing". */
  playing?: boolean;
  newest?: boolean;
  onPlay?: () => void;
  compact?: boolean;
  parent?: Margin;
  onReply?: (friend: Margin) => void;
  /** A composer is open: a second reply can't begin, and a saved reply can't change under the composer's own copy of it, until it closes. */
  replyDisabled?: boolean;
  /** The Margins screen lists this reply under the Margin it answers. */
  indented?: boolean;
  /** A friend's reply on the Margins screen: "Reply to your Margin at 12:34", or that this browser can't find it. Shown first. */
  threadLine?: string;
}) {
  const player = usePlayer();
  const data = useData();
  const { toast } = useUi();
  // The copy's length as the player knows it for this episode, else as the episode says (one rule: playsAfterOthers).
  const length =
    player.episode?.id === margin.episodeId ? copyLength(player.measuredDuration, player.time) : undefined;
  const afterOthers = playsAfterOthers(margin, length);
  const label = margin.text ? margin.text : `Voice Margin, ${formatClock(margin.voice?.durationSeconds ?? 0)} long`;
  const replyLine = margin.author === undefined ? rowLine(margin, parent && playsAfterOthers(parent, length) ? { author: parent.author } : parent) : undefined;
  // The visible row says more than the label used to: keep the tag, author, date and reply line in the spoken name.
  const [starPending, setStarPending] = useState<boolean>();
  const starWrites = useRef(0);
  const starred = shownStar(starPending, isStarred(margin));
  const details = [playing ? 'Playing' : '', newest ? 'Newest' : '', margin.author ?? '', starred ? 'Starred' : '', compact ? '' : shortDate(margin.createdAt), replyLine ?? ''].filter(Boolean).join(', ');
  // "Stop replying" and "Reply to Cole" are one button: it needs the Margin it answers, or answered, to be on the episode.
  const stoppable = replyLine !== undefined && parent !== undefined;
  const replying = margin.replyToId !== undefined;
  const replyable = onReply !== undefined && firesByItself(margin);
  // The second Reply is only for a Margin too long to see whole on one screen (Cole, 2026-12-04, #5801): its words
  // taller than half the window.
  const wordsRef = useRef<HTMLButtonElement>(null);
  const long = useTallerThan(wordsRef, 0.5, replyable);
  const change = async () => {
    try {
      await data.addMargin(replying ? stopReplying(margin) : resumeReplying(margin));
    } catch (error) {
      // A storage failure has already said what wasn't saved.
      if (!(error instanceof NotSavedError)) toast(`The reply wasn’t updated: ${plainError(error)}`, 'problem');
    }
  };
  // The star flips at once and is held here until the stored Margin agrees; a failed write flips it back, and the write
  // has already said what wasn't saved. A double tap is two writes in order, and it ends where it began.
  const flipStar = async () => {
    const next = starTapWrites(starPending, isStarred(margin));
    setStarPending(next);
    starWrites.current += 1;
    try {
      await data.setStarred(margin.id, next);
    } catch (error) {
      if (!(error instanceof NotSavedError)) toast(`The star wasn’t kept: ${plainError(error)}`, 'problem');
    } finally {
      starWrites.current -= 1;
      if (starWrites.current === 0) setStarPending(undefined);
    }
  };
  return (
    <li className={`margin${newest ? ' is-newest' : ''}${indented ? ' is-reply' : ''}${playing ? ' is-playing' : ''}`}>
      <button
        ref={wordsRef}
        type="button"
        className="margin-open"
        aria-label={`${threadLine ? `${threadLine}. ` : ''}${afterOthers ? AFTER_OTHERS_WORDS : `Play from ${formatClock(margin.atSeconds)}`}: ${label}${details ? `. ${details}` : ''}`}
        onClick={() => {
          // One with no time in this copy opens the episode where the listener left it; it plays when the episode ends.
          void player.open(margin.episodeId, afterOthers ? {} : { at: margin.atSeconds });
          onPlay?.();
        }}
      >
        <span className="margin-body">
          {threadLine !== undefined && <span className="row-meta reply-meta">{threadLine}</span>}
          {margin.text ? <span className="margin-text">{margin.text}</span> : <span className="margin-text margin-voice-label">Voice Margin, {formatClock(margin.voice?.durationSeconds ?? 0)}</span>}
          {!compact && (
            <span className="row-meta">
              {newest && <span className="tag tag-orange">Newest</span>}
              {starred && <span className="tag tag-quiet">Starred</span>}
              {margin.author ? `${margin.author}, ` : ''}
              {shortDate(margin.createdAt)}
            </span>
          )}
          {replyLine !== undefined && <span className="row-meta reply-meta">{replyLine}</span>}
        </span>
      </button>
      {/* The moment and the row's controls share a line above the words, so the words get the card's whole width
          (Cole, 2026-12-04, #5801). The words' button comes first in the reading order, as before. */}
      <span className="margin-time" aria-hidden="true">
        {marginClock(margin, length)}
      </span>
      <span className="margin-controls">
        {margin.voice && <VoiceButton voice={margin.voice} />}
        {stoppable && (
          <button type="button" className="margin-reply" disabled={replyDisabled} onClick={() => void change()}>
            {replying ? STOP_REPLYING : replyTo(parent.author)}
          </button>
        )}
        {replyable && (
          <button type="button" className="margin-reply" aria-label={replyMarginName(afterOthers ? { author: margin.author, atSeconds: Number.NaN } : margin)} disabled={replyDisabled} onClick={() => onReply(margin)}>
            Reply
          </button>
        )}
        {canStar(margin) && (
          <button type="button" className="icon-button margin-star" aria-label="Star for sharing" aria-pressed={starred} onClick={() => void flipStar()}>
            <StarIcon filled={starred} />
          </button>
        )}
      </span>
      {/* A second Reply where a long Margin ends, for a thumb that has just read it. The same control as the one above,
          so a screen reader and the keyboard meet it once (the one above). */}
      {replyable && long && (
        <span className="margin-foot">
          <button type="button" className="margin-reply" aria-hidden="true" tabIndex={-1} disabled={replyDisabled} onClick={() => onReply(margin)} data-testid="margin-reply-below">
            Reply
          </button>
        </span>
      )}
    </li>
  );
}

/** Whether the element is taller than `share` of the window, kept current as either changes size. Off: always false. */
function useTallerThan(ref: { current: HTMLElement | null }, share: number, on: boolean): boolean {
  const [taller, setTaller] = useState(false);
  useEffect(() => {
    const el = ref.current;
    if (!on || !el) return;
    const check = () => setTaller(el.getBoundingClientRect().height > window.innerHeight * share);
    check();
    window.addEventListener('resize', check);
    const observer = typeof ResizeObserver === 'undefined' ? undefined : new ResizeObserver(check);
    observer?.observe(el);
    return () => {
      window.removeEventListener('resize', check);
      observer?.disconnect();
    };
  }, [ref, share, on]);
  return on && taller;
}
