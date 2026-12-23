// The one place the UI's ports are bound to implementations: `src/sources/` (#2983) and `src/packet/` (#2984).
// No component imports those modules directly, so a test or a later swap changes only this file.
import { readPacket } from '../packet/read.ts';
import { recordVoiceMargin } from '../packet/record.ts';
import { writePacket } from '../packet/write.ts';
import { packetShowFor } from './logic/import.ts';
import { downloadSizeLabel } from '../transcribe/catalog.ts';
import { createTranscriber } from '../transcribe/client.ts';
import type { PacketPort, RecorderPort, Services, SourcesPort, TranscriberPort } from './ports.ts';

/**
 * The share-link server's origin, whose `/api/v1/relay` reads feeds a browser may not (#2985). Set at build time
 * (`VITE_RELAY_ORIGIN`); empty means this build has no relay, and a blocked feed says so after asking.
 */
export const RELAY_ORIGIN: string = ((import.meta.env.VITE_RELAY_ORIGIN as string | undefined) ?? '').trim();

/** Search, feeds and voice lookups only work online, so they load on first use, outside the offline shell (#6248). */
const online = () => import('./online-sources.ts');

const relayBase = (): { relayBase?: string } => (RELAY_ORIGIN ? { relayBase: RELAY_ORIGIN } : {});

const sources: SourcesPort = {
  searchPodcasts: async (term) => (await online()).searchPodcasts(term),
  searchShowsAndEpisodes: async (term) => (await online()).searchShowsAndEpisodes(term),
  async readFeed(feedUrl, { relayAllowed, fresh }) {
    const { show, episodes } = await (await online()).readFeed(feedUrl, { consent: relayAllowed, ...relayBase(), reason: 'feed-refresh', fresh });
    return { show, episodes };
  },
  async findPostVoice(pageUrl, { relayAllowed }) {
    const voice = await (await online()).readSubstackVoice(pageUrl, { consent: relayAllowed, ...relayBase() });
    if (!voice) return null;
    return {
      audioUrl: voice.audioUrl,
      audioOrigin: voice.origin,
      ...(voice.durationSeconds !== undefined && { durationSeconds: voice.durationSeconds }),
    };
  },
  async findAppleEpisodeAudio(pageUrl, { relayAllowed, title }) {
    const found = await (await online()).findAppleEpisodeAudio(pageUrl, { feed: { title, consent: relayAllowed, ...relayBase() } });
    if (!found) return null;
    return {
      audioUrl: found.audioUrl,
      audioOrigin: found.audioOrigin,
      ...(found.durationSeconds !== undefined && { durationSeconds: found.durationSeconds }),
      ...(found.title !== undefined && { title: found.title }),
    };
  },
};

const recorder: RecorderPort = {
  start: () => recordVoiceMargin(),
};

const packets: PacketPort = {
  async readPacket(bytes, fileName) {
    const read = await readPacket(bytes, fileName === undefined ? {} : { fileName });
    const { itemType, ...episode } = read.episode;
    return {
      contentDigest: read.contentDigest,
      ...(itemType && { itemType }),
      ...(read.sender && { sender: read.sender }),
      episode,
      margins: read.margins,
      textMarginCount: read.textMargins.length,
      percentMargins: read.percentMargins,
      pageMargins: read.pageMargins,
    };
  },
  async writePacket(episode, margins, holder, sender, purpose) {
    // A "Shared by …" holder is not the episode's show; the packet names the show the friend's packet named (#4689).
    const show = packetShowFor(holder, episode);
    const written = await writePacket(episode, margins, { ...(show && { show }), ...(sender && { sender }), ...(purpose && { purpose }) });
    return {
      bytes: written.bytes,
      fileName: written.fileName,
      mimeType: written.mimeType,
      contentDigest: written.contentDigest,
      included: written.included,
      ...(written.notice && { notice: written.notice }),
    };
  },
};

// Nothing starts until the listener turns transcription on: the worker and the model load on the first prepare().
const transcriber: TranscriberPort = Object.assign(createTranscriber(), { sizeLabel: downloadSizeLabel() });

export const services: Services = { sources, recorder, packets, transcriber };
