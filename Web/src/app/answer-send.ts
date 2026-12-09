// One answer, sent through the link's reply box in one tap (#5802): the same packet "Send to <sender>" in the Share section
// writes (#4675), holding only this Margin, so the sender's phone opens it with the importer it already has. On success
// the Margin is marked sent, as the Share section marks it, so its row shows the Sent tag and a reopened link knows.
import type { Episode, Margin, Show } from '../shared/model.ts';
import type { DataApi } from './data.tsx';
import { postAnswer, type ReplyFailure } from './logic/reply-box.ts';
import { sendsThroughLink } from './logic/reply-send.ts';
import { senderForPacket } from './logic/share-send.ts';
import { forgetReplyBox, type ReplyBoxState } from './reply-boxes.ts';
import { services } from './services.ts';

export type ReadyBox = Extract<ReplyBoxState, { kind: 'ready' }>;

export type AnswerSent = { kind: 'sent'; notice?: string } | { kind: 'failed'; failure: ReplyFailure };

/** Whether this Margin can go through this link's box: a reply only to a Margin from the link's own packet. */
export function answerFitsBox(margin: Pick<Margin, 'replyToId'>, box: ReadyBox): boolean {
  return sendsThroughLink(margin as Margin, box.packetDigest);
}

/** Writes `margin` as a packet and posts it to the box. Throws only on a write that failed before anything was sent. */
export async function sendAnswer(
  data: Pick<DataApi, 'markSentThrough' | 'addSharedAs'>,
  episode: Episode,
  show: Show | undefined,
  margin: Margin,
  box: ReadyBox,
  name: string | undefined,
): Promise<AnswerSent> {
  const written = await services.packets.writePacket(episode, [margin], show, senderForPacket(name ?? ''));
  const result = await postAnswer(box.box, written.bytes);
  if (result.kind === 'failed') {
    // The box can't take answers any more: a reload shows today's Share section (#5419).
    if (result.failure === 'ended') forgetReplyBox(episode.id, box.box.linkId);
    return { kind: 'failed', failure: result.failure };
  }
  await data.markSentThrough(written.included, box.box.linkId).catch((error: unknown) => console.warn('Could not mark which Margins were sent.', error));
  data.addSharedAs(written).catch((error: unknown) => console.warn('Could not keep which packet a Margin was shared in.', error));
  return written.notice ? { kind: 'sent', notice: written.notice } : { kind: 'sent' };
}
