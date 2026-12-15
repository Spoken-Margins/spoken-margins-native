// The share-link page (Arrival.tsx) lives outside the offline shell (#6248): opening a friend's link fetches its packet,
// so the page needs the network anyway. This part stays in the shell. It draws what Arrival draws while the link opens,
// so the friend sees the same "Opening the Margins…" while the page loads, and Arrival's offline card when it can't.
import { useEffect, useRef } from 'react';
import { ARRIVAL_WORDS } from '../logic/arrival.ts';
import type { ParsedLink } from '../logic/share-link.ts';
import { useOnDemand } from '../on-demand.ts';

const loadArrival = () => import('./Arrival.tsx');

export function ArrivalOnDemand({ link, onDone }: { link: ParsedLink; onDone: (playing: boolean) => void }) {
  const arrival = useOnDemand(loadArrival);
  if (arrival.status === 'ready') return <arrival.module.Arrival link={link} onDone={onDone} />;
  if (arrival.status === 'failed') return <ArrivalOffline />;
  return (
    <div className="arrival" role="dialog" aria-modal="true" aria-label="Opening the Margins">
      <div className="arrival-body">
        <p className="arrival-brand">Spoken Margins</p>
        <p role="status" className="arrival-status">
          Opening the Margins…
        </p>
      </div>
    </div>
  );
}

/** Arrival's card for a link opened offline, word for word: the help page can't load either, so it has no help link. */
function ArrivalOffline() {
  const heading = useRef<HTMLHeadingElement>(null);
  useEffect(() => heading.current?.focus(), []);
  const at = ARRIVAL_WORDS.offline.indexOf('. ');
  const head = at === -1 ? ARRIVAL_WORDS.offline : ARRIVAL_WORDS.offline.slice(0, at + 1);
  const rest = at === -1 ? '' : ARRIVAL_WORDS.offline.slice(at + 2);
  return (
    <div className="arrival" role="dialog" aria-modal="true" aria-labelledby="arrival-title" data-testid="arrival-failed">
      <div className="arrival-body arrival-centered">
        <p className="arrival-brand">Spoken Margins</p>
        <h1 id="arrival-title" className="arrival-title" ref={heading} tabIndex={-1}>
          {head}
        </h1>
        {rest && <p className="arrival-text">{rest}</p>}
      </div>
    </div>
  );
}
