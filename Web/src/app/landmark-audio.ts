// The browser's half of the landmark recording and placement (#6017): MP3 bytes of the pinned copy, from a frame
// boundary, decoded to 8 kHz mono by the browser's own decoder. Nothing here is kept or sent anywhere.
import { SAMPLE_RATE } from '../shared/landmark/fingerprint.ts';

/** Decodes MP3 bytes (starting at a frame) to mono samples at the fingerprint's 8 kHz. Throws when the browser can't. */
export async function decodeAt8k(mp3: Uint8Array): Promise<Float32Array> {
  if (typeof OfflineAudioContext === 'undefined') throw new Error('no OfflineAudioContext');
  const context = new OfflineAudioContext(1, 1, SAMPLE_RATE);
  // decodeAudioData takes the buffer over, so it gets a copy of just these bytes.
  const buffer = await context.decodeAudioData(mp3.slice().buffer);
  const channels = buffer.numberOfChannels;
  const mono = new Float32Array(buffer.length);
  for (let c = 0; c < channels; c++) {
    const data = buffer.getChannelData(c);
    for (let i = 0; i < data.length; i++) mono[i] += data[i] / channels;
  }
  return mono;
}
