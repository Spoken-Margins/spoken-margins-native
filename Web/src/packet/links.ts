// Which links may travel in a packet: a port of the app's ShareableLinkPolicy
// (Packages/SessionKit/Sources/SessionKit/ShareableLinkPolicy.swift). A link that could hold an access secret
// (a private feed host, a "premium" path, a token-like query or fragment) is left out of the packet.
// The reasons for each rule are in the Swift file. Both are tested on Contracts/fixtures/link-policy/shareable-links.json.

const PRIVATE_HOST_SUFFIXES = [
  'patreon.com', 'patreonusercontent.com', 'supercast.com', 'supercast.tech', 'supportingcast.fm', 'memberful.com',
  'memberfulcontent.com', 'subscribers.transistor.fm', 'subscribe.transistor.fm',
];
const PUBLIC_HEX_IDENTIFIER_FEED_HOSTS = ['rss.amperwave.net'];
const PRIVATE_PATH_MARKERS = new Set([
  'private', 'premium', 'paid', 'subscriber', 'subscribers', 'member', 'members', 'patron', 'patrons', 'supporter',
  'supporters',
]);
const CREDENTIAL_QUERY_FRAGMENTS = [
  'token', 'auth', 'key', 'secret', 'sig', 'hash', 'pass', 'pwd', 'session', 'credential', 'jwt', 'expire', 'policy',
  'hmac', 'access',
];
// Ordinary words that hold a fragment above (`monkey` holds `key`), excused only as a whole part of a name.
const ORDINARY_NAME_WORDS = new Set([
  'keyword', 'keywords', 'keyboard', 'keyboards', 'keynote', 'keynotes', 'keyframe', 'keyframes',
  'monkey', 'monkeys', 'turkey', 'donkey', 'hockey', 'jockey', 'whiskey',
  'author', 'authors', 'passage', 'passages', 'passenger', 'passengers', 'compass', 'passion',
  'hashtag', 'hashtags', 'design', 'designs', 'designer', 'designers', 'insight', 'insights', 'signal', 'signals',
  'accessibility', 'accessory', 'accessories',
]);
// File services whose share link carries an id or a key by design, by host, first path segment and parameter.
const PUBLIC_SHARE_PARAMETERS: ReadonlyArray<{ hosts: string[]; firstSegments: string[]; names: string[] }> = [
  { hosts: ['dropbox.com', 'www.dropbox.com', 'dl.dropboxusercontent.com'], firstSegments: ['scl'], names: ['rlkey'] },
  {
    hosts: ['drive.google.com', 'docs.google.com', 'drive.usercontent.google.com'],
    firstSegments: ['uc', 'open', 'download', 'file'], names: ['id', 'resourcekey'],
  },
  { hosts: ['f000', 'f001', 'f002', 'f003', 'f004', 'f005'].map((n) => `${n}.backblazeb2.com`), firstSegments: ['b2api'], names: ['fileid'] },
  { hosts: ['open.spotify.com'], firstSegments: ['episode', 'show'], names: ['si'] },
];

function decodedOnce(value: string): string {
  const input = new TextEncoder().encode(value);
  const out: number[] = [];
  const hexValue = (byte: number): number | null => {
    if (byte >= 0x30 && byte <= 0x39) return byte - 0x30;
    if (byte >= 0x61 && byte <= 0x66) return byte - 0x61 + 10;
    if (byte >= 0x41 && byte <= 0x46) return byte - 0x41 + 10;
    return null;
  };
  for (let i = 0; i < input.length; ) {
    const high = input[i] === 0x25 && i + 2 < input.length ? hexValue(input[i + 1]) : null;
    const low = high !== null ? hexValue(input[i + 2]) : null;
    if (high !== null && low !== null) {
      out.push((high << 4) | low);
      i += 3;
    } else {
      out.push(input[i]);
      i += 1;
    }
  }
  return new TextDecoder().decode(new Uint8Array(out));
}

