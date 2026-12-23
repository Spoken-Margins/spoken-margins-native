// The arrival preview's Margins (part of #3216). Only the share-link page draws a preview, so this loads with it, outside
// the offline shell (#6873).
import type { Episode, Margin, Show } from '../../shared/model.ts';
import type { PacketRead } from '../ports.ts';
import { placeImport } from './import.ts';

/**
 * The packet's Margins as the arrival preview shows them (part of #3216): as this browser will hold them once placed.
 * A packet's Margin ids come from its digest, so a Margin the listener already has from an earlier packet has another
 * id here; the preview shows the stored copy (heard, the listener's own), and its starts queue the id the player finds.
 */
export function previewMargins(
  read: PacketRead,
  shows: readonly Show[],
  episodes: readonly Episode[],
  existing: readonly Margin[],
  unnamedAuthor: string | undefined,
): Margin[] {
  return placeImport(read, shows, episodes, undefined, existing, { unnamedAuthor }).held;
}
