// The web store's shape and how an older one is read (#3012). Plain TypeScript, so `npm run test:web` covers it
// (schema.test.ts) without a browser.
//
// Two version numbers, on purpose:
// - `DB_VERSION` is IndexedDB's own. It changes only when an object store or index is added, and stays 1 so a
//   copy of the web app still open in another tab, or cached by the service worker, keeps opening the database.
//   (An older copy asking for a lower version than the database has gets a VersionError and can't open it.)
// - `SCHEMA_VERSION` is ours, a row in the `settings` store. It says what the records look like. Readers fill
//   in anything an older shape lacks, and never rewrite or delete a record they don't understand, so a newer
//   copy's data survives an older copy and the other way round.
//
// Shapes:
// 1. #2989 to #3010: shows, episodes, margins, positions, settings {relayAllowed, relayAsked, playbackRate}.
//    No version row.
// 2. #3012: adds the version row and the settings persistAsked and lastBackupAt. Records are unchanged.
//    Later settings that default when missing (transcription, on-device speech-to-text) keep shape 2: an older copy
//    ignores a setting it doesn't know, and a newer one reads its default.
//    #3043: a voice Margin's audio is stored as bytes (`voice.data`) instead of a Blob (`voice.blob`), since Safari's
//    private browsing won't store a Blob. Rows with a Blob still read; see voice-rows.ts. Still shape 2.
//    Part of #3216: a Margin may carry `heard` and `leadIn`, and settings `marginAutoplay`; an older copy ignores all
//    three. Still shape 2.
//    #4425: Library membership. Settings `libraryModel` ('' or 'added') and `libraryMovedOut` (episode ids), plus one
//    row per episode the listener's Library holds or dropped, under the key `library:<episode id>` with the value
//    `{ in, at }`. All are settings rows that default when missing, so an older copy ignores them (`readSettings` skips
//    keys it doesn't know). Still shape 2: no record changed and no store was added.
//    #4426: a show record may carry `unfollowedAt` (the listener unfollowed it; the record and its episodes stay), and
//    one settings row per dismissed episode, under the key `dismissed:<episode id>` with the value `{ dismissed, at }`.
//    An older copy ignores both. Still shape 2.
//    #6546: an episode under a friend's holder may carry `arrivedAt`, when their file or link last landed on it. An
//    older copy ignores it. Still shape 2.
//    #5419: one settings row per episode whose link carried a reply box, under the key `replyBox:<episode id>`, so
//    "Send to <sender>" survives a reload. Its value is read by `readReplyBoxRow` (logic/reply-box.ts); here it passes
//    through as it is. An older copy ignores it. Still shape 2.
//    #5689: settings `quietEpisodeIds`, episode id to the time "Margins off for this listen" started
//    (logic/quiet-listen.ts). Defaults to none when missing; an older copy ignores it. Still shape 2.
//    #3576: setting `skipSeconds`, how far Back and Forward jump (5, 10, 15 or 30; 15 when missing or anything else).
//    An older copy ignores it. Still shape 2.
//    #6376: one settings row per quote link whose notes the listener kept on an episode, under the key
//    `linkNotes:<episode id>:<digest>` (`linkNotesDigest`, logic/quote-link.ts), read by `readKeptLinkNotes`. Never in
//    a packet, a share or a backup. An older copy ignores it. Still shape 2.
import type { Episode, Margin, PlaybackPosition, Show } from '../../shared/model.ts';
import { DEFAULT_SKIP_SECONDS, isSkipChoice } from '../logic/skip.ts';
export const DB_VERSION = 1;
export const SCHEMA_VERSION = 2;
export const SCHEMA_KEY = 'schemaVersion';

