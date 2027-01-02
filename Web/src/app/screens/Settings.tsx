import { useEffect, useRef, useState } from 'react';
import { useData } from '../data.tsx';
import { saveFile } from '../download.ts';
import { DownloadIcon } from '../icons.tsx';
import { useMarginFilePicker, type OpenFile } from '../import.tsx';
import { backupSource, backupSummary, buildBackup } from '../logic/backup.ts';
import { plainError } from '../logic/messages.ts';
import { SKIP_CHOICES } from '../logic/skip.ts';
import { lastBackupLine, persistNote } from '../logic/storage.ts';
import { services } from '../services.ts';
import { KeepsRoom } from '../KeepsRoom.tsx';
import { modelSizeLabel } from '../../transcribe/catalog.ts';
import { RELAY_BODY, useUi } from '../ui.tsx';

export function Settings({ onRestoreFile }: { onRestoreFile: OpenFile }) {
  const { settings, setSetting } = useData();
  const on = settings.relayAllowed;
  return (
    <div className="screen">
      <header className="screen-header">
        <h1 id="settings-title" tabIndex={-1}>
          Settings
        </h1>
      </header>

      {/* The control comes first and the long explanation folds away: a short screen to scan, with the
          full text one tap down. Sections aren't labelled regions, so the screen adds no landmarks. */}
      <ListeningSection />

      <section className="settings-section">
        <h2>Reading feeds through our server</h2>
        <label className="switch-row">
          <span>
            <span className="switch-label">Use the server for feeds that need it</span>
            {/* Out of the switch's name (its role already says on or off) and read as its description. */}
            <span id="relay-state" className="switch-state" data-state={on ? 'on' : 'off'} aria-hidden="true">
              {on ? 'On' : settings.relayAsked ? 'Off' : 'Off, you’ll be asked the first time a feed needs it'}
            </span>
          </span>
          <input
            type="checkbox"
            role="switch"
            className="switch"
            checked={on}
            aria-describedby="relay-state"
            onChange={(event) => {
              void setSetting('relayAllowed', event.target.checked);
              void setSetting('relayAsked', true);
            }}
          />
        </label>
        <p>Only for feeds your browser can’t read. The server keeps a public feed for up to half an hour, and no record of who asked.</p>
        <details className="more">
          <summary>How this works</summary>
          <p>{RELAY_BODY}</p>
          <p>Feeds your browser can read directly never go through the server.</p>
        </details>
      </section>

      <TranscriptionSection />

      <BackupSection onRestoreFile={onRestoreFile} />

      <section className="settings-section">
        <h2>Privacy</h2>
        <p>Your shows, your place in each episode and your Margins stay in this browser, and there is no account. A name you type when sharing stays here too, and goes only into the files you share. Our server reads a feed for you only when your browser can’t and you’ve said yes. It keeps a public feed for up to half an hour so it doesn’t ask the publisher twice, never keeps a link that looks private, and keeps no record of who asked. Opening a shared link fetches its locked copy from our server, which can’t read it.</p>
        <label className="switch-row">
          <span>
            <span className="switch-label">Tell friends when I open Margins they sent by link</span>
            <span id="opened-state" className="switch-state" data-state={settings.openedReceipts ? 'on' : 'off'} aria-hidden="true">
              {settings.openedReceipts ? 'On' : 'Off'}
            </span>
          </span>
          <input
            type="checkbox"
            role="switch"
            className="switch"
            checked={settings.openedReceipts}
            aria-describedby="opened-state opened-help"
            onChange={(event) => void setSetting('openedReceipts', event.target.checked)}
          />
        </label>
        <p id="opened-help">Opening them sends only a mark that the link was opened: no name, device or time of day. The host an episode’s audio comes from sees the play either way.</p>
        <details className="more">
          <summary>More about privacy</summary>
          <p>Opening a friend’s link and pressing Play (or another start button) tells our server that link was opened, unless you turn that off above.</p>
          <p>Clearing this site’s data in your browser removes them.</p>
          <p>Episodes play straight from the address in the show’s feed or in your friend’s link. That host, and any it passes the request to, sees the play, as with any podcast app.</p>
          <p>The microphone is used only while you record a voice Margin.</p>
          <p>Writing out a voice Margin’s words happens on this device. The recording is never uploaded.</p>
        </details>
      </section>

      <section className="settings-section">
        <h2>About Spoken Margins</h2>
        <p>
          Listen to podcasts and Substack posts in their own voices, and leave written or spoken Margins at the moment they belong. Margins travel as
          .spokenmargins files, which the Spoken Margins iPhone app opens.
        </p>
        <p className="muted">Web app, early version. Source code under AGPL-3.0.</p>
        <p>
          <a className="settings-link" href="https://spokenmargins.proximitytoprogress.com/copyright/" target="_blank" rel="noopener noreferrer">
            Copyright and DMCA
          </a>
        </p>
      </section>
    </div>
  );
}

