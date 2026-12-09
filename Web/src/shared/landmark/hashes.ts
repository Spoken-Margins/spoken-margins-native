// The light half of the landmark fingerprint (#6017): its constants, the hash codec and the clip shape the packet
// carries. The spectrogram and matcher are in fingerprint.ts, which re-exports this file. Rules:
// docs/landmark-fingerprint.md; change them only together with ALGORITHM.

export const ALGORITHM = 'sm-landmark-v1';
export const SAMPLE_RATE = 8000;
export const CLIP_DURATION_MS = 8000;
export const MINIMUM_CLIP_DURATION_MS = 3000;

export interface LandmarkHash {
  /** (first peak bin) << 15 | (second peak bin) << 6 | gap in frames. */
  key: number;
  /** Frame of the first peak, counted from the clip's start. */
  frame: number;
}

/** Five bytes a hash, big-endian: the 24-bit key, then the 16-bit frame. Base64 in the packet. */
export function encodeHashes(list: LandmarkHash[]): string {
  const bytes = new Uint8Array(list.length * 5);
  list.forEach((hash, i) => {
    const frame = Math.max(0, Math.min(0xffff, hash.frame));
    bytes[i * 5] = (hash.key >>> 16) & 0xff;
    bytes[i * 5 + 1] = (hash.key >>> 8) & 0xff;
    bytes[i * 5 + 2] = hash.key & 0xff;
    bytes[i * 5 + 3] = frame >>> 8;
    bytes[i * 5 + 4] = frame & 0xff;
  });
  let binary = '';
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary);
}

export function decodeHashes(base64: string): LandmarkHash[] | null {
  let binary: string;
  try {
    binary = atob(base64);
  } catch {
    return null;
  }
  if (binary.length % 5 !== 0) return null;
  const result: LandmarkHash[] = [];
  for (let i = 0; i < binary.length; i += 5) {
    const b = (n: number) => binary.charCodeAt(i + n);
    result.push({ key: ((b(0) << 16) | (b(1) << 8) | b(2)) >>> 0, frame: (b(3) << 8) | b(4) });
  }
  return result;
}

/** The fingerprint of the seconds before one Margin, as the packet carries it. */
export interface LandmarkClip {
  clipStartMs: number;
  clipEndMs: number;
  hashes: string;
}
