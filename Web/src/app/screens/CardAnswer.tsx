// The answer panel on the listen-here card (#6054; Design on #5802, "Around it" and "The panel"): opened from the answer
// row's mic or Aa under the sender's Margin that just ended. One panel in the place of the card's pinned buttons, whose
// main button is "Send to <sender>": a spoken answer records until that tap, which stops and sends it; a typed one sends
// its words. A failed send keeps the answer here, with Try again and the file instead. The run paused for it, and goes on
// after Send or Cancel (the card's own job). The answer is built in logic/card-answer.ts and sent by answer-send.ts.
import { useEffect, useRef, useState } from 'react';
import { formatClock } from '../../shared/clock.ts';
import type { Margin } from '../../shared/model.ts';
import { answerAsFile, answerFileLabel, answerFitsBox, sendAnswer } from '../answer-send.ts';
import { useData } from '../data.tsx';
import { answerWords } from '../logic/answer-prompt.ts';
import { cardAnswerEpisode, cardAnswerMargin, cardBox, type CardBox } from '../logic/card-answer.ts';
import { plainError } from '../logic/messages.ts';
import { REPLY_SEND_WORDS } from '../logic/reply-send.ts';
import type { PacketRead, VoiceRecording } from '../ports.ts';
import { services } from '../services.ts';
import { LevelWave } from './AnswerOffer.tsx';
import { AnswerFailure, AnswerNameField, WhoHears, useSendAnswer, type SendTo } from './AnswerSend.tsx';

// The card reads these too, through the same hand-over (ArrivalListen.tsx, CardAnswering).
export { cardBox };

/** Nothing about an answer from the card is stored: the card keeps no Library item for a text (answer-send.ts asks). */
const NOTHING_KEPT = { markSentThrough: () => Promise.resolve(), addSharedAs: () => Promise.resolve() };

/** How an answer from the card goes out, through the link's box or as a file. */
export function cardSendTo(read: PacketRead, box: CardBox, who: string, then: Pick<SendTo, 'onSent' | 'onFiled'>): SendTo {
  const episodeFor = (margin: Margin) => cardAnswerEpisode(read, margin.episodeId);
  return {
    who,
    ...(box.box.audience && { audience: true }),
    fits: (m) => answerFitsBox(m, box),
    send: (m, name) => sendAnswer(NOTHING_KEPT, episodeFor(m), undefined, m, box, name),
    fileLabel: answerFileLabel(),
    asFile: (m, name) => answerAsFile(NOTHING_KEPT, episodeFor(m), undefined, m, name),
    ...then,
  };
}

function newId(): string {
  return crypto.randomUUID ? crypto.randomUUID() : `${Date.now()}-${Math.random().toString(16).slice(2)}`;
}

export interface CardAnswerProps {
  kind: 'record' | 'write';
  /** The sender's Margin being answered. */
  parent: Margin;
  sendTo: SendTo;
  /** The panel closes: after a sent or filed answer, or Cancel or Done. */
  onClose: () => void;
  /** The microphone failed: the same answer can still be typed. */
  onWriteInstead: () => void;
  /** Send was tapped: called inside the tap, before anything is awaited, so the card can ready its sounds to go on. */
  onSendTap?: () => void;
}

export function CardAnswer(props: CardAnswerProps) {
  return props.kind === 'write' ? <CardWrite {...props} /> : <CardRecord {...props} />;
}

/** After a send that failed: the answer is kept here, with Done, the file instead and (unless the box ended) Try again. */
function FailedActions({ who, sendTo, sending, ended, onDone, onFile, onRetry }: {
  who: string;
  sendTo: SendTo;
  sending: boolean;
  ended: boolean;
  onDone: () => void;
  onFile: () => void;
  onRetry: () => void;
}) {
  return (
    <div className="composer-actions">
      <button type="button" className="button" onClick={onDone}>
        Done
      </button>
      <button type="button" className="button" disabled={sending} onClick={onFile}>
        {sendTo.fileLabel}
      </button>
      {!ended && (
        <button type="button" className="button button-primary" disabled={sending} onClick={onRetry} aria-label={`${REPLY_SEND_WORDS.tryAgain}: ${answerWords(who).send}`}>
          {REPLY_SEND_WORDS.tryAgain}
        </button>
      )}
    </div>
  );
}

