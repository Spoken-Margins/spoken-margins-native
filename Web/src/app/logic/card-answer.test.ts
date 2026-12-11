import assert from 'node:assert/strict';
import { test } from 'node:test';

import { writePacket } from '../../packet/write.ts';
import { readPacket } from '../../packet/read.ts';
import { cardAnswerEpisode, cardAnswerMargin, cardBox } from './card-answer.ts';
import type { ReplyBox } from './reply-box.ts';

const DIGEST = 'a'.repeat(64);
const parent = { id: `packet:${DIGEST}:margin-0002`, episodeId: `packet:${DIGEST}`, atSeconds: 0 };
const article = {
  episode: { itemType: 'text', title: 'An essay on an ordinary site', pageUrl: 'https://example.com/essay', publisher: 'Example Publisher' },
};

test('the answer answers its Margin by the packet id, at its place, with the trimmed words', () => {
  const at = new Date('2026-12-10T12:00:00Z');
  const m = cardAnswerMargin(parent, { id: 'a-1', createdAt: at, text: '  Agreed.  ' });
  assert.deepEqual(m, { id: 'a-1', episodeId: parent.episodeId, atSeconds: 0, createdAt: at.toISOString(), text: 'Agreed.', replyToId: parent.id });
  // A timed Margin (an episode with no audio): the answer sits at its moment.
  assert.equal(cardAnswerMargin({ ...parent, atSeconds: 125 }, { id: 'a-2', createdAt: at, text: 'x' }).atSeconds, 125);
  // Only whitespace: no words at all, not an empty string.
  assert.equal('text' in cardAnswerMargin(parent, { id: 'a-3', createdAt: at, text: '   ' }), false);
});

test('the item an answer names is the packet’s own, never the publisher or anything of this browser’s', () => {
  const e = cardAnswerEpisode(article, parent.episodeId);
  assert.deepEqual(e, { id: parent.episodeId, showId: '', title: 'An essay on an ordinary site', pageUrl: 'https://example.com/essay' });
});

test('a box only from a reply part that opened; gone (an intro link) and unreachable give none', () => {
  const box = { linkId: 'l', boxId: 'b' } as unknown as ReplyBox;
  const read = { sender: ' Maya ', contentDigest: DIGEST };
  assert.deepEqual(cardBox({ kind: 'box', box }, read), { kind: 'ready', box, sender: 'Maya', packetDigest: DIGEST });
  assert.equal(cardBox({ kind: 'gone' }, read), undefined);
  assert.equal(cardBox({ kind: 'unreachable' }, read), undefined);
});

test('the answer to an article Margin goes out as a reply the packet reader reads back: its parent, its words, the article’s address', async () => {
  const answer = cardAnswerMargin(parent, { id: 'a-1', createdAt: new Date('2026-12-10T12:00:00Z'), text: 'Typed back.' });
  const written = await writePacket(cardAnswerEpisode(article, parent.episodeId), [answer], { sender: 'Sam' });
  const read = await readPacket(written.bytes);
  assert.equal(read.sender, 'Sam');
  assert.equal(read.margins.length, 1);
  assert.equal(read.margins[0].text, 'Typed back.');
  assert.equal(read.margins[0].replyToId, parent.id);
  assert.equal(read.episode.pageUrl, 'https://example.com/essay');
  assert.equal(read.episode.title, 'An essay on an ordinary site');
  // One conversation: the reply names its parent packet and Margin, which the sender's phone matches (ReplyParentItemMatch).
  assert.equal(Object.keys(read.conversationIds ?? {}).length, 1);
});
