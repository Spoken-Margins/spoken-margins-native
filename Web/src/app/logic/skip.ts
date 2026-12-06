// How far the web player's Back and Forward jump (#3576). The listener picks one length on Settings › Listening; it
// applies to both on-screen buttons and to the Lock Screen's or headphones' seek when the browser gives no offset.
// Plain TypeScript, so `npm run test:web` covers it (skip.test.ts) without a browser.

/** The lengths Settings offers, in seconds. */
export const SKIP_CHOICES: readonly number[] = Object.freeze([5, 10, 15, 30]);

/** The length before the listener picks one, and for any stored value that isn't a choice. */
export const DEFAULT_SKIP_SECONDS = 15;

/** Whether a stored value is one of the lengths Settings offers. */
export function isSkipChoice(value: unknown): value is number {
  return typeof value === 'number' && SKIP_CHOICES.includes(value);
}

/**
 * How far a Media Session seek moves: the browser's own offset when it gives a usable one (a finite number above 0),
 * and the listener's chosen length otherwise.
 */
export function seekOffset(details: { seekOffset?: number | null } | undefined, skipSeconds: number): number {
  const offset = details?.seekOffset;
  if (typeof offset === 'number' && Number.isFinite(offset) && offset > 0) return offset;
  return skipSeconds;
}
