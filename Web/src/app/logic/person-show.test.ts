import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { Episode, Margin, Show } from '../../shared/model.ts';
import { writePacket } from '../../packet/write.ts';
import { readPacket } from '../../packet/read.ts';
import { episode as fixtureEpisode } from '../../packet/fixtures.ts';
import type { PacketRead } from '../ports.ts';
import { followedAgainRecord, refreshable, unfollowToast } from './follow-state.ts';
import { placeImport, sharedShowFor } from './import.ts';
import { followingMatches, followingRows, libraryRowMatches, libraryRows, marginGroups, marginMatches } from './library.ts';
import { isHolder, personIds, personInitial, personKicker, personMarginsLine, personName, personOf, personSummary, showLine, showSearchTexts, shownMargin } from './person-show.ts';
import { followingMatchLine } from './search-words.ts';

const holder = (sender: string | undefined, followedAt = '2026-10-01T00:00:00Z'): Show => sharedShowFor(sender, followedAt);
const ana = holder('Ana');
const episode = (id: string, extra: Partial<Episode> = {}): Episode => ({ id: `shared:Ana#${id}`, showId: 'shared:Ana', title: id, ...extra });
const margin = (id: string, episodeId: string, extra: Partial<Margin> = {}): Margin => ({ id, episodeId, atSeconds: 10, createdAt: '2026-10-02T00:00:00Z', text: id, author: 'Ana', ...extra });
const feed: Show = { id: 'feed:a', kind: 'podcast', title: 'A Feed', feedUrl: 'https://feeds.test/a', followedAt: '2026-10-01T00:00:00Z' };

test('who a holder is: its name, initial and line, over neighbouring senders', () => {
  const rows: Array<[string | undefined, string, string, string, boolean]> = [
    // sender, name, initial, line, a person with no Margins
    ['Ana', 'Ana', 'A', 'From Ana · Harbor Review', true],
    ['  ana  ', 'ana', 'A', 'From ana · Harbor Review', true],
    ['Zoë', 'Zoë', 'Z', 'From Zoë · Harbor Review', true],
    ['Shared by Ana', 'Shared by Ana', 'S', 'From Shared by Ana · Harbor Review', true],
    [undefined, 'Your friend', '•', 'From your friend · Harbor Review', false],
    ['   ', 'Your friend', '•', 'From your friend · Harbor Review', false],
    ['Someone', 'Your friend', '•', 'From your friend · Harbor Review', false],
    ['your friend', 'Your friend', '•', 'From your friend · Harbor Review', false],
  ];
  for (const [sender, name, initial, line, person] of rows) {
    const show = holder(sender);
    assert.ok(isHolder(show), `${sender}`);
    assert.equal(personName(show), name, `${sender}`);
    assert.equal(personInitial(show), initial, `${sender}`);
    assert.equal(personKicker(show, { showTitle: 'Harbor Review' }), line, `${sender}`);
    assert.equal(personIds([show], []).has(show.id), person, `${sender}`);
  }
  assert.equal(personKicker(ana, {}), 'From Ana');
  assert.ok(!isHolder(feed));
});

test('a nameless holder is a person only while a friend who gave no name signed a Margin on it', () => {
  const nameless = holder(undefined);
  const id = 'shared:#e';
  for (const author of ['Your friend', 'Someone', ' someone ']) assert.ok(personIds([nameless], [margin('m', id, { author })]).has('shared:'), author);
  // The listener's own restored backup: unsigned, or signed with a real name.
  for (const author of [undefined, '', 'Cole']) assert.ok(!personIds([nameless], [margin('m', id, { author })]).has('shared:'), `${author}`);
  assert.ok(!personIds([nameless], [margin('m', 'shared:Ana#e')]).has('shared:'));
  assert.equal(showLine(nameless, {}, personIds([nameless], [])), 'Shared with you');
});

test('no holder is refreshed, followed again or not', () => {
  assert.ok(refreshable(feed));
  assert.ok(!refreshable(ana));
  assert.ok(!refreshable(holder(undefined)));
  assert.ok(!refreshable(followedAgainRecord({ ...ana, unfollowedAt: 'x' })));
});

