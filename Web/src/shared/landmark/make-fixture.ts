// Regenerates Contracts/fixtures/landmark-fingerprint/cases.json: node Web/src/shared/landmark/make-fixture.ts
import { writeFileSync } from 'node:fs';
import { hashes, encodeHashes } from './fingerprint.ts';
import { lcgTones } from './synthetic.ts';
const clips = [{ name: 'eight seconds', seed: 1, seconds: 8 }, { name: 'five seconds', seed: 42, seconds: 5 }, { name: 'four seconds', seed: 2026, seconds: 4 }];
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const out: any = { generator: 'lcg-tones-v1', algorithm: 'sm-landmark-v1', note: 'Both the web (Web/src/shared/landmark/fingerprint.test.ts) and the app (SessionKitCoreTests/LandmarkFingerprintTests) regenerate each clip and must find at least 97% of these hashes; each match case must land on expectedFrame (plus or minus 2) and be confident unless expectConfident is false.', clips: [], matches: [] };
for (const c of clips) { const h = hashes(lcgTones(c.seed, c.seconds)); out.clips.push({ ...c, hashCount: h.length, hashes: encodeHashes(h) }); }
const cases = [
  { name: 'clip after 20 s of other audio', clip: { seed: 1, seconds: 8 }, haystack: [{ seed: 7, seconds: 20 }, { seed: 1, seconds: 8 }, { seed: 9, seconds: 10 }], expectedFrame: 625, expectConfident: true },
  { name: 'clip not in the audio', clip: { seed: 1, seconds: 8 }, haystack: [{ seed: 7, seconds: 20 }, { seed: 9, seconds: 10 }], expectedFrame: null, expectConfident: false },
  { name: 'clip at the very start', clip: { seed: 5, seconds: 8 }, haystack: [{ seed: 5, seconds: 8 }, { seed: 11, seconds: 30 }], expectedFrame: 0, expectConfident: true },
];
out.matches.push(...cases);
writeFileSync(new URL('../../../../Contracts/fixtures/landmark-fingerprint/cases.json', import.meta.url), JSON.stringify(out, null, 2) + '\n');
console.log('clips', out.clips.map((c: { hashCount: number }) => c.hashCount));
