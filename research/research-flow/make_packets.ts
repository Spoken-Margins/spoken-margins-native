// One `.spokenmargins` packet per source, written by the web app's own writer and read back by its own reader (the app's
// reader checks them again: `appcheck packet`). Nothing in the format changes. What a packet can't say, this leaves out:
// that a stop is a repeat or the end is only in its words, and the order of the sources is in no packet at all.
//
//   node make_packets.ts <placed.json> <out dir> <https address the narration is served at>
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { readPacket } from '../../Web/src/packet/read.ts';
import { writePacket } from '../../Web/src/packet/write.ts';

const [placed, out, base] = process.argv.slice(2);
const course = JSON.parse(readFileSync(placed, 'utf8'));
mkdirSync(out, { recursive: true });
const madeAt = new Date().toISOString();
for (const [index, piece] of course.pieces.entries()) {
  const episode = {
    id: piece.url, showId: 'course', title: piece.title, guid: piece.url, pageUrl: piece.url,
    audioUrl: `${base}/${piece.audio}`, durationSeconds: piece.seconds,
  };
  const margins = piece.stops.map((stop: { note: string; seconds: number }, n: number) => ({
    id: `stop-${n + 1}`, episodeId: piece.url, atSeconds: stop.seconds, createdAt: madeAt, text: stop.note, copyLengthSeconds: piece.seconds,
  }));
  const packet = await writePacket(episode, margins, { show: { id: 'course', title: course.title } as never, sender: `${course.by} (AI)` });
  const back = await readPacket(packet.bytes);
  if (back.margins.length !== margins.length) throw new Error(`${piece.title}: ${back.margins.length} of ${margins.length} came back`);
  const file = `${out}/${index + 1}-${packet.fileName}`;
  writeFileSync(file, packet.bytes);
  console.log(`${file}\t${margins.length} Margins\t${packet.bytes.length} bytes`);
}
