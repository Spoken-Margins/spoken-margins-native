// Opening a `.spokenmargins` file, however it arrives: the file picker on the Library and Margins tabs (#3039), a
// file dropped on the app, a file the installed app is opened with (desktop Chrome and Edge), (installed on Android)
// the share sheet through the service worker, or a share link (#3003), whose packet is fetched sealed and opened
// with the key in its `#` part. Each lands the listener on the first Margin's moment in Now Playing (#2979). A page
// opened at a link starts on the arrival page instead (screens/Arrival.tsx, #2168).
import { useCallback, useRef, type ReactNode } from 'react';
import { useData } from './data.tsx';
import { packetsToOpen } from './logic/backup.ts';
import { clipsToCompare, importSummary, placeImport, unnamedAuthorFor, type Arrival, type Landing, type PlacedImport } from './logic/import.ts';
import { learnVoiceKeys } from './logic/voice-key.ts';
import { kindNoun, opensListenCard } from './logic/arrival-card.ts';
import type { ArrivedPacket } from './logic/file-arrival.ts';
import type { PacketRead } from './ports.ts';
import { packetPickerAccept, packetRoute } from './logic/native-packets.ts';
import { plainError } from './logic/messages.ts';
import { NotSavedError } from './logic/storage.ts';
import { LINK_MESSAGES, ShareLinkError, openSharedPacket, type ParsedLink } from './logic/share-link.ts';
import { fetchReplyOutcome } from './logic/reply-box.ts';
import { fetchIntroMark, linkShareFetch } from './logic/intro-link.ts';
import { senderNameOrNone } from './logic/reply-words.ts';
import { usePlayer } from './player.tsx';
import { trackReplyBox } from './reply-boxes.ts';
import { services } from './services.ts';
import { useUi } from './ui.tsx';

/**
 * Stores one packet. `as` is `'backup'` only when the listener chose it under Restore a backup in Settings, so its unsigned
 * Margins are their own; otherwise it is a friend's. `alone`: it is the only packet being opened, so a text-kind file may open the listen-here card instead of
 * being stored (#5265).
 */
export type OpenMarginFile = (bytes: Uint8Array, fileName: string | undefined, as: 'file' | 'backup', alone?: boolean) => Promise<void>;

/** Opens one file from a picker, a drop or the system. `onlyFile`: nothing else came with it. */
export type OpenFile = (bytes: Uint8Array, fileName: string | undefined, onlyFile?: boolean) => Promise<void>;

/** Shows the listen-here card for a file's Margins on something the web app can't play (#5265). */
export type ListenToFile = (read: PacketRead) => void;
export type OpenShareLink = (parsed: ParsedLink) => Promise<void>;

/** Reads a packet, stores its Margins (and its episode, when new) and opens Now Playing at the first one. */
function useLandPacket(
  onLanded: (landing: Landing) => void,
  onListen?: ListenToFile,
): (
  bytes: Uint8Array,
  fileName: string | undefined,
  arrival: Arrival,
  alone?: boolean,
  onPlaced?: (episodeId: string, read: PacketRead, placed: PlacedImport) => void,
) => Promise<void> {
  const data = useData();
  const player = usePlayer();
  const { toast } = useUi();
  const dataRef = useRef(data);
  dataRef.current = data;

  return useCallback(
    async (bytes, fileName, arrival, alone = false, onPlaced) => {
      const read = await services.packets.readPacket(bytes, fileName);
      // A single file of Margins on a text's words opens the card that plays them here, before anything is written (#5265).
      if (onListen && opensListenCard(read, arrival, alone)) {
        onListen(read);
        return;
      }
      // The clips are compared before anything is placed, so a friend's voice Margin is never taken for one already here (#6184).
      await learnVoiceKeys(clipsToCompare(read, dataRef.current.episodes, dataRef.current.margins));
      const current = dataRef.current;
      const placed = placeImport(read, current.shows, current.episodes, undefined, current.margins, { unnamedAuthor: unnamedAuthorFor(arrival), backup: arrival === 'backup' });
      onPlaced?.(placed.episode.id, read, placed);
      if (placed.show) await current.follow(placed.show, [placed.episode]);
      else if (placed.newEpisode) await current.updateEpisode(placed.episode);
      for (const margin of placed.margins) await current.addMargin(margin);
      // A friend's item is the listener's to keep, even a copy that was moved out or removed. Quiet: never drops the landing.
      await current.addToLibrary(placed.episode.id, { quiet: true });
      toast(importSummary(placed, read.sender, kindNoun(read)));
      if (placed.landAt === undefined) return;
      await player.open(placed.episode.id, { at: placed.landAt, episode: placed.episode });
      onLanded({ episodeId: placed.episode.id, at: placed.landAt });
    },
    [player, toast, onLanded, onListen],
  );
}

/** Opens one Margin file and calls `onLanded` once Now Playing should show its moment. */
export function useOpenMarginFile(onLanded: (landing: Landing) => void, onListen?: ListenToFile): OpenMarginFile {
  const land = useLandPacket(onLanded, onListen);
  const { toast } = useUi();
  return useCallback(
    async (bytes, fileName, as, alone = false) => {
      try {
        await land(bytes, fileName, as, alone);
      } catch (error) {
        // A write that failed has already said what wasn't saved.
        if (!(error instanceof NotSavedError)) toast(`Couldn’t open ${fileName ?? 'the file'}. ${plainError(error)}`, 'problem');
      }
    },
    [land, toast],
  );
}

