// Words that change by themselves (a status, a button's "Hear" and "Pause") in the room of the tallest and widest they can
// be, so a change never moves a button under the listener's finger (Cole, 2026-12-18; #7203).
import type { ReactNode } from 'react';

/**
 * Shows `children` in the room of every one of `words`. The others are drawn by the stylesheet, hidden, so they are no
 * part of the page's text: nothing reads, finds or copies them. A line break in one is a new line.
 */
export function KeepsRoom({ words, children }: { words: readonly string[]; children: ReactNode }) {
  return (
    <span className="keeps-room">
      <span>{children}</span>
      {[...new Set(words)].map((w) => (
        <i key={w} aria-hidden="true" data-words={w} />
      ))}
    </span>
  );
}
