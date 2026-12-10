// A fake constant-bitrate MP3 for placement tests (#6017): MPEG-1 layer III, 32 kHz, 128 kbit/s, so every frame is
// 576 bytes and 36 ms (288 samples at 8 kHz). Each frame's payload names the source signal and frame it stands for,
// and `fakeDecode` turns frames back into those samples, so a test can build copies with different ads.

export const FRAME_BYTES = 576;
export const SAMPLES_PER_FRAME_8K = 288;

export interface FramePiece {
  source: number;
  firstFrame: number;
  frames: number;
}

export function fakeMP3(pieces: FramePiece[], options: { id3Bytes?: number; infoFrame?: boolean; bitrateIndexAt?: (i: number) => number } = {}): Uint8Array {
  const total = pieces.reduce((n, p) => n + p.frames, 0) + (options.infoFrame ? 1 : 0);
  const id3 = options.id3Bytes ?? 0;
  const out = new Uint8Array((id3 ? id3 + 10 : 0) + total * FRAME_BYTES);
  let at = 0;
  if (id3) {
    out.set([0x49, 0x44, 0x33, 4, 0, 0, (id3 >> 21) & 0x7f, (id3 >> 14) & 0x7f, (id3 >> 7) & 0x7f, id3 & 0x7f]);
    at = id3 + 10;
  }
  const writeHeader = (offset: number, bitrateIndex = 9) => {
    // FF FB: MPEG-1 layer III, no CRC. 9 = 128 kbit/s; sample rate index 2 = 32 kHz; joint stereo.
    out[offset] = 0xff;
    out[offset + 1] = 0xfb;
    out[offset + 2] = (bitrateIndex << 4) | (2 << 2);
    out[offset + 3] = 0x40;
  };
  let index = 0;
  if (options.infoFrame) {
    writeHeader(at);
    out.set([0x49, 0x6e, 0x66, 0x6f], at + 4 + 32); // "Info"
    at += FRAME_BYTES;
    index++;
  }
  for (const piece of pieces) {
    for (let f = 0; f < piece.frames; f++) {
      writeHeader(at, options.bitrateIndexAt?.(index) ?? 9);
      out[at + 8] = piece.source;
      out[at + 9] = ((piece.firstFrame + f) >> 16) & 0x7f;
      out[at + 10] = ((piece.firstFrame + f) >> 8) & 0xff;
      out[at + 11] = (piece.firstFrame + f) & 0xff;
      at += FRAME_BYTES;
      index++;
    }
  }
  return out;
}

/** Decodes whole frames from the start of `bytes` back into the samples of `sources`. */
export function fakeDecode(sources: Map<number, Float32Array>): (bytes: Uint8Array) => Promise<Float32Array> {
  return async (bytes) => {
    const frames = Math.floor(bytes.length / FRAME_BYTES);
    const out = new Float32Array(frames * SAMPLES_PER_FRAME_8K);
    for (let f = 0; f < frames; f++) {
      const at = f * FRAME_BYTES;
      if (bytes[at] !== 0xff) throw new Error('lost sync');
      const signal = sources.get(bytes[at + 8]);
      const frame = (bytes[at + 9] << 16) | (bytes[at + 10] << 8) | bytes[at + 11];
      if (!signal) continue;
      out.set(signal.subarray(frame * SAMPLES_PER_FRAME_8K, (frame + 1) * SAMPLES_PER_FRAME_8K), f * SAMPLES_PER_FRAME_8K);
    }
    return out;
  };
}

export const rangeFetch = (file: Uint8Array) => async (start: number, end: number) => file.slice(start, end);
