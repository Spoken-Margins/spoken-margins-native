import { test } from 'node:test';
import assert from 'node:assert/strict';
import { BodyTooLargeError, readCapped } from './capped-body.ts';

test('a body up to the limit is read whole; one byte more is refused, announced or not', async () => {
  const bytes = (n: number) => Uint8Array.from({ length: n }, (_, i) => i % 251);
  for (const n of [0, 1, 9, 10]) assert.deepEqual(await readCapped(new Response(bytes(n)), 10), bytes(n));
  await assert.rejects(readCapped(new Response(bytes(11)), 10), BodyTooLargeError);
  await assert.rejects(readCapped(new Response(bytes(1), { headers: { 'content-length': '11' } }), 10), BodyTooLargeError);
  assert.deepEqual(await readCapped(new Response(null), 10), new Uint8Array());
});

test('chunks are joined in order', async () => {
  const parts = [[1, 2], [3], [], [4, 5, 6]].map((p) => Uint8Array.from(p));
  const body = new ReadableStream<Uint8Array>({ start: (c) => { for (const p of parts) c.enqueue(p); c.close(); } });
  assert.deepEqual(await readCapped(new Response(body), 6), Uint8Array.from([1, 2, 3, 4, 5, 6]));
});
