// Focus goes back where the listener was when a layer (Now Playing, a sheet, a pop-up) closes. Without
// this, closing one drops focus on the page itself and a keyboard or screen-reader user starts over at
// the top (WCAG 2.4.3).
import { useEffect, useRef, useState } from 'react';

/**
 * On unmount, focuses what had focus when the component first rendered. If that element is gone (the
 * mini player unmounts while Now Playing is open, or the app card that opened "See what it does" hid in the
 * same tap), focuses the first match of `fallback` that takes focus, looked for inside `scope()` when given
 * (the screen under the layer), then the screen's heading.
 */
export function useRestoreFocus(fallback?: string, scope?: () => ParentNode | null | undefined): void {
  // Read during the first render, before any child effect moves focus into the new layer.
  const [before] = useState(() => document.activeElement as HTMLElement | null);
  // The latest scope, without re-running the effect: a re-run would restore focus while the layer is still open.
  const scopeRef = useRef(scope);
  scopeRef.current = scope;
  useEffect(
    () => () => {
      // Where to look is read now, while the layer is still in the page; the focus waits for the next frame.
      const within = scopeRef.current?.() ?? document;
      // After React has finished the commit that removed this layer and put the opener back.
      requestAnimationFrame(() => {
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
      });
    },
    [before, fallback],
  );
}
