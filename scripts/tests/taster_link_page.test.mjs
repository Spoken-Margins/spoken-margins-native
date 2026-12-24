// The taster link's page without the app (Site/t/, #6514): Site/t/taster.js and page.js, driven in linkedom with a fake
// fetch and a spy for location.replace. The real browser (Safari keeping the text fragment after the redirect) is the
// Test Desk's.
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { test } from "node:test";
import { parseHTML } from "linkedom";
import { GO_AT_ONCE, start } from "../../Site/t/page.js";
import { findTaster, openingWords, packIdFromHash, passageUrl, plan } from "../../Site/t/taster.js";

const catalog = JSON.parse(readFileSync(new URL("../../Site/onboarding/catalog/v1/catalog.json", import.meta.url), "utf8"));
const html = readFileSync(new URL("../../Site/t/index.html", import.meta.url), "utf8");
const webRule = new URL("../../Web/src/app/logic/friend-end-tasters.ts", import.meta.url);

test("#6514: the pack id in the # part, by the same table as the app's TasterLink", () => {
  const rows = [
    ["", null],
    ["#", null],
    ["#pack=", null],
    ["#pack", null],
    ["#pack=a", "a"],
    ["pack=a", "a"],
    ["#pack=a&pack=b", "a"],
    ["#from=web&pack=big-questions&x=1", "big-questions"],
    ["#pack=Big-Questions", null],
    ["#pack=big%2Dquestions", "big-questions"],
    ["#pack=big%20questions", null],
    ["#pack=big_questions", null],
    ["#pack=%C3%A9", null],
    ["#pack=%E0%A4%A", null],
    ["#pack=../l/abc", null],
    ["#pack=https%3A%2F%2Fevil.example.com", null],
    [`#pack=${"a".repeat(64)}`, "a".repeat(64)],
    [`#pack=${"a".repeat(65)}`, null],
  ];
  for (const [hash, expected] of rows) assert.equal(packIdFromHash(hash), expected, hash);
});

test("#6514: only a pack in the catalog with an https taster page is followed", () => {
  const first = catalog.packs[0];
  assert.equal(findTaster(catalog, first.id), first.taster);
  assert.equal(findTaster(catalog, "no-such-pack"), null);
  assert.equal(findTaster(null, first.id), null);
  assert.equal(findTaster({ packs: [{ id: "x" }] }, "x"), null, "a pack with no taster");
  for (const url of ["javascript:alert(1)", "http://writer.example.com/p", "data:text/html,hi", "not a url"]) {
    assert.equal(findTaster({ packs: [{ id: "x", taster: { url, quote: "q" } }] }, "x"), null, url);
  }
});

test("#6514: the passage address is the web arrival's rule (#6490)", () => {
  const t = { url: "https://a.example.com/p/one#old", quote: "Well-known  words, here: then a long middle part and the  very last one." };
  assert.equal(passageUrl(t), "https://a.example.com/p/one#:~:text=Well%2Dknown%20words%2C%20here%3A%20then,the%20very%20last%20one.");
  assert.equal(passageUrl({ url: "https://a.example.com/p/one", quote: "Short quote of six words." }), "https://a.example.com/p/one#:~:text=Short%20quote%20of%20six%20words.");
  // Curly apostrophes (three catalog quotes have them) are kept, percent-encoded.
  assert.match(passageUrl(catalog.packs[0].taster), /#:~:text=So%20how%20does%20anyone,and%20they%20go%20insane\.$/);
});

test("#6514: every catalog taster's address is the web arrival's, once its rule is on main", { skip: !existsSync(webRule) && "the web rule arrives with #6516" }, async () => {
  const web = await import(webRule.href);
  for (const pack of catalog.packs.filter((p) => p.taster)) {
    assert.equal(passageUrl(pack.taster), web.passageUrl({ ...pack.taster, pack: pack.id }), pack.id);
    assert.equal(openingWords(pack.taster), web.openingWords(pack.taster), pack.id);
  }
});

test("#6514: every pack with a taster plans a trip to its writer's page", () => {
  const withTaster = catalog.packs.filter((p) => p.taster);
  assert.ok(withTaster.length >= 1);
  for (const pack of withTaster) {
    const next = plan(`#pack=${pack.id}`, catalog);
    assert.equal(next.kind, "go", pack.id);
    assert.ok(next.url.startsWith(pack.taster.url.split("#")[0] + "#:~:text="), pack.id);
  }
});

function build({ hash, response }) {
  const { document } = parseHTML(html);
  const calls = { replaced: [], fetched: [] };
  const env = {
    hash,
    catalogURL: "/onboarding/catalog/v1/catalog.json",
    fetch: async (url) => {
      calls.fetched.push(String(url));
      if (response instanceof Error) throw response;
      return response ?? { ok: true, json: async () => catalog };
    },
    replace: (url) => calls.replaced.push(url),
    goAtOnce: true,
  };
  return { document, calls, env };
}

const shown = (document, id) => !document.getElementById(id).hidden;

test("#6514: a known pack replaces the page with the writer's page at the passage, and shows nothing else", async () => {
  assert.equal(GO_AT_ONCE, true);
  const pack = catalog.packs[0];
  const { document, calls, env } = build({ hash: `#pack=${pack.id}` });
  assert.ok(shown(document, "reading"));
  assert.equal(document.getElementById("reading").textContent, "Spoken Margins");
  await start(document, env);
  assert.deepEqual(calls.fetched, ["/onboarding/catalog/v1/catalog.json"]);
  assert.deepEqual(calls.replaced, [passageUrl(pack.taster)]);
  assert.ok(!shown(document, "unavailable"));
  assert.ok(!shown(document, "card"));
});

test("#6514: an unknown pack, no # part, or no catalog says the taster isn't available", async () => {
  for (const [hash, response] of [["#pack=gone", undefined], ["", undefined], ["#pack=curious-generalist", { ok: false }], ["#pack=curious-generalist", new Error("offline")]]) {
    const { document, calls, env } = build({ hash, response });
    await start(document, env);
    assert.deepEqual(calls.replaced, [], hash);
    assert.ok(shown(document, "unavailable"), hash);
    assert.ok(!shown(document, "reading"), hash);
    assert.equal(document.querySelector("#unavailable h1").textContent, "This taster isn't available");
    assert.equal(document.querySelector("#unavailable .lede").textContent, "It may have left our list.");
    assert.equal(document.querySelector("#unavailable a").textContent, "Get Spoken Margins");
  }
});

test("#6514: the fallback card carries the passage in a link the friend taps", async () => {
  const pack = catalog.packs[0];
  const { document, calls, env } = build({ hash: `#pack=${pack.id}` });
  await start(document, { ...env, goAtOnce: false });
  assert.deepEqual(calls.replaced, []);
  assert.ok(shown(document, "card"));
  const link = document.getElementById("card-link");
  assert.equal(link.getAttribute("href"), passageUrl(pack.taster));
  assert.equal(link.textContent, "Read from that part ↗");
  assert.equal(link.getAttribute("aria-label"), `Read from that part: ${pack.taster.title}, ${pack.taster.source}`);
  assert.equal(document.getElementById("card-title").textContent, pack.taster.title);
  assert.equal(document.getElementById("card-note").textContent, pack.taster.note);
  assert.equal(document.getElementById("card-starts").textContent, "It starts: “So how does anyone ever develop a value…”");
});

test("#6514: the page runs no inline script (the site's CSP) and sends no referrer to the writer", () => {
  assert.doesNotMatch(html, /<script(?![^>]*\bsrc=)[^>]*>/);
  assert.match(html, /<meta name="referrer" content="no-referrer">/);
});
