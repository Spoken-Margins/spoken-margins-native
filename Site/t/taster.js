// A friend's taster link without the app (#6514): `spokenmargins.com/t/#pack=<pack id>`. With the app, iOS opens the
// app on the link instead (once the association file lists `/t/*`); this page is where the link lands without it. It
// reads the pack from the `#` part, finds the pack's taster in this site's own catalog, and sends the browser to the
// writer's page at the passage, the same address the web arrival's "Read from that part" builds (#6490).
//
// The link names a pack, never an address: this page can only ever send a browser to a page our catalog lists.
// Pure functions; page.js is the only code that touches the browser. The app reads the same links with
// `TasterLink` (SessionKit), whose table test holds the same pack id rule.

/** 1 to 64 of a-z, 0-9 and "-": the catalog's pack ids. */
export const PACK_ID = /^[a-z0-9-]{1,64}$/;

/** The pack id in a link's `#` part (`#pack=…`, the first `pack` wins, other keys ignored), or null. */
export function packIdFromHash(hash) {
  const fragment = String(hash ?? "").replace(/^#/, "");
  for (const pair of fragment.split("&")) {
    const at = pair.indexOf("=");
    if (at < 0 || pair.slice(0, at) !== "pack") continue;
    let value;
    try {
      value = decodeURIComponent(pair.slice(at + 1));
    } catch {
      return null;
    }
    return PACK_ID.test(value) ? value : null;
  }
  return null;
}

/** The pack's taster in the catalog, or null: no such pack, no taster, or a taster whose page isn't an https page. */
export function findTaster(catalog, packId) {
  if (!packId || !catalog || !Array.isArray(catalog.packs)) return null;
  const pack = catalog.packs.find((candidate) => candidate && candidate.id === packId);
  const taster = pack && pack.taster;
  if (!taster || typeof taster.url !== "string" || typeof taster.quote !== "string") return null;
  let page;
  try {
    page = new URL(taster.url);
  } catch {
    return null;
  }
  if (page.protocol !== "https:" || !page.hostname) return null;
  return taster;
}

/**
 * The writer's page, opening at the passage: a text fragment of the quote's first and last few words. The same rule
 * as the web arrival's `passageUrl` (Web/src/app/logic/friend-end-tasters.ts, #6490); a browser that doesn't know
 * fragments, or a page whose words changed, opens at the top.
 */
export function passageUrl(taster) {
  const words = taster.quote.normalize("NFC").replace(/\s+/g, " ").trim().split(" ");
  const enc = (part) => encodeURIComponent(part.join(" ")).replace(/-/g, "%2D");
  const fragment = words.length <= 8 ? enc(words) : `${enc(words.slice(0, 4))},${enc(words.slice(-4))}`;
  const base = taster.url.split("#")[0];
  return `${base}#:~:text=${fragment}`;
}

/**
 * The passage's first words, as the fallback card shows them: the web arrival's `openingWords` rule (#6514), for a
 * browser that opens the writer's page at the top (Safari on iOS does on some Substack pages).
 */
export function openingWords(taster, count = 8) {
  const words = taster.quote.normalize("NFC").replace(/\s+/g, " ").trim().split(" ");
  const head = words.slice(0, count).join(" ");
  return words.length > count ? `${head.replace(/[,;:.!?]+$/, "")}…` : head;
}

/** What the page does with a link: go to the writer's page, or say the taster isn't available. */
export function plan(hash, catalog) {
  const taster = findTaster(catalog, packIdFromHash(hash));
  return taster ? { kind: "go", url: passageUrl(taster), taster } : { kind: "unavailable" };
}