function CardWrite({ parent, sendTo, onClose, onSendTap }: CardAnswerProps) {
  const data = useData();
  const who = sendTo.who;
  const words = answerWords(who);
  const [text, setText] = useState('');
  const [typedName, setTypedName] = useState<string>();
  const sender = useSendAnswer(sendTo, typedName);
  // Built once: a Try again sends the same answer, never a second one.
  const built = useRef<Margin | undefined>(undefined);
  const input = useRef<HTMLTextAreaElement>(null);
  useEffect(() => input.current?.focus(), []);

  const send = async () => {
    const value = text.trim();
    if ((!value && !built.current) || sender.sending) return;
    onSendTap?.();
    built.current ??= cardAnswerMargin(parent, { id: newId(), createdAt: new Date(), text: value });
    if (await sender.send(built.current)) onClose();
  };
  const fileInstead = async () => {
    if (built.current && (await sender.sendAsFile(built.current))) onClose();
  };
  const failed = built.current !== undefined && sender.failure !== undefined;

  return (
    <form
      className="composer composer-answer card-answer"
      data-testid="card-answer"
      onSubmit={(event) => {
        event.preventDefault();
        void send();
      }}
    >
      <label htmlFor="card-answer-text">{words.panelTitle}</label>
      <textarea
        id="card-answer-text"
        ref={input}
        rows={3}
        value={text}
        readOnly={built.current !== undefined}
        onChange={(event) => setText(event.target.value)}
        onKeyDown={(event) => {
          if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) void send();
          // Not while it is going: the send can't be called back, so closing would only hide it.
          if (event.key === 'Escape' && !sender.sending) onClose();
        }}
      />
      {!data.settings.senderName && built.current === undefined && <AnswerNameField who={who} value={typedName ?? ''} onChange={setTypedName} />}
      <WhoHears sendTo={sendTo} />
      <AnswerFailure failure={built.current ? sender.failure : undefined} who={who} audience={sendTo.audience} />
      {failed ? (
        <FailedActions
          who={who}
          sendTo={sendTo}
          sending={sender.sending}
          ended={sender.failure === 'ended'}
          onDone={onClose}
          onFile={() => void fileInstead()}
          onRetry={() => void send()}
        />
      ) : (
        <div className="composer-actions">
          <button type="button" className="button" disabled={sender.sending} onClick={onClose}>
            Cancel
          </button>
          <button type="submit" className="button button-primary" disabled={!text.trim() || sender.sending}>
            {sender.sending ? REPLY_SEND_WORDS.sending : words.send}
          </button>
        </div>
      )}
    </form>
  );
}