export interface Settings {
  /** The listener allowed feeds a browser can't read to go through the Spoken Margins server. */
  relayAllowed: boolean;
  /** The relay pop-up has been answered once, either way. */
  relayAsked: boolean;
  playbackRate: number;
  /** The browser was asked once to keep this site's storage (after the first saved Margin). */
  persistAsked: boolean;
  /** When "Back up all Margins" last wrote a file, as an ISO date. Empty before the first backup. */
  lastBackupAt: string;
  /**
   * On-device speech-to-text for voice Margins: '' until the listener has answered, then 'on' or 'off'. Nothing is
   * downloaded while it is not 'on'.
   */
  transcription: '' | 'on' | 'off';
  /**
   * The name the listener typed in the Share panel, for the packets they send. Optional and empty until typed; kept in
   * this browser and written only into a shared file (#4107). A backup never carries it.
   */
  senderName: string;
  /**
   * The Margins tab's Autoplay (part of #3216): which Margins play by themselves when the episode reaches them. 'unheard'
   * (friends' Margins not yet heard), 'all', or 'none' (a tone marks each). Defaults to 'unheard'.
   */
  marginAutoplay: 'unheard' | 'all' | 'none';
  /**
   * Which rule decides what the Library holds (#4425). '' (the default, and every store from before #4425): every
   * stored episode. 'added': only episodes whose membership row says in. Set once, after the one-time move has written
   * its rows, so a move cut short runs again.
   */
  libraryModel: '' | 'added';
  /**
   * Episode ids the one-time move left out of the Library (#4425), for the Library's notice and its Put them back.
   * Cleared by Got it. Anything that is not an array of strings reads as empty.
   */
  libraryMovedOut: readonly string[];
  /**
   * Web Settings' "Tell friends when I open Margins they sent by link" (#5275). On by default; off means no opened mark
   * ever leaves this browser and the arrival shows no notice. A backup never carries it.
   */
  openedReceipts: boolean;
  /**
   * The links this browser already told the server were opened (#5275): link id to the ISO date it was sent, so a link
   * is signalled once. Entries older than 31 days are dropped. A backup never carries it.
   */
  openedSignalled: Readonly<Record<string, string>>;
  /**
   * The episodes whose Margins are off for this listen (#5689): episode id to when that started, in ms since 1970.
   * Cleared per episode at its end, by the Next Margin pill or by a start the listener asks for; lapses after 14 days
   * (logic/quiet-listen.ts). Kept in this browser only: never in a Margin, a packet or a backup.
   */
  quietEpisodeIds: Readonly<Record<string, number>>;
  /**
   * How far Back and Forward jump, in seconds (#3576): one of logic/skip.ts's SKIP_CHOICES, 15 by default. Kept in this
   * browser only, like the speed: a backup never carries it.
   */
  skipSeconds: number;
}

export const DEFAULT_SETTINGS: Settings = Object.freeze({
  relayAllowed: false,
  relayAsked: false,
  playbackRate: 1,
  persistAsked: false,
  lastBackupAt: '',
  transcription: '',
  senderName: '',
  marginAutoplay: 'unheard',
  libraryModel: '',
  libraryMovedOut: Object.freeze([]) as readonly string[],
  openedReceipts: true,
  openedSignalled: Object.freeze({}) as Readonly<Record<string, string>>,
  quietEpisodeIds: Object.freeze({}) as Readonly<Record<string, number>>,
  skipSeconds: DEFAULT_SKIP_SECONDS,
});

/** The settings-store key prefix of a Library membership row (#4425): `library:<episode id>`. */
export const MEMBERSHIP_PREFIX = 'library:';

/**
 * Whether the listener's Library holds an episode (#4425). `in: false` is a removal (#4424), kept so a later pass never
 * adds the episode back on its own. `at` is when the row was first written, as an ISO date ('' when a stored row had
 * none).
 */
export interface Membership {
  in: boolean;
  at: string;
}

/** Membership rows by episode id. Episodes with no row are not in the Library once it is migrated. */
export type LibraryMembership = Readonly<Record<string, Membership>>;

/** The settings-store key prefix of an episode's dismissal row (#4426): `dismissed:<episode id>`. */
export const DISMISSED_PREFIX = 'dismissed:';

/**
 * Whether the listener dismissed an episode from its show's list (#4426). `dismissed: false` is a dismissal undone or
 * brought back. `at` is when the row was written, as an ISO date.
 */
export interface DismissedRow {
  dismissed: boolean;
  at: string;
}