test('friends and shows sort together by when something arrived, with the fallbacks', () => {
  const bob = holder('Bob', '2026-10-03T00:00:00Z');
  const cy = holder('Cy', '2026-10-06T00:00:00Z');
  const episodes: Episode[] = [
    episode('old', { arrivedAt: '2026-10-09T00:00:00Z', publishedAt: '2020-01-01T00:00:00Z' }),
    episode('newer', { publishedAt: '2026-01-01T00:00:00Z' }),
    { id: 'shared:Bob#b', showId: bob.id, title: 'b' },
    { id: 'feed:a#1', showId: feed.id, title: 'f', publishedAt: '2026-10-07T00:00:00Z' },
  ];
  const margins = [margin('m', 'shared:Ana#newer', { createdAt: '2026-10-08T00:00:00Z' })];
  const rows = followingRows([feed, ana, bob, cy], episodes, [], undefined, { ids: personIds([ana, bob, cy], margins), margins });
  // Ana (arrived 10-09), the feed (10-07), Cy (nothing listed: followed 10-06), Bob (followed 10-03).
  assert.deepEqual(rows.map((r) => r.show.id), ['shared:Ana', 'feed:a', 'shared:Cy', 'shared:Bob']);
  assert.deepEqual(rows[0]!.episodes.map((e) => e.title), ['old', 'newer'], 'the last one sent first, not the newest published');
  assert.equal(rows[0]!.newest!.title, 'old');
});

test('counts: heard, unheard, two episodes, another author, none left', () => {
  const episodes = [episode('one'), episode('two')];
  const margins = [
    margin('later', 'shared:Ana#one', { atSeconds: 90 }),
    margin('heard', 'shared:Ana#one', { atSeconds: 5, heard: true }),
    margin('two', 'shared:Ana#two', { author: ' ANA ', heard: true }),
    margin('bob', 'shared:Ana#one', { author: 'Bob' }),
    margin('mine', 'shared:Ana#one', { author: undefined }),
  ];
  const person = personOf(ana, episodes, margins);
  assert.deepEqual(personMarginsLine(person.margins), { text: '1 new Margin', isNew: true });
  assert.equal(person.unheard, 1);
  assert.equal(personSummary(person), '3 Margins on 2 episodes');
  assert.equal(shownMargin(person, 'shared:Ana#one')?.id, 'later', 'the first unheard one');
  assert.equal(shownMargin(person, 'shared:Ana#two')?.id, 'two', 'else the first');
  const allHeard = personOf(ana, episodes, margins.map((m) => ({ ...m, heard: true })));
  assert.deepEqual(personMarginsLine(allHeard.margins), { text: '3 Margins', isNew: false });
  assert.equal(shownMargin(allHeard, 'shared:Ana#one')?.id, 'heard');
  assert.equal(personMarginsLine([]), undefined);
  assert.equal(personSummary(personOf(ana, [episode('one')], [])), '1 episode');
  assert.equal(personSummary(personOf(ana, [], margins)), undefined);
  assert.equal(personMarginsLine([margin('a', 'e'), margin('b', 'e')])?.text, '2 new Margins');
});

test('search matches the friend’s name, "From Ana", the real show and the stored title; an episode on its own title', () => {
  const episodes = [episode('one', { title: 'The Quiet Engine', showTitle: 'Harbor Review' })];
  const margins = [margin('m', 'shared:Ana#one')];
  const persons = personIds([ana], margins);
  const rows = followingRows([ana], episodes, [], undefined, { ids: persons, margins });
  const [libraryRow] = libraryRows(episodes, [ana], []);
  for (const query of ['ana', 'From Ana', 'harbor review', 'Shared by Ana']) {
    assert.equal(followingMatches(query, rows).shows.length, 1, query);
    assert.equal(followingMatches(query, rows).episodes.length, 0, query);
    assert.ok(libraryRowMatches(query, libraryRow!, new Map(), persons), query);
    const found = marginMatches(query, marginGroups(margins, episodes), (_, e) => showSearchTexts(ana, e, persons));
    assert.equal(found.length, 1, query);
  }
  assert.equal(followingMatches('quiet', rows).episodes.length, 1);
  assert.equal(followingMatches('bob', rows).shows.length, 0);
});

