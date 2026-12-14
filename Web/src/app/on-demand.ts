// A part of the app that lives outside the offline shell (vite.config.ts, ONLINE_DIR, #6248) loads the first time it is
// drawn. It is something that needs the network to do anything, so a page that can't fetch it says the listener is
// offline instead. Loaded once, it stays for the life of the page.
import { useEffect, useState } from 'react';

const loaded = new Map<() => Promise<unknown>, unknown>();

export type OnDemand<T> = { status: 'loading' } | { status: 'failed' } | { status: 'ready'; module: T };

/** Starts `load` (a module-level `() => import(...)`) when first drawn, and again on a later draw after a failure. */
export function useOnDemand<T>(load: () => Promise<T>): OnDemand<T> {
  const [state, setState] = useState<OnDemand<T>>(() => (loaded.has(load) ? { status: 'ready', module: loaded.get(load) as T } : { status: 'loading' }));
  useEffect(() => {
    if (state.status !== 'loading') return;
    let live = true;
    load().then(
      (module) => {
        loaded.set(load, module);
        if (live) setState({ status: 'ready', module });
      },
      () => {
        if (live) setState({ status: 'failed' });
      },
    );
    return () => {
      live = false;
    };
  }, [load, state.status]);
  return state;
}
