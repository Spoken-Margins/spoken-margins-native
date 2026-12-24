// The one wrapper for a web layer drawn over a screen (#6582): a named modal dialog that keeps focus inside it (Tab wraps,
// focus that lands outside comes back, and the page behind is inert while it is open), closes on Escape and, when it
// closes, gives focus back where the listener was (focus.ts). "See what it does" did all of this by
// hand except the last, so closing it left a keyboard or screen-reader user on the page body. A layer drawn through this
// can't forget any of the four. Layer-scan.test.ts fails for a `role="dialog"` drawn anywhere else.
import { useCallback, useEffect, useRef, type ReactNode, type RefObject } from 'react';
import { useRestoreFocus } from './focus.ts';
import { FRAME_ESCAPE } from './frame-escape.ts';

/** What can take focus inside a layer, in Tab order (no positive tabindex is used in the app). */
const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), iframe, [tabindex]:not([tabindex="-1"])';

/** Marks the two focus catchers at the layer's edges. */
const SENTINEL = 'data-layer-edge';

/** Open layers, newest last: only the top one answers Escape and Tab. */
const open: object[] = [];

type Name = { label: string; labelledBy?: never } | { labelledBy: string; label?: never };

/**
 * Makes everything outside `layer` inert (no focus, no pointer, out of the accessibility tree): each sibling of the
 * layer and of each of its ancestors up to <body>. Returns what puts every one back as it was.
 */
function inertBehind(layer: HTMLElement): () => void {
  const changed: Array<[HTMLElement, boolean]> = [];
  for (let node: HTMLElement = layer; node.parentElement && node !== document.body; node = node.parentElement) {
    for (const sibling of Array.from(node.parentElement.children)) {
      if (sibling === node || !(sibling instanceof HTMLElement) || sibling instanceof HTMLScriptElement) continue;
      changed.push([sibling, sibling.inert]);
      sibling.inert = true;
    }
  }
  return () => {
    for (const [element, was] of changed) element.inert = was;
  };
}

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
  const wrap = (to: 'first' | 'last') => {
    const all = Array.from(box.current?.querySelectorAll<HTMLElement>(FOCUSABLE) ?? []).filter((el) => !el.hasAttribute(SENTINEL) && el.getClientRects().length > 0);
    (to === 'first' ? all[0] : all[all.length - 1])?.focus();
  };

  useEffect(() => {
    const layer = box.current;
    if (!layer) return;
    host.current = layer.parentElement?.closest('[role="dialog"], dialog') ?? null;
    const token = {};
    open.push(token);
    const restoreInert = inertBehind(layer);
    const controls = () => Array.from(layer.querySelectorAll<HTMLElement>(FOCUSABLE)).filter((el) => !el.hasAttribute(SENTINEL) && el.getClientRects().length > 0);
    (initialFocus?.current ?? controls()[0])?.focus();
    const onKey = (event: KeyboardEvent) => {
      if (open[open.length - 1] !== token) return;
      if (event.key === 'Escape') {
        // A typed character still being composed (an IME) takes Escape for itself.
        if (event.isComposing) return;
        // Ahead of the screen underneath, which closes itself on Escape too (Now Playing).
        event.stopPropagation();
        event.preventDefault();
        close.current();
        return;
      }
      if (event.key !== 'Tab') return;
      const all = controls();
      if (all.length === 0) {
        event.preventDefault();
        return;
      }
      const first = all[0];
      const last = all[all.length - 1];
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
    // Tab out of the end of the ink animations' frame happens in the frame's own document, where onKey never hears it:
    // wherever focus lands outside the top layer, by Tab, a click or a script, it comes back in.
    const onFocusIn = (event: FocusEvent) => {
      if (open[open.length - 1] !== token) return;
      const target = event.target;
      if (target instanceof Node && layer.contains(target)) return;
      (controls()[0] ?? layer).focus();
    };
    // Escape inside one of this layer's frames; a message from anywhere else is not one.
    const onMessage = (event: MessageEvent) => {
      if (open[open.length - 1] !== token || event.data !== FRAME_ESCAPE) return;
      if (Array.from(layer.querySelectorAll('iframe')).some((frame) => frame.contentWindow === event.source)) close.current();
    };
    window.addEventListener('keydown', onKey, true);
    window.addEventListener('message', onMessage);
    document.addEventListener('focusin', onFocusIn, true);
    return () => {
      window.removeEventListener('keydown', onKey, true);
      window.removeEventListener('message', onMessage);
      document.removeEventListener('focusin', onFocusIn, true);
      open.splice(open.indexOf(token), 1);
      restoreInert();
    };
    // Runs once per opening: a new onClose or initialFocus doesn't move focus again.
  }, []);

  return (
    <div
      ref={box}
      className={className}
      role="dialog"
      aria-modal="true"
      tabIndex={-1}
      {...(name.label !== undefined ? { 'aria-label': name.label } : { 'aria-labelledby': name.labelledBy })}
      {...(testId && { 'data-testid': testId })}
    >
      {/* Tab out of the end of a frame (the ink animations) happens in the frame's document, out of onKey's hearing:
          these two catch focus at either edge and send it round, so it never leaves for the browser's own controls. */}
      <span {...{ [SENTINEL]: '' }} tabIndex={0} aria-hidden="true" onFocus={() => wrap('last')} />
      {children}
      <span {...{ [SENTINEL]: '' }} tabIndex={0} aria-hidden="true" onFocus={() => wrap('first')} />
    </div>
  );
}
