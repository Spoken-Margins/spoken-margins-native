// An answer from the listen-here card (#6054): the card for an article, PDF, book or episode the browser can't play has
// no player and, for a text, nothing stored in the web Library. So the answer is built here from the packet as read: it
// answers that Margin (`replyToId`, the packet's own `packet:<digest>:margin-000N` id) at that Margin's place, and goes
// out in the same one-Margin packet Now Playing's one-tap answer writes (answer-send.ts, packet/write.ts), naming the
// item by the packet's own title and address, so the sender's phone files it on their copy, next to the Margin it answers.
// No DOM here, so `npm run test:web` covers it (card-answer.test.ts).
import type { Episode, Margin } from '../../shared/model.ts';
import type { PacketRead } from '../ports.ts';
import type { ReplyBox, ReplyFetchOutcome } from './reply-box.ts';
import { senderNameOrNone } from './reply-words.ts';

/** The reply box a card's answer goes through: as the Share section reads it (reply-boxes.ts, `ready`). */
export interface CardBox {
  kind: 'ready';
  box: ReplyBox;
  sender: string | undefined;
  packetDigest: string;
}

/** The box for this card, once the link's reply part settled: a box that takes answers, or none (no part, an intro link, offline). */
export function cardBox(outcome: ReplyFetchOutcome, read: Pick<PacketRead, 'sender' | 'contentDigest'>): CardBox | undefined {
  if (outcome.kind !== 'box') return undefined;
  return { kind: 'ready', box: outcome.box, sender: senderNameOrNone(read.sender), packetDigest: read.contentDigest };
}

/**
 * The item an answer names: the packet's own title and public addresses, never anything of this browser's. `id` is the
 * id the card's Margins carry (the read's placeholder `packet:<digest>`, or the stored copy's for an episode).
 */
export function cardAnswerEpisode(read: Pick<PacketRead, 'episode'>, id: string): Episode {
  const e = read.episode;
  return {
    id,
    showId: '',
    title: e.title,
    ...(e.guid !== undefined && { guid: e.guid }),
    ...(e.pageUrl !== undefined && { pageUrl: e.pageUrl }),
    ...(e.audioUrl !== undefined && { audioUrl: e.audioUrl }),
    ...(e.audioOrigin !== undefined && { audioOrigin: e.audioOrigin }),
    ...(e.durationSeconds !== undefined && { durationSeconds: e.durationSeconds }),
    ...(e.publishedAt !== undefined && { publishedAt: e.publishedAt }),
    ...(e.showTitle !== undefined && { showTitle: e.showTitle }),
  };
}

/**
 * The answer to `parent`: at its place (a Margin on the text's words has none of its own, so 0, as the packet reader
 * gives it), answering it by its packet id. Words for a typed answer, or a voice for a spoken one; a voice with no words
 * gets the writer's placeholder words, as every voice Margin the web shares does (#3025).
 */
export function cardAnswerMargin(
  parent: Pick<Margin, 'id' | 'episodeId' | 'atSeconds'>,
  fields: { id: string; createdAt: Date; text?: string; voice?: NonNullable<Margin['voice']> },
): Margin {
  const text = fields.text?.trim();
  return {
    id: fields.id,
    episodeId: parent.episodeId,
    atSeconds: parent.atSeconds,
    createdAt: fields.createdAt.toISOString(),
    ...(text && { text }),
    ...(fields.voice && { voice: fields.voice }),
    replyToId: parent.id,
  };
}

