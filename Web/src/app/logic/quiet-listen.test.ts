// "Margins off for this listen" (#5689): the per-episode rule, the gate the player's time update asks, and the pill's
// second listen. The gate test drives the same pieces player.tsx's onTimeUpdate does (CrossingClock, `arrival`, `crossing`)
// over a run of time updates, so a player that ignored quiet would fail it.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import type { Margin } from '../../shared/model.ts';
import { readSettings } from '../store/schema.ts';
import { CrossingClock } from './margin-autoplay.ts';

const file = JSON.parse(readFileSync(new URL('../../../../Contracts/fixtures/margins-control-center/cases.json', import.meta.url), 'utf8')) as {
  constants: Record<string, unknown>;
  labels: Record<string, unknown>;
};
// The build hands the rules their words (vite.config.ts); here the test does, before they load.
(globalThis as Record<string, unknown>).marginsControlCenterWords = { constants: file.constants, labels: file.labels };
const { arrival, hearingOf, marginRows } = await import('./margins-control-center.ts');
const quiet = await import('./quiet-listen.ts');

const DAY = 24 * 60 * 60 * 1000;
const T0 = Date.parse('2026-12-02T12:00:00Z');

const margin = (id: string, atSeconds: number, extra: Partial<Margin> = {}): Margin => ({
  id,
  episodeId: 'ep',
  atSeconds,
  createdAt: `2026-12-01T10:00:${String(atSeconds % 60).padStart(2, '0')}Z`,
  text: `Margin ${id}`,
  ...extra,
});
const sams = (id: string, atSeconds: number, extra: Partial<Margin> = {}) => margin(id, atSeconds, { author: 'Sam', ...extra });

// ---------- The rule ----------

test('an episode is quiet from its start until it ends, and only that episode', () => {
  const none = { quietEpisodeIds: {} };
  assert.equal(quiet.isQuiet(none, 'ep', T0), false);
  assert.equal(quiet.isQuiet(none, undefined, T0), false);
  const on = { quietEpisodeIds: quiet.start({}, 'ep', T0) };
  assert.equal(quiet.isQuiet(on, 'ep', T0), true);
  assert.equal(quiet.isQuiet(on, 'other', T0), false);
  const off = { quietEpisodeIds: quiet.end(on.quietEpisodeIds, 'ep') };
  assert.equal(quiet.isQuiet(off, 'ep', T0), false);
});

test('quiet lapses 14 days after it started, so a half-heard episode never stays quiet for good', () => {
  const settings = { quietEpisodeIds: quiet.start({}, 'ep', T0) };
  assert.equal(quiet.isQuiet(settings, 'ep', T0 + 14 * DAY - 1), true);
  assert.equal(quiet.isQuiet(settings, 'ep', T0 + 14 * DAY), false);
  assert.equal(quiet.isQuiet(settings, 'ep', T0 + 30 * DAY), false);
});

test('starting quiet drops lapsed entries and restarts the clock; ending one that is not quiet changes nothing', () => {
  const old = quiet.start({}, 'old', T0);
  const both = quiet.start(old, 'ep', T0 + 15 * DAY);
  assert.deepEqual(Object.keys(both), ['ep']);
  const again = quiet.start(both, 'ep', T0 + 20 * DAY);
  assert.equal(again.ep, T0 + 20 * DAY);
  assert.equal(quiet.end(both, 'nope'), both, 'the same object back, so the player skips the write');
  // A name that is an Object property never reads as quiet.
  assert.equal(quiet.isQuiet({ quietEpisodeIds: {} }, 'toString', T0), false);
  assert.equal(quiet.isQuiet({ quietEpisodeIds: {} }, '__proto__', T0), false);
});

