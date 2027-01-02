// The words on the card a file shows before anything in it is stored (screens/FileArrival.tsx). A file's sender name is
// whatever the file says, so the card says so too. Plain TypeScript, so `npm run test:web` covers it.
import type { PacketRead } from '../ports.ts';
import { senderNameOrNone } from './reply-words.ts';

export interface ArrivedPacket {
  name: string | undefined;
  bytes: Uint8Array;
  read: PacketRead;
}

type Counted = Pick<PacketRead, 'margins' | 'pageMargins' | 'sender' | 'episode'>;

const marginCount = (read: Counted): number => read.margins.length + read.pageMargins.length;
const marginWords = (n: number): string => (n === 1 ? '1 Margin' : `${n} Margins`);

/** "Add 2 Margins from Ana?" when every packet names the same sender; otherwise only how many. */
export function fileArrivalTitle(reads: readonly Counted[]): string {
  const names = new Set(reads.map((read) => senderNameOrNone(read.sender)));
  const [only] = names;
  const from = names.size === 1 && only !== undefined ? ` from ${only}` : '';
  return `Add ${marginWords(reads.reduce((n, read) => n + marginCount(read), 0))}${from}?`;
}

/** One packet's line: what the Margins are on, and who the file says they are from. */
export function fileArrivalRow(read: Counted): { title: string; detail: string } {
  const show = read.episode.showTitle ?? read.episode.publisher;
  const from = senderNameOrNone(read.sender);
  return {
    title: read.episode.title,
    detail: [show, marginWords(marginCount(read)), from === undefined ? 'no name given' : `from ${from}`].filter(Boolean).join(' · '),
  };
}

/** Whether the card says where a backup goes: a `.zip` holding Margins with no name may be the listener's own. */
export function mayBeOwnBackup(reads: readonly Counted[], archived: boolean): boolean {
  return archived && reads.some((read) => senderNameOrNone(read.sender) === undefined);
}

export const FILE_ARRIVAL_WORDS = Object.freeze({
  explain: 'Nothing is added yet. A file can carry any name, so add it only if you were expecting it.',
  backup: 'Is this your own backup? Use Restore a backup in Settings, so your Margins stay yours. Added here, Margins with no name show as from “Your friend”.',
  settings: 'Go to Settings',
  add: 'Add Margins',
  leave: 'Don’t add',
});
