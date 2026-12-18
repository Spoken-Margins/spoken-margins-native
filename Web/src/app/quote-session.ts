// The quote link on screen now, and the link notes kept in this browser (#6376, docs/quote-links.md).
//
// One quote arrival at a time: the episode it opened, the link, and the card's state. `QuoteLinkArrival` (App.tsx) writes
// it and runs the placement; Now Playing reads it to draw the card, the diamonds and the "Link notes" section.
//
// Keep stores the link's notes on that episode as a `linkNotes:<episode id>` settings row, beside the Margins but never
// one of them: they are not Margins, so no share, packet, backup or export carries them. ✕ drops the card and the notes
// from this listen, and a kept row stays until Undo.
import { useSyncExternalStore } from 'react';
import { readKeptLinkNotes, type KeptLinkNotes, type QuoteCardState, type QuoteLink } from './logic/quote-link.ts';
import { putMany, remove } from './store/db.ts';
import { LINK_NOTES_PREFIX } from './store/schema.ts';

export interface QuoteArrival {
  episodeId: string;
  link: QuoteLink;
  /** The link's `#` part as it arrived, for "Open in the Spoken Margins app". Never sent anywhere. */
  fragment: string;
  state: QuoteCardState | undefined;
}

let arrival: QuoteArrival | undefined;
const kept = new Map<string, KeptLinkNotes>();
const listeners = new Set<() => void>();
const notify = () => {
  for (const listener of listeners) listener();
};
const subscribe = (listener: () => void) => {
  listeners.add(listener);
  return () => listeners.delete(listener);
};

export function setQuoteArrival(next: QuoteArrival | undefined): void {
  arrival = next;
  notify();
}

/** The card's new state, only while the same episode's arrival is on screen. */
export function setQuoteState(episodeId: string, state: QuoteCardState): void {
  if (!arrival || arrival.episodeId !== episodeId) return;
  arrival = { ...arrival, state };
  notify();
}

export function currentQuoteArrival(): QuoteArrival | undefined {
  return arrival;
}

export function useQuoteArrival(): QuoteArrival | undefined {
  return useSyncExternalStore(subscribe, () => arrival);
}

/** "Find the exact spot" (screen 8): the runner registers what it does, and the card calls it. */
let findExact: (() => void) | undefined;
export function onFindExact(run: (() => void) | undefined): void {
  findExact = run;
}
export function findExactSpot(): void {
  findExact?.();
}

/** Brings back the notes kept in storage, from the snapshot's `linkNotes:` rows, before the first screen draws. */
export function restoreLinkNotes(rows: Readonly<Record<string, unknown>> | undefined): void {
  if (!rows) return;
  for (const [episodeId, value] of Object.entries(rows)) {
    const notes = readKeptLinkNotes(value);
    if (notes) kept.set(episodeId, notes);
  }
  notify();
}

/** Keeps a link's notes on the episode. Throws when the browser didn't store them, so the card can say so. */
export async function keepLinkNotes(episodeId: string, notes: KeptLinkNotes): Promise<void> {
  await putMany('settings', [{ key: `${LINK_NOTES_PREFIX}${episodeId}`, value: notes }]);
  kept.set(episodeId, notes);
  notify();
}

/** Undo of Keep: the notes go; the episode stays. */
export async function dropLinkNotes(episodeId: string): Promise<void> {
  await remove('settings', `${LINK_NOTES_PREFIX}${episodeId}`);
  kept.delete(episodeId);
  notify();
}

export function useKeptLinkNotes(episodeId: string | undefined): KeptLinkNotes | undefined {
  return useSyncExternalStore(subscribe, () => (episodeId === undefined ? undefined : kept.get(episodeId)));
}
