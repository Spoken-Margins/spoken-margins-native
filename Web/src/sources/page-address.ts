// What a page's address alone says: an Apple Podcasts episode page's ids, a Substack post page, and whether two addresses
// name one page. Apart from apple.ts and substack.ts, which read those pages and load only when one is read, outside the
// offline shell (app/online-sources.ts, #6873). Both export these again. App code imports them from here.

/** The ids an Apple Podcasts episode page names: the show in the path (`/id1445582279`), the episode in `?i=`. */
export interface AppleEpisodeRef {
  showId: string;
  episodeId: string;
}

const APPLE_HOSTS = new Set(['podcasts.apple.com', 'itunes.apple.com']);
const ID = /^[0-9]{1,19}$/;

/** The show and episode ids of an Apple Podcasts episode page, or undefined for any other address (or a show page with no `?i=`). */
export function appleEpisodeRef(pageUrl: string): AppleEpisodeRef | undefined {
  let url: URL;
  try {
    url = new URL(pageUrl);
  } catch {
    return undefined;
  }
  if (url.protocol !== 'https:' || !APPLE_HOSTS.has(url.hostname.toLowerCase())) return undefined;
  const shows = url.pathname
    .split('/')
    .map((segment) => /^id([0-9]{1,19})$/.exec(segment)?.[1])
    .filter((id): id is string => id !== undefined);
  const episodes = url.searchParams.getAll('i');
  const episodeId = episodes[0];
  // Exactly one show id and one episode id: a page that names two of either is not read as either.
  if (shows.length !== 1 || episodes.length !== 1 || episodeId === undefined || !ID.test(episodeId)) return undefined;
  return { showId: withoutLeadingZeros(shows[0] as string), episodeId: withoutLeadingZeros(episodeId) };
}

/** `0123` and `123` name one Apple id; the lookup's `trackId` is a number, so the ids are compared without padding. */
function withoutLeadingZeros(id: string): string {
  return id.replace(/^0+(?=[0-9])/, '');
}

/** Same scheme, host and path, ignoring host case, trailing slashes, the query and the fragment. */
export function samePage(a: string, b: string): boolean {
  function key(raw: string): string | undefined {
    try {
      const url = new URL(raw);
      return `${url.protocol}//${url.host.toLowerCase()}${url.pathname.replace(/\/+$/, '')}`;
    } catch {
      return undefined;
    }
  }
  const left = key(a);
  return left !== undefined && left === key(b);
}

/** `/p/<slug>`, with an optional trailing slash: Substack's post path on every publication's domain. */
function isPostPath(path: string): boolean {
  const segments = path.split('/');
  if (segments[segments.length - 1] === '') segments.pop();
  return segments.length === 3 && segments[0] === '' && segments[1] === 'p' && (segments[2] as string).length > 0;
}

/**
 * Whether a link is a Substack post page: an https `/p/<slug>` address on any host (publications on their own
 * domain keep Substack's post path), or a `substack.com` or `<name>.substack.com` address with `/p/<slug>` in its
 * path, such as a shared `open.substack.com/pub/<name>/p/<slug>`. A feed (`/feed`) is not a post page. Such a page is
 * read only when the listener taps that post (owner, 2026-10-21).
 */
export function isSubstackPostUrl(raw: string): boolean {
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return false;
  }
  if (url.protocol !== 'https:' || !url.hostname) return false;
  const host = url.hostname.toLowerCase();
  const onSubstack = host === 'substack.com' || host.endsWith('.substack.com');
  return isPostPath(url.pathname) || (onSubstack && /\/p\/[^/]/.test(url.pathname));
}
