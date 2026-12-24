// The UI's view of the logic modules: `src/sources/` (#2983: podcast search, feed reading, Substack voice, the
// relay path) and `src/packet/` (#2984: `.spokenmargins` read and write, voice recording to AAC). The UI talks only
// to these interfaces; `services.ts` binds them to the real modules (#2979).
import type { AudioOrigin, Episode, Margin, PageMargin, PercentMargin, Show } from '../shared/model.ts';

/**
 * Thrown when a feed can't be read straight from the browser and the listener hasn't allowed the relay. It is the
 * sources module's own class, so `instanceof` works on what the real module throws.
 */
export { NeedsRelayConsent } from '../sources/errors.ts';
import type { ShowsAndEpisodes } from '../sources/search.ts';
import type { RecheckLook, RecheckSource } from './logic/episode-recheck.ts';
export type { EpisodeHit, ShowsAndEpisodes } from '../sources/search.ts';

export interface FeedRead {
  show: Show;
  episodes: Episode[];
}

export interface PostVoice {
  audioUrl: string;
  audioOrigin: AudioOrigin;
  durationSeconds?: number;
  /** The episode's own title, when the lookup names it (Apple's does; a quote link's episode needs it, #6376). */
  title?: string;
}

export interface SourcesPort {
  /** Shows matching a name, newest-followed state not included. */
  searchPodcasts(term: string): Promise<Show[]>;
  /** Shows and episodes matching a name (#5510); one search failing leaves the other's results. */
  searchShowsAndEpisodes(term: string): Promise<ShowsAndEpisodes>;
  /**
   * Reads a feed. Throws `NeedsRelayConsent` when the browser can't and `relayAllowed` is false. `fresh` is for a
   * refresh the listener tapped: through the server it asks for a copy no more than a minute old (#6544).
   */
  readFeed(feedUrl: string, options: { relayAllowed: boolean; fresh?: boolean }): Promise<FeedRead>;
  /**
   * Finds a Substack post's own voice. Called only when the listener taps the post (owner, 2026-10-21),
   * which is why the reason is part of the call.
   */
  findPostVoice(pageUrl: string, options: { relayAllowed: boolean; reason: 'listener-tap' }): Promise<PostVoice | null>;
  /**
   * Finds the audio of the Apple Podcasts episode a page names, through Apple's public lookup (#4783). Only for an
   * address `episodeVoice` calls `apple-lookup`, and only when the listener has opened the link or tapped the episode.
   * Null when Apple doesn't list that episode with audio and the show's own feed has no one item with `title` (Apple lists a
   * show's newest 200, so an older episode is found in the feed). Throws `NeedsRelayConsent` when the feed can't be read by
   * the browser and `relayAllowed` is false, and another error when the lookup or the feed couldn't be asked or answered.
   */
  findAppleEpisodeAudio(pageUrl: string, options: { relayAllowed: boolean; title: string }): Promise<PostVoice | null>;
  /**
   * Looks an episode whose audio stopped loading up once more (#6545), in `source` (logic/episode-recheck.ts picks it), and
   * says where it stands. Only after the listener's own Play failed. Throws `NeedsRelayConsent` when the feed can't be read
   * by the browser and `relayAllowed` is false; every other trouble is `failed`, never thrown.
   */
  recheckEpisodeAudio(source: RecheckSource, episode: Pick<Episode, 'title' | 'guid' | 'publishedAt'>, options: { relayAllowed: boolean }): Promise<RecheckLook>;
}

export interface RecordedVoice {
  blob: Blob;
  mimeType: string;
  durationSeconds: number;
}

export interface VoiceRecording {
  /** Stops and returns what was recorded. */
  stop(): Promise<RecordedVoice>;
  /** Stops and throws the recording away. */
  cancel(): void;
  /** The microphone's level now, 0 to 1, for the voice answer's wave (#5802). Absent where nothing measures it. */
  level?(): number;
}

export interface RecorderPort {
  /** Asks for the microphone and starts recording. Rejects when the browser or the listener says no. */
  start(): Promise<VoiceRecording>;
}

/** The episode a packet is about, as far as the packet says. */
export type PacketEpisode = Omit<Episode, 'id' | 'showId'> & { showTitle?: string; publisher?: string };

export interface PacketRead {
  contentDigest: string;
  /** The sender's name, when they gave one. */
  sender?: string;
  episode: PacketEpisode;
  /** Margins placed by time. Their `episodeId` is a placeholder until the importer places them. */
  margins: Margin[];
  /** Margins on an article's text, whether or not they can be placed. */
  textMarginCount: number;
  /** The article-text Margins that say how far through the article they sit, so they can be placed on its voice (#4421). */
  percentMargins: PercentMargin[];
  /**
   * Every Margin on the text's words, with the quote it sits on and its rough place when it has one (#5265): what the card
   * for a link the browser can't play lists. `percentMargins` stays the set the player places.
   */
  pageMargins: PageMargin[];
  /** The packet's `item.itemType` (`text`, `podcast`, `pdf`, `epub`, `other`), when it gave one: the card's nouns (#5265). */
  itemType?: string;
}

export interface PacketWritten {
  bytes: Uint8Array;
  fileName: string;
  mimeType: string;
  /** The packet's content digest: the `<digest>` in the `packet:<digest>:margin-000N` id its Margins have in a reply. */
  contentDigest: string;
  /** Ids of the Margins in the file, in the order the writer named them `margin-0001`, `margin-0002`, ... */
  included: string[];
  /** The app's words for Margins left out (no words to share), when any were. */
  notice?: string;
}

export interface PacketPort {
  /** Opens a `.spokenmargins` file. Throws a `PacketError` with a plain message when it can't. */
  readPacket(bytes: Uint8Array, fileName?: string): Promise<PacketRead>;
  /**
   * Writes one episode's Margins as a `.spokenmargins` file the iPhone app imports. `sender` is the name the friend
   * sees on it; none leaves the file unsigned. `purpose` is `'backup'` only for the listener's own backup, which keeps
   * the episode's audio link when its show's feed is private; anything sent is `'send'`, the default (#6555).
   */
  writePacket(episode: Episode, margins: readonly Margin[], show?: Show, sender?: string, purpose?: 'send' | 'backup'): Promise<PacketWritten>;
}

/**
 * On-device speech-to-text for voice Margins (`src/transcribe/`). The recording is decoded and transcribed in this
 * browser; the only request is the model's one download from Hugging Face, after the listener says yes.
 */
export interface TranscriberPort {
  /** Whether this browser can run the model at all. */
  supported(): boolean;
  /** What the listener downloads once, such as "28 MB". */
  readonly sizeLabel: string;
  /** Whether the model is already kept in this browser. */
  isDownloaded(): Promise<boolean>;
  /** Loads the model, downloading it the first time; progress is bytes of the known total. */
  prepare(onProgress?: (loaded: number, total: number) => void): Promise<'webgpu' | 'wasm'>;
  /** The words in a recording, or '' when none were heard. */
  transcribe(voice: Blob, onSegment?: (done: number, total: number) => void): Promise<{ text: string; ms: number; device: 'webgpu' | 'wasm' }>;
  /** Forgets the downloaded model. */
  remove(): Promise<void>;
  /** Stops a load or run that has gone quiet, keeping the downloaded model. */
  abandon(): void;
}

export interface Services {
  sources: SourcesPort;
  recorder: RecorderPort;
  packets: PacketPort;
  transcriber: TranscriberPort;
}
