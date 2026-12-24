// Apart from title.ts, which writing a packet needs offline: only a look-up in a show's feed compares two titles
// (sources/apple-feed.ts), so this loads with it, outside the offline shell (#6873).
import { boundedTitle } from './title.ts';

/**
 * `SharedItemTitle.agree`: whether two titles name one item by `same`, the comparing site's own rule. They agree whole, as
 * before any title was cut, or after both are put through `boundedTitle`, so a packet's cut title matches the listener's full
 * copy. Neither side's title is cut on its own.
 */
export function titlesAgree(first: string, second: string, same: (a: string, b: string) => boolean): boolean {
  if (same(first, second)) return true;
  const firstBounded = boundedTitle(first);
  const secondBounded = boundedTitle(second);
  if (firstBounded === first && secondBounded === second) return false;
  return same(firstBounded, secondBounded);
}
