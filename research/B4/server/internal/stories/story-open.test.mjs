// The browser half of a private story (#851), checked against the vector the Swift and Go tests use.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import {
  DamagedStoryError,
  PART,
  followerPublicKey,
  hex,
  importFollowerKey,
  invite,
  itemStatement,
  keyInfo,
  keysStatement,
  openFrame,
  openItem,
  openStoryKey,
  sealFrame,
  statement,
  storyID,
  u64,
  verify,
  concat,
} from './story-open.mjs';

const v = JSON.parse(readFileSync(new URL('../../../contracts/fixtures/story-sealing-vector.json', import.meta.url), 'utf8'));
const fromHex = (s) => new Uint8Array(Buffer.from(s, 'hex'));
const fromB64 = (s) => new Uint8Array(Buffer.from(s, 'base64'));
const damaged = (e) => e instanceof DamagedStoryError;

const id = fromHex(v.storyIDHex);
const posterKey = fromHex(v.posterPublicKeyHex);
const seat = fromHex(v.seatIDHex);
const copy = fromB64(v.keyCopy.sealedBase64);
const item = {
  item: fromHex(v.item.itemIDHex),
  epoch: v.epoch,
  wrapped: fromB64(v.item.wrappedKeyBase64),
  body: fromB64(v.item.bodyBase64),
};

test('the story id comes from the poster key', async () => {
  assert.equal(hex(await storyID(posterKey)), v.storyIDHex);
});

test('every statement has the vector bytes and its signature verifies', async () => {
  const inv = await invite(fromHex(v.invite.secretHex));
  const built = {
    'sm-story-create-v1': statement('sm-story-create-v1', id, posterKey),
    'sm-story-invite-v1': statement('sm-story-invite-v1', id, inv.id, fromHex(v.invite.proofHashHex), u64(v.expiryHour)),
    'sm-story-seat-v1': statement('sm-story-seat-v1', id, seat, inv.id, fromHex(v.follower.publicKeyHex)),
    'sm-story-decline-v1': statement('sm-story-decline-v1', id, inv.id),
    'sm-story-keys-v1': keysStatement(id, v.epoch, [{ seat, data: copy }]),
    'sm-story-item-v1': await itemStatement(id, item.item, item.epoch, item.wrapped, item.body),
    'sm-story-remove-v1': statement('sm-story-remove-v1', id, seat),
    'sm-story-read-v1': statement('sm-story-read-v1', id, u64(v.unixMinute)),
  };
  assert.equal(v.statements.length, Object.keys(built).length);
  for (const s of v.statements) {
    assert.equal(hex(built[s.label]), s.bytesHex, s.label);
    assert.ok(await verify(posterKey, built[s.label], fromHex(s.signatureHex)), s.label);
  }
  const changed = statement('sm-story-remove-v1', id, new Uint8Array(16));
  assert.equal(await verify(posterKey, changed, fromHex(v.statements[6].signatureHex)), false);
});

test('the invite derivations and the join note match', async () => {
  const inv = await invite(fromHex(v.invite.secretHex));
  assert.equal(hex(inv.id), v.invite.idHex);
  assert.equal(hex(inv.proof), v.invite.proofHex);
  assert.equal(hex(inv.joinKey), v.invite.joinKeyHex);
  const note = await openFrame(fromB64(v.joinNote.sealedBase64), PART.joinNote, inv.joinKey, concat(id, inv.id));
  assert.equal(new TextDecoder().decode(note), v.joinNote.plaintext);
  const again = await sealFrame(note, PART.joinNote, inv.joinKey, concat(id, inv.id), fromHex(v.joinNote.nonceHex));
  assert.equal(Buffer.from(again).toString('base64'), v.joinNote.sealedBase64);
});

test('the key copy opens with HPKE written on WebCrypto, and the item opens with it', async () => {
  const priv = await importFollowerKey(fromHex(v.follower.privateKeyHex));
  const pub = await followerPublicKey(priv);
  assert.equal(hex(pub), v.follower.publicKeyHex);
  assert.equal(hex(keyInfo(id, seat, v.epoch)), v.keyCopy.infoHex);
  const storyKey = await openStoryKey(copy, priv, pub, id, seat, v.epoch);
  assert.equal(hex(storyKey), v.storyKeyHex);
  assert.deepEqual(await openItem(item, id, storyKey), fromB64(v.item.packetBase64));
});

test('a copy for another epoch, seat or key, and a moved item, do not open', async () => {
  const priv = await importFollowerKey(fromHex(v.follower.privateKeyHex));
  const pub = await followerPublicKey(priv);
  await assert.rejects(openStoryKey(copy, priv, pub, id, seat, v.epoch + 1), damaged);
  await assert.rejects(openStoryKey(copy, priv, pub, id, new Uint8Array(16), v.epoch), damaged);
  const stranger = await importFollowerKey(new Uint8Array(32).fill(9));
  await assert.rejects(openStoryKey(copy, stranger, await followerPublicKey(stranger), id, seat, v.epoch), damaged);
  const storyKey = fromHex(v.storyKeyHex);
  await assert.rejects(openItem({ ...item, epoch: item.epoch + 1 }, id, storyKey), damaged);
  await assert.rejects(openItem({ ...item, item: new Uint8Array(16) }, id, storyKey), damaged);
  await assert.rejects(openItem(item, new Uint8Array(16), storyKey), damaged);
  await assert.rejects(openItem({ ...item, body: item.body.slice(0, 10) }, id, storyKey), damaged);
});
