// The web app's shared data model. Every module (`app`, `sources`, `packet`) imports these types and no
// module redefines them, so threads working in parallel agree on shapes. Field names follow the app's
// contracts where one exists (`Contracts/schemas/`); `packet` maps between these and the packet format.
//
// Logic modules are plain TypeScript run by Node 24's type stripping: erasable syntax only (no `enum`,
// no `namespace`, no parameter properties), and relative imports carry their `.ts` extension.

import type { LandmarkClip } from './landmark/hashes.ts';

/** A podcast or Substack publication the listener follows. */
export interface Show {
  id: string;
  kind: 'podcast' | 'substack';
  title: string;
  author?: string;
  /** The RSS feed. A Substack's is `https://<name>.substack.com/feed`. */
  feedUrl: string;
  /** The show's own web page, when the feed names one. */
  siteUrl?: string;
  artworkUrl?: string;
  /** iTunes collection id, when the show came from search. */
  itunesId?: number;
  followedAt: string;
  /** When the feed was last read successfully by a refresh (#2977). Unset until the first refresh after following. */
  refreshedAt?: string;
  /**
   * When the listener unfollowed the show, as an ISO date (#4426). The record and its episodes stay stored; the show
   * leaves Following and refresh stops reading it. Absent (never `undefined`) on a followed show.
   */
  unfollowedAt?: string;
}

/** Where an episode's audio comes from. Substack posts play the publisher's or Substack's own voice. */
export type AudioOrigin = 'podcast-enclosure' | 'substack-voiceover' | 'substack-generated-voice';

/** One playable episode or Substack post. */
export interface Episode {
  id: string;
  showId: string;
  title: string;
  /** The feed item's guid, the strongest identity when packets are matched across devices. */
  guid?: string;
  /** The episode's or post's public page. */
  pageUrl?: string;
  /** Unset for a Substack post whose voice is found only when the listener taps it. */
  audioUrl?: string;
  audioOrigin?: AudioOrigin;
  durationSeconds?: number;
  publishedAt?: string;
  /**
   * The show's own title as a friend's packet named it, kept only on an episode filed under a "Shared by …" holder (#4689).
   * The holder's title is the web's, not the show's, so a reply packet carries this one instead.
   */
  showTitle?: string;
  /**
   * The show's feed as a friend's packet named it (`item.source`, a podcast feed), kept on an episode filed under a
   * "Shared by …" holder, whose own `feedUrl` is empty (#6545). Read once when the episode's audio stops loading, to find
   * the address the show gives now; a reply packet names it again. Absent on older records and on packets that name none.
   */
  sourceFeedUrl?: string;
  /**
   * When a friend's file or link last landed on this episode, filed under that sender's holder (#6546), as an ISO date.
   * It orders the friend on Following. Kept in this browser only and never written to a packet; absent on older records.
   */
  arrivedAt?: string;
}

