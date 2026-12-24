// "A good part next" (#6490) lives outside the offline shell (vite.config.ts, ONLINE_DIR, #6248): each taster opens a
// writer's page on the web, so it needs the network anyway, and its list and words would otherwise grow the shell
// every listener downloads first. Mount this as soon as a friend's item is open, with `show` false: the chunk loads
// then, long before the end, so the section is ready the moment it is due and never arrives late over the app card
// below it. Offline, or while it loads, it draws nothing.
import { useEffect, useState } from 'react';
import { useData } from '../data.tsx';
import { useOnDemand } from '../on-demand.ts';

const loadTasters = () => import('./FriendEndTasters.tsx');

export function FriendEndTastersOnDemand(props: {
  show: boolean;
  seed: string;
  itemUrl?: string | undefined;
  onOpen?: () => void;
  /** Something that sits below this section is on screen (the arrival's app card): hold the section's room while
   *  hidden, so its first arrival never pushes that card down (#6478, audit on b83eda6). */
  keepRoom?: boolean;
}) {
  const tasters = useOnDemand(loadTasters);
  const data = useData();
  // Once shown for this item, the section keeps its room when `show` turns false (Hear them again, an answer), hidden,
  // so its coming back when a replay ends on its own never pushes the app card under it (#6478, audit on c822c92).
  const [shownFor, setShownFor] = useState<string>();
  const ready = tasters.status === 'ready';
  useEffect(() => {
    if (props.show && ready) setShownFor(props.seed);
  }, [props.show, ready, props.seed]);
  if (!ready) return null;
  const keepsRoom = shownFor === props.seed || props.keepRoom === true;
  if (!props.show && !keepsRoom) return null;
  // Never a page already in the web Library (Design state 4).
  const haveUrls = data.episodes.flatMap((episode) => (episode.pageUrl ? [episode.pageUrl] : []));
  const section = <tasters.module.FriendEndTasters seed={props.seed} itemUrl={props.itemUrl} haveUrls={haveUrls} onOpen={props.onOpen} />;
  if (props.show) return section;
  return (
    <div style={{ visibility: 'hidden' }} aria-hidden="true" inert>
      {section}
    </div>
  );
}
