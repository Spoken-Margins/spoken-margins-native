// The one wrapper for a web layer drawn over a screen (#6582): a named modal dialog that keeps Tab inside it, closes on
// Escape and, when it closes, gives focus back where the listener was (focus.ts). "See what it does" did all of this by
// hand except the last, so closing it left a keyboard or screen-reader user on the page body. A layer drawn through this
// can't forget any of the four. Layer-scan.test.ts fails for a `role="dialog"` drawn anywhere else.
import { useCallback, useEffect, useRef, type ReactNode, type RefObject } from 'react';
import { useRestoreFocus } from './focus.ts';

/** What can take focus inside a layer, in Tab order (no positive tabindex is used in the app). */
const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), iframe, [tabindex]:not([tabindex="-1"])';

/** Open layers, newest last: only the top one answers Escape and Tab. */
const open: object[] = [];

type Name = { label: string; labelledBy?: never } | { labelledBy: string; label?: never };

export type LayerProps = Name & {
  className: string;
  onClose: () => void;
  children: ReactNode;
  /** Takes focus when the layer opens; otherwise its first control does. */
  initialFocus?: RefObject<HTMLElement | null>;
  /**
   * Where focus goes on close when the control that opened the layer is gone by then: the first match that takes focus,
   * looked for in the screen the layer is drawn over.
   */
  returnTo?: string;
  testId?: string;
};

export function Layer({ className, onClose, children, initialFocus, returnTo, testId, ...name }: LayerProps) {
  const box = useRef<HTMLDivElement>(null);
  // The screen under the layer (Now Playing, the friend's arrival), read while the layer is still in the page.
  const host = useRef<ParentNode | null>(null);
  const underneath = useCallback(() => host.current, []);
  useRestoreFocus(returnTo, underneath);
  const close = useRef(onClose);
  close.current = onClose;

  useEffect(() => {
    const layer = box.current;
    if (!layer) return;
    host.current = layer.parentElement?.closest('[role="dialog"], dialog') ?? null;
    const token = {};
    open.push(token);
    (initialFocus?.current ?? layer.querySelector<HTMLElement>(FOCUSABLE))?.focus();
    const onKey = (event: KeyboardEvent) => {
      if (open[open.length - 1] !== token) return;
      if (event.key === 'Escape') {
        // Ahead of the screen underneath, which closes itself on Escape too (Now Playing).
        event.stopPropagation();
        event.preventDefault();
        close.current();
        return;
      }
      if (event.key !== 'Tab') return;
      const controls = Array.from(layer.querySelectorAll<HTMLElement>(FOCUSABLE)).filter((el) => el.getClientRects().length > 0);
      if (controls.length === 0) {
        event.preventDefault();
        return;
      }
      const first = controls[0];
      const last = controls[controls.length - 1];
      const active = document.activeElement;
      const inside = active instanceof Node && layer.contains(active);
      if (event.shiftKey && (active === first || !inside)) {
        event.preventDefault();
        last.focus();
      } else if (!event.shiftKey && (active === last || !inside)) {
        event.preventDefault();
        first.focus();
      }
    };
    window.addEventListener('keydown', onKey, true);
    return () => {
      window.removeEventListener('keydown', onKey, true);
      open.splice(open.indexOf(token), 1);
    };
    // Runs once per opening: a new onClose or initialFocus doesn't move focus again.
  }, []);

  return (
    <div
      ref={box}
      className={className}
      role="dialog"
      aria-modal="true"
      {...(name.label !== undefined ? { 'aria-label': name.label } : { 'aria-labelledby': name.labelledBy })}
      {...(testId && { 'data-testid': testId })}
    >
      {children}
    </div>
  );
}
