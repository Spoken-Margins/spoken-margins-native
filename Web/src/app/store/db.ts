// The web app's own storage: IndexedDB in this browser, nothing on a server. Shows, episodes, Margins
// (voice audio included, as bytes: see voice-rows.ts), resume positions and settings. Every write is a single put or delete,
// so a closed tab never leaves half a change behind. Another tab may have written since this one loaded, so
// a change to a Margin is made on the stored record (`changeMargin`), never on a copy held in memory (#7286).
import type { Episode, Margin, PlaybackPosition, Show } from '../../shared/model.ts';
import { fromRow, toRow, type MarginRow } from './voice-rows.ts';
import { DB_VERSION, upgrade, type SettingRow, type Settings, type Snapshot } from './schema.ts';
import { isLostConnection } from '../logic/storage.ts';

const DB_NAME = 'spoken-margins';

export { DEFAULT_SETTINGS, type Settings, type Snapshot } from './schema.ts';

type StoreName = 'shows' | 'episodes' | 'margins' | 'positions' | 'settings';

/** How long an open may go unanswered before a write fails and says so, rather than leaving a spinner up forever. */
export const OPEN_TIMEOUT_MS = 8_000;

let opening: Promise<IDBDatabase> | undefined;
let connection: IDBDatabase | undefined;

/** Drops the cached connection if it is still `db`, so the next call opens a fresh one. */
function forget(db?: IDBDatabase): void {
  if (db && connection !== db) return;
  if (connection) {
    try {
      connection.close();
    } catch {
      // Already closed or closing: nothing to release.
    }
  }
  connection = undefined;
  opening = undefined;
}

function open(): Promise<IDBDatabase> {
  if (opening) return opening;
  const attempt = new Promise<IDBDatabase>((resolve, reject) => {
    let settled = false;
    const request = indexedDB.open(DB_NAME, DB_VERSION);
    // An open Safari never answers (its storage process gone) would otherwise hold every write, and the share link's
    // arrival, on a spinner with no message (#5648).
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      if (opening === attempt) opening = undefined;
      reject(new DOMException('This browser didn’t open its storage in time.', 'TimeoutError'));
    }, OPEN_TIMEOUT_MS);
    request.onupgradeneeded = () => {
      const db = request.result;
      if (!db.objectStoreNames.contains('shows')) db.createObjectStore('shows', { keyPath: 'id' });
      if (!db.objectStoreNames.contains('episodes')) db.createObjectStore('episodes', { keyPath: 'id' }).createIndex('showId', 'showId');
      if (!db.objectStoreNames.contains('margins')) db.createObjectStore('margins', { keyPath: 'id' }).createIndex('episodeId', 'episodeId');
      if (!db.objectStoreNames.contains('positions')) db.createObjectStore('positions', { keyPath: 'episodeId' });
      if (!db.objectStoreNames.contains('settings')) db.createObjectStore('settings', { keyPath: 'key' });
    };
    request.onsuccess = () => {
      const db = request.result;
      clearTimeout(timer);
      if (settled) {
        db.close(); // Answered after the timeout: the caller has moved on, and the next write opens again.
        return;
      }
      settled = true;
      // A newer copy of the app needs a new store: let it open rather than block it. This copy reopens on its
      // next write, and that write fails with a message rather than silently.
      db.onversionchange = () => forget(db);
      // The browser closed it under us (#5648): Safari does when its storage process goes away, and every
      // transaction on it then throws "The database connection is closing". The next write opens a fresh one.
      db.onclose = () => forget(db);
      connection = db;
      resolve(db);
    };
    request.onerror = () => {
      clearTimeout(timer);
      if (settled) return;
      settled = true;
      // Let the next write try again rather than fail forever on one bad open (a private window, a full disk).
      if (opening === attempt) opening = undefined;
      reject(request.error);
    };
  });
  opening = attempt;
  return attempt;
}

/**
 * Runs `work` on the connection, and once more on a fresh one when the browser had dropped it (#5648). Before this,
 * a dropped connection stayed cached, so every write until a reload failed and stacked its own card: a friend opening
 * a share link saw three. Each write is a put or delete of whole records, so running it again stores the same thing.
 */
async function withDb<T>(work: (db: IDBDatabase) => Promise<T>): Promise<T> {
  const db = await open();
  try {
    return await work(db);
  } catch (error) {
    if (!isLostConnection(error)) throw error;
    forget(db);
    return work(await open());
  }
}

function done(tx: IDBTransaction): Promise<void> {
  return new Promise((resolve, reject) => {
    tx.oncomplete = () => resolve();
    // An aborted transaction can carry no error (a closed tab, a version change); still reject with one, so the
    // listener is told what wasn't saved rather than shown "null".
    tx.onerror = () => reject(tx.error ?? new DOMException('The write didn’t finish.', 'AbortError'));
    tx.onabort = () => reject(tx.error ?? new DOMException('The write didn’t finish.', 'AbortError'));
  });
}

