/**
 * "A good part next" (#6490): at the end of what a friend was sent, one or two of the catalog's tasters, each opening
 * the writer's own page at its passage (the browser can't read an outside article aloud). Shown only once nothing is
 * asked of the friend any more: the Margins are heard and no answer row, panel or Sent line is up (#5802).
 */
import './FriendEndTasters.css';
import { FRIEND_END_TITLE, OPEN_AT_PART, STARTS_AT, minutesFromStop, openingWords, passageUrl, pickTasters } from '../logic/friend-end-tasters.ts';

export function FriendEndTasters(props: { seed: string; itemUrl?: string | undefined; haveUrls?: readonly string[]; onOpen?: () => void }) {
  const tasters = pickTasters(props.seed, props.itemUrl, props.haveUrls);
  if (tasters.length === 0) return null;
  return (
    <section className="friend-tasters" aria-labelledby="friend-tasters-title" data-testid="friend-tasters">
      <h2 id="friend-tasters-title">{FRIEND_END_TITLE}</h2>
      <ul>
        {tasters.map((taster) => (
          <li key={taster.pack} className="friend-taster" data-testid={`friend-taster-${taster.pack}`}>
            <p className="friend-taster-source">{taster.source}</p>
            <p className="friend-taster-title">{taster.title}</p>
            <p className="friend-taster-note">
              <span className="friend-taster-ai" aria-label="Note written by AI">
                AI
              </span>{' '}
              {taster.note}
            </p>
            <p className="friend-taster-starts">
              {STARTS_AT}: “{openingWords(taster)}”
            </p>
            <p className="friend-taster-go">
              <span>Free · {minutesFromStop(taster)} min from there</span>
              <a
                className="button friend-taster-open"
                href={passageUrl(taster)}
                target="_blank"
                rel="noopener noreferrer"
                aria-label={`${OPEN_AT_PART}: ${taster.title}, ${taster.source}`}
                onClick={props.onOpen}
              >
                {OPEN_AT_PART} ↗
              </a>
            </p>
          </li>
        ))}
      </ul>
    </section>
  );
}
