import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { Episode, Margin, PlaybackPosition, Show } from '../../shared/model.ts';
import { DB_VERSION, DEFAULT_SETTINGS, readDismissed, readMembership, readReplyBoxRows, readSettings, SCHEMA_KEY, SCHEMA_VERSION, storedVersion, upgrade, type StoredRows } from './schema.ts';

// The rows the web store held before #3012 (shape 1), as db.ts wrote them: no version row, three settings.
function shapeOne(): StoredRows {
  const show: Show = { id: 'feed:https://feeds.test/a.rss', kind: 'podcast', title: 'A', feedUrl: 'https://feeds.test/a.rss', followedAt: '2026-10-30T01:00:00Z' };
  const episode: Episode = { id: `${show.id}#g1`, showId: show.id, title: 'One', guid: 'g1', audioUrl: 'https://media.test/1.mp3' };
  const voice = { blob: new Blob([new Uint8Array([1, 2, 3])], { type: 'audio/mp4' }), mimeType: 'audio/mp4', durationSeconds: 2.5 };
  const margins: Margin[] = [
    { id: 'm1', episodeId: episode.id, atSeconds: 12, createdAt: '2026-10-30T01:01:00Z', text: 'Written' },
    { id: 'm2', episodeId: episode.id, atSeconds: 40.5, createdAt: '2026-10-30T01:02:00Z', voice },
  ];
  const positions: PlaybackPosition[] = [{ episodeId: episode.id, seconds: 41, updatedAt: '2026-10-30T01:03:00Z' }];
  return {
    shows: [show],
    episodes: [episode],
    margins,
    positions,
    settings: [
      { key: 'relayAllowed', value: true },
      { key: 'relayAsked', value: true },
      { key: 'playbackRate', value: 1.5 },
    ],
  };
}

test('IndexedDB’s own version stays 1, so an older copy open in another tab can still open the database', () => {
  // Raising it makes every copy built before the raise fail to open with a VersionError: a store change needs a
  // new object store and a plan for the older copies, not a casual bump.
  assert.equal(DB_VERSION, 1);
});

test('shape 1 (no version row) reads into the current shape with every record untouched', () => {
  const rows = shapeOne();
  const { snapshot, from, writes } = upgrade(rows);
  assert.equal(from, 1);
  assert.deepEqual(writes, [{ key: SCHEMA_KEY, value: SCHEMA_VERSION }]);
  assert.equal(snapshot.margins, rows.margins, 'records pass through as they are');
  assert.equal(snapshot.margins[1]?.voice?.blob, rows.margins[1]?.voice?.blob, 'voice audio is the same Blob');
  assert.deepEqual(snapshot.shows, rows.shows);
  assert.deepEqual(snapshot.episodes, rows.episodes);
  assert.deepEqual(snapshot.positions, rows.positions);
  assert.deepEqual(snapshot.settings, { ...DEFAULT_SETTINGS, relayAllowed: true, relayAsked: true, playbackRate: 1.5 });
  assert.equal(snapshot.settings.persistAsked, false);
  assert.equal(snapshot.settings.lastBackupAt, '');
});

test('the current shape reads without writing anything', () => {
  const rows = shapeOne();
  rows.settings.push({ key: SCHEMA_KEY, value: SCHEMA_VERSION }, { key: 'lastBackupAt', value: '2026-10-30T02:00:00Z' }, { key: 'persistAsked', value: true });
  const { snapshot, from, writes } = upgrade(rows);
  assert.equal(from, SCHEMA_VERSION);
  assert.deepEqual(writes, []);
  assert.equal(snapshot.settings.lastBackupAt, '2026-10-30T02:00:00Z');
  assert.equal(snapshot.settings.persistAsked, true);
});

test('a store from a newer copy is read as it is, and its version row is never lowered', () => {
  const rows = shapeOne();
  const future = { ...rows.margins[0], colour: 'blue' } as Margin;
  rows.margins = [future];
  rows.settings.push({ key: SCHEMA_KEY, value: SCHEMA_VERSION + 3 }, { key: 'someFutureSetting', value: 'x' });
  const { snapshot, from, writes } = upgrade(rows);
  assert.equal(from, SCHEMA_VERSION + 3);
  assert.deepEqual(writes, []);
  assert.equal((snapshot.margins[0] as Margin & { colour?: string }).colour, 'blue', 'a field this copy doesn’t know survives');
  assert.equal('someFutureSetting' in snapshot.settings, false);
});

