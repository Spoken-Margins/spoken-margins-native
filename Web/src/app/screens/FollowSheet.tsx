// The Follow sheet's contents: search Apple for a show or an episode, or follow a feed by its link (#5510). Everything it
// does needs the network, so it loads when the listener opens the sheet, outside the offline shell (#6248). The sheet
// itself (the dialog, its heading and Close) is Following.tsx's FollowSheetFrame, which is open from the tap, so Escape
// and Close work while this part is still loading, and says so when it can't load.
import { useCallback, useEffect, useRef, useState, type CSSProperties, type FormEvent } from 'react';
import { useData } from '../data.tsx';
import { minutes, shortDate } from '../format.ts';
import { PlayIcon } from '../icons.tsx';
import { followedShows } from '../logic/follow-state.ts';
import { plainError } from '../logic/messages.ts';
import { searchEpisodeOpen, searchSections, type SearchSectionKey } from '../logic/search-results.ts';
import type { EpisodeHit, ShowsAndEpisodes } from '../ports.ts';
import { normalizeFeedUrl } from '../logic/suggestions.ts';
import { KeepsRoom } from '../KeepsRoom.tsx';
import { usePlayer } from '../player.tsx';
import { services } from '../services.ts';
import { Artwork, FloatingProblem, SuggestedShows, useFollowFeed } from './FollowParts.tsx';

function looksLikeUrl(text: string): boolean {
  return /^https?:\/\//i.test(text) || /^[\w-]+(\.[\w-]+)+\/?\S*$/.test(text);
}

