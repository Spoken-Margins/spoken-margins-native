// Escape inside a layer's frame (#6582). A key pressed in a frame is heard only by the frame's own document, so a
// sandboxed frame runs this script and says so to the layer around it (Layer.tsx). The web host's
// Content-Security-Policy lets a srcdoc frame run an inline script only by its hash (research/B4/deploy/caddy-web.caddy,
// held by e2e-guard/csp-guard.test.ts): change the script and change the hash.

/** What a framed page posts to its layer for Escape. */
export const FRAME_ESCAPE = 'spoken-margins:layer-escape';

export const FRAME_ESCAPE_SCRIPT = `addEventListener('keydown',(e)=>{if(e.key==='Escape'&&!e.isComposing)parent.postMessage('${FRAME_ESCAPE}','*')})`;

/** A framed page's HTML, made to close its layer on Escape. Every `srcDoc` in a layer goes through this. */
export function closingOnEscape(html: string): string {
  return `${html}<script>${FRAME_ESCAPE_SCRIPT}</script>`;
}
