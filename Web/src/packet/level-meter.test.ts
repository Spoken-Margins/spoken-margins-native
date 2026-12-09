import assert from 'node:assert/strict';
import { test } from 'node:test';

import { levelOf, openLevelMeter, type LevelContext } from './level-meter.ts';

test('#5802: silence reads 0, speech moves the wave, and loud sound caps at 1', () => {
  assert.equal(levelOf([]), 0);
  assert.equal(levelOf(new Float32Array(512)), 0);
  const speech = Float32Array.from({ length: 512 }, (_, i) => 0.1 * Math.sin(i / 5));
  const quiet = Float32Array.from({ length: 512 }, (_, i) => 0.01 * Math.sin(i / 5));
  assert.ok(levelOf(speech) > 0.3 && levelOf(speech) < 1, String(levelOf(speech)));
  assert.ok(levelOf(quiet) > 0 && levelOf(quiet) < levelOf(speech));
  assert.equal(levelOf(new Float32Array(512).fill(1)), 1);
  assert.equal(levelOf([Number.NaN, Number.POSITIVE_INFINITY, 0]), 0);
});

const fakeContext = (fill: number) => {
  const calls: string[] = [];
  const context: LevelContext = {
    createMediaStreamSource: () => ({ connect: () => calls.push('connect'), disconnect: () => calls.push('disconnect') }),
    createAnalyser: () => ({ fftSize: 2048, getFloatTimeDomainData: (s) => s.fill(fill) }),
    close: async () => {
      calls.push('close');
    },
  };
  return { context, calls };
};

test('#5802: the meter reads the stream through an analyser, and closing it lets the context go once', () => {
  const { context, calls } = fakeContext(0.25);
  const meter = openLevelMeter({} as MediaStream, () => context);
  assert.ok(meter.level() > 0.5);
  meter.close();
  meter.close();
  assert.equal(meter.level(), 0);
  assert.deepEqual(calls, ['connect', 'disconnect', 'close']);
});

test('#5802: a page with no AudioContext, or one that refuses the stream, gets a flat wave and no error', () => {
  const none = openLevelMeter({} as MediaStream, () => {
    throw new Error('no AudioContext');
  });
  assert.equal(none.level(), 0);
  const { context, calls } = fakeContext(0.5);
  const refusing = openLevelMeter({} as MediaStream, () => ({
    ...context,
    createMediaStreamSource: () => {
      throw new Error('refused');
    },
  }));
  assert.equal(refusing.level(), 0);
  assert.doesNotThrow(() => refusing.close());
  assert.deepEqual(calls, ['close']);
});