/** Everything under the sheet's heading. It draws inside FollowSheetFrame's open dialog. */
export function FollowSheetBody({ onClose, onPlay, initialQuery }: { onClose: () => void; onPlay: () => void; initialQuery?: string }) {
  const data = useData();
  const player = usePlayer();
  const [query, setQuery] = useState(initialQuery ?? '');
  const [results, setResults] = useState<ShowsAndEpisodes>();
  const [expanded, setExpanded] = useState<ReadonlySet<SearchSectionKey>>(new Set());
  // Bumped by every answer, so a new Search draws fresh rows (and their rise) rather than reusing the last ones.
  const [answer, setAnswer] = useState(0);
  const [searching, setSearching] = useState(false);
  const { busy: following, problem, setProblem, followFeed } = useFollowFeed(onClose);
  const busy = following || searching;
  const submitRef = useRef<HTMLButtonElement>(null);
  const headings = useRef(new Map<SearchSectionKey, HTMLHeadingElement>());
  const [focusSection, setFocusSection] = useState<SearchSectionKey>();
  useEffect(() => {
    if (!focusSection) return;
    headings.current.get(focusSection)?.focus({ preventScroll: true });
    setFocusSection(undefined);
  }, [focusSection]);

  /** The name search: what Search does, and what runs by itself when the sheet is given a name to look for. */
  const runSearch = useCallback(
    async (text: string) => {
      setSearching(true);
      setProblem(undefined);
      try {
        const found = await services.sources.searchShowsAndEpisodes(text);
        setResults(found);
        setExpanded(new Set());
        setAnswer((n) => n + 1);
        if (found.shows.length + found.episodes.length === 0) setProblem(`Nothing found for “${text}”. Try fewer words, or paste the show’s feed link.`);
      } catch (error) {
        setProblem(plainError(error));
      } finally {
        setSearching(false);
      }
    },
    [setProblem],
  );

  // Given a name, look for it at once. An address is only filled in: following stays a tap.
  const started = useRef(false);
  useEffect(() => {
    if (started.current) return;
    started.current = true;
    const text = initialQuery?.trim();
    if (text && !looksLikeUrl(text)) void runSearch(text);
  }, [initialQuery, runSearch]);

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    const text = query.trim();
    if (!text) return;
    if (looksLikeUrl(text)) {
      await followFeed(/^https?:\/\//i.test(text) ? text : `https://${text}`);
      return;
    }
    await runSearch(text);
  };

  /**
   * Plays an episode result (#5510). The mirror is written before `open`, and nothing is awaited ahead of it, so
   * `play()` keeps Safari's tap gesture. The show is stored unfollowed: it stays out of Following until followed.
   */
  const playHit = (hit: EpisodeHit) => {
    const plan = searchEpisodeOpen(data.shows, data.episodes, hit, new Date().toISOString());
    if (plan.episode) void data.storeSearchEpisode(plan.show, plan.episode);
    void player.open(plan.openId, plan.episode ? { episode: plan.episode } : {});
    onClose();
    onPlay();
  };

  // Only followed shows carry the tag: an unfollowed one offers Follow again (#4426, #646).
  const followedList = followedShows(data.shows);
  const followed = new Set(followedList.map((s) => normalizeFeedUrl(s.feedUrl)));
  const sections = results ? searchSections(results, expanded) : [];
  const found = sections.length > 0;
  // The first 8 rows of an answer rise in, 40 ms apart, in screen order; rows shown by "Show all" don't.
  let risen = 0;
  const rise = (): CSSProperties | undefined => {
    if (risen >= 8) return undefined;
    return { animationDelay: `${40 * risen++}ms` };
  };
  const showAll = (key: SearchSectionKey) => {
    setExpanded((current) => new Set([...current, key]));
    setFocusSection(key);
  };
  return (
    <>
      <form className="follow-form" onSubmit={(event) => void submit(event)}>
        <label htmlFor="follow-query">Name of a show or episode, or a feed link</label>
        <div className="follow-input">
          <input
            id="follow-query"
            type="search"
            inputMode="search"
            autoComplete="off"
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            placeholder="Hard Fork Jensen Huang"
          />
          <button ref={submitRef} type="submit" className="button button-primary" disabled={busy}>
            <KeepsRoom words={['Looking…', 'Follow', 'Search']}>{busy ? 'Looking…' : looksLikeUrl(query.trim()) ? 'Follow' : 'Search'}</KeepsRoom>
          </button>
        </div>
      </form>
      {problem && <FloatingProblem
          problem={problem}
          onClose={() => {
            setProblem(undefined);
            submitRef.current?.focus();
          }}
        />}
      {sections.map((section) => {
        const label = section.key === 'shows' ? 'Shows' : 'Episodes';
        const animate = expanded.size === 0;
        return (
          <section key={`${section.key}-${answer}`} className="search-section">
            <h3
              className="section-heading"
              tabIndex={-1}
              ref={(el) => {
                if (el) headings.current.set(section.key, el);
                else headings.current.delete(section.key);
              }}
            >
              {label}
            </h3>
            <ul className="rows" aria-label={section.key === 'shows' ? 'Shows that match' : 'Episodes that match'}>
              {section.key === 'shows'
                ? section.rows.map((show) => {
                    const style = animate ? rise() : undefined;
                    return (
                    <li key={show.feedUrl} className={style ? 'row show-row search-rise' : 'row show-row'} style={style}>
                      <span className="row-open">
                        <Artwork show={show} />
                        <span className="row-main">
                          <span className="row-title">{show.title}</span>
                          {show.author && <span className="row-meta">{show.author}</span>}
                        </span>
                      </span>
                      {followed.has(normalizeFeedUrl(show.feedUrl)) ? (
                        <span className="tag tag-quiet">Following</span>
                      ) : (
                        <button type="button" className="button" disabled={busy} onClick={() => void followFeed(show.feedUrl)}>
                          Follow
                        </button>
                      )}
                    </li>
                    );
                  })
                : section.rows.map((hit) => <EpisodeHitRow key={hit.trackId} hit={hit} disabled={busy} style={animate ? rise() : undefined} onPlay={() => playHit(hit)} />)}
              {section.moreCount !== undefined && (
                <li className="search-more-row">
                  <button type="button" className="search-more" aria-expanded="false" onClick={() => showAll(section.key)}>
                    {`Show all ${section.rows.length + section.moreCount} ${section.key === 'shows' ? 'shows' : 'episodes'}`}
                  </button>
                </li>
              )}
            </ul>
          </section>
        );
      })}
      {results?.episodesFailed && found && (
        <p className="muted search-status" role="status">
          Episode search didn’t answer. Tap Search to try again.
        </p>
      )}
      {!found && (
        <SuggestedShows inSheet busy={busy} followedFeedUrls={followedList.map((s) => s.feedUrl)} onFollow={(feedUrl) => void followFeed(feedUrl)} />
      )}
      {/* The app's Follow sheet footer, word for word (#4176): where a paid show's private RSS link comes from. At the foot (#5510). */}
      <p className="muted" data-testid="follow-private-feed-hint">
        Or type a show’s feed link. For a paid show, such as one on Patreon, copy your private RSS link from the creator’s page.
      </p>
    </>
  );
}

/** Typographic apostrophes in a shown title; the stored title stays Apple's. */
function displayTitle(title: string): string {
  return title.replace(/'/g, '’');
}

/** One episode result (#5510): the show's art, its name over the title, date and length, and a play disc. One button. */
function EpisodeHitRow({ hit, disabled, style, onPlay }: { hit: EpisodeHit; disabled: boolean; style?: CSSProperties; onPlay: () => void }) {
  const date = shortDate(hit.publishedAt);
  const length = minutes(hit.durationSeconds);
  const name = ['Play ' + hit.title + ' from ' + hit.showName, date, length].filter(Boolean).join(', ');
  return (
    <li className={style ? 'row show-row search-rise' : 'row show-row'} style={style}>
      <button type="button" className="row-open episode-hit" aria-label={name} data-testid={`search-episode-${hit.trackId}`} disabled={disabled} onClick={onPlay}>
        <Artwork show={{ title: hit.showName, artworkUrl: hit.artworkUrl }} />
        <span className="row-main">
          <span className="row-kicker">{hit.showName}</span>
          <span className="row-title episode-hit-title">{displayTitle(hit.title)}</span>
          {(date || length) && (
            <span className="row-meta">
              {date && <span>{date}</span>}
              {date && length && <span aria-hidden="true">·</span>}
              {length && <span>{length}</span>}
            </span>
          )}
        </span>
        <span className="play-disc" aria-hidden="true">
          <PlayIcon />
        </span>
      </button>
    </li>
  );
}
