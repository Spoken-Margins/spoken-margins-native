// Keeping a listener's Margins when the browser's storage fails (#3012). A listener's Margins are their data
// (AGENTS.md, "Protect owner data"), so nothing here may drop one without telling them:
// - a failed write names what wasn't saved and why, in one plain sentence;
// - persistent storage is asked for once, after the first saved Margin, never on load;
// - Settings says plainly when the browser hasn't agreed to keep them.
// Plain TypeScript, so `npm run test:web` covers it (storage.test.ts).

/** What a failed write leaves the listener with: the first sentence names it, the second says why. */
export const STORAGE_REASONS = Object.freeze({
  full: 'This browser has run out of space for this site. Back up your Margins in Settings, then free some space.',
  // A friend opening a first link has no Margins to back up, so the backup clause is added only for a listener who has
  // some (`notSavedMessage`'s `hasOwnMargins`). Reloading is what clears a connection Safari dropped (#5648).
  refused: 'This browser wouldn’t store it. Reload the page, then try again.',
  refusedBackup: 'If it keeps happening, back up your Margins in Settings.',
});

/** Whether a browser storage error means the site is out of space. Looks through `cause`, as wrappers keep it there. */
export function isQuotaError(error: unknown): boolean {
  for (let current = error, depth = 0; current && depth < 4; depth += 1) {
    if (typeof current !== 'object') return false;
    const { name, code } = current as { name?: unknown; code?: unknown };
    // Chrome and Safari name it; old Safari gives only code 22; Firefox's IndexedDB once used its own name.
    if (name === 'QuotaExceededError' || name === 'NS_ERROR_DOM_QUOTA_REACHED' || code === 22 || code === 1014) return true;
    current = (current as { cause?: unknown }).cause;
  }
  return false;
}

/**
 * Whether a storage error means the browser dropped this page's connection to its storage rather than refused the
 * value: Safari closes it when its storage process goes away (a crash, or iOS reclaiming it while Safari was in the
 * background), and every later transaction on it throws `InvalidStateError` ("The database connection is closing")
 * until a fresh connection is opened (#5648). In-flight writes then abort with `UnknownError`, or with no error at
 * all (`AbortError` from db.ts). `TimeoutError` is db.ts's own, for an open that never answered. These are worth one
 * retry on a new connection; a quota, a value the browser can't clone (#3043) or a broken key never is.
 */
export function isLostConnection(error: unknown): boolean {
  if (!error || typeof error !== 'object' || isQuotaError(error)) return false;
  const { name } = error as { name?: unknown };
  return name === 'InvalidStateError' || name === 'UnknownError' || name === 'AbortError' || name === 'TimeoutError' || name === 'TransactionInactiveError';
}

/**
 * One plain message for writes that failed: `lead` names the latest (“Your Margin at 12:04 wasn’t saved.”), `others`
 * counts the earlier ones still on the same card, so a browser that stops storing shows one card, not one per write.
 */
export function notSavedMessage(lead: string, error: unknown, options: { hasOwnMargins?: boolean; others?: number } = {}): string {
  const { hasOwnMargins = true, others = 0 } = options;
  const more = others === 1 ? ' One other thing wasn’t saved either.' : others > 1 ? ` ${others} other things weren’t saved either.` : '';
  const reason = isQuotaError(error) ? STORAGE_REASONS.full : hasOwnMargins ? `${STORAGE_REASONS.refused} ${STORAGE_REASONS.refusedBackup}` : STORAGE_REASONS.refused;
  return `${lead}${more} ${reason}`;
}

/** A write that failed and has already been shown to the listener, so a caller doesn't show it twice. */
export class NotSavedError extends Error {
  constructor(message: string, options?: { cause?: unknown }) {
    super(message, options);
    this.name = 'NotSavedError';
  }
}

/**
 * Which failures to show. A write the listener asked for (a Margin, a follow) is shown every time it fails. The
 * ones the app makes on its own every few seconds (your place in an episode, a setting) are shown on the first
 * failure only, and again only after one of that kind has worked, so a full disk doesn't stack a toast a second.
 */
export type WriteKind = 'margin' | 'delete-margin' | 'follow' | 'unfollow' | 'refresh' | 'episode' | 'position' | 'setting' | 'library' | 'dismiss';
const QUIET_REPEATS: ReadonlySet<WriteKind> = new Set(['position', 'setting', 'refresh']);

/** A write the app makes on its own, not one the listener asked for: a storage card names the listener's first (#5648). */
export function isBackgroundWrite(kind: WriteKind): boolean {
  return QUIET_REPEATS.has(kind);
}

export class FailureGate {
  readonly #failing = new Set<WriteKind>();

  /** Call when a write fails; true when the listener should be told. */
  failed(kind: WriteKind): boolean {
    if (!QUIET_REPEATS.has(kind)) return true;
    if (this.#failing.has(kind)) return false;
    this.#failing.add(kind);
    return true;
  }

  /** Call when a write works, so the next failure of its kind is shown again. */
  worked(kind: WriteKind): void {
    this.#failing.delete(kind);
  }
}

/**
 * Whether the browser keeps this site's storage when space runs low. `unknown` until it has been checked;
 * `unsupported` where the browser has no StorageManager.persist (some older and in-app browsers).
 */
export type PersistState = 'unknown' | 'kept' | 'not-kept' | 'unsupported';

/**
 * Ask the browser to keep storage only once there is something worth keeping: after a Margin is saved, never on
 * load, and only once (Firefox shows a prompt; asking on every Margin would nag).
 */
export function shouldAskToPersist(state: PersistState, asked: boolean, marginsSaved: number): boolean {
  return marginsSaved > 0 && !asked && (state === 'not-kept' || state === 'unknown');
}

/** The quiet line Settings shows when the browser hasn't agreed to keep the listener's Margins, or nothing. */
export function persistNote(state: PersistState, asked: boolean): string | undefined {
  if (state === 'unsupported') return 'This browser doesn’t promise to keep your Margins if space runs low, so back them up now and then.';
  if (state === 'not-kept' && asked) return 'This browser hasn’t agreed to keep your Margins for good, and may clear them if space runs low. Back them up now and then.';
  return undefined;
}

/** “Last backed up 30 Oct 2026, 9:12 pm”, or that there has been no backup yet. */
export function lastBackupLine(iso: string | undefined, locale?: string): string {
  const when = iso ? new Date(iso) : undefined;
  if (!when || Number.isNaN(when.getTime())) return 'Not backed up yet.';
  const date = when.toLocaleDateString(locale, { day: 'numeric', month: 'short', year: 'numeric' });
  const time = when.toLocaleTimeString(locale, { hour: 'numeric', minute: '2-digit' });
  return `Last backed up ${date}, ${time}.`;
}