test('a setting row of the wrong type keeps its default rather than breaking the app', () => {
  const settings = readSettings([
    { key: 'playbackRate', value: '2' },
    { key: 'relayAllowed', value: 'yes' },
    { key: 'lastBackupAt', value: 1234 },
    { key: 'playbackRate', value: Number.NaN },
    { key: 'toString', value: 'x' },
  ]);
  assert.deepEqual(settings, DEFAULT_SETTINGS);
  assert.equal(storedVersion([{ key: SCHEMA_KEY, value: '2' }]), 1);
  assert.equal(storedVersion([{ key: SCHEMA_KEY, value: 0 }]), 1);
  assert.equal(storedVersion([]), 1);
});

test('the transcription answer reads back, and an unknown value means not asked yet', () => {
  assert.equal(readSettings([]).transcription, '');
  assert.equal(readSettings([{ key: 'transcription', value: 'on' }]).transcription, 'on');
  assert.equal(readSettings([{ key: 'transcription', value: 'off' }]).transcription, 'off');
  // A value no copy writes (or a newer copy's) is not taken as a yes, so nothing downloads on it.
  assert.equal(readSettings([{ key: 'transcription', value: 'always' }]).transcription, '');
  assert.equal(readSettings([{ key: 'transcription', value: true }]).transcription, '');
});

test('the name typed in the Share panel reads back, and anything but text means none (#4107)', () => {
  assert.equal(readSettings([]).senderName, '');
  assert.equal(readSettings([{ key: 'senderName', value: 'Sam' }]).senderName, 'Sam');
  assert.equal(readSettings([{ key: 'senderName', value: 7 }]).senderName, '');
  assert.equal(readSettings([{ key: 'senderName', value: true }]).senderName, '');
});

// #4425: Library membership rows and the two settings that go with them. Shape-2 settings rows: no new store, no
// version change, and an older reader ignores all of them.
test('library: rows read into snapshot.library, and an older reader ignores them', () => {
  const rows = shapeOne();
  rows.settings.push(
    { key: SCHEMA_KEY, value: SCHEMA_VERSION },
    { key: 'library:feed:a#g1', value: { in: true, at: '2026-11-23T15:00:00Z' } },
    { key: 'library:feed:a#g2', value: { in: false, at: '2026-11-23T16:00:00Z' } },
    { key: 'libraryModel', value: 'added' },
    { key: 'libraryMovedOut', value: ['feed:a#g3'] },
  );
  const { snapshot, writes } = upgrade(rows);
  assert.deepEqual(writes, [], 'no version change and nothing to write');
  assert.equal(SCHEMA_VERSION, 2);
  assert.deepEqual({ ...snapshot.library }, {
    'feed:a#g1': { in: true, at: '2026-11-23T15:00:00Z' },
    'feed:a#g2': { in: false, at: '2026-11-23T16:00:00Z' },
  });
  assert.equal(snapshot.settings.libraryModel, 'added');
  assert.deepEqual(snapshot.settings.libraryMovedOut, ['feed:a#g3']);
  // readSettings skips keys it doesn't know, which is how a copy from before #4425 reads the same rows.
  const read = readSettings(rows.settings) as unknown as Record<string, unknown>;
  assert.equal(Object.keys(read).some((k) => k.startsWith('library:')), false);
  assert.equal(read.playbackRate, 1.5);
});

test('a store with no membership rows reads an empty Library and the defaults', () => {
  const { snapshot } = upgrade(shapeOne());
  assert.deepEqual({ ...snapshot.library }, {});
  assert.equal(snapshot.settings.libraryModel, '');
  assert.deepEqual(snapshot.settings.libraryMovedOut, []);
});

test('malformed library: rows are skipped; a missing or non-string at reads as empty', () => {
  const library = readMembership([
    { key: 'library:ok', value: { in: true, at: '2026-11-23T15:00:00Z' } },
    { key: 'library:no-at', value: { in: false } },
    { key: 'library:number-at', value: { in: true, at: 5 } },
    { key: 'library:string', value: 'in' },
    { key: 'library:null', value: null },
    { key: 'library:array', value: [true] },
    { key: 'library:string-in', value: { in: 'true', at: '2026-11-23T15:00:00Z' } },
    { key: 'library:missing-in', value: { at: '2026-11-23T15:00:00Z' } },
    { key: 'library:', value: { in: true, at: '2026-11-23T15:00:00Z' } },
    { key: 'libraryModel', value: 'added' },
    { key: 'relayAllowed', value: true },
  ]);
  assert.deepEqual({ ...library }, {
    ok: { in: true, at: '2026-11-23T15:00:00Z' },
    'no-at': { in: false, at: '' },
    'number-at': { in: true, at: '' },
  });
  assert.equal(Object.getPrototypeOf(library), null, 'no inherited keys');
});

