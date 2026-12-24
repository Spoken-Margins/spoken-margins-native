// The item title a web packet carries, by the iPhone app's rule (`SharedItemTitle` in SessionKitSharing, #6445, #6455).
//
// Every shipped packet reader accepts a title of 1 to 500 characters that is not blank, but the four readers count
// differently: Swift and Contracts/tools count Characters, this web reader counts `Intl.Segmenter` grapheme clusters, whose
// Unicode version depends on the browser, and the schema counts code points. A title the readers already accepted is sent
// exactly as before; only a longer one, which no build could send, is cut, to at most 500 Unicode scalars, which is at most
// 500 by every one of those counts. Plain TypeScript, no DOM.

import { characterCount, swiftTrim } from './swift.ts';

/** The most characters a packet title may have, by every shipped reader's count. */
export const TITLE_MAX_CHARACTERS = 500;
/** The most Unicode scalars a cut title may have. */
export const TITLE_MAX_SCALARS = 500;
/** What a packet calls an item whose title is blank. */
export const UNTITLED = 'Untitled';

const segmenter = new Intl.Segmenter('en', { granularity: 'grapheme' });
/** Swift's `Character.isWhitespace`: the Unicode White_Space property. */
const WHITE_SPACE = /\p{White_Space}+/u;

function scalarCount(text: string): number {
  let count = 0;
  for (const _ of text) count += 1;
  return count;
}

/**
 * `SharedItemTitle.bounded`: a title of 500 or fewer characters comes back unchanged, however many scalars it holds. A
 * longer one is composed (NFC), each run of whitespace made one space, outer whitespace removed, then cut to the longest
 * run of whole characters from its start that is at most 500 scalars (an accent, conjunct or emoji is never split), and
 * trimmed again. Idempotent: a cut title is at most 500 characters.
 */
export function boundedTitle(title: string): string {
  if (characterCount(title) <= TITLE_MAX_CHARACTERS) return title;
  const normal = title.normalize('NFC').split(WHITE_SPACE).filter((part) => part !== '').join(' ');
  let scalars = 0;
  let cut = '';
  for (const { segment } of segmenter.segment(normal)) {
    const next = scalars + scalarCount(segment);
    if (next > TITLE_MAX_SCALARS) break;
    scalars = next;
    cut += segment;
  }
  return swiftTrim(cut);
}

/** `SharedItemTitle.packetTitle`: the bounded title, or "Untitled" when that is blank, so every packet passes the readers. */
export function packetTitle(title: string): string {
  const value = boundedTitle(title);
  return swiftTrim(value) === '' ? UNTITLED : value;
}