/**
 * Backing up (#3012). Margins live only in this browser, which may clear them, so one tap saves all of them in
 * files the iPhone app and this web app open. Says when that last happened, and, quietly, when the browser
 * hasn't agreed to keep them.
 */
function BackupSection({ onRestoreFile }: { onRestoreFile: OpenFile }) {
  const picker = useMarginFilePicker(onRestoreFile, 'restore-file');
  const data = useData();
  const { toast } = useUi();
  const [busy, setBusy] = useState(false);
  const note = persistNote(data.persist, data.settings.persistAsked);
  const count = data.margins.length;

  const backUp = async () => {
    setBusy(true);
    try {
      // Read at the tap: another tab may have made Margins since this one loaded (#7240). A browser that can't read its
      // storage still backs up what this tab holds, says so, and doesn't count it as a backup.
      const stored = await data.readStored().catch(() => undefined);
      const source = stored ? backupSource(data, stored) : data;
      if (source.margins.length === 0) {
        toast(stored ? 'No Margins yet.' : 'Nothing was backed up.', stored ? 'info' : 'problem');
        return;
      }
      const result = await buildBackup(source, (episode, margins, show, sender, purpose) => services.packets.writePacket(episode, margins, show, sender, purpose));
      if (result.file) {
        // Through the Android app's share sheet there; a closed sheet saved nothing, so it neither says so nor counts.
        const file = new File([result.file.bytes as BlobPart], result.file.name, { type: result.file.mimeType });
        if ((await saveFile(file, 'Spoken Margins backup')) === 'cancelled') return;
        if (stored) await data.setSetting('lastBackupAt', new Date().toISOString());
      }
      const summary = backupSummary(result, (error) => plainError(error));
      const unread = stored ? '' : ' This browser couldn’t read its storage, so Margins made in another tab may be missing. Reload the page and back up again.';
      toast(summary.text + unread, summary.problem || !stored ? 'problem' : 'info');
    } catch (error) {
      toast(`Your Margins weren’t backed up. ${plainError(error)}`, 'problem');
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="settings-section" aria-labelledby="backup-title">
      <h2 id="backup-title">Backing up your Margins</h2>
      <p>Your Margins are kept only in this browser. A backup saves all of them as a file that the iPhone app and this web app open.</p>
      {note && (
        <p className="storage-note" data-testid="storage-note">
          {note}
        </p>
      )}
      <p data-testid="last-backup">{lastBackupLine(data.settings.lastBackupAt || undefined)}</p>
      <button type="button" className="button backup-button" disabled={busy} onClick={() => void backUp()}>
        <DownloadIcon />
        Back up all Margins
      </button>
      {count === 0 && <p className="muted">No Margins yet.</p>}
      <p>To bring a backup back, choose its file here. Only choose a backup you made: Margins in it with no name become yours.</p>
      <button type="button" className="button restore-button" onClick={picker.choose}>
        Restore a backup
      </button>
      {picker.input}
    </section>
  );
}

/** As long as the download's own line gets, for its room. */
const MODEL_PROGRESS_ROOM = 'Downloading the speech model, 188 of 188 MB…';

/**
 * On-device speech-to-text for voice Margins. Turning it on is the opt-in: the model downloads then (or at the
 * first recording), straight from Hugging Face, and stays in this browser until removed here.
 */
function TranscriptionSection() {
  const { settings, setSetting } = useData();
  const { toast } = useUi();
  const transcriber = services.transcriber;
  const supported = transcriber.supported();
  const on = settings.transcription === 'on';
  const [downloaded, setDownloaded] = useState(false);
  const [progress, setProgress] = useState<string>();

  useEffect(() => {
    let live = true;
    void transcriber.isDownloaded().then((kept) => {
      if (live) setDownloaded(kept);
    });
    return () => {
      live = false;
    };
  }, [transcriber, on]);

  const turn = async (value: boolean) => {
    await setSetting('transcription', value ? 'on' : 'off');
    if (!value) return;
    // Turning it on is the listener's yes, so the download starts now rather than after their next recording.
    setProgress(`Downloading the speech model (${transcriber.sizeLabel})…`);
    try {
      await transcriber.prepare((loaded, total) =>
        setProgress(`Downloading the speech model, ${Math.round(loaded / 1e6)} of ${Math.round(total / 1e6)} MB…`),
      );
      setDownloaded(await transcriber.isDownloaded());
      setProgress(undefined);
    } catch (error) {
      setProgress(undefined);
      toast(`The speech model didn’t download. ${plainError(error)} It will try again at your next voice Margin.`, 'problem');
    }
  };

  const removeModel = async () => {
    await transcriber.remove();
    setDownloaded(false);
    await setSetting('transcription', 'off');
    toast('The speech model was removed from this browser.');
  };

  const onStates = ['On, the speech model is on this device', `On, downloads ${transcriber.sizeLabel} the first time it’s needed`] as const;
  const state = !supported
    ? 'Not available in this browser'
    : on
      ? onStates[downloaded ? 0 : 1]
      : `Off. Turning it on downloads ${transcriber.sizeLabel} once`;

  return (
    <section className="settings-section" aria-labelledby="transcribe-title">
      <h2 id="transcribe-title">Writing out voice Margins</h2>
      <label className="switch-row">
        <span>
          <span className="switch-label">Write out my words on this device</span>
          <span id="transcribe-state" className="switch-state" data-state={on ? 'on' : 'off'} aria-hidden="true">
            {on ? <KeepsRoom words={onStates}>{state}</KeepsRoom> : state}
          </span>
        </span>
        <input
          type="checkbox"
          role="switch"
          className="switch"
          checked={on && supported}
          disabled={!supported}
          aria-describedby="transcribe-state"
          onChange={(event) => void turn(event.target.checked)}
        />
      </label>
      <p>After you record, the words are written out for you to check and edit. A voice Margin is shared only with words.</p>
      <details className="more">
        <summary>About the speech model</summary>
        <p>
          The speech model (Moonshine Tiny, MIT licence, {modelSizeLabel()}) comes straight from Hugging Face, not from us. The engine that runs it
          comes with this app. Both are kept in this browser. Your recording is turned into words on this device and is never uploaded.
        </p>
        <p>It runs on this device’s processor. On a recent laptop, a 30-second recording takes a second or two; a phone may take longer.</p>
      </details>
      {/* One place, whether the model is coming, kept or didn't come, so the download's end moves nothing (#7203). */}
      {(on || downloaded) && (
        <div className="model-place">
          <span className="button" style={{ visibility: 'hidden' }} aria-hidden="true" data-words="Remove the speech model" />
          {progress ? (
            <p role="status" data-testid="transcribe-download">
              <KeepsRoom words={[MODEL_PROGRESS_ROOM]}>{progress}</KeepsRoom>
            </p>
          ) : (
            <>
              <i aria-hidden="true" data-words={MODEL_PROGRESS_ROOM} />
              {downloaded && (
                <button type="button" className="button" onClick={() => void removeModel()}>
                  Remove the speech model
                </button>
              )}
            </>
          )}
        </div>
      )}
    </section>
  );
}

/**
 * Listening › Back and Forward (#3576): how far the player's Back and Forward jump, one tap among four lengths. Saved on
 * tap like the switches below; the fill moves once the write has landed, and a refused write keeps the old length (the
 * storage card says why). Until the stored settings load, nothing is checked and the choices are disabled, so a wrong 15
 * never shows and a tap can't be overwritten by the late load.
 */
function ListeningSection() {
  const { settings, setSetting, ready } = useData();
  const chosen = settings.skipSeconds;
  return (
    <section className="settings-section">
      <h2>Listening</h2>
      <div className="skip-card">
        <div className="skip-head">
          <span id="skip-label" className="switch-label">
            Back and Forward
          </span>
          {ready && <SkipPreview seconds={chosen} />}
        </div>
        <div className="skip-choices" role="radiogroup" aria-labelledby="skip-label">
          {SKIP_CHOICES.map((n) => (
            <label key={n} className="skip-choice">
              <input
                type="radio"
                name="skip-seconds"
                className="visually-hidden"
                value={n}
                aria-label={`${n} seconds`}
                checked={ready && chosen === n}
                disabled={!ready}
                onChange={() => void setSetting('skipSeconds', n)}
              />
              <span aria-hidden="true">{n} sec</span>
            </label>
          ))}
        </div>
      </div>
    </section>
  );
}

const ROLL_MS = 300;

/**
 * The card's only explanation: the two buttons as Now Playing draws them, with the chosen length inside (#3576). On a
 * change the old number rolls out and the new one in, and each arrow kicks once the way it jumps; with Reduce Motion
 * the number just changes. Nothing moves on first render, and Now Playing's own icons never animate.
 */
function SkipPreview({ seconds }: { seconds: number }) {
  const shown = useRef(seconds);
  const [rollFrom, setRollFrom] = useState<number>();
  useEffect(() => {
    const before = shown.current;
    shown.current = seconds;
    if (before === seconds) return;
    if (typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches) {
      setRollFrom(undefined);
      return;
    }
    setRollFrom(before);
    const timer = setTimeout(() => setRollFrom(undefined), ROLL_MS);
    return () => clearTimeout(timer);
  }, [seconds]);
  const rolling = rollFrom !== undefined;
  const numbers = (
    <>
      {rolling && (
        <text key={`old-${rollFrom}`} className="skip-roll-out" x="12" y="15.2" textAnchor="middle" fontSize="7.5" fill="currentColor" stroke="none" fontWeight="700">
          {rollFrom}
        </text>
      )}
      <text key={`new-${seconds}`} className={rolling ? 'skip-roll-in' : undefined} x="12" y="15.2" textAnchor="middle" fontSize="7.5" fill="currentColor" stroke="none" fontWeight="700">
        {seconds}
      </text>
    </>
  );
  return (
    <span className="skip-preview" aria-hidden="true" data-seconds={seconds}>
      <svg className="icon" width={32} height={32} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" focusable="false">
        <g className={rolling ? 'skip-kick-back' : undefined}>
          <path d="M4 12a8 8 0 1 0 2.4-5.7M4 4v4h4" />
        </g>
        {numbers}
      </svg>
      <svg className="icon" width={32} height={32} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" focusable="false">
        <g className={rolling ? 'skip-kick-forward' : undefined}>
          <path d="M20 12a8 8 0 1 1-2.4-5.7M20 4v4h-4" />
        </g>
        {numbers}
      </svg>
    </span>
  );
}