test('the web store reads the setting, and an older store without it loads with nothing quiet', () => {
  assert.deepEqual(readSettings([]).quietEpisodeIds, {});
  assert.deepEqual(readSettings([{ key: 'marginAutoplay', value: 'all' }]).quietEpisodeIds, {});
  assert.deepEqual(readSettings([{ key: 'quietEpisodeIds', value: { ep: T0 } }]).quietEpisodeIds, { ep: T0 });
  for (const bad of [null, ['ep'], { ep: 'yesterday' }, { ep: Number.NaN }, 'ep', 3]) {
    assert.deepEqual(readSettings([{ key: 'quietEpisodeIds', value: bad }]).quietEpisodeIds, {}, JSON.stringify(bad));
  }
});

// ---------- The gate (player.tsx's time update) ----------

/**
 * Plays from `from` to `to` in time updates a quarter second apart, as the audio element reports them, and does what
 * player.tsx's onTimeUpdate does with each: the Margins crossed, the ones that come up, and what fires or sounds a tone.
 */
function play(margins: readonly Margin[], opts: { quietFor: (now: number) => boolean; autoplay: 'unheard' | 'all' | 'none'; from: number; to: number; asked?: readonly string[] }) {
  const clock = new CrossingClock();
  const comeUp = new Set<string>();
  const fired: string[] = [];
  let tones = 0;
  clock.playing(opts.from);
  for (let t = opts.from + 0.25; t <= opts.to + 1e-9; t += 0.25) {
    const started = t === opts.from + 0.25 ? margins.filter((m) => opts.asked?.includes(m.id)) : [];
    for (const m of started) comeUp.add(m.id);
    const due = clock.update(margins.filter((m) => !comeUp.has(m.id)), t, () => true);
    for (const m of due) comeUp.add(m.id);
    const outcome = quiet.crossing({ quiet: opts.quietFor(t), started, due, plays: (m) => arrival({ hearing: hearingOf(m) }, opts.autoplay) === 'plays' });
    fired.push(...outcome.fire.map((m) => m.id));
    if (outcome.tone) tones += 1;
  }
  return { fired, tones, comeUp };
}

const friendsAndMine = [sams('sam-1', 30), margin('mine', 45), sams('sam-heard', 60, { heard: true })];

test('playback crossing a friend’s Margin while quiet fires nothing and sounds no tone', () => {
  for (const autoplay of ['unheard', 'all', 'none'] as const) {
    const run = play(friendsAndMine, { quietFor: () => true, autoplay, from: 20, to: 70 });
    assert.deepEqual(run.fired, [], `${autoplay}: nothing plays`);
    assert.equal(run.tones, 0, `${autoplay}: no tone`);
    // Each still came up, so turning Margins on just after doesn't fire the one behind the playhead.
    assert.deepEqual([...run.comeUp].sort(), ['mine', 'sam-1', 'sam-heard']);
  }
});

test('with Margins on, the same playback plays the unheard friend’s Margin and a tone marks the others', () => {
  const run = play(friendsAndMine, { quietFor: () => false, autoplay: 'unheard', from: 20, to: 70 });
  assert.deepEqual(run.fired, ['sam-1']);
  assert.equal(run.tones, 2);
});

test('a Margin the listener asked for plays while quiet, and only that one', () => {
  const run = play(friendsAndMine, { quietFor: () => true, autoplay: 'unheard', from: 29.9, to: 70, asked: ['sam-1'] });
  assert.deepEqual(run.fired, ['sam-1']);
  assert.equal(run.tones, 0);
});

test('turned on mid-listen, the next Margin plays as Autoplay says', () => {
  const run = play(friendsAndMine, { quietFor: (t) => t < 40, autoplay: 'all', from: 20, to: 70 });
  assert.deepEqual(run.fired, ['mine', 'sam-heard']);
});

// ---------- The second listen (the pill's third state) ----------

