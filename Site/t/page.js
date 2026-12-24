// The /t/ page's browser side (#6514): reads the catalog, then replaces itself with the writer's page at the passage.
// `document` and `env` are passed in, so a test can drive it with a fake DOM. The last lines are the only code that
// touches the real browser.
import { openingWords, plan } from "./taster.js";

/**
 * Go straight to the writer's page (true), or show one "Read from that part" link the friend taps (false). The
 * Design's fallback, for a browser found not to honour a text fragment after a script's redirect: the tap carries it.
 */
export const GO_AT_ONCE = true;

export async function start(document, env) {
  let catalog = null;
  try {
    const response = await env.fetch(env.catalogURL);
    if (response.ok) catalog = await response.json();
  } catch {
    catalog = null;
  }
  const next = plan(env.hash, catalog);
  if (next.kind === "go" && env.goAtOnce) {
    env.replace(next.url);
    return next;
  }
  if (next.kind === "go") showCard(document, next);
  else showUnavailable(document);
  return next;
}

function showUnavailable(document) {
  document.getElementById("reading").hidden = true;
  document.getElementById("unavailable").hidden = false;
}

function showCard(document, next) {
  document.getElementById("reading").hidden = true;
  const card = document.getElementById("card");
  document.getElementById("card-source").textContent = next.taster.source ?? "";
  document.getElementById("card-title").textContent = next.taster.title ?? "";
  document.getElementById("card-note").textContent = next.taster.note ?? "";
  document.getElementById("card-starts").textContent = `It starts: “${openingWords(next.taster)}”`;
  const link = document.getElementById("card-link");
  link.setAttribute("href", next.url);
  link.setAttribute("aria-label", `Read from that part: ${next.taster.title}, ${next.taster.source}`);
  card.hidden = false;
}

if (typeof document !== "undefined" && typeof location !== "undefined") {
  start(document, {
    fetch: (url) => fetch(url, { credentials: "omit" }),
    catalogURL: new URL("/onboarding/catalog/v1/catalog.json", location.href),
    hash: location.hash,
    // replace, so Back from the writer's page returns to the friend's arrival, not to this page.
    replace: (url) => location.replace(url),
    goAtOnce: GO_AT_ONCE,
  });
}