function all<T>(db: IDBDatabase, store: StoreName): Promise<T[]> {
  return new Promise((resolve, reject) => {
    const request = db.transaction(store).objectStore(store).getAll();
    request.onsuccess = () => resolve(request.result as T[]);
    request.onerror = () => reject(request.error);
  });
}

export async function loadAll(): Promise<Snapshot> {
  const [shows, episodes, margins, positions, settings] = await withDb((db) =>
    Promise.all([
      all<Show>(db, 'shows'),
      all<Episode>(db, 'episodes'),
      all<MarginRow>(db, 'margins'),
      all<PlaybackPosition>(db, 'positions'),
      all<SettingRow>(db, 'settings'),
    ]),
  );
  const upgraded = upgrade({ shows, episodes, margins: margins.map(fromRow), positions, settings });
  // Recording the shape is worth doing but not worth failing a load over: the rows read fine without it.
  if (upgraded.writes.length) await putMany('settings', upgraded.writes).catch(() => undefined);
  return upgraded.snapshot;
}

export async function putMany(store: StoreName, values: readonly object[]): Promise<void> {
  await withDb(async (db) => {
    const tx = db.transaction(store, 'readwrite');
    const os = tx.objectStore(store);
    for (const value of values) os.put(value);
    await done(tx);
  });
}

/** An episode's Margins as the store holds them now. */
export async function episodeMargins(episodeId: string): Promise<Margin[]> {
  return withDb(
    (db) =>
      new Promise((resolve, reject) => {
        const request = db.transaction('margins').objectStore('margins').index('episodeId').getAll(episodeId);
        request.onsuccess = () => resolve((request.result as MarginRow[]).map(fromRow));
        request.onerror = () => reject(request.error);
      }),
  );
}

/**
 * Reads one Margin's row and writes it back in one transaction (#7286), so what another tab saved on it stays. `next`
 * gets the stored row (undefined when there is none) and returns the row to store, or undefined to write nothing. It
 * runs inside the transaction, so it can't await, and it leaves the voice's stored bytes as they are.
 */
async function rewriteMargin(id: string, next: (stored: MarginRow | undefined) => MarginRow | undefined): Promise<void> {
  await withDb(async (db) => {
    const tx = db.transaction('margins', 'readwrite');
    const os = tx.objectStore('margins');
    const stored = os.get(id);
    let failed: unknown;
    stored.onsuccess = () => {
      try {
        const row = next(stored.result as MarginRow | undefined);
        if (row) os.put(row);
      } catch (error) {
        failed = error;
        tx.abort();
      }
    };
    await done(tx).catch((error: unknown) => {
      throw failed ?? error;
    });
  });
}

/**
 * Changes a stored Margin (a star, a sent mark), built from the stored record and never from a tab's memory. A Margin
 * the store no longer has (deleted in another tab) is not written back. Returns false for one.
 */
export async function changeMargin(id: string, change: (stored: Margin) => Margin | undefined): Promise<boolean> {
  let found = false;
  await rewriteMargin(id, (row) => {
    found = row !== undefined;
    if (!row) return undefined;
    const changed = change(row as unknown as Margin);
    return changed && (changed as unknown as MarginRow);
  });
  return found;
}

/** Saves a whole Margin, first letting `keep` carry over what the stored record has that this copy may not (#7286). */
export async function putMarginKeeping(margin: Margin, keep: (next: Margin, stored: Margin | undefined) => Margin): Promise<void> {
  const row = await toRow(margin);
  await rewriteMargin(margin.id, (stored) => keep(row as unknown as Margin, stored as unknown as Margin | undefined) as unknown as MarginRow);
}

export async function remove(store: StoreName, key: string): Promise<void> {
  await withDb(async (db) => {
    const tx = db.transaction(store, 'readwrite');
    tx.objectStore(store).delete(key);
    await done(tx);
  });
}

/**
 * Writes a refreshed show and its new or changed episodes in one transaction (#2977). Only refresh calls it. The stored
 * show is read inside the same transaction: if the listener unfollowed it meanwhile (#4426), the episodes are written
 * and the show record is left as it is, so a feed read or refresh write in flight can't undo an unfollow. The `put`
 * calls are made from the `get`'s callback with no `await` between, or the transaction would commit early.
 */
export async function putShowWithEpisodes(show: Show, episodes: readonly Episode[]): Promise<void> {
  await withDb(async (db) => {
    const tx = db.transaction(['shows', 'episodes'], 'readwrite');
    const shows = tx.objectStore('shows');
    const stored = shows.get(show.id);
    stored.onsuccess = () => {
      const record = stored.result as Show | undefined;
      if (!(record && Object.hasOwn(record, 'unfollowedAt'))) shows.put(show);
      for (const episode of episodes) tx.objectStore('episodes').put(episode);
    };
    await done(tx);
  });
}

export async function putSetting<K extends keyof Settings>(key: K, value: Settings[K]): Promise<void> {
  await putMany('settings', [{ key, value }]);
}
