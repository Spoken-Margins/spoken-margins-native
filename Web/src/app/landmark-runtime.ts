// The landmark scan's heavy half (#6017): the recorder, the placer with its spectrogram and matcher, and the decoder.
// The player loads it with import() only when a podcast is scanned, and the build writes it outside the offline shell
// (vite.config.ts, ONLINE_DIR): it needs the network to do anything, so offline listeners never download it.
export { recordLandmark } from './logic/landmark-record.ts';
export { DEFAULT_BYTE_BUDGET, newProgress, placeMargins } from '../shared/landmark/placer.ts';
export { decodeAt8k } from './landmark-audio.ts';
