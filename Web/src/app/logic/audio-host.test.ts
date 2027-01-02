import assert from 'node:assert/strict';
import { test } from 'node:test';
import { audioHostLine } from './audio-host.ts';
import { placeImport } from './import.ts';
import type { Episode } from '../../shared/model.ts';
import type { PacketRead } from '../ports.ts';

const from = (audioUrl: string) => audioHostLine({ audioUrl });

test('the audio address names its host, whole, as the browser asks for it (#7211)', () => {
  assert.equal(from('https://media.harbourstories.example/ep1.mp3'), 'Audio from media.harbourstories.example, which sees each play');
  assert.equal(from('https://www.Example.COM:8443/a?b=c#d'), 'Audio from www.example.com, which sees each play');
  assert.equal(from('https://user:pw@cdn.example.com/a.mp3'), 'Audio from cdn.example.com, which sees each play');
  assert.equal(from('https://bücher.example/a.mp3'), 'Audio from xn--bcher-kva.example, which sees each play');
  const long = `${'a'.repeat(63)}.${'b'.repeat(63)}.${'c'.repeat(63)}.example`;
  assert.equal(from(`https://${long}/a.mp3`), `Audio from ${long}, which sees each play`);
});

test('an episode whose voice is looked up on the tap names where it is looked up', () => {
  assert.equal(
    audioHostLine({ pageUrl: 'https://someone.substack.com/p/a-post' }),
    'Audio found through someone.substack.com. Its host sees each play.',
  );
  assert.equal(
    audioHostLine({ pageUrl: 'https://podcasts.apple.com/us/podcast/a-show/id123456?i=1000654321' }),
    'Audio found through Apple Podcasts. Its host sees each play.',
  );
});

test('no address, a page with no voice, and an address that won’t parse show no line', () => {
  assert.equal(audioHostLine({}), undefined);
  assert.equal(audioHostLine({ pageUrl: 'https://example.com/an-article' }), undefined);
  assert.equal(from('not an address'), undefined);
  assert.equal(from('file:///etc/hosts'), undefined);
});

const packet = (episode: Partial<PacketRead['episode']>): PacketRead => ({
  episode: { guid: 'g1', title: 'Episode', pageUrl: 'https://example.com/e1', ...episode },
  margins: [],
  percentMargins: [],
  textMarginCount: 0,
  contentDigest: 'digest',
});
const kept = (fields: Partial<Episode>): Episode => ({ id: 'mine#g1', showId: 'mine', title: 'Episode', ...fields });

test('the line reads the placed episode, so a stored copy’s own address wins over the packet’s', () => {
  const read = packet({ audioUrl: 'https://sender.example/e1.mp3' });
  assert.equal(audioHostLine(placeImport(read, [], []).episode), 'Audio from sender.example, which sees each play');
  const own = kept({ guid: 'g1', pageUrl: 'https://example.com/e1', audioUrl: 'https://feed.example/e1.mp3' });
  assert.equal(audioHostLine(placeImport(read, [], [own]).episode), 'Audio from feed.example, which sees each play');
});

test('a copy matched by its page alone keeps having no audio, and so no line', () => {
  const read = packet({ guid: undefined, audioUrl: 'https://sender.example/e1.mp3' });
  const own = kept({ pageUrl: 'https://example.com/e1' });
  assert.equal(audioHostLine(placeImport(read, [], [own]).episode), undefined);
});
