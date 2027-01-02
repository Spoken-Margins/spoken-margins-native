import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { Margin, PageMargin } from '../../shared/model.ts';
import { fileArrivalRow, fileArrivalTitle, mayBeOwnBackup } from './file-arrival.ts';

const margin = (id: string): Margin => ({ id, episodeId: 'e', atSeconds: 1, createdAt: '2026-10-30T11:00:00Z', text: 'x' });
function read(sender: string | undefined, timed: number, onText = 0, showTitle?: string) {
  return {
    ...(sender !== undefined && { sender }),
    episode: { id: 'e', showId: 's', title: 'Episode 1', publishedAt: '', ...(showTitle && { showTitle }) } as never,
    margins: Array.from({ length: timed }, (_, i) => margin(`t${i}`)),
    pageMargins: Array.from({ length: onText }, (_, i): PageMargin => ({ margin: margin(`p${i}`) })),
  };
}

test('the question counts every Margin, and names a sender only when every packet names the same one', () => {
  assert.equal(fileArrivalTitle([read('Ana', 1)]), 'Add 1 Margin from Ana?');
  assert.equal(fileArrivalTitle([read('Ana', 1, 2), read('Ana', 1)]), 'Add 4 Margins from Ana?');
  assert.equal(fileArrivalTitle([read('Ana', 1), read('Ben', 1)]), 'Add 2 Margins?');
  assert.equal(fileArrivalTitle([read('Ana', 1), read(undefined, 1)]), 'Add 2 Margins?');
  // No name, a blank one, and the words that stand in for one are all "no name".
  for (const none of [undefined, '', '  ', 'Your friend']) assert.equal(fileArrivalTitle([read(none, 2)]), 'Add 2 Margins?');
});

test('a row says what the Margins are on and who the file says they are from', () => {
  assert.deepEqual(fileArrivalRow(read('Ana', 2, 0, 'Example Show')), { title: 'Episode 1', detail: 'Example Show · 2 Margins · from Ana' });
  assert.deepEqual(fileArrivalRow(read(undefined, 1)), { title: 'Episode 1', detail: '1 Margin · no name given' });
});

test('only a .zip with Margins under no name points to Restore a backup', () => {
  assert.equal(mayBeOwnBackup([read('Ana', 1), read(undefined, 1)], true), true);
  assert.equal(mayBeOwnBackup([read('Ana', 1)], true), false);
  assert.equal(mayBeOwnBackup([read(undefined, 1)], false), false);
});
