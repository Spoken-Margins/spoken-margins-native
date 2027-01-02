// What a tab does with an episode's Margins as the store holds them now (#7286): another tab may have added, starred,
// sent or deleted some since this one loaded. Plain TypeScript, covered by stored-margins.test.ts.
import type { Margin } from '../../shared/model.ts';

const facts = ({ voice, ...rest }: Margin): string =>
  JSON.stringify([Object.entries(rest).sort(([a], [b]) => a.localeCompare(b)), voice && [voice.mimeType, voice.durationSeconds, voice.blob?.size]]);

/**
 * `held` with this episode's Margins replaced by `stored`. A Margin that reads the same keeps the object in memory (a
 * voice Margin's audio is not swapped under a player), and `held` itself comes back when nothing differs.
 */
export function withStoredEpisode(held: Margin[], episodeId: string, stored: readonly Margin[]): Margin[] {
  const byId = new Map(stored.map((m) => [m.id, m]));
  let changed = false;
  const next: Margin[] = [];
  for (const margin of held) {
    if (margin.episodeId !== episodeId) {
      next.push(margin);
      continue;
    }
    const now = byId.get(margin.id);
    byId.delete(margin.id);
    if (now && facts(now) === facts(margin)) next.push(margin);
    else {
      changed = true;
      if (now) next.push(now);
    }
  }
  return changed || byId.size > 0 ? [...next, ...byId.values()] : held;
}
