import assert from 'node:assert/strict';
import { test } from 'node:test';

import type { Margin } from '../../shared/model.ts';
import { sameMargins, shareSelection } from './reply-back.ts';
import { withStoredEpisode } from './stored-margins.ts';

const own = (id: string, extra: Partial<Margin> = {}): Margin => ({ id, episodeId: 'ep', atSeconds: 1, createdAt: '2026-11-01T10:00:00Z', text: id, ...extra });

test('#7286: the store’s Margins replace the episode’s; other episodes and unchanged ones keep their objects', () => {
  const other = own('x', { episodeId: 'other' });
  const a = own('a');
  const gone = own('gone');
  const held = [other, a, gone];
  const next = withStoredEpisode(held, 'ep', [{ ...a }, own('new')]);
  assert.deepEqual(next.map((m) => m.id), ['x', 'a', 'new']);
  assert.equal(next[0], other);
  assert.equal(next[1], a);
  const starred = { ...a, starred: true };
  assert.equal(withStoredEpisode(held, 'ep', [starred, gone])[1], starred);
  assert.equal(withStoredEpisode(held, 'ep', [{ ...gone }, { ...a }]), held, 'nothing differs, so nothing is redrawn');
});

test('#7286: a tap sends nothing when the store’s Margins would write another set than the list showed', () => {
  const held = [own('a'), own('b')];
  const select = (margins: Margin[]) => shareSelection(margins, {}, 0, false).toWrite;
  assert.ok(sameMargins(select(held), select([own('b'), own('a', { text: 'reworded elsewhere' })])));
  assert.ok(!sameMargins(select(held), select([...held, own('c')])), 'a Margin made elsewhere');
  assert.ok(!sameMargins(select(held), select([own('a', { starred: true }), own('b')])), 'a star made elsewhere');
  assert.ok(!sameMargins(held, [own('a', { sentThrough: 'link' }), own('b')]), 'sent elsewhere, though still ticked');
});
