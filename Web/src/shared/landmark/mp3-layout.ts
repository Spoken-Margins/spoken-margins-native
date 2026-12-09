// What a placement scan needs to know about an MP3 episode to turn byte offsets into exact playback times without
// downloading the whole file (#6017). Only constant-bitrate MPEG layer III is placeable. The app mirror is
// Packages/SessionKit/Sources/SessionKit/MP3StreamLayout.swift.

export interface FrameHeader {
  bitrate: number;
  sampleRate: number;
  samplesPerFrame: number;
  length: number;
  isMPEG1: boolean;
  isMono: boolean;
}

export interface MP3Layout {
  /** The first byte of playable audio: after any ID3v2 tag and any Info header frame. */
  audioStart: number;
  header: FrameHeader;
}

export type ParseResult =
  | { kind: 'layout'; layout: MP3Layout }
  | { kind: 'needsPrefix'; length: number }
  | { kind: 'unsupported'; reason: string };

const MPEG1_BITRATES = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
const MPEG2_BITRATES = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];
const RATES = [44100, 48000, 32000];

export const agrees = (a: FrameHeader, b: FrameHeader): boolean =>
  a.bitrate === b.bitrate && a.sampleRate === b.sampleRate && a.samplesPerFrame === b.samplesPerFrame;

export const bytesPerSecond = (layout: MP3Layout): number => layout.header.bitrate / 8;
export const secondsAtByte = (layout: MP3Layout, offset: number): number =>
  (offset - layout.audioStart) / bytesPerSecond(layout);
export const byteAtSeconds = (layout: MP3Layout, seconds: number): number =>
  layout.audioStart + Math.floor(Math.max(0, seconds) * bytesPerSecond(layout));

export function frameHeader(bytes: Uint8Array, offset: number): FrameHeader | null {
  if (offset < 0 || offset + 4 > bytes.length) return null;
  const b1 = bytes[offset + 1];
  const b2 = bytes[offset + 2];
  const b3 = bytes[offset + 3];
  if (bytes[offset] !== 0xff || (b1 & 0xe0) !== 0xe0) return null;
  const version = (b1 >> 3) & 0x03;
  const layer = (b1 >> 1) & 0x03;
  if (version === 1 || layer !== 1) return null;
  const bitrateIndex = b2 >> 4;
  const sampleRateIndex = (b2 >> 2) & 0x03;
  if (bitrateIndex === 0 || bitrateIndex >= 15 || sampleRateIndex >= 3) return null;
  const isMPEG1 = version === 3;
  const sampleRate = RATES[sampleRateIndex] >> (isMPEG1 ? 0 : version === 2 ? 1 : 2);
  const bitrate = (isMPEG1 ? MPEG1_BITRATES : MPEG2_BITRATES)[bitrateIndex] * 1000;
  const padding = (b2 >> 1) & 0x01;
  const length = Math.floor(((isMPEG1 ? 144 : 72) * bitrate) / sampleRate) + padding;
  if (length <= 4) return null;
  return { bitrate, sampleRate, samplesPerFrame: isMPEG1 ? 1152 : 576, length, isMPEG1, isMono: b3 >> 6 === 3 };
}

/** The first offset at or after `from` where two valid frame headers follow one another. */
export function firstFrame(
  bytes: Uint8Array,
  from: number,
  limit = bytes.length,
): { offset: number; header: FrameHeader } | null {
  const end = Math.min(limit, bytes.length);
  for (let offset = Math.max(0, from); offset + 4 <= end; offset++) {
    const header = frameHeader(bytes, offset);
    if (!header) continue;
    const next = frameHeader(bytes, offset + header.length);
    if (next && next.sampleRate === header.sampleRate && next.isMPEG1 === header.isMPEG1) return { offset, header };
  }
  return null;
}

/** Frames from `from` to the end, or null if one disagrees with the layout or the sync is lost early. */
export function checkedFrames(layout: MP3Layout, bytes: Uint8Array, from: number): number | null {
  let offset = from;
  let count = 0;
  while (offset + 4 <= bytes.length) {
    const frame = frameHeader(bytes, offset);
    if (!frame) return bytes.length - offset < layout.header.length + 4 && count > 0 ? count : null;
    if (!agrees(frame, layout.header)) return null;
    count++;
    offset += frame.length;
  }
  return count;
}

const ascii = (bytes: Uint8Array, at: number, count: number): string =>
  at >= 0 && at + count <= bytes.length ? String.fromCharCode(...bytes.subarray(at, at + count)) : '';

/** Reads the layout from the first bytes of the file. */
export function parseLayout(bytes: Uint8Array): ParseResult {
  let start = 0;
  if (bytes.length >= 10 && bytes[0] === 0x49 && bytes[1] === 0x44 && bytes[2] === 0x33) {
    const size = ((bytes[6] & 0x7f) << 21) | ((bytes[7] & 0x7f) << 14) | ((bytes[8] & 0x7f) << 7) | (bytes[9] & 0x7f);
    start = 10 + size + (bytes[5] & 0x10 ? 10 : 0);
    if (start + 4096 > bytes.length) return { kind: 'needsPrefix', length: start + 16384 };
  }
  const first = firstFrame(bytes, start, Math.min(bytes.length, start + 8192));
  if (!first) return { kind: 'unsupported', reason: 'no_mpeg_layer3_frame' };
  const { header } = first;
  const sideInfo = header.isMPEG1 ? (header.isMono ? 17 : 32) : header.isMono ? 9 : 17;
  const tag = ascii(bytes, first.offset + 4 + sideInfo, 4);
  const vbri = ascii(bytes, first.offset + 36, 4);
  if (tag === 'Xing' || vbri === 'VBRI') return { kind: 'unsupported', reason: 'variable_bitrate' };
  const audioStart = tag === 'Info' ? first.offset + header.length : first.offset;
  if (tag === 'Info') {
    const next = frameHeader(bytes, audioStart);
    if (!next || !agrees(next, header)) return { kind: 'unsupported', reason: 'info_frame_disagrees' };
  }
  return { kind: 'layout', layout: { audioStart, header } };
}