function CardRecord({ parent, sendTo, onClose, onWriteInstead, onSendTap }: CardAnswerProps) {
  const data = useData();
  const who = sendTo.who;
  const words = answerWords(who);
  const [recording, setRecording] = useState<VoiceRecording | null>(null);
  const [problem, setProblem] = useState<string>();
  const [elapsed, setElapsed] = useState(0);
  const [typedName, setTypedName] = useState<string>();
  const sender = useSendAnswer(sendTo, typedName);
  const [phase, setPhase] = useState<'recording' | 'sending' | 'failed'>('recording');
  const built = useRef<Margin | undefined>(undefined);
  const live = useRef<VoiceRecording | null>(null);
  const gone = useRef(false);
  const heading = useRef<HTMLParagraphElement>(null);

  // The microphone starts as the panel opens; the friend's tap on the mic is the gesture it needs. Leaving the card
  // mid-recording throws the recording away and frees the microphone.
  useEffect(() => {
    gone.current = false;
    heading.current?.focus();
    services.recorder
      .start()
      .then((r) => {
        if (gone.current) {
          r.cancel();
          return;
        }
        live.current = r;
        setRecording(r);
      })
      .catch((error: unknown) => setProblem(`Recording didn’t start. ${plainError(error, 'microphone')}`));
    return () => {
      gone.current = true;
      live.current?.cancel();
      live.current = null;
    };
  }, []);

  useEffect(() => {
    if (!recording) return;
    const begun = Date.now();
    const timer = window.setInterval(() => setElapsed((Date.now() - begun) / 1000), 250);
    return () => window.clearInterval(timer);
  }, [recording]);

  const cancel = () => {
    live.current?.cancel();
    live.current = null;
    setRecording(null);
    onClose();
  };

  /** "Send to <sender>": stop, build the answer, send it. A failure keeps it here with Try again. */
  const stopAndSend = async () => {
    const r = live.current;
    if (!r) return;
    live.current = null;
    onSendTap?.();
    setPhase('sending');
    let voice;
    try {
      voice = await r.stop();
    } catch (error) {
      setRecording(null);
      setProblem(plainError(error, 'microphone'));
      return;
    }
    setRecording(null);
    built.current = cardAnswerMargin(parent, { id: newId(), createdAt: new Date(), voice });
    if (await sender.send(built.current)) onClose();
    else setPhase('failed');
  };
  const retry = async () => {
    if (!built.current) return;
    onSendTap?.();
    setPhase('sending');
    if (await sender.send(built.current)) onClose();
    else setPhase('failed');
  };
  const fileInstead = async () => {
    if (built.current && (await sender.sendAsFile(built.current))) onClose();
  };

  if (problem) {
    return (
      <div className="composer composer-recording card-answer" data-testid="card-answer" aria-live="polite">
        <p className="problem" role="alert">
          <span className="toast-mark" aria-hidden="true">!</span>
          {problem}
        </p>
        <div className="composer-actions">
          <button type="button" className="button" onClick={onClose}>
            Close
          </button>
          <button type="button" className="button button-primary" onClick={onWriteInstead}>
            Write it instead
          </button>
        </div>
      </div>
    );
  }

  if (phase !== 'recording') {
    return (
      <div className="composer composer-recording composer-answer card-answer" data-testid="card-answer">
        <p className="recording-line" role="status">
          {phase === 'sending' ? REPLY_SEND_WORDS.sending : words.panelTitle}
        </p>
        <AnswerFailure failure={phase === 'failed' ? sender.failure : undefined} who={who} audience={sendTo.audience} />
        {phase === 'failed' && (
          <FailedActions
            who={who}
            sendTo={sendTo}
            sending={sender.sending}
            ended={sender.failure === 'ended'}
            onDone={onClose}
            onFile={() => void fileInstead()}
            onRetry={() => void retry()}
          />
        )}
      </div>
    );
  }

  return (
    <div className="composer composer-recording composer-answer card-answer" data-testid="card-answer" role="group" aria-label={words.panelTitle}>
      <p ref={heading} tabIndex={-1} className="recording-line" role="status">
        <span className="rec-dot" aria-hidden="true" />
        {recording ? words.panelTitle : 'Starting the microphone…'}
        {recording && (
          <span className="recording-clock" aria-hidden="true">
            {formatClock(elapsed)} so far
          </span>
        )}
      </p>
      {recording && <LevelWave level={recording.level} />}
      {!data.settings.senderName && <AnswerNameField who={who} value={typedName ?? ''} onChange={setTypedName} />}
      <WhoHears sendTo={sendTo} />
      <div className="composer-actions">
        <button type="button" className="button" onClick={cancel}>
          Cancel
        </button>
        <button type="button" className="button button-primary" disabled={!recording} onClick={() => void stopAndSend()}>
          {words.send}
        </button>
      </div>
    </div>
  );
}
