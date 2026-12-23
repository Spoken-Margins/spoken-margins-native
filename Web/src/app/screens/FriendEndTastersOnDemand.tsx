// "A good part next" (#6490) lives outside the offline shell (vite.config.ts, ONLINE_DIR, #6248): each taster opens a
// writer's page on the web, so it needs the network anyway, and its list and words would otherwise grow the shell
// every listener downloads first. Mount this as soon as a friend's item is open, with `show` false: the chunk loads
// then, long before the end, so the section is ready the moment it is due and never arrives late over the app card
// below it. Offline, or while it loads, it draws nothing.
import { useOnDemand } from '../on-demand.ts';

const loadTasters = () => import('./FriendEndTasters.tsx');

export function FriendEndTastersOnDemand(props: { show: boolean; seed: string; itemUrl?: string | undefined; onOpen?: () => void }) {
  const tasters = useOnDemand(loadTasters);
  if (!props.show || tasters.status !== 'ready') return null;
  return <tasters.module.FriendEndTasters seed={props.seed} itemUrl={props.itemUrl} onOpen={props.onOpen} />;
}