test('each search count line names friends', () => {
  assert.equal(followingMatchLine(0, 0, 1), '1 friend matches.');
  assert.equal(followingMatchLine(0, 0, 2), '2 friends match.');
  assert.equal(followingMatchLine(2, 0, 1), '1 friend and 2 shows match.');
  assert.equal(followingMatchLine(2, 3, 1), '1 friend, 2 shows and 3 episodes match.');
  assert.equal(followingMatchLine(0, 3, 1), '1 friend and 3 episodes match.');
  assert.equal(followingMatchLine(1, 0), '1 show matches.');
  assert.equal(followingMatchLine(1, 2), '1 show and 2 episodes match.');
});

test('the Unfollow toast for a friend', () => {
  const base = { title: 'Shared by Ana', person: 'Ana', shared: true, migrated: true, inLibrary: 1, leaving: 1, hasMargins: true };
  assert.equal(unfollowToast(base), 'Unfollowed Ana. What they shared stays in your Library.');
  assert.equal(unfollowToast({ ...base, inLibrary: 0 }), 'Unfollowed Ana. Their Margins stay in the Margins tab.');
  assert.equal(unfollowToast({ ...base, inLibrary: 0, hasMargins: false }), 'Unfollowed Ana.');
  assert.equal(unfollowToast({ ...base, migrated: false, leaving: 2 }), 'Unfollowed Ana. 2 episodes leave your Library. Their Margins stay in the Margins tab.');
  assert.equal(unfollowToast({ ...base, person: 'your friend', inLibrary: 0, hasMargins: false }), 'Unfollowed your friend.');
});

const read = (sender: string | undefined, extra: Partial<PacketRead['episode']> = {}): PacketRead => ({
  contentDigest: 'd'.repeat(64), ...(sender && { sender }), episode: { title: 'E', guid: 'g1', ...extra }, margins: [], textMarginCount: 0, percentMargins: [], pageMargins: [],
});

test('arrival is stamped by a file or link on this sender’s own copy, never by a backup or another sender', () => {
  const kept: Episode = { id: 'shared:Ana#g1', showId: 'shared:Ana', title: 'E', guid: 'g1', arrivedAt: 'BEFORE' };
  const again = placeImport(read('Ana'), [ana], [kept], 'NOW');
  assert.equal(again.episode.arrivedAt, 'NOW');
  assert.equal(again.newEpisode, true);
  assert.equal(again.show, undefined);
  const backup = placeImport(read('Ana'), [ana], [kept], 'NOW', [], { backup: true });
  assert.equal(backup.episode.arrivedAt, 'BEFORE');
  assert.equal(backup.newEpisode, false);
  const bob = placeImport(read('Bob'), [ana], [kept], 'NOW');
  assert.equal(bob.episode.arrivedAt, 'BEFORE');
  assert.equal(bob.show, undefined);
  assert.equal(placeImport(read('Ana'), [], [], 'NOW', [], { backup: true }).episode.arrivedAt, undefined);
  const own: Episode = { id: 'feed:a#g1', showId: feed.id, title: 'E', guid: 'g1' };
  const owned = placeImport(read('Ana'), [feed], [own], 'NOW');
  assert.equal(owned.episode, own);
  assert.equal(owned.show, undefined, 'an episode already owned from a feed makes no person');
});

test('an unfollowed friend comes back when their link lands on a copy already kept; an unfollowed feed never does', () => {
  const gone: Show = { ...ana, unfollowedAt: 'LATER' };
  const kept: Episode = { id: 'shared:Ana#g1', showId: 'shared:Ana', title: 'E', guid: 'g1' };
  assert.equal(placeImport(read('Ana'), [gone], [kept], 'NOW').show?.id, 'shared:Ana');
  assert.equal(placeImport(read('Ana'), [gone], [kept], 'NOW', [], { backup: true }).show, undefined);
  const own: Episode = { id: 'feed:a#g1', showId: feed.id, title: 'E', guid: 'g1' };
  assert.equal(placeImport(read('Ana'), [{ ...feed, unfollowedAt: 'LATER' }], [own], 'NOW').show, undefined);
});

test('a packet never carries the arrival time', async () => {
  const written = await writePacket({ ...fixtureEpisode, arrivedAt: '2026-10-09T00:00:00Z' }, [margin('m', fixtureEpisode.id)], { packageId: 'p', createdAt: new Date('2026-10-30T12:00:00Z') });
  assert.ok(!new TextDecoder().decode(written.bytes).includes('arrivedAt'));
  assert.ok(!('arrivedAt' in (await readPacket(written.bytes)).episode));
});
