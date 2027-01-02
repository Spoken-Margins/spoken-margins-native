// "Back up all Margins" (#3012): every Margin in this browser, in files the iPhone app (Builds 32 and 34) and
// this web app open. Plain TypeScript, so `npm run test:web` covers it (backup.test.ts).
//
// A `.spokenmargins` packet holds one episode and up to 50 Margins. So the backup is the packet writer's own files,
// one per episode (more past 50), unchanged. One packet downloads as itself; more go into one `.zip`, stored rather
// than compressed. A voice Margin with no words goes in its packet like any other: the writer gives it placeholder
// words (#3025). Backups made before that may also hold a "Voice Margins without words" folder of loose audio,
// which reading a backup skips.
import { readZip, writeZip, type ZipInput } from '../../packet/zip.ts';
import type { Episode, Margin, Show } from '../../shared/model.ts';
import type { PacketWritten } from '../ports.ts';
import type { Snapshot } from '../store/db.ts';
import { UNNAMED_SENDER } from './import.ts';
import { canStar } from './star.ts';

export const MARGINS_PER_PACKET = 50;
const PACKET_EXTENSION = '.spokenmargins';

/**
 * `sender` signs the packet: none for the listener's own Margins, the friend's name for a friend's (#6183). `purpose` is
 * always `'backup'` here: a backup keeps each episode's audio link, a private feed's too, so restoring it plays (#6555).
 */
export type WritePacket = (episode: Episode, margins: readonly Margin[], show: Show | undefined, sender: string | undefined, purpose: 'backup') => Promise<PacketWritten>;

export interface BackupFile {
  name: string;
  bytes: Uint8Array;
  mimeType: string;
}

export interface BackupResult {
  /** Undefined when there was nothing to back up. */
  file?: BackupFile;
  /** Margins inside packets, which the apps open. */
  inPackets: number;
  /** Episodes with at least one Margin in a packet. */
  episodes: number;
  /** Episodes whose packet couldn't be written, with how many Margins that left out and why. */
  failed: Array<{ title: string; margins: number; error: unknown }>;
  /** Margins whose episode isn't in this browser any more, so no packet can name it. */
  unplaced: number;
}

/** `name`, or `name-2`, `name-3`… before the extension, whichever isn't taken yet. */
export function uniqueName(name: string, taken: Set<string>): string {
  const dot = name.lastIndexOf('.');
  const stem = dot > 0 ? name.slice(0, dot) : name;
  const ext = dot > 0 ? name.slice(dot) : '';
  let candidate = name;
  for (let n = 2; taken.has(candidate.toLowerCase()); n += 1) candidate = `${stem}-${n}${ext}`;
  taken.add(candidate.toLowerCase());
  return candidate;
}

export function backupFileName(now: Date): string {
  const day = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
  return `Spoken-Margins-backup-${day}.zip`;
}

type Held = Pick<Snapshot, 'shows' | 'episodes' | 'margins' | 'library' | 'positions' | 'dismissed'>;

/**
 * What the store holds that this tab's memory doesn't, added to the memory (#7240). Another tab writes to the same
 * store, and a tab reads it only once, on load. Only adds: nothing this tab holds is changed or dropped, and nothing is
 * written back, so stale memory never undoes another tab's change.
 */
export function withMissing<T extends Held>(memory: T, stored: Held): T {
  const add = <R extends { id: string }>(held: R[], more: readonly R[]): R[] => {
    const ids = new Set(held.map((r) => r.id));
    const missing = more.filter((r) => !ids.has(r.id));
    return missing.length ? [...held, ...missing] : held;
  };
  const placed = new Set(memory.positions.map((p) => p.episodeId));
  return {
    ...memory,
    // With its episode comes the other tab's place in it, so playing it here doesn't start over and write that away.
    positions: [...memory.positions, ...stored.positions.filter((p) => !placed.has(p.episodeId))],
    dismissed: { ...stored.dismissed, ...memory.dismissed },
    shows: add(memory.shows, stored.shows),
    episodes: add(memory.episodes, stored.episodes),
    margins: add(memory.margins, stored.margins),
    library: { ...stored.library, ...memory.library },
  };
}

/**
 * What a backup is built from: every Margin the store holds now, not the ones this tab read when it loaded (#7240). The
 * episodes and shows they name come from the store too, with this tab's added for any the store never kept (an episode
 * whose write failed).
 */
export function backupSource(memory: Held, stored: Held): Pick<Snapshot, 'shows' | 'episodes' | 'margins'> {
  const both = withMissing(stored, memory);
  return { shows: both.shows, episodes: both.episodes, margins: stored.margins };
}

