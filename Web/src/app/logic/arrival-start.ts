// The arrival's suggested start says how far in the friend's Margin is (Cole, 2026-12-04, #5801): "Start 1 min in, with
// Cole's Margin". The iOS app keeps the shared "Start with unheard Margins" from the cases file; this is the web's own.
import { possessive } from './arrival.ts';
import { senderNameOrNone } from './reply-words.ts';
import type { Row } from './margins-control-center.ts';

/** How far in, in words a listener reads at a glance: "40 sec", "1 min", "20 min", "1 hr 5 min". Minutes round down. */
export function howFarIn(ms: number): string {
  const seconds = Math.max(0, Math.floor(ms / 1000));
  if (seconds < 60) return `${seconds} sec`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes} min`;
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  return rest === 0 ? `${hours} hr` : `${hours} hr ${rest} min`;
}

/**
 * The words on the arrival's suggested start. `atMs` is where the first unheard thread's Margin sits (not the lead-in the
 * start seeks to, which is 20 s earlier). Whose Margin: the one friend whose unheard Margins these are; with two or more
 * friends, or no name, "unheard Margins". A Margin in the first few seconds needs no distance.
 */
export function startWithUnheardLabel(rows: readonly Row[], atMs: number): string {
  const unheard = rows.filter((row) => row.hearing === 'unheard');
  const senders = new Set(unheard.map((row) => senderNameOrNone(row.sender)));
  const name = senders.size === 1 ? [...senders][0] : undefined;
  const whose = name ? `${possessive(name)} ${unheard.length === 1 ? 'Margin' : 'Margins'}` : 'unheard Margins';
  if (atMs < 5000) return `Start with ${whose}`;
  return `Start ${howFarIn(atMs)} in, with ${whose}`;
}

