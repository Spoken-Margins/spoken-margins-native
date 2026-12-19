// Focus goes back where the listener was when a layer (Now Playing, a sheet, a pop-up) closes. Without
// this, closing one drops focus on the page itself and a keyboard or screen-reader user starts over at
// the top (WCAG 2.4.3).
import { useEffect, useRef, useState } from 'react';

/** The longest focus waits on a held key. */
const KEY_UP_CEILING_MS = 2000;

/** Keys held down right now, so focus goes back only once the key that closed a layer is up (see whenKeysUp). */
const held = new Set<string>();
let listening = false;

function listenForKeys(): void {
  if (listening || typeof window === 'undefined') return;
  listening = true;
  window.addEventListener('keydown', (event) => held.add(event.code || event.key), true);
  window.addEventListener(
    'keyup',
    (event) => {
      // macOS sends no keyup for a key pressed while Command is down, so letting go of Command lets go of everything.
      if (event.key === 'Meta') held.clear();
      else held.delete(event.code || event.key);
    },
    true,
  );
  // A key let go in another window never sends its keyup here.
  window.addEventListener('blur', () => held.clear());
}

/**
 * Runs `then` once no key is held. Enter presses a button on keydown and repeats while held, so focus put on Play while
 * the Enter that pressed Close is still down would press Play too; the same goes for Escape held into a Space.
 */
function whenKeysUp(then: () => void): void {
  if (held.size === 0) {
    then();
    return;
  }
  let done = false;
  const finish = () => {
    if (done) return;
    done = true;
    window.removeEventListener('keyup', onUp, true);
    window.removeEventListener('blur', finish);
    clearTimeout(ceiling);
    then();
  };
  const onUp = () => {
    if (held.size === 0) finish();
  };
  // Registered after listenForKeys' own keyup, so `held` is already up to date when this runs.
  window.addEventListener('keyup', onUp, true);
  window.addEventListener('blur', finish);
  // Only a ceiling, for a keyup the page never hears: focus still comes back.
  const ceiling = setTimeout(finish, KEY_UP_CEILING_MS);
}

/**
 * On unmount, focuses what had focus when the component first rendered. If that element is gone (the
 * mini player unmounts while Now Playing is open, or the app card that opened "See what it does" hid in the
 * same tap), focuses the first match of `fallback` that takes focus, looked for inside `scope()` when given
 * (the screen under the layer), then the screen's heading. Waits for any held key to come up first, so the key that
 * closed the layer can't press what gets focus.
 */
export function useRestoreFocus(fallback?: string, scope?: () => ParentNode | null | undefined): void {
  // Read during the first render, before any child effect moves focus into the new layer.
  const [before] = useState(() => {
    listenForKeys();
    return document.activeElement as HTMLElement | null;
  });
  // The latest scope, without re-running the effect: a re-run would restore focus while the layer is still open.
  const scopeRef = useRef(scope);
  scopeRef.current = scope;
  useEffect(
    () => () => {
      // Where to look is read now, while the layer is still in the page; the focus waits for the next frame.
      const within = scopeRef.current?.() ?? document;
      // After React has finished the commit that removed this layer and put the opener back, and after the key that
      // closed it is up.
      const restore = () => {
        const active = document.activeElement;
        if (active && active !== document.body) return;
        if (before && before !== document.body && before.isConnected) {
          before.focus();
          return;
        }
        const matches = fallback ? Array.from(within.querySelectorAll<HTMLElement>(fallback)) : [];
        for (const next of matches) {
          next.focus();
          if (document.activeElement === next) return;
        }
        document.querySelector<HTMLElement>('main h1')?.focus();
      };
      requestAnimationFrame(() => whenKeysUp(restore));
    },
    [before, fallback],
  );
}