/** Dismissal rows by episode id. An episode with no row is not dismissed. */
export type Dismissals = Readonly<Record<string, DismissedRow>>;

/** The settings-store key prefix of an episode's kept reply box (#5419): `replyBox:<episode id>`. */
export const REPLY_BOX_PREFIX = 'replyBox:';

/** The settings-store key prefix of a quote link's notes kept on an episode (#6376): `linkNotes:<episode id>:<digest>`. */
export const LINK_NOTES_PREFIX = 'linkNotes:';

export interface Snapshot {
  shows: Show[];
  episodes: Episode[];
  margins: Margin[];
  positions: PlaybackPosition[];
  settings: Settings;
  /** Library membership by episode id (#4425), read from the `library:` setting rows. */
  library: LibraryMembership;
  /** Dismissals by episode id (#4426), read from the `dismissed:` setting rows. */
  dismissed: Dismissals;
  /** Kept reply boxes by episode id (#5419), the `replyBox:` rows' values as stored; reply-boxes.ts reads them. */
  replyBoxes?: Readonly<Record<string, unknown>>;
  /** Kept quote-link notes by `<episode id>:<digest>` (#6376), the `linkNotes:` rows' values as stored; quote-session.ts reads them. */
  linkNotes?: Readonly<Record<string, unknown>>;
}

export interface SettingRow {
  key: string;
  value: unknown;
}

/** What the stores hold, read as they are. */
export interface StoredRows {
  shows: Show[];
  episodes: Episode[];
  margins: Margin[];
  positions: PlaybackPosition[];
  settings: SettingRow[];
}

export interface Upgraded {
  snapshot: Snapshot;
  /** The shape the rows were in. 1 when there is no version row. */
  from: number;
  /** Setting rows to write so the store records the current shape. Empty when nothing needs writing. */
  writes: SettingRow[];
}

/** The shape the stored rows are in: the version row, or 1 when there isn't one. */
export function storedVersion(rows: readonly SettingRow[]): number {
  const row = rows.find((r) => r.key === SCHEMA_KEY);
  return typeof row?.value === 'number' && Number.isInteger(row.value) && row.value >= 1 ? row.value : 1;
}

/** Settings from their rows: a known key with a value of the right type wins; anything else keeps its default. */
export function readSettings(rows: readonly SettingRow[]): Settings {
  const settings: Settings = { ...DEFAULT_SETTINGS };
  const target = settings as unknown as Record<string, unknown>;
  for (const row of rows) {
    if (!Object.hasOwn(DEFAULT_SETTINGS, row.key)) continue;
    if (typeof row.value !== typeof target[row.key]) continue;
    if (typeof row.value === 'number' && !Number.isFinite(row.value)) continue;
    if (row.key === 'transcription' && !['', 'on', 'off'].includes(row.value as string)) continue;
    if (row.key === 'marginAutoplay' && !['unheard', 'all', 'none'].includes(row.value as string)) continue;
    if (row.key === 'libraryModel' && !['', 'added'].includes(row.value as string)) continue;
    if (row.key === 'skipSeconds' && !isSkipChoice(row.value)) continue;
    if (row.key === 'openedSignalled') {
      const value = row.value as Record<string, unknown>;
      if (value === null || Array.isArray(value) || !Object.values(value).every((at) => typeof at === 'string')) continue;
      target[row.key] = Object.fromEntries(Object.entries(value));
      continue;
    }
    if (row.key === 'quietEpisodeIds') {
      const value = row.value as Record<string, unknown>;
      if (value === null || Array.isArray(value) || !Object.values(value).every((at) => typeof at === 'number' && Number.isFinite(at))) continue;
      target[row.key] = Object.fromEntries(Object.entries(value));
      continue;
    }
    if (row.key === 'libraryMovedOut') {
      if (!Array.isArray(row.value) || !row.value.every((id) => typeof id === 'string')) continue;
      target[row.key] = [...(row.value as string[])];
      continue;
    }
    target[row.key] = row.value;
  }
  return settings;
}

