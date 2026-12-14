// What a voice Margin's clip says, as a key two copies of one clip share (#6184). A packet carries a voice Margin's clip
// rebuilt around the same AAC frames (normalizeM4a), so a clip that went out in a packet and came back keeps its frames
// but not its bytes. The key is the SHA-256 of the frames, or of the whole file when it isn't AAC in an `.m4a`.
// Hashing is async and the import's matching is not (the share-link page must reach `player.open` in the friend's tap),
// so keys are learned ahead with `learnVoiceKeys` and read back with `voiceKey`.
import { demuxAac } from '../../packet/m4a.ts';

const known = new WeakMap<Blob, string>();
const learning = new WeakMap<Blob, Promise<void>>();

/** The clip's key once `learnVoiceKeys` has seen its blob; undefined before that. */
export function voiceKey(blob: Blob): string | undefined {
  return known.get(blob);
}

async function sha256(bytes: Uint8Array): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes as BufferSource));
  return Array.from(digest, (b) => b.toString(16).padStart(2, '0')).join('');
}

async function learn(blob: Blob): Promise<void> {
  const bytes = new Uint8Array(await blob.arrayBuffer());
  let content = bytes;
  try {
    const { frames } = demuxAac(bytes);
    const length = frames.reduce((n, f) => n + f.length, 0);
    content = new Uint8Array(length);
    let at = 0;
    for (const frame of frames) {
      content.set(frame, at);
      at += frame.length;
    }
  } catch {
    // Not AAC in an `.m4a`: the whole file is what there is to compare.
  }
  known.set(blob, await sha256(content));
}

/** Learns the key of every voice clip among these Margins. A clip that can't be read gets no key. */
export async function learnVoiceKeys(margins: Iterable<{ voice?: { blob: Blob } }>): Promise<void> {
  const waits: Promise<void>[] = [];
  for (const margin of margins) {
    const blob = margin.voice?.blob;
    if (!blob || known.has(blob)) continue;
    let wait = learning.get(blob);
    if (!wait) {
      wait = learn(blob).catch(() => undefined);
      learning.set(blob, wait);
    }
    waits.push(wait);
  }
  await Promise.all(waits);
}
