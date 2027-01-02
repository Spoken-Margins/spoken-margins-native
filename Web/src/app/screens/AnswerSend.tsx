// Sending one answer straight to the link's sender (#5802), shared by Now Playing's composers and the listen-here card's
// answer panel (#6054): the composer's way to send (`SendTo`), the send itself with the kept name, the optional name field
// and the line after a failed send.
import { useRef, useState } from 'react';
import type { Margin } from '../../shared/model.ts';
import type { AnswerSent } from '../answer-send.ts';
import { useData } from '../data.tsx';
import { answerWords } from '../logic/answer-prompt.ts';
import type { ShareEnd } from '../logic/app-invite.ts';
import { plainError } from '../logic/messages.ts';
import type { ReplyFailure } from '../logic/reply-box.ts';
import { failureLine, whoHearsLine } from '../logic/reply-send.ts';
import { SENDER_NAME_LIMIT, senderForPacket } from '../logic/share-send.ts';
import { useUi } from '../ui.tsx';

/** A composer's way to send what it made straight to the link's sender (#5802), on a link whose box takes answers. */
export interface SendTo {
  /** The sender's name ("Maya", or "your friend"). */
  who: string;
  /** An owner's audience link (#6012): Spoken Margins hears the answer too, and passes it on. */
  audience?: boolean;
  /** Whether this Margin can go through the link (a reply only to a Margin from the link's own packet). */
  fits(margin: Pick<Margin, 'replyToId'>): boolean;
  send(margin: Margin, name: string | undefined): Promise<AnswerSent>;
  /**
   * The Margin as the store holds it now, before it goes (#7286): another tab may have changed, sent or deleted it.
   * `stale` says why it must not go. Absent where the answer is never stored (the listen-here card).
   */
  held?(margin: Margin, how: 'send' | 'file'): Promise<{ margin: Margin } | { stale: string }>;
  /** Called once an answer went: the Sent line, no more offers, then the app card. */
  onSent(margin: Margin): void;
  /** After a failed send: "Send as a file instead" (or this page's way to hand over a file), and what it does. */
  fileLabel: string;
  asFile(margin: Margin, name: string | undefined): Promise<ShareEnd>;
  /** Called once the file went: no more offers, then the app card, as a reply file from the Share section. */
  onFiled(): void;
}

/**
 * Sending one answer from a composer (#5802): the name kept first, as the Share section keeps it, then the packet posted.
 * A double tap sends once. A failure leaves the answer saved here, and says what to do in `failureLine`'s words.
 */
export function useSendAnswer(sendTo: SendTo | undefined, typedName: string | undefined) {
  const data = useData();
  const { toast } = useUi();
  const [sending, setSending] = useState(false);
  const [failure, setFailure] = useState<ReplyFailure>();
  const busy = useRef(false);
  /** The typed name is kept first, as the Share section keeps it, and goes on the packet. */
  const keptName = async (): Promise<string> => {
    const name = typedName ?? data.settings.senderName;
    const kept = senderForPacket(name) ?? '';
    if (kept !== data.settings.senderName) await data.setSetting('senderName', kept).catch(() => undefined);
    return name;
  };
  const send = async (margin: Margin): Promise<boolean> => {
    if (!sendTo || busy.current) return false;
    busy.current = true;
    setSending(true);
    setFailure(undefined);
    try {
      const name = await keptName();
      const now = (await sendTo.held?.(margin, 'send')) ?? { margin };
      // Deleted or already sent elsewhere: nothing goes, and the panel closes on what is true.
      if ('stale' in now) {
        toast(now.stale);
        return true;
      }
      const result = await sendTo.send(now.margin, name);
      if (result.kind === 'failed') {
        setFailure(result.failure);
        return false;
      }
      if (result.notice) toast(result.notice);
      sendTo.onSent(margin);
      return true;
    } catch (error) {
      toast(`Your answer wasn’t sent. It is kept here. ${plainError(error)}`, 'problem');
      return false;
    } finally {
      busy.current = false;
      setSending(false);
    }
  };
  /** "Send as a file instead" after a failed send: true once the file was shared or saved; a closed sheet leaves the panel. */
  const sendAsFile = async (margin: Margin): Promise<boolean> => {
    if (!sendTo || busy.current) return false;
    busy.current = true;
    setSending(true);
    try {
      const name = await keptName();
      const now = (await sendTo.held?.(margin, 'file')) ?? { margin };
      if ('stale' in now) {
        toast(now.stale);
        return true;
      }
      const outcome = await sendTo.asFile(now.margin, name);
      if (outcome !== 'shared' && outcome !== 'saved') return false;
      sendTo.onFiled();
      return true;
    } catch (error) {
      toast(`Your answer wasn’t shared. It is kept here. ${plainError(error)}`, 'problem');
      return false;
    } finally {
      busy.current = false;
      setSending(false);
    }
  };
  return { sending, failure, send, sendAsFile };
}

/** "Your name (optional)", only while no name is kept: an unnamed answer reaches the sender as "A friend" (#5802). */
export function AnswerNameField({ who, value, onChange }: { who: string; value: string; onChange: (value: string) => void }) {
  return (
    <div className="share-name answer-name">
      <label htmlFor="answer-name">Your name (optional)</label>
      <input
        id="answer-name"
        type="text"
        maxLength={SENDER_NAME_LIMIT}
        autoComplete="nickname"
        value={value}
        placeholder={answerWords(who).namePlaceholder}
        onChange={(event) => onChange(event.target.value)}
      />
    </div>
  );
}

/** The panel's line after a failed send: the answer is saved here, and the panel's file button sends it as a file. */
export function AnswerFailure({ failure, who, audience = false }: { failure: ReplyFailure | undefined; who: string; audience?: boolean }) {
  const line = failure && failureLine(failure, who.startsWith('your friend') ? undefined : who, audience);
  // The audience link's ended line already says the answer stays here.
  const tail = failure === 'ended' && audience ? '' : ' Your answer is saved here.';
  return (
    <div role="status" className="answer-failure">
      {line && <p className="muted">{line}{tail}</p>}
    </div>
  );
}

/**
 * On an audience link (#6012), the line beside every Send that says who hears the answer, before the tap: the creator
 * and Spoken Margins, which passes it on. The glyph is decoration; the words carry it. Nothing on any other link.
 */
export function WhoHears({ sendTo, many = false }: { sendTo: Pick<SendTo, 'who' | 'audience'> | undefined; many?: boolean }) {
  if (!sendTo?.audience) return null;
  const who = sendTo.who.startsWith('your friend') ? undefined : sendTo.who;
  return (
    <p className="muted who-hears" data-testid="who-hears">
      <svg width="22" height="16" viewBox="0 0 22 16" aria-hidden="true" focusable="false">
        <circle cx="6" cy="6" r="4" fill="currentColor" opacity="0.7" />
        <circle cx="16" cy="6" r="4" fill="currentColor" />
      </svg>
      <span>{whoHearsLine(who, many)}</span>
    </p>
  );
}
