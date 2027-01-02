// Reads a response's body up to a size, so an answer larger than anything the link server keeps is dropped as it
// arrives instead of being held in memory. Plain TypeScript, so the node tests cover it.

/** The body ran past the most the caller takes. */
export class BodyTooLargeError extends Error {
  constructor(max: number) {
    super(`The answer is larger than ${max} bytes.`);
    this.name = 'BodyTooLargeError';
  }
}

/** The whole body, or `BodyTooLargeError` as soon as more than `max` bytes are announced or have arrived. */
export async function readCapped(response: Response, max: number): Promise<Uint8Array> {
  if (Number(response.headers.get('content-length') ?? 0) > max) {
    void response.body?.cancel().catch(() => undefined);
    throw new BodyTooLargeError(max);
  }
  if (!response.body) return new Uint8Array();
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > max) {
      void reader.cancel().catch(() => undefined);
      throw new BodyTooLargeError(max);
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let at = 0;
  for (const chunk of chunks) {
    out.set(chunk, at);
    at += chunk.length;
  }
  return out;
}