test('libraryModel reads only "" or "added"; libraryMovedOut only an array of strings', () => {
  for (const value of ['Added', 'on', 1, true, null]) {
    assert.equal(readSettings([{ key: 'libraryModel', value }]).libraryModel, '', `libraryModel ${String(value)}`);
  }
  for (const value of ['feed:a#g1', { 0: 'x' }, null, ['ok', 3], 7]) {
    assert.deepEqual(readSettings([{ key: 'libraryMovedOut', value }]).libraryMovedOut, [], `libraryMovedOut ${JSON.stringify(value)}`);
  }
  const stored = ['a', 'b'];
  const read = readSettings([{ key: 'libraryMovedOut', value: stored }]).libraryMovedOut;
  assert.deepEqual(read, ['a', 'b']);
  assert.notEqual(read, stored, 'a copy, so nothing edits the stored row in place');
  assert.ok(Object.isFrozen(DEFAULT_SETTINGS.libraryMovedOut), 'the shared default can\'t be pushed to');
});

test('#4426: dismissed: rows read into snapshot.dismissed; malformed rows are skipped; settings ignore them', () => {
  const rows = shapeOne();
  rows.settings.push(
    { key: 'dismissed:ep-1', value: { dismissed: true, at: '2026-11-25T00:00:00Z' } },
    { key: 'dismissed:ep-2', value: { dismissed: false, at: '2026-11-25T01:00:00Z' } },
    { key: 'dismissed:not-object', value: 'yes' },
    { key: 'dismissed:not-boolean', value: { dismissed: 'true', at: '2026-11-25T00:00:00Z' } },
    { key: 'dismissed:not-string-at', value: { dismissed: true, at: 5 } },
    { key: 'dismissed:', value: { dismissed: true, at: '2026-11-25T00:00:00Z' } },
  );
  const { snapshot } = upgrade(rows);
  assert.deepEqual({ ...snapshot.dismissed }, {
    'ep-1': { dismissed: true, at: '2026-11-25T00:00:00Z' },
    'ep-2': { dismissed: false, at: '2026-11-25T01:00:00Z' },
  });
  assert.deepEqual(readDismissed([{ key: 'dismissed:constructor', value: { dismissed: true, at: 'x' } }]).constructor, { dismissed: true, at: 'x' });
  assert.equal(readDismissed([]).constructor, undefined, 'no inherited value');
  assert.deepEqual(readSettings(rows.settings), { ...DEFAULT_SETTINGS, relayAllowed: true, relayAsked: true, playbackRate: 1.5 });
});

test('#5419: replyBox: rows pass into snapshot.replyBoxes as stored; settings ignore them', () => {
  const rows = shapeOne();
  const value = { v: 1, box: 'x' };
  rows.settings.push({ key: 'replyBox:ep-1', value }, { key: 'replyBox:', value }, { key: 'replyBox:constructor', value: 'odd' });
  const { snapshot } = upgrade(rows);
  assert.deepEqual({ ...snapshot.replyBoxes }, { 'ep-1': value, constructor: 'odd' });
  assert.equal(readReplyBoxRows([]).constructor, undefined, 'no inherited value');
  assert.deepEqual(readSettings(rows.settings), { ...DEFAULT_SETTINGS, relayAllowed: true, relayAsked: true, playbackRate: 1.5 });
});

test('#6376: linkNotes: rows pass into snapshot.linkNotes as stored; settings ignore them', () => {
  const value = { stops: [{ number: 2, note: 'n' }], keptAt: '2026-12-18T00:00:00Z' };
  const rows = shapeOne();
  const other = { stops: [{ number: 1, note: 'm' }], keptAt: '2026-12-18T00:01:00Z' };
  // Two links kept on one episode are two rows; an episode id may hold colons.
  rows.settings.push(
    { key: 'linkNotes:link:quote#https://a.example/ep.mp3:00000000000001', value },
    { key: 'linkNotes:link:quote#https://a.example/ep.mp3:00000000000002', value: other },
    { key: 'linkNotes:', value: 'no id' },
  );
  const { snapshot } = upgrade(rows);
  assert.deepEqual({ ...snapshot.linkNotes }, {
    'link:quote#https://a.example/ep.mp3:00000000000001': value,
    'link:quote#https://a.example/ep.mp3:00000000000002': other,
  });
  assert.deepEqual(readSettings(rows.settings), { ...DEFAULT_SETTINGS, relayAllowed: true, relayAsked: true, playbackRate: 1.5 });
});