function fullyDecoded(value: string): string {
  let current = value;
  for (let i = 0; i < 3; i += 1) {
    const next = decodedOnce(current);
    if (next === current) break;
    current = next;
  }
  return current;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function looksLikeSecret(value: string, allowsWordSlug = false): boolean {
  const trimmed = value.replace(/%/g, '').replace(/^=+|=+$/g, '');
  if ([...trimmed].length < 32 || UUID.test(trimmed)) return false;
  if (!/^[A-Za-z0-9_-]+$/.test(trimmed)) return false;
  if (allowsWordSlug && isWordSlug(trimmed)) return false;
  return /[A-Za-z]/.test(trimmed) && /[0-9]/.test(trimmed);
}

// An article's address words in a path segment, such as `analyzing-sb-27-keeping-human-control` (#6277): three or
// more parts split by `-` or `_`, each all letters, all digits or an episode label (`ep01`, #6555), or two such parts
// with no long number. The same rule as ShareableLinkPolicy.swift's isWordSlug; query values and anchors don't get it.
// Two parts need letters that read as words (not `QzKxPmWn…_20261201`); one part must be camel-case words ending in a
// numbered label (`ConversationsWithGrandmaEpisode12`).
function isWordSlug(value: string): boolean {
  const parts = value.split(/[-_]/).filter((part) => part.length > 0);
  if (parts.length === 1) return isCamelCaseLabel(parts[0]!);
  if (parts.length < 2) return false;
  if (parts.length === 2 && parts.some((part) => /^[0-9]{15,}$/.test(part) || (/^[A-Za-z]+$/.test(part) && !camelCaseWords(part)))) return false;
  return parts.every((part) => /^[A-Za-z]+$/.test(part) || /^[0-9]+$/.test(part) || NUMBERED_LABEL.test(part) || isCamelCaseLabel(part));
}
/** Words of two or more letters, a capital only at a word's start, each with a vowel (`y` counts); else undefined. */
function camelCaseWords(letters: string): string[] | undefined {
  if (!/^[A-Za-z][a-z]+(?:[A-Z][a-z]+)*$/.test(letters)) return undefined;
  const words = letters.split(/(?=[A-Z])/);
  return words.every((word) => /[aeiouy]/i.test(word)) ? words : undefined;
}
function isCamelCaseLabel(part: string): boolean {
  const match = /^([A-Za-z]+)([0-9]{1,4})$/.exec(part);
  const words = match ? camelCaseWords(match[1]!) : undefined;
  return words !== undefined && words.length >= 2 && LABEL_WORDS.includes(words[words.length - 1]!.toLowerCase());
}
const LABEL_WORDS = [
  'e', 'ep', 'eps', 'episode', 's', 'season', 'series', 'pt', 'part', 'v', 'ver', 'version', 'vol', 'volume', 'ch', 'chapter',
  'no', 'num', 'number', 'day', 'week', 'take', 'track', 'mix', 'edit', 'draft', 'final', 'mp',
];
// A query name whose value is a title in words; any other name's value stays under the plain shape rule.
const TITLE_QUERY_NAMES = ['title'];
// Query names whose hex value is a file's version, put there to refresh a cache (`episode.mp3?v=<hash>`, #6555).
const VERSION_QUERY_NAMES = ['v', 'ver', 'version'];
// 32 to 64 lowercase hex digits (a file's hash), and an audio, video or transcript file named by one.
const HEX_NAME = /^[0-9a-f]{32,64}$/;
const HEX_NAMED_MEDIA_FILE = /^[0-9a-f]{32,64}\.(?:mp3|m4a|aac|ogg|oga|opus|wav|flac|mp4|m4v|webm|vtt|srt)$/i;
const NUMBERED_LABEL = new RegExp(`^(?:${[
  `(?:${LABEL_WORDS.join('|')})[0-9]{1,4}`,
  '[0-9]{1,5}(?:st|nd|rd|th|am|pm|s|m|h|min|mins|k|kb|kbps|hz|khz)',
  's[0-9]{1,3}e[0-9]{1,3}',
  '[0-9]{2}t[0-9]{2}',
].join('|')})$`, 'i');

const stem = (segment: string): string => segment.split('.')[0] ?? segment;
const isHyphenlessUUID = (value: string): boolean => /^[0-9a-fA-F]{32}$/.test(value);

function pathSegmentHoldsCredential(segment: string, allowsHex: boolean): boolean {
  const decoded = fullyDecoded(segment);
  const parts = decoded.split('/').filter(Boolean);
  if (parts.some((part) => PRIVATE_PATH_MARKERS.has(stem(part).toLowerCase()))) return true;
  if (!decoded.includes('://')) {
    return parts.some((part) => {
      const partStem = stem(part);
      if (allowsHex && isHyphenlessUUID(partStem)) return false;
      return looksLikeSecret(partStem, true);
    });
  }
  const whole = stem(decoded);
  if (allowsHex && isHyphenlessUUID(whole)) return false;
  return looksLikeSecret(whole);
}

/** A name that holds a credential fragment once its ordinary words are taken out (`authorToken` still does). */
function nameHoldsCredential(name: string): boolean {
  const excused = (part: string): string => (ORDINARY_NAME_WORDS.has(part.toLowerCase()) ? ' ' : part);
  const rest = name.replace(/[A-Za-z0-9]+/g, (word) => (excused(word) === ' ' ? ' ' : word.replace(/[A-Z]*[a-z0-9]+|[A-Z]+/g, excused)));
  return CREDENTIAL_QUERY_FRAGMENTS.some((fragment) => rest.toLowerCase().includes(fragment));
}

/**
 * A long path segment that a public service puts in every link of its kind: a Drive file id, a commit, a Spotify episode
 * page, a Wix audio file, a gist's id, a Medium story's id.
 */
function isPublicIdentifier(segments: readonly string[], index: number, host: string): boolean {
  const segment = segments[index]!;
  const commit = /^[0-9a-f]{40}$/i;
  const gist = /^[0-9a-f]{32}$/;
  // A homemade show's file named by its hash (#6555 Design item 3); Substack's own are left to needsFeedVerdict.
  // `api.substack.com.` (a trailing dot) is the same host, so the dot can't move a Substack file out of its feed check.
  const bareHost = host.replace(/\.+$/, '');
  if (index === segments.length - 1 && bareHost !== 'substack.com' && !bareHost.endsWith('.substack.com') && HEX_NAMED_MEDIA_FILE.test(segment)
    && HEX_NAME.test(segment.split('.')[0]!)) return true;
  if (host === 'medium.com' || host.endsWith('.medium.com')) {
    const title = index === segments.length - 1 ? /^(.+)-[0-9a-f]{8,12}$/.exec(segment)?.[1] : undefined;
    return title !== undefined && !pathSegmentHoldsCredential(title, false);
  }
  // A Megaphone feed: a network or show name in one case, then ten digits (#7193).
  if (host === 'feeds.megaphone.fm') return segments.length === 1 && /^(?:[a-z]+|[A-Z]+)[0-9]{10}$/.test(segment);
  if (host === 'static.wixstatic.com') return index === 1 && segments.length === 2 && segments[0] === 'mp3' && /^[0-9a-f]{6}_[0-9a-f]{32}\.mp3$/.test(segment);
  if (host === 'gist.githubusercontent.com' || host === 'gist.github.com') {
    if (index === 1) return gist.test(segment) && (segments.length === 2 || segments[2] === 'raw');
    return index === 3 && segments[2] === 'raw' && gist.test(segments[1]!) && commit.test(segment);
  }
  if (host === 'drive.google.com') return index === 2 && segments[0] === 'file' && segments[1] === 'd' && /^[A-Za-z0-9_-]+$/.test(segment);
  if (host === 'raw.githubusercontent.com') return index === 2 && commit.test(segment);
  if (host === 'github.com') return index === 3 && (segments[2] === 'raw' || segments[2] === 'blob') && commit.test(segment);
  if (host === 'podcasters.spotify.com' || host === 'creators.spotify.com' || host === 'anchor.fm') {
    const title = index > 0 && segments[index - 1] === 'episodes' ? /^(.*)-e[A-Za-z0-9]{4,9}$/.exec(segment)?.[1] : undefined;
    return title !== undefined && !pathSegmentHoldsCredential(title, false);
  }
  return false;
}

function queryItemHoldsCredential(item: string): boolean {
  const eq = item.indexOf('=');
  if (nameHoldsCredential(eq < 0 ? item : item.slice(0, eq))) return true;
  return eq >= 0 && looksLikeSecret(item.slice(eq + 1));
}

function fragmentHoldsCredential(encoded: string): boolean {
  let fragment = fullyDecoded(encoded);
  const directive = fragment.indexOf(':~:');
  if (directive >= 0) fragment = fragment.slice(0, directive);
  if (fragment.startsWith('!')) fragment = fragment.slice(1);
  const question = fragment.indexOf('?');
  const head = question < 0 ? fragment : fragment.slice(0, question);
  const tail = question < 0 ? '' : fragment.slice(question + 1);
  const segments = head.split('/').filter(Boolean);
  if (head.includes('/') && segments.some((s) => PRIVATE_PATH_MARKERS.has(stem(s).toLowerCase()))) return true;
  if (segments.some((s) => looksLikeSecret(stem(s)))) return true;
  for (const item of head.split('&').filter(Boolean)) if (item.includes('=') && queryItemHoldsCredential(item)) return true;
  for (const item of tail.split('&').filter(Boolean)) if (queryItemHoldsCredential(item)) return true;
  return false;
}

/**
 * True for a Substack audio or transcript file (`ShareableLinkPolicy.needsFeedVerdict`, #6555): a public and a paid
 * episode's address look the same, so the link passes `shareableLink` and only the show's feed says whether it may go.
 */
export function needsFeedVerdict(value: string | undefined): boolean {
  if (!value) return false;
  try {
    const path = rawPath(value);
    return path !== undefined && isSubstackFile(new URL(value).hostname.toLowerCase(), path);
  } catch {
    return false;
  }
}

/**
 * The path as written, as Swift's URLComponents reads it: a browser's `pathname` resolves `.` and `..` and turns `\`
 * into `/`, which would let `/premium/../feed.rss` or a token before a `..` go unread. Undefined for a `\` in it.
 */
function rawPath(value: string): string | undefined {
  const path = /^[A-Za-z][A-Za-z0-9+.-]*:\/\/[^/?#]*([^?#]*)/.exec(value)?.[1];
  return path === undefined || path.includes('\\') ? undefined : path;
}
const SUBSTACK_FILE = /^\/feed\/podcast\/(?:[0-9]+\/[0-9a-f]{32}\.mp3|transcript\/[0-9]+\/[0-9a-f]{32}\.vtt)$/;
const isSubstackFile = (host: string, path: string): boolean => host === 'api.substack.com' && SUBSTACK_FILE.test(path);

/**
 * An address URL readers disagree on (#6555 audit on b55b270): a browser reads `\\` as `/` and drops tab and newline, so
 * `https://cdn.example.net\\members/e.mp3` reaches `/members/` while the raw reading takes it as host. Any `\\`, control
 * character or space as written, or a `\\` or control character once decoded (`%5C`, `%0A`), makes the link private.
 */
function isAmbiguousAddress(value: string): boolean {
  // eslint-disable-next-line no-control-regex
  return /[\\\x00-\x20\x7f]/.test(value) || /[\\\x00-\x1f\x7f]/.test(fullyDecoded(value));
}

/** The link unchanged when it is an http(s) link holding no access secret, else undefined. */
export function shareableLink(value: string | undefined): string | undefined {
  if (!value || isAmbiguousAddress(value)) return undefined;
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return undefined;
  }
  if (url.protocol !== 'http:' && url.protocol !== 'https:') return undefined;
  const host = url.hostname.toLowerCase();
  if (!host || url.username || url.password) return undefined;
  if (PRIVATE_HOST_SUFFIXES.some((suffix) => host === suffix || host.endsWith(`.${suffix}`))) return undefined;
  const allowsHex = PUBLIC_HEX_IDENTIFIER_FEED_HOSTS.includes(host);
  const path = rawPath(value);
  if (path === undefined) return undefined;
  const segments = path.split('/').filter(Boolean);
  const substackFile = isSubstackFile(host, path);
  for (const [index, segment] of segments.entries()) {
    if (substackFile) break;
    if (!isPublicIdentifier(segments, index, host) && pathSegmentHoldsCredential(segment, allowsHex)) return undefined;
  }
  const shareNames = PUBLIC_SHARE_PARAMETERS.find((s) => s.hosts.includes(host) && s.firstSegments.includes(segments[0] ?? ''))?.names ?? [];
  for (const item of url.search.replace(/^\?/, '').split('&').filter(Boolean)) {
    const eq = item.indexOf('=');
    const name = fullyDecoded(eq < 0 ? item : item.slice(0, eq));
    if (shareNames.includes(name.toLowerCase())) continue;
    if (nameHoldsCredential(name)) return undefined;
    if (eq >= 0 && VERSION_QUERY_NAMES.includes(name.toLowerCase()) && HEX_NAME.test(fullyDecoded(item.slice(eq + 1)))) continue;
    if (eq >= 0 && looksLikeSecret(fullyDecoded(item.slice(eq + 1)), TITLE_QUERY_NAMES.includes(name.toLowerCase()))) return undefined;
  }
  if (url.hash.length > 1 && fragmentHoldsCredential(url.hash.slice(1))) return undefined;
  return value;
}

/** A GUID unchanged unless it is a link that fails `shareableLink`; plain GUIDs are safe to share. */
export function shareableEpisodeGUID(value: string | undefined): string | undefined {
  if (value === undefined) return undefined;
  if (!/^https?:/i.test(value)) return value;
  return shareableLink(value);
}

/** One spelling per address: https, no fragment, no trailing slash, each escape decoded (AutomaticSourceAccess.comparisonKey). */
function comparisonKey(value: string): string {
  try {
    const url = new URL(value.trim());
    return `${url.host}${decodedOnce(url.pathname).replace(/(.)\/+$/, '$1')}${url.search}`;
  } catch {
    return value.trim();
  }
}

/**
 * An episode's links as they may leave the browser, the app's rule for a private feed (AutomaticSourceAccess.swift, #5340):
 * an audio file from a paid feed is often an ordinary address with no secret in it, so only the feed says it is private.
 * When the show's feed fails the link check, the audio link stays here, and so does any page link or guid that is the
 * audio or feed link. The episode's own web page still goes. No feed address is no evidence of anything, except for a
 * Substack file (`needsFeedVerdict`), which goes only when the feed is known and public.
 */
export function sendableEpisodeLinks(
  episode: { pageUrl?: string; audioUrl?: string; guid?: string }, feedUrl: string | undefined,
): { pageUrl?: string; audioUrl?: string; guid?: string } {
  const feed = feedUrl?.trim() ?? '';
  const feedIsPublic = /^https?:/i.test(feed) && shareableLink(feed) !== undefined;
  const restricted = /^https?:/i.test(feed) && !feedIsPublic;
  const isUnvouched = (link: string): boolean => !feedIsPublic && needsFeedVerdict(link);
  const accessLinks = new Set(restricted ? [episode.audioUrl, feed].flatMap((link) => (link ? [comparisonKey(link)] : [])) : []);
  const pageUrl = shareableLink(episode.pageUrl);
  const audioUrl = shareableLink(episode.audioUrl);
  const guid = shareableEpisodeGUID(episode.guid);
  return {
    ...(pageUrl && !isUnvouched(pageUrl) && !accessLinks.has(comparisonKey(pageUrl)) && { pageUrl }),
    ...(audioUrl && !restricted && !isUnvouched(audioUrl) && { audioUrl }),
    ...(guid !== undefined && !(/^https?:/i.test(guid) && (isUnvouched(guid) || accessLinks.has(comparisonKey(guid)))) && { guid }),
  };
}
