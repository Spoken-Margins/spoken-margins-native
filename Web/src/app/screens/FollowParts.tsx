// The pieces of the Following tab that both the tab and its Follow sheet draw: a show's artwork, following a feed, the
// line that says a follow failed, and the suggested shows. They live apart from FollowSheet.tsx so the sheet, which
// needs the network for everything it does, can load on demand outside the offline shell (#6248).
import { useCallback, useState } from 'react';
import type { Show } from '../../shared/model.ts';
import { useData } from '../data.tsx';
import { CloseIcon } from '../icons.tsx';
import { newestFirst } from '../logic/library.ts';
import { plainError } from '../logic/messages.ts';
import { suggestionsToShow } from '../logic/suggestions.ts';
import { services } from '../services.ts';
import { useClearSearches } from '../search.tsx';
import { useRelay, useUi } from '../ui.tsx';

export function Artwork({ show, friend }: { show: Pick<Show, 'title' | 'artworkUrl'>; friend?: string }) {
  const [broken, setBroken] = useState(false);
  // A friend (#6546): their initial in a round plum picture. Shows stay square and green, so shape tells them apart too.
  if (friend) {
    return (
      <span className="artwork artwork-letter person-face" aria-hidden="true">
        {friend}
      </span>
    );
  }
  if (!show.artworkUrl || broken) {
    return (
      <span className="artwork artwork-letter" aria-hidden="true">
        {show.title.trim().charAt(0).toUpperCase() || '?'}
      </span>
    );
  }
  return <img className="artwork" src={show.artworkUrl} alt="" loading="lazy" onError={() => setBroken(true)} />;
}

/**
 * Reads a feed and follows it (the Follow sheet's address, a search result, a suggested show). A feed the browser
 * can't read asks once for the server, through `useRelay`. `onFollowed` runs after the show is in the Library.
 */
export function useFollowFeed(onFollowed?: () => void) {
  const data = useData();
  const relay = useRelay();
  const { toast } = useUi();
  const clearSearches = useClearSearches();
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string>();

  const followFeed = useCallback(
    async (feedUrl: string) => {
      setBusy(true);
      setProblem(undefined);
      try {
        const read = await relay((relayAllowed) => services.sources.readFeed(feedUrl, { relayAllowed }), { link: feedUrl });
        // Just read, so the next automatic refresh leaves it for 30 minutes.
        await data.follow({ ...read.show, refreshedAt: new Date().toISOString() }, newestFirst(read.episodes));
        toast(`Following ${read.show.title}. Open it to pick episodes for your Library.`);
        // A followed show must not sit behind a search kept from before. Not through `onFollowed`, which also runs on Close.
        clearSearches();
        onFollowed?.();
      } catch (error) {
        setProblem(plainError(error));
      } finally {
        setBusy(false);
      }
    },
    [data, relay, toast, onFollowed, clearSearches],
  );
  return { busy, problem, setProblem, followFeed };
}

export function ProblemLine({ problem }: { problem: string }) {
  return (
    <p className="problem" role="alert">
      <span className="toast-mark" aria-hidden="true">!</span>
      {problem}
    </p>
  );
}

/**
 * A failure that comes some time after the tap that asked: it floats over what is below it, with a way to put it away, so
 * it pushes no button (#7203). Draw it where it should show; it takes no room there.
 */
export function FloatingProblem({ problem, onClose }: { problem: string; onClose: () => void }) {
  return (
    <div className="floating-problem">
      <div>
        <ProblemLine problem={problem} />
        <button type="button" className="toast-close" aria-label="Dismiss this message" onClick={onClose}>
          <CloseIcon />
        </button>
      </div>
    </div>
  );
}

/**
 * A short hand-picked list, one tap each (#3610). It draws letters, never artwork, and touches no feed until a tap,
 * so showing it contacts no publisher. Substack feeds can't be read by a browser directly, so the first tap
 * usually asks once about our server; the line says so before the listener taps. The button says Add, not Follow,
 * so it never shares a name with the sheet's own Follow button.
 */
export function SuggestedShows({
  busy,
  followedFeedUrls,
  onFollow,
  inSheet = false,
}: {
  busy: boolean;
  followedFeedUrls: string[];
  onFollow: (feedUrl: string) => void;
  /** In the sheet the heading sits under the sheet's own h2. */
  inSheet?: boolean;
}) {
  const shows = suggestionsToShow(followedFeedUrls);
  if (shows.length === 0) return null;
  return (
    <section className="suggested" aria-labelledby="suggested-title">
      {inSheet ? <h3 id="suggested-title">Or start with one of these</h3> : <h2 id="suggested-title">Or start with one of these</h2>}
      <ul className="rows" aria-label="Suggested shows">
        {shows.map((show) => (
          <li key={show.feedUrl} className="row show-row">
            <span className="row-open">
              <span className="artwork artwork-letter" aria-hidden="true">
                {show.title.trim().charAt(0).toUpperCase()}
              </span>
              <span className="row-main">
                <span className="row-title">{show.title}</span>
                <span className="row-meta">{show.about}</span>
              </span>
            </span>
            <button type="button" className="button" disabled={busy} aria-label={`Add ${show.title}`} onClick={() => onFollow(show.feedUrl)}>
              Add
            </button>
          </li>
        ))}
      </ul>
      <p className="muted">
        These shows’ feeds can’t be read straight from a browser, so your first tap may ask to use our server. It keeps no record of who asked.
      </p>
    </section>
  );
}
