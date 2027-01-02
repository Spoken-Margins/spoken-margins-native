// Which host a friend's browser will fetch a link's audio from, said on the arrival before any Play (#7211). The sender's
// packet names the address, so a sender who runs that host sees the play whatever the page is told to keep quiet. The
// answer comes from the same placed episode Play uses, and the same `episodeVoice`, so the line and Play can't differ.
// Plain TypeScript with no DOM, so `npm run test:web` covers it.
import type { Episode } from '../../shared/model.ts';
import { episodeVoice, webAddress } from './playability.ts';

/** The host exactly as the browser will ask for it: whole, `xn--` form, no port. Nothing for an address that won't parse. */
function hostOf(address: string | undefined): string | undefined {
  const url = webAddress(address);
  return url === undefined ? undefined : new URL(url).hostname;
}

/** The arrival's line about the audio's host, or none when there is no audio to fetch or its address won't parse. */
export function audioHostLine(episode: Pick<Episode, 'audioUrl' | 'pageUrl'>): string | undefined {
  switch (episodeVoice(episode)) {
    case 'own': {
      const host = hostOf(episode.audioUrl);
      return host && `Audio from ${host}, which sees each play`;
    }
    case 'post-lookup': {
      const host = hostOf(episode.pageUrl);
      return host && `Audio found through ${host}. Its host sees each play.`;
    }
    case 'apple-lookup':
      return 'Audio found through Apple Podcasts. Its host sees each play.';
    default:
      return undefined;
  }
}