export async function buildBackup(
  data: { episodes: readonly Episode[]; shows: readonly Show[]; margins: readonly Margin[] },
  write: WritePacket,
  now = new Date(),
): Promise<BackupResult> {
  const episodes = new Map(data.episodes.map((e) => [e.id, e]));
  const shows = new Map(data.shows.map((s) => [s.id, s]));
  const byEpisode = new Map<string, Margin[]>();
  let unplaced = 0;
  for (const margin of data.margins) {
    if (!episodes.has(margin.episodeId)) {
      unplaced += 1;
      continue;
    }
    const list = byEpisode.get(margin.episodeId) ?? [];
    list.push(margin);
    byEpisode.set(margin.episodeId, list);
  }

  const result: BackupResult = { inPackets: 0, episodes: 0, failed: [], unplaced };
  const packets: ZipInput[] = [];
  const taken = new Set<string>();

  for (const [episodeId, margins] of byEpisode) {
    const episode = episodes.get(episodeId) as Episode;
    const show = shows.get(episode.showId);
    let written = 0;
    // A packet has one sender for all its Margins and no author per Margin, so each author gets packets of their own
    // (#6183): the listener's own unsigned, first, and each friend's signed with the friend's name. Restoring then
    // reads a friend's Margins back as the friend's, and the iPhone app opens them as that friend's.
    for (const [sender, authored] of byAuthor(margins)) {
      const sorted = [...authored].sort((a, b) => a.atSeconds - b.atSeconds);
      for (let i = 0; i < sorted.length; i += MARGINS_PER_PACKET) {
        const chunk = sorted.slice(i, i + MARGINS_PER_PACKET);
        try {
          const packet = await write(episode, chunk, show, sender, 'backup');
          packets.push({ path: uniqueName(packet.fileName, taken), data: packet.bytes, deflate: false });
          written += packet.included.length;
          // The writer leaves out a written Margin with no words by its own (Swift) rules; never let that pass quietly.
          const missed = chunk.length - packet.included.length;
          if (missed > 0) result.failed.push({ title: episode.title, margins: missed, error: new Error(packet.notice ?? 'Left out of the file.') });
        } catch (error) {
          result.failed.push({ title: episode.title, margins: chunk.length, error });
        }
      }
    }
    if (written) {
      result.inPackets += written;
      result.episodes += 1;
    }
  }

  // Always a .zip, even for one packet. The packet manifest has no room for a marker, so nothing in a file says it is a
  // backup; the listener does, by choosing it under Restore a backup in Settings.
  if (packets.length > 0) {
    result.file = { name: backupFileName(now), bytes: await writeZip(packets), mimeType: 'application/zip' };
  }
  return result;
}

/**
 * An episode's Margins by who made them: the listener's own (no author) under `undefined`, first, then each friend's under
 * the friend's name, in the order they first appear. A friend's Margins are never folded in with the listener's own.
 */
export function byAuthor(margins: readonly Margin[]): Array<[string | undefined, Margin[]]> {
  const groups = new Map<string | undefined, Margin[]>([[undefined, []]]);
  for (const margin of margins) {
    // The same test Share uses (`canStar`): a Margin with any author is a friend's; one with a blank name is "Your friend".
    const author = canStar(margin) ? undefined : margin.author?.trim() || UNNAMED_SENDER;
    const list = groups.get(author) ?? [];
    list.push(margin);
    groups.set(author, list);
  }
  return [...groups].filter(([, list]) => list.length > 0);
}

const count = (n: number, one: string, many: string): string => (n === 1 ? `1 ${one}` : `${n} ${many}`);

/** What the listener is told after a backup, and whether any of it is a problem (something not backed up). */
export function backupSummary(result: BackupResult, describe: (error: unknown) => string): { text: string; problem: boolean } {
  const parts: string[] = [];
  if (result.file) {
    parts.push(
      result.inPackets
        ? `Backed up ${count(result.inPackets, 'Margin', 'Margins')} from ${count(result.episodes, 'episode', 'episodes')} as ${result.file.name}.`
        : `Saved ${result.file.name}.`,
    );
  } else {
    parts.push('Nothing was backed up.');
  }
  for (const failure of result.failed) {
    parts.push(`${count(failure.margins, 'Margin', 'Margins')} on “${failure.title}” couldn’t be backed up. ${describe(failure.error)}`);
  }
  if (result.unplaced) {
    parts.push(`${count(result.unplaced, 'Margin isn’t', 'Margins aren’t')} linked to an episode in this browser, so ${result.unplaced === 1 ? 'it wasn’t' : 'they weren’t'} backed up.`);
  }
  return { text: parts.join(' '), problem: !result.file || result.failed.length > 0 || result.unplaced > 0 };
}

/**
 * The packets in one file, however it came: a `.zip`'s packets, or the file itself. A file with no name (an opaque
 * Android content URI) is looked inside. Anything that isn't a `.zip` of packets goes to the packet reader as it is,
 * which says plainly when it isn't a Margin file. `archived` says the packets came out of a `.zip`, never that they are
 * the listener's own: only Restore a backup in Settings opens a file as that.
 */
export async function packetsToOpen(bytes: Uint8Array, fileName: string | undefined): Promise<Array<{ name: string | undefined; bytes: Uint8Array; archived: boolean }>> {
  if (isBackupArchive(fileName) || fileName === undefined) {
    const packets = await packetsInBackup(bytes).catch(() => []);
    if (packets.length > 0) return packets.map((p) => ({ ...p, archived: true }));
  }
  return [{ name: fileName, bytes, archived: false }];
}

/** Whether a file is named as a `.zip` of packets, as a backup is, rather than a single packet. */
export function isBackupArchive(fileName: string | undefined): boolean {
  return /\.zip$/i.test(fileName ?? '');
}

/** The packets inside a backup `.zip`, in archive order. Anything else, such as an older backup's loose audio, is skipped. */
export async function packetsInBackup(bytes: Uint8Array): Promise<Array<{ name: string; bytes: Uint8Array }>> {
  const entries = await readZip(bytes, {
    totalBytes: 1024 * 1024 * 1024,
    compressionRatio: 100,
    entryBytes: (path) => (path.toLowerCase().endsWith(PACKET_EXTENSION) ? 100 * 1024 * 1024 : 50 * 1024 * 1024),
  });
  const out: Array<{ name: string; bytes: Uint8Array }> = [];
  for (const [path, data] of entries) {
    if (!path.toLowerCase().endsWith(PACKET_EXTENSION)) continue;
    out.push({ name: path.slice(path.lastIndexOf('/') + 1), bytes: data });
  }
  return out;
}
