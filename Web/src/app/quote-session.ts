// The quote link on screen now, and the link notes kept in this browser (#6376, docs/quote-links.md).
//
// One quote arrival at a time: the episode it opened, the link, and the card's state. `QuoteLinkArrival` (App.tsx) writes
// it and runs the placement; Now Playing reads it to draw the card, the diamonds and the "Link notes" section.
//
// Keep stores the link's notes on that episode as a `linkNotes:<episode id>:<digest>` settings row, one per link
// (`linkNotesDigest`), beside the Margins but never one of them: they are not Margins, so no share, packet, backup or
// export carries them. Keeping a second link adds a row; the same link kept again is the same row. ✕ drops the card and
// the notes from this listen, and a kept row stays until Undo, which takes away only that link's row.
import { useSyncExternalStore } from 'react';
import { linkNotesKey, readKeptLinkNotes, readLinkNotesKey, type KeptLinkNotes, type QuoteCardState, type QuoteLink } from './logic/quote-link.ts';
import { putMany, remove } from './store/db.ts';
import { LINK_NOTES_PREFIX } from './store/schema.ts';

export interface QuoteArrival {
  episodeId: string;
  link: QuoteLink;
  /** The link's `#` part as it arrived, for "Open in the Spoken Margins app". Never sent anywhere. */
  fragment: string;
  state: QuoteCardState | undefined;
}

/** One link's notes kept on an episode, named by the link's digest. */
export interface KeptEntry {
  digest: string;
  notes: KeptLinkNotes;
}

let arrival: QuoteArrival | undefined;
/** By episode id: that episode's kept links, oldest first. Each list is replaced whole, so a screen sees a change. */
const kept = new Map<string, readonly KeptEntry[]>();
const putKept = (episodeId: string, entry: KeptEntry) => {
  const others = (kept.get(episodeId) ?? []).filter((e) => e.digest !== entry.digest);
  kept.set(episodeId, [...others, entry].sort((a, b) => a.notes.keptAt.localeCompare(b.notes.keptAt)));
};
const dropKept = (episodeId: string, digest: string) => {
  const rest = (kept.get(episodeId) ?? []).filter((e) => e.digest !== digest);
  if (rest.length) kept.set(episodeId, rest);
  else kept.delete(episodeId);
};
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

/**
 * Brings back the notes kept in storage, from the snapshot's `linkNotes:` rows (keyed `<episode id>:<digest>`), before
 * the first screen draws. A row whose key or value doesn't read is left alone.
 */
export function restoreLinkNotes(rows: Readonly<Record<string, unknown>> | undefined): void {
  if (!rows) return;
  for (const [key, value] of Object.entries(rows)) {
    const named = readLinkNotesKey(key);
    const notes = readKeptLinkNotes(value);
    if (named && notes) putKept(named.episodeId, { digest: named.digest, notes });
  }
  notify();
}

/** Keeps a link's notes on the episode. Throws when the browser didn't store them, so the card can say so. */
export async function keepLinkNotes(episodeId: string, digest: string, notes: KeptLinkNotes): Promise<void> {
  await putMany('settings', [{ key: `${LINK_NOTES_PREFIX}${linkNotesKey(episodeId, digest)}`, value: notes }]);
  putKept(episodeId, { digest, notes });
  notify();
}

/** Undo of Keep: that link's notes go; other links' notes and the episode stay. */
export async function dropLinkNotes(episodeId: string, digest: string): Promise<void> {
  await remove('settings', `${LINK_NOTES_PREFIX}${linkNotesKey(episodeId, digest)}`);
  dropKept(episodeId, digest);
  notify();
}

/** The links whose notes are kept on the episode, oldest first. */
export function useKeptLinkNotes(episodeId: string | undefined): readonly KeptEntry[] | undefined {
  return useSyncExternalStore(subscribe, () => (episodeId === undefined ? undefined : kept.get(episodeId)));
}