/**
 * Library membership from the `library:<episode id>` setting rows (#4425). A row whose value is not an object with a
 * boolean `in`, or whose key names no episode, is skipped. A missing or non-string `at` reads as ''. The result has no
 * prototype, so an episode id such as `constructor` can't read an inherited value.
 */
export function readMembership(rows: readonly SettingRow[]): LibraryMembership {
  const library: Record<string, Membership> = Object.create(null) as Record<string, Membership>;
  for (const row of rows) {
    if (typeof row.key !== 'string' || !row.key.startsWith(MEMBERSHIP_PREFIX)) continue;
    const id = row.key.slice(MEMBERSHIP_PREFIX.length);
    if (!id) continue;
    const value = row.value;
    if (typeof value !== 'object' || value === null || Array.isArray(value)) continue;
    const { in: isIn, at } = value as { in?: unknown; at?: unknown };
    if (typeof isIn !== 'boolean') continue;
    library[id] = { in: isIn, at: typeof at === 'string' ? at : '' };
  }
  return library;
}

/**
 * Dismissals from the `dismissed:<episode id>` setting rows (#4426). A row whose value is not an object with a boolean
 * `dismissed` and a string `at`, or whose key names no episode, is skipped. No prototype, as in `readMembership`.
 */
export function readDismissed(rows: readonly SettingRow[]): Dismissals {
  const dismissed: Record<string, DismissedRow> = Object.create(null) as Record<string, DismissedRow>;
  for (const row of rows) {
    if (typeof row.key !== 'string' || !row.key.startsWith(DISMISSED_PREFIX)) continue;
    const id = row.key.slice(DISMISSED_PREFIX.length);
    if (!id) continue;
    const value = row.value;
    if (typeof value !== 'object' || value === null || Array.isArray(value)) continue;
    const { dismissed: isDismissed, at } = value as { dismissed?: unknown; at?: unknown };
    if (typeof isDismissed !== 'boolean' || typeof at !== 'string') continue;
    dismissed[id] = { dismissed: isDismissed, at };
  }
  return dismissed;
}

/** The `replyBox:<episode id>` rows' values by episode id (#5419), unread: `readReplyBoxRow` checks each. No prototype. */
export function readReplyBoxRows(rows: readonly SettingRow[]): Readonly<Record<string, unknown>> {
  return rowsWithPrefix(rows, REPLY_BOX_PREFIX);
}

/** The `linkNotes:<episode id>:<digest>` rows' values by the key after the prefix (#6376), unread: quote-session.ts checks each. No prototype. */
export function readLinkNotesRows(rows: readonly SettingRow[]): Readonly<Record<string, unknown>> {
  return rowsWithPrefix(rows, LINK_NOTES_PREFIX);
}

function rowsWithPrefix(rows: readonly SettingRow[], prefix: string): Readonly<Record<string, unknown>> {
  const values: Record<string, unknown> = Object.create(null) as Record<string, unknown>;
  for (const row of rows) {
    if (typeof row.key !== 'string' || !row.key.startsWith(prefix)) continue;
    const id = row.key.slice(prefix.length);
    if (id) values[id] = row.value;
  }
  return values;
}

/**
 * Reads stored rows of any shape into the current one. Records pass through as they are, unknown fields
 * included, so a write back keeps what a newer copy added. A store from a newer copy is read the same way and
 * its version row is left alone.
 */
export function upgrade(rows: StoredRows): Upgraded {
  const from = storedVersion(rows.settings);
  const snapshot: Snapshot = {
    shows: rows.shows,
    episodes: rows.episodes,
    margins: rows.margins,
    positions: rows.positions,
    settings: readSettings(rows.settings),
    library: readMembership(rows.settings),
    dismissed: readDismissed(rows.settings),
    replyBoxes: readReplyBoxRows(rows.settings),
    linkNotes: readLinkNotesRows(rows.settings),
  };
  // 1 to 2 changed no record, only added the version row (and settings that default when missing).
  const writes = from < SCHEMA_VERSION ? [{ key: SCHEMA_KEY, value: SCHEMA_VERSION }] : [];
  return { snapshot, from, writes };
}