test('unheard friend’s Margins win: "Skip to Sam’s Margins", from the first one’s lead-in', () => {
  const margins = [sams('a', 100, { voice: { blob: new Blob(), mimeType: 'audio/mp4', durationSeconds: 50 } }), sams('b', 300), margin('mine', 50)];
  const listen = quiet.secondListen(marginRows(margins), margins, 'unheard', false);
  assert.ok(listen);
  assert.equal(listen.whose, 'Sam’s');
  // 50 s of voice + 8 s written + two 20 s lead-ins = 98 s, about 2 min.
  assert.equal(listen.minutes, 2);
  assert.equal(listen.label, 'Skip to Sam’s Margins · 2 min');
  assert.equal(listen.seekToMs, 80_000);
  assert.equal(listen.atMs, 100_000);
  assert.deepEqual(listen.queue, ['a']);
});

test('several friends unheard read "the"; a stand-in sender name is not a name', () => {
  const two = [sams('a', 100), margin('b', 200, { author: 'Ana' })];
  assert.equal(quiet.secondListen(marginRows(two), two, 'unheard', false)?.label, 'Skip to the Margins · 1 min');
  const unnamed = [margin('a', 100, { author: 'Your friend' })];
  assert.equal(quiet.secondListen(marginRows(unnamed), unnamed, 'unheard', false)?.whose, 'the');
});

test('with none unheard: the listener’s own ("your"), else the heard friends’ ("the"), from the first thread’s root', () => {
  const own = [sams('heard', 30, { heard: true }), margin('mine', 90)];
  const mine = quiet.secondListen(marginRows(own), own, 'unheard', true);
  assert.equal(mine?.whose, 'your');
  assert.equal(mine?.seekToMs, 70_000);
  assert.deepEqual(mine?.queue, ['mine']);
  const heard = [sams('heard', 30, { heard: true })];
  const again = quiet.secondListen(marginRows(heard), heard, 'unheard', true);
  assert.equal(again?.whose, 'the');
  assert.equal(again?.seekToMs, 10_000);
});

test('mid-listen, Margins already heard wait for the end; unheard ones still show (#5794)', () => {
  // Cole's phone: past his only Margin, mid-episode, the pill offered "Skip to your Margins".
  const own = [margin('mine', 90)];
  assert.equal(quiet.secondListen(marginRows(own), own, 'unheard', false), null);
  assert.equal(quiet.secondListen(marginRows(own), own, 'unheard', true)?.whose, 'your');
  const heard = [sams('heard', 30, { heard: true })];
  assert.equal(quiet.secondListen(marginRows(heard), heard, 'unheard', false), null);
  const unheard = [sams('new', 30), margin('mine', 90)];
  assert.equal(quiet.secondListen(marginRows(unheard), unheard, 'unheard', false)?.whose, 'Sam’s');
});

test('nothing to skip to when every Margin is silent or there are none', () => {
  const silent = [sams('quiet', 30, { readAloud: false })];
  assert.equal(quiet.secondListen(marginRows(silent), silent, 'unheard', true), null);
  assert.equal(quiet.secondListen([], [], 'unheard', true), null);
});

test('the arrival’s third start says what it does', () => {
  assert.equal(quiet.QUIET_START.episode, 'Episode first, Margins later');
  assert.equal(quiet.QUIET_START.article, 'Article first, Margins later');
  assert.equal(quiet.quietStartSpoken('Sam'), 'Episode first, Margins later. Sam’s Margins stay quiet for this listen.');
  assert.equal(quiet.quietStartSpoken('your friend', 'article'), 'Article first, Margins later. Your friend’s Margins stay quiet for this listen.');
});

test('#6556 at the end, an unheard Margin that plays after the others is offered and plays where the listener is', () => {
  const margins = [sams('done', 100, { heard: true }), sams('past', 185)];
  const rows = marginRows(margins, 180);
  assert.equal(quiet.secondListen(rows, margins, 'unheard', false), null, 'mid-listen it still comes by itself at the end');
  const listen = quiet.secondListen(rows, margins, 'unheard', true);
  assert.equal(listen?.label, 'Skip to Sam’s Margins · 1 min');
  assert.deepEqual([listen?.here, listen?.queue], [true, ['past']]);
});