/** A Margin, anchored by time in its episode's audio. */
export interface Margin {
  id: string;
  episodeId: string;
  /** Seconds into the episode's audio where the Margin sits. */
  atSeconds: number;
  createdAt: string;
  /** Written text, or the transcript of a voice Margin when one exists. */
  text?: string;
  /** A voice Margin's audio. Packets carry only AAC in an `.m4a` container. */
  voice?: { blob: Blob; mimeType: string; durationSeconds: number };
  /** Set on Margins imported from someone else's packet. */
  author?: string;
  /**
   * Where this Margin travelled when the listener shared it (#4174): one `packet:<digest>:margin-000N` per packet it
   * went out in, which is the id a friend's reply to it carries as `replyToId`. Set on the share path only, never
   * written into a packet. Absent on a Margin that was never shared, or shared before this was kept.
   */
  sharedAs?: string[];
  /**
   * The share link whose reply box this Margin went back through (#4675, "Send to <sender>"): the link's id, set after
   * the server took the post. Never written into a packet. Absent on a Margin never sent that way.
   */
  sentThrough?: string;
  /** The Margin this one answers (2026-10-25 call: recorded during a friend's Margin = a reply). */
  replyToId?: string;
  /**
   * The Margin this one answered before the listener chose "Stop replying" (#4107). Only `replyToId` is ever written to a
   * packet, so a stopped reply goes out as the listener's own Margin; this keeps the link so "Reply to …" can put it back.
   */
  formerReplyToId?: string;
  /**
   * The sender's ask, carried from the packet's `readAloud: false` on a written Margin (#3445): the browser's voice
   * doesn't read it, though its words still show. Only ever `false`; absent means read aloud.
   */
  readAloud?: false;
  /**
   * How much of the episode the sender asked their friend to hear before this Margin, in seconds, 0 to 300, from the
   * packet's `leadInMs` (#4171). Absent means the usual 20 seconds. Never written to a packet by the web.
   */
  leadInSeconds?: number;
  /**
   * The length of the copy this Margin was made on, in seconds (#4614, #4175): from the packet's `item.durationMs` for a
   * friend's Margin on a podcast, from the player for the listener's own. A podcast with dynamic ads is a different file
   * on each request, so the player compares this with the copy it loaded. Absent when the length is unknown.
   */
  copyLengthSeconds?: number;
  /**
   * The listener starred their own Margin to share (#4172): Share starts only the starred ones ticked, as the iPhone app's
   * does. Kept in this browser only. It is never written to a packet or a backup, so a restored Margin comes back unstarred.
   * Only ever `true`; absent means not starred.
   */
  starred?: true;
  /**
   * This friend's Margin came in through an introduction link (#4784): the link's sealed preview said answers stay with
   * each listener, so the Share section never names the sender as a destination. Kept in this browser only, like
   * `heard`: never written to a packet. Only ever `true`; absent means an ordinary friend's Margin.
   */
  fromIntro?: true;
  /**
   * The listener has listened to some of this friend's Margin (part of #3216): its clip or its read-aloud words started.
   * Reading or looking at it never sets this. Kept in this browser only, like `starred`: never written to a packet or a
   * backup. Only ever `true`; absent means not heard yet.
   */
  heard?: true;
  /**
   * The source text just before a friend's Margin, from the packet's anchor (`prefix`), for the Margins tab's "After …"
   * line. Kept in this browser only; the packet writer never reads it.
   */
  leadIn?: string;
  /**
   * The open fingerprints of the 8 seconds before this podcast Margin and, when the copy had them, the 8 seconds after
   * (#6017), in the copy it was made on. Recorded on the listener's own Margin after it is saved, read from a friend's
   * packet's `landmark_fingerprints` part on theirs. Written into the packet's optional part; nothing else reads it.
   */
  landmark?: MarginLandmark;
  /**
   * Set in memory only, never stored or written into a packet: while a friend's Margin is placed on the copy this
   * listener plays (#6017), `atSeconds` holds the placed time and this holds the sender's. The data layer and the packet
   * writer put the sender's time back before anything is kept (logic/landmark-place.ts `withoutPlacement`).
   */
  senderAtSeconds?: number;
}

/** A Margin's landmark clips (#6017): times are milliseconds in the copy the Margin was made on. */
export interface MarginLandmark {
  clip: LandmarkClip;
  after?: LandmarkClip;
}

/**
 * A Margin a friend left on an article's words, with no time of its own: it carries how far through the article it
 * sits, and goes where that percent of the audio that plays the article reaches (#4421).
 */
export interface PercentMargin {
  /** The Margin, ready to store once placed. `atSeconds` is 0 until then. */
  margin: Margin;
  /** How far through the article it sits, 0 to 100, as the sender's app measured it. */
  percent: number;
}

/**
 * A Margin a friend left on a text's words, as the card for a link the browser can't play lists it (#5265): with the
 * words it sits on (`quote`, the anchor's exact text) and how far through it sits, when the packet says.
 */
export interface PageMargin {
  /** The Margin, with `atSeconds` 0: it has no time of its own. */
  margin: Margin;
  /** How far through the text it sits, 0 to 100, when the sender's app measured it. */
  percent?: number;
  /** The words the Margin sits on, when the packet carries them. */
  quote?: string;
}

/** Where the listener left off in an episode. */
export interface PlaybackPosition {
  episodeId: string;
  seconds: number;
  updatedAt: string;
}
