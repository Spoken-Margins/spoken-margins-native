// The microphone's level while a voice answer records (#5802, Design: "a coral level wave from an AnalyserNode on the
// recording stream"). It reads the same stream the recorder takes and never touches what is recorded. Where the browser
// gives no AudioContext, or refuses one, the level is always 0 and the wave lies flat: recording goes on as before.

/** The part of an AnalyserNode the meter reads, so a test can stand in for one. */
export interface LevelAnalyser {
  fftSize: number;
  getFloatTimeDomainData(samples: Float32Array<ArrayBuffer>): void;
}

/** The part of an AudioContext the meter uses. */
export interface LevelContext {
  createMediaStreamSource(stream: MediaStream): { connect(node: never): unknown; disconnect(): void };
  createAnalyser(): LevelAnalyser;
  resume?(): Promise<void>;
  close?(): Promise<void>;
}

export interface LevelMeter {
  /** 0 (silence) to 1 (loud speech) for the last few milliseconds of sound. */
  level(): number;
  /** Lets the context go. Safe to call twice. */
  close(): void;
}

/**
 * How loud a run of samples sounds, 0 to 1: the root mean square, square-rooted so quiet speech still moves the wave
 * (speech sits around 0.02–0.2 RMS), and capped at 1. Empty or broken input is silence.
 */
export function levelOf(samples: ArrayLike<number>): number {
  if (samples.length === 0) return 0;
  let sum = 0;
  for (let i = 0; i < samples.length; i += 1) {
    const s = samples[i];
    if (Number.isFinite(s)) sum += s * s;
  }
  const rms = Math.sqrt(sum / samples.length);
  return Math.min(1, Math.sqrt(rms) * 1.6);
}

const SILENT: LevelMeter = { level: () => 0, close: () => undefined };

/** Opens a meter on `stream`. Never throws: a page that can't measure gets a meter that reads 0. */
export function openLevelMeter(stream: MediaStream, makeContext: () => LevelContext = () => new AudioContext() as unknown as LevelContext): LevelMeter {
  let context: LevelContext;
  try {
    context = makeContext();
  } catch {
    return SILENT;
  }
  try {
    context.resume?.().catch(() => undefined);
    const source = context.createMediaStreamSource(stream);
    const analyser = context.createAnalyser();
    analyser.fftSize = 1024;
    source.connect(analyser as never);
    const samples = new Float32Array(analyser.fftSize);
    let closed = false;
    return {
      level() {
        if (closed) return 0;
        analyser.getFloatTimeDomainData(samples);
        return levelOf(samples);
      },
      close() {
        if (closed) return;
        closed = true;
        source.disconnect();
        context.close?.().catch(() => undefined);
      },
    };
  } catch {
    context.close?.().catch(() => undefined);
    return SILENT;
  }
}
