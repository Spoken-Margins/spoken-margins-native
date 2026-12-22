// One answer, sent through the link's reply box in one tap (#5802): the same packet "Send to <sender>" in the Share section
// writes (#4675), holding only this Margin, so the sender's phone opens it with the importer it already has. On success
// the Margin is marked sent, as the Share section marks it, so its row shows the Sent tag and a reopened link knows.
import type { Episode, Margin, Show } from '../shared/model.ts';
import { capacitorBridge } from '../sources/native-http.ts';
import type { DataApi } from './data.tsx';
import { downloadFile } from './download.ts';
import type { ShareEnd } from './logic/app-invite.ts';
import { shareNativePacket } from './logic/native-packets.ts';
import { answerRetryKey, postAnswer, type ReplyFailure } from './logic/reply-box.ts';
import { fileInsteadLabel, sendsThroughLink, type FileFallback } from './logic/reply-send.ts';
import { senderForPacket, sendFile } from './logic/share-send.ts';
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
  // A "Try again" of this same answer sends the first try's sealed bytes, so it is never kept twice (#6538).
  const result = await postAnswer(box.box, written.bytes, undefined, undefined, answerRetryKey([margin], name ?? ''));
  if (result.kind === 'failed') {
    // The box can't take answers any more: a reload shows today's Share section (#5419).
    if (result.failure === 'ended') forgetReplyBox(episode.id, box.box.linkId);
    return { kind: 'failed', failure: result.failure };
  }
  await data.markSentThrough(written.included, box.box.linkId).catch((error: unknown) => console.warn('Could not mark which Margins were sent.', error));
  data.addSharedAs(written).catch((error: unknown) => console.warn('Could not keep which packet a Margin was shared in.', error));
  return written.notice ? { kind: 'sent', notice: written.notice } : { kind: 'sent' };
}

const PACKET_TYPE = 'application/vnd.spokenmargins.package+zip';

/** How this page hands over a file: Android's share sheet in the app, the system share sheet where there is one, else a download. */
export function answerFileRoute(): FileFallback {
  if (capacitorBridge()) return 'native';
  try {
    return typeof navigator.canShare === 'function' && navigator.canShare({ files: [new File([], 'x.spokenmargins', { type: PACKET_TYPE })] }) ? 'send' : 'save';
  } catch {
    return 'save';
  }
}

/** "Send as a file instead", "Save as a file instead" or "Save or send instead", for this page. */
export function answerFileLabel(): string {
  return fileInsteadLabel(answerFileRoute());
}

/**
 * After a send that failed (#5802, Design: "Try again and Send as a file instead"): the same one-Margin packet as a file,
 * through the share sheet where there is one, else downloaded. A sheet the browser refuses falls back to the download.
 */
export async function answerAsFile(
  data: Pick<DataApi, 'addSharedAs'>,
  episode: Episode,
  show: Show | undefined,
  margin: Margin,
  name: string | undefined,
): Promise<ShareEnd> {
  const written = await services.packets.writePacket(episode, [margin], show, senderForPacket(name ?? ''));
  data.addSharedAs(written).catch((error: unknown) => console.warn('Could not keep which packet a Margin was shared in.', error));
  const route = answerFileRoute();
  const bridge = capacitorBridge();
  if (route === 'native' && bridge) return shareNativePacket(bridge, written.bytes, written.fileName, episode.title);
  const file = new File([written.bytes as BlobPart], written.fileName, { type: written.mimeType });
  if (route === 'send') {
    const outcome = await sendFile((shared) => navigator.share(shared), file, episode.title);
    if (outcome !== 'refused') return outcome;
  }
  downloadFile(file);
  return 'saved';
}
