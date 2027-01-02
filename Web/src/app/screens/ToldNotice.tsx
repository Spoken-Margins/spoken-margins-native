// What the arrival says after Don't tell (#7211): two lines, each with a small picture. The line to the sender is cut;
// the line to the audio's host is not. The pictures are decoration, and the words say it all.
import { useEffect, useRef } from 'react';
import { HOST_STILL_SEES, toldNotNotice } from '../logic/opened-signal.ts';

export function ToldNotice({ who, initial, hostSees }: { who: string; initial: string; hostSees: boolean }) {
  // The tapped button is gone, so focus comes here rather than to the top of the page.
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => ref.current?.focus({ preventScroll: true }), []);
  return (
    <div ref={ref} className="arrival-opened told" data-testid="arrival-opened" role="status" tabIndex={-1}>
      <p>
        <svg className="told-pic" viewBox="0 0 68 26" width="68" height="26" aria-hidden="true">
          <path className="told-cut-line" d="M3 13h13M36 13h6" strokeDasharray="3 4" />
          <path className="told-cut" d="M21.5 8.5l9 9M30.5 8.5l-9 9" />
          <circle className="told-av" cx="55" cy="13" r="11" />
          <text x="55" y="17" textAnchor="middle">
            {initial}
          </text>
        </svg>
        <span>{toldNotNotice(who)}</span>
      </p>
      {hostSees && (
        <p>
          <svg className="told-pic" viewBox="0 0 68 26" width="68" height="26" aria-hidden="true">
            <path className="told-arrow" d="M3 13h34M32.5 8.5l4.5 4.5-4.5 4.5" />
            <g transform="translate(43.5 2) scale(.92)">
              <path d="M4 9.5v5h3.5L12 18.5v-13L7.5 9.5z" />
              <path d="M15.5 9a4.5 4.5 0 0 1 0 6M18 6.5a8 8 0 0 1 0 11" />
            </g>
          </svg>
          <span>{HOST_STILL_SEES}</span>
        </p>
      )}
    </div>
  );
}
