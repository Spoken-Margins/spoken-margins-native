// The card a file shows before anything in it is stored: what it holds, who it says it is from, and a yes or no. A file the
// system hands over, and any `.zip`, comes through here (useFileWays in import.tsx). Nothing in the file is played, fetched
// or kept until "Add Margins". The words are in logic/file-arrival.ts.
import { useRef } from 'react';
import { Layer } from '../Layer.tsx';
import type { ArrivedFile } from '../import.tsx';
import { FILE_ARRIVAL_WORDS as WORDS, fileArrivalRow, fileArrivalTitle, mayBeOwnBackup } from '../logic/file-arrival.ts';

export function FileArrival({ file, onAdd, onLeave, onSettings }: {
  file: ArrivedFile;
  onAdd: () => void;
  onLeave: () => void;
  onSettings: () => void;
}) {
  // The question, not its yes, gets the focus: a key already on its way down never answers it.
  const heading = useRef<HTMLHeadingElement>(null);
  const reads = file.packets.map((packet) => packet.read);
  return (
    <Layer className="arrival arrival-preview file-arrival" labelledBy="file-arrival-title" testId="file-arrival" onClose={onLeave} initialFocus={heading} returnTo="#library-title">
      <div className="arrival-body">
        <p className="arrival-sub">Spoken Margins</p>
        <h1 id="file-arrival-title" className="arrival-title" tabIndex={-1} ref={heading}>
          {fileArrivalTitle(reads)}
        </h1>
        <ul className="file-arrival-rows">
          {reads.map((read, index) => {
            const row = fileArrivalRow(read);
            return (
              <li key={index}>
                <strong>{row.title}</strong>
                <span>{row.detail}</span>
              </li>
            );
          })}
        </ul>
        <p className="arrival-explain">{WORDS.explain}</p>
        {mayBeOwnBackup(reads, file.archived) && (
          <div className="arrival-explain">
            <p>{WORDS.backup}</p>
            <button type="button" className="link-button" onClick={onSettings}>
              {WORDS.settings}
            </button>
          </div>
        )}
      </div>
      <div className="arrival-starts">
        <button type="button" className="button button-primary arrival-play" onClick={onAdd}>
          {WORDS.add}
        </button>
        <button type="button" className="button arrival-play" onClick={onLeave}>
          {WORDS.leave}
        </button>
      </div>
    </Layer>
  );
}
