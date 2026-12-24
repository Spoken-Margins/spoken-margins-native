// How a tapped episode is stored, ahead of the write (#5510). What a search's results look like and what each tap stores
// is in search-results.ts, which loads with the Follow sheet.

/**
 * Stores a tapped episode with the mirror first (Design, "The order inside the tap"): `apply` runs synchronously, so
 * the player finds the episode in the same tap and `play()` keeps Safari's gesture. `write` then runs unawaited by the
 * caller; when it fails `notSaved` tells the listener, and the episode keeps playing from the mirror this session.
 */
export function storeMirrorFirst(apply: () => void, write: () => Promise<unknown>, notSaved: (error: unknown) => void): Promise<void> {
  apply();
  return write().then(
    () => undefined,
    (error: unknown) => notSaved(error),
  );
}
