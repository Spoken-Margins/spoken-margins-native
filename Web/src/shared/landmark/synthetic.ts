// The deterministic test audio both implementations generate for the shared fingerprint cases (#6017):
// "lcg-tones-v1", 100 ms steps of three tones plus a little noise, at 8 kHz. Mirrored in
// Packages/SessionKit/Tests/SessionKitCoreTests/LandmarkFingerprintTests.swift.

export function lcgTones(seed: number, seconds: number): Float32Array {
  let state = seed >>> 0;
  const next = (): number => {
    state = (Math.imul(1664525, state) + 1013904223) >>> 0;
    return state;
  };
  const steps = seconds * 10;
  const out = new Float32Array(steps * 800);
  for (let step = 0; step < steps; step++) {
    const tones: [number, number][] = [];
    for (let i = 0; i < 3; i++) tones.push([150 + (next() % 3000), 0.1 + (next() % 1000) / 2000]);
    for (let n = 0; n < 800; n++) {
      const g = step * 800 + n;
      let s = 0;
      for (const [f, a] of tones) s += a * Math.sin((2 * Math.PI * f * g) / 8000);
      const noise = (((next() % 2001) - 1000) / 1000) * 0.01;
      out[g] = Math.fround(s * 0.3 + noise);
    }
  }
  return out;
}

/** Joins generated pieces, each `{ seed, seconds }`, end to end. */
export function lcgSequence(pieces: { seed: number; seconds: number }[]): Float32Array {
  const parts = pieces.map((p) => lcgTones(p.seed, p.seconds));
  const out = new Float32Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const part of parts) {
    out.set(part, at);
    at += part.length;
  }
  return out;
}