/** Opens a share link's Margins. A damaged link, or one whose packet won't open, says so plainly. */
export function useOpenShareLink(onLanded: (landing: Landing) => void): OpenShareLink {
  const land = useLandPacket(onLanded);
  const { toast } = useUi();
  const data = useData();
  const dataRef = useRef(data);
  dataRef.current = data;
  return useCallback(
    async (parsed) => {
      if (parsed.kind === 'none') {
        toast(LINK_MESSAGES.notALink, 'problem');
        return;
      }
      if (parsed.kind === 'damaged') {
        toast(LINK_MESSAGES.damaged, 'problem');
        return;
      }
      // The link's reply part (#4675), fetched beside the packet and never waited on.
      const replyFetch = fetchReplyOutcome(parsed.link);
      // Its sealed preview (#4784): an introduction link's Margins are marked once stored, and it takes no answers.
      const introFetch = fetchIntroMark(parsed.link);
      let stored!: () => void;
      const landed = new Promise<void>((resolve) => {
        stored = resolve;
      });
      let bytes: Uint8Array;
      try {
        bytes = await openSharedPacket(parsed.link);
      } catch (error) {
        toast(error instanceof ShareLinkError ? error.message : LINK_MESSAGES.damaged, 'problem');
        return;
      }
      try {
        await land(bytes, 'shared.spokenmargins', 'link', false, (episodeId, read, placed) => {
          const markIntro = async () => {
            await landed;
            await dataRef.current.markFromIntro(placed.margins.map((m) => m.id));
          };
          trackReplyBox(episodeId, linkShareFetch(replyFetch, introFetch, markIntro), senderNameOrNone(read.sender), read.contentDigest);
        });
      } catch (error) {
        // A write that failed has already said what wasn't saved. Otherwise it opened under the key but isn't a
        // packet this app can read.
        if (!(error instanceof NotSavedError)) toast(`${LINK_MESSAGES.damaged} ${plainError(error)}`, 'problem');
      } finally {
        stored();
      }
    },
    [land, toast],
  );
}

/** A file waiting for the listener's yes (screens/FileArrival.tsx): its packets, read, and nothing stored yet. */
export interface ArrivedFile {
  packets: ArrivedPacket[];
  /** The packets came out of a `.zip`, which may be the listener's own backup. */
  archived: boolean;
}

/**
 * The ways into the app for a file.
 * - `arrived`: a file the system handed over (the installed app's share target, the Android app). The listener didn't
 *   choose it inside the app, so it is always shown first and stored only after a tap.
 * - `picked`: a file chosen, dropped or double-clicked. One packet opens at once; a `.zip` is shown first, since it may be
 *   a friend's or the listener's own backup, and neither its name nor its contents say which.
 * - `restore`: a file chosen under Restore a backup in Settings. The only way a file's unsigned Margins are the listener's.
 *
 * `show` puts a file's card up and settles once it is answered and anything agreed to is stored. Files are taken one at a
 * time, whichever way they came, so nothing opens under a card and a second card waits for the first.
 */
export function useFileWays(open: OpenMarginFile, show: (file: ArrivedFile) => Promise<void>): { arrived: OpenFile; picked: OpenFile; restore: OpenFile } {
  const { toast } = useUi();
  const last = useRef<Promise<void>>(Promise.resolve());
  const inTurn = useCallback((work: () => Promise<void>): Promise<void> => {
    const mine = last.current.then(work);
    last.current = mine.catch(() => undefined);
    return mine;
  }, []);
  const ask = useCallback(
    async (packets: Awaited<ReturnType<typeof packetsToOpen>>) => {
      const readable: ArrivedPacket[] = [];
      for (const { bytes, name } of packets) {
        try {
          readable.push({ bytes, name, read: await services.packets.readPacket(bytes, name) });
        } catch (error) {
          toast(`Couldn’t open ${name ?? 'the file'}. ${plainError(error)}`, 'problem');
        }
      }
      if (readable.length > 0) await show({ packets: readable, archived: packets.some((p) => p.archived) });
    },
    [show, toast],
  );
  const arrived = useCallback<OpenFile>((bytes, fileName) => inTurn(async () => ask(await packetsToOpen(bytes, fileName))), [ask, inTurn]);
  const picked = useCallback<OpenFile>(
    (bytes, fileName, onlyFile = false) =>
      inTurn(async () => {
        const packets = await packetsToOpen(bytes, fileName);
        if (packets.some((p) => p.archived)) await ask(packets);
        else await open(bytes, fileName, 'file', onlyFile);
      }),
    [ask, open, inTurn],
  );
  const restore = useCallback<OpenFile>(
    (bytes, fileName) =>
      inTurn(async () => {
        for (const packet of await packetsToOpen(bytes, fileName)) await open(packet.bytes, packet.name, 'backup');
      }),
    [open, inTurn],
  );
  return { arrived, picked, restore };
}

/** Files from a drop or a picker, one at a time. */
export async function openFiles(files: Iterable<File>, open: OpenFile): Promise<void> {
  const all = [...files];
  for (const file of all) await open(new Uint8Array(await file.arrayBuffer()), file.name, all.length === 1);
}

/**
 * The Margin file picker: `input` goes once on a screen, and `choose` opens it from any button there. The input keeps
 * `data-testid="margin-file"` for the end-to-end tests; Settings' Restore a backup names its own.
 */
export function useMarginFilePicker(open: OpenFile, testId = 'margin-file'): { choose: () => void; input: ReactNode } {
  const picker = useRef<HTMLInputElement>(null);
  const choose = useCallback(() => picker.current?.click(), []);
  const input = (
    <input
      ref={picker}
      type="file"
      accept={packetPickerAccept(packetRoute())}
      hidden
      data-testid={testId}
      onChange={(event) => {
        const files = Array.from(event.target.files ?? []);
        event.target.value = '';
        void openFiles(files, open);
      }}
    />
  );
  return { choose, input };
}
