import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";
import vm from "node:vm";
import { build } from "esbuild";
import { parseHTML } from "linkedom";
import Defuddle from "defuddle/full";
import {
  captureReadablePage,
  fallbackReadableMarkdown,
  htmlTablesAsMarkdown,
  isDataBlob,
  normalizeSocialEmbedsForReading,
  readableParagraphs,
  readableText,
  sourceMetadata
} from "./browserExtractionCore.mjs";
import {
  PDF_LINK_NOTICE,
  canRetry,
  capturePage,
  invokeInjectedCapture,
  invokeInjectedPDFRead,
  storeRemotePDF
} from "./popupCore.mjs";
import { BUNDLES, esbuildOptions } from "./bundleConfig.mjs";
import { browserLikePage, withHTMLImplementation } from "./testDocument.mjs";
import { JOURNAL_BYLINE, JOURNAL_SECTIONS, journalArticleBody } from "./journalArticleFixture.mjs";

function articleDocument() {
  const body = "<p>" + "Useful article prose. ".repeat(80) + "</p>";
  const { document, window } = parseHTML(`<!doctype html><html><head>
    <title>Retirement Guide</title><meta name="author" content="A. Writer">
    </head><body><nav>Navigation noise</nav><article>
    <h2>First section</h2>${body}<h3>Second section</h3>${body}
    </article><footer>Footer noise</footer></body></html>`);
  Object.defineProperty(document, "location", { value: { href: "https://example.com/guide" } });
  Object.defineProperty(document, "URL", { value: "https://example.com/guide" });
  globalThis.document = document;
  globalThis.window = window;
  return document;
}

test("native and bundled fallbacks consume nested quotations and lists once, preserving authored repetition", () => {
  const { document } = parseHTML(`<html><head><title>Quotation</title></head><body><article>
    <blockquote><p>First quoted paragraph.</p><p>Second quoted paragraph.</p>
      <blockquote><p>Nested quotation.</p></blockquote>
      <ul><li>List parent.<ul><li>Nested list.</li></ul></li></ul>
    </blockquote>
    <p>Intentional repetition.</p><p>Intentional repetition.</p>
  </article></body></html>`);
  Object.defineProperty(document, "location", { value: { href: "https://example.com/quote" } });
  // Execute the actual emergency script shipped in the native extractor, not
  // a copied implementation that could pass while the native path regresses.
  const swift = fs.readFileSync("App/SpokenMarginsApp/Sources/SpokenMarginsApp/AppOwnedReadablePageExtractor.swift", "utf8");
  const script = swift.split('private static let semanticFallbackJavaScript = #"""')[1].split('"""#')[0];
  const native = new Function("document", script)(document);
  assert.equal(native.metadata.extractor, "native_semantic_dom_fallback");
  for (const text of [native.text, fallbackReadableMarkdown(document)]) {
    for (const passage of ["First quoted paragraph.", "Second quoted paragraph.", "Nested quotation.", "List parent.", "Nested list."]) {
      assert.equal(text.split(passage).length - 1, 1, passage);
    }
    assert.equal(text.split("Intentional repetition.").length - 1, 2);
    assert.ok(text.indexOf("First quoted paragraph.") < text.indexOf("Second quoted paragraph."));
  }
});

test("social cards retain authored commentary and omit listening-hostile interface metadata", () => {
  const markdown = `Before the post.

[

![X avatar for @netflix](https://cdn.example/avatar.jpg)

Netflix@netflix

DANG!, a new adult animated series, premieres September 8, until their high-achieving sister Ruthie wants

<video controls="" src="https://video.example/trailer.mp4"></video>

3:00 PM · Aug 11, 2026 · 29.7M Views

---

1.42K Replies · 975 Reposts · 23.3K Likes

](https://x.com/netflix/status/2087192315823538471)

After the post.`;

  const normalized = normalizeSocialEmbedsForReading(markdown);

  assert.equal(
    normalized,
    "Before the post.\n\nPost from Netflix. DANG!, a new adult animated series, premieres September 8, until their high-achieving sister Ruthie wants. Media attached.\n\nAfter the post."
  );
  assert.doesNotMatch(normalized, /video|29\.7M|Replies|Reposts|Likes|x\.com|\[|\]/i);
});

test("social-card cleanup preserves quoted posts and ordinary audience prose", () => {
  const markdown = `[

Writer@writer

This is the writer's response.

![](https://cdn.example/quoted-avatar.jpg)

Netflix @netflix

This is the quoted post.

24 Replies · 30 Reposts · 401 Likes

](https://twitter.com/writer/status/1)

The trailer received 29.7M Views in ordinary article prose.`;

  assert.equal(
    normalizeSocialEmbedsForReading(markdown),
    "Post from Writer. This is the writer's response. Quoted post from Netflix. This is the quoted post.\n\nThe trailer received 29.7M Views in ordinary article prose."
  );
});

test("readable capture falls back to local semantic Markdown when the test DOM cannot run Defuddle", () => {
  const document = articleDocument();
  const originalError = console.error;
  const originalLog = console.log;
  console.error = () => {};
  console.log = () => {};
  let payload;
  try {
    payload = captureReadablePage({ crypto: { randomUUID: () => "test-id" }, navigator: {} }, document);
  } finally {
    console.error = originalError;
    console.log = originalLog;
  }

  assert.equal(payload.captureMode, "readable_page");
  assert.equal(payload.contentFormat, "markdown");
  assert.equal(payload.metadata.extractor, "semantic_dom_fallback");
  assert.equal(payload.metadata.extractorVersion, "1");
  assert.match(payload.metadata.extractionError, /No readable page text was found/);
  assert.equal(payload.metadata.networkFallback, false);
  assert.match(payload.text, /## First section/i);
  assert.match(payload.text, /### Second section/i);
  assert.doesNotMatch(payload.text, /Navigation noise|Footer noise/);
  // The rest of the hand-off the app reads: where the page came from, which
  // schema it is, and that capturing must not start a listening session.
  assert.deepEqual(payload.source, {
    url: "https://example.com/guide",
    title: "Retirement Guide",
    author: "A. Writer",
    publishedAt: null
  });
  assert.equal(payload.id, "test-id");
  assert.equal(payload.schemaVersion, "browser-text-handoff.v1");
  assert.equal(payload.selection, null);
  assert.deepEqual(payload.requestedContinuation, { startSession: false, preferredPlaybackOwner: "app" });
});

// The real extractor, not the fallback: the page is a linkedom document with
// the one browser feature Defuddle's Markdown step needs (testDocument.mjs).
function withGlobalDocument(document, run) {
  const previous = globalThis.document;
  globalThis.document = document;
  try {
    return run();
  } finally {
    globalThis.document = previous;
  }
}

const articleProse = "<p>" + "Useful article prose. ".repeat(40) + "</p>";

test("readable capture hands the app Defuddle's Markdown with the page's source details", () => {
  const document = browserLikePage({
    head: `<title>Retirement Guide</title><meta name="author" content="A. Writer">
      <meta property="article:published_time" content="2026-09-01">`,
    body: `<nav>Navigation noise</nav><article><h2>First section</h2>${articleProse}
      <h3>Second section</h3>${articleProse}</article><footer>Footer noise</footer>`
  });
  const payload = withGlobalDocument(document, () =>
    captureReadablePage({ crypto: { randomUUID: () => "test-id" }, navigator: { userAgent: "test-agent" } }, document)
  );

  assert.equal(payload.id, "test-id");
  assert.equal(payload.schemaVersion, "browser-text-handoff.v1");
  assert.equal(payload.captureMode, "readable_page");
  assert.equal(payload.contentFormat, "markdown");
  assert.deepEqual(payload.source, {
    url: "https://example.com/guide",
    title: "Retirement Guide",
    author: "A. Writer",
    publishedAt: "2026-09-01"
  });
  assert.equal(payload.selection, null);
  assert.deepEqual(payload.requestedContinuation, { startSession: false, preferredPlaybackOwner: "app" });
  assert.match(payload.createdAt, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/);
  assert.deepEqual(payload.metadata, {
    extractor: "defuddle",
    extractorVersion: "0.19.5",
    networkFallback: false,
    opening: "whole",
    userAgent: "test-agent"
  });
  assert.match(payload.text, /^## First section\n\nUseful article prose\./);
  assert.match(payload.text, /\n\n### Second section\n\nUseful article prose\./);
  assert.doesNotMatch(payload.text, /Navigation noise|Footer noise/);
});

// alignment.anthropic.com marks every table cell colspan='1' rowspan='1'.
// Defuddle keeps any table with a span attribute as HTML, and the app read
// each cell's paragraph aloud as a sentence of its own (#5364).
const spanOneTable = `<p class="table-caption"><b>Table D1. Neuron audit.</b> One row per checkpoint.</p>
  <div class="table-scroll"><table><thead><tr>
    <td colspan='1' rowspan='1'><p><span style='font-weight: 700;'>Checkpoint</span></p></td>
    <td colspan='1' rowspan='1'><p><span style='font-weight: 700;'>Method</span></p></td>
    <td colspan='1' rowspan='1'><p><span style='font-weight: 700;'>WMDP-cyber accuracy</span></p></td>
  </tr></thead><tbody></tbody><tbody>
    <tr><td colspan='1' rowspan='1'><p>Zephyr RMU</p></td><td colspan='1' rowspan='1'><p>RMU</p></td><td colspan='1' rowspan='1'><p>0.27</p></td></tr>
    <tr><td colspan='1' rowspan='1'><p>Llama-3 TAR</p></td><td colspan='1' rowspan='1'><p>TAR</p></td><td colspan='1' rowspan='1'><p>0.24</p></td></tr>
  </tbody></table></div>`;

test("#5364: a table whose cells carry colspan=1 reaches the app as a Markdown table, not cell-by-cell HTML", () => {
  const document = browserLikePage({
    head: "<title>Neuron basis</title>",
    body: `<article><h2>D. Case study 2</h2>${articleProse}${spanOneTable}${articleProse}</article>`
  });
  const payload = withGlobalDocument(document, () =>
    captureReadablePage({ crypto: { randomUUID: () => "test-id" }, navigator: {} }, document)
  );
  assert.equal(payload.metadata.extractor, "defuddle");
  assert.doesNotMatch(payload.text, /<\/?(table|td|tr|thead|tbody)\b/i);
  assert.ok(payload.text.includes([
    "| Checkpoint | Method | WMDP-cyber accuracy |",
    "| --- | --- | --- |",
    "| Zephyr RMU | RMU | 0.27 |",
    "| Llama-3 TAR | TAR | 0.24 |"
  ].join("\n")), payload.text);
  assert.match(payload.text, /Table D1\. Neuron audit\./);
});

test("#5364: HTML tables left in Markdown become Markdown tables, spans laid out on a grid", () => {
  const { document } = parseHTML("<!doctype html><html><body></body></html>");
  const cases = [
    ["span one, header cells tagged td",
      `<table><thead><tr><td colspan="1" rowspan="1"><p>A</p></td><td colspan=" 1 "><p>B</p></td></tr></thead><tbody><tr><td>1</td><td>2</td></tr></tbody></table>`,
      "| A | B |\n| --- | --- |\n| 1 | 2 |"],
    ["a real column span fills the columns it covers",
      `<table><tr><th>Family</th><th>C</th><th>P</th></tr><tr><td colspan="2">Both</td><td>3</td></tr></table>`,
      "| Family | C | P |\n| --- | --- | --- |\n| Both | Both | 3 |"],
    ["a real row span fills the rows below, never past the table",
      `<table><tr><th>Group</th><th>Model</th></tr><tr><td rowspan="9">Llama</td><td>8B</td></tr><tr><td>70B</td></tr></table>`,
      "| Group | Model |\n| --- | --- |\n| Llama | 8B |\n| Llama | 70B |"],
    ["ragged rows are padded to the widest",
      `<table><tr><th>One</th></tr><tr><td>a</td><td>b</td></tr></table>`,
      "| One |  |\n| --- | --- |\n| a | b |"],
    ["a pipe stays inside its cell, and a cell's paragraphs stay separate words",
      `<table><tr><th>Expr</th><th>Note</th></tr><tr><td>a|b</td><td><p>first</p><p>second</p></td></tr></table>`,
      "| Expr | Note |\n| --- | --- |\n| a\\|b | first second |"],
    ["an unknown or zero span counts as one",
      `<table><tr><th colspan="x">A</th><th rowspan="0">B</th></tr><tr><td>1</td><td>2</td></tr></table>`,
      "| A | B |\n| --- | --- |\n| 1 | 2 |"]
  ];
  for (const [name, html, expected] of cases) {
    const result = htmlTablesAsMarkdown(`Before.\n\n${html}\n\nAfter.`, document);
    assert.equal(result, `Before.\n\n${expected}\n\nAfter.`, name);
  }
  assert.equal(htmlTablesAsMarkdown("No table here.", document), "No table here.");
  const simple = "<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>";
  const asMarkdown = "| A | B |\n| --- | --- |\n| 1 | 2 |";
  assert.equal(htmlTablesAsMarkdown(`<table><caption>Table 2. Scores.</caption><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>`, document),
    `Table 2. Scores.\n\n${asMarkdown}`, "a caption stays, as a line above the rows");
  const fenced = "```html\n" + simple + "\n```";
  assert.equal(htmlTablesAsMarkdown(fenced, document), fenced, "a code sample in a fence is left as written");
  assert.equal(htmlTablesAsMarkdown(`Use \`<table>\` for data.\n\n${simple}`, document),
    `Use \`<table>\` for data.\n\n${asMarkdown}`, "a mention of <table> in prose doesn't hide the real table");
  assert.equal(htmlTablesAsMarkdown(`<table><tr><td>never closed\n\n${simple}`, document),
    `<table><tr><td>never closed\n\n${asMarkdown}`, "an unclosed table doesn't hide the next one");
  const code = "```\na\n\n\n\nb\n```";
  assert.equal(htmlTablesAsMarkdown(`${code}\n\n${simple}\n\nAfter.`, document), `${code}\n\n${asMarkdown}\n\nAfter.`,
    "blank lines elsewhere are left alone");
  assert.equal(htmlTablesAsMarkdown("<table><tr><td>x<table><tr><td>y</td></tr></table></td><td>z</td></tr></table>", document),
    "| x y | z |\n| --- | --- |", "a nested table's words stay apart");
  assert.equal(htmlTablesAsMarkdown("<table></table>", document), "<table></table>", "an empty table is left as it was");
});

test("#5364: both semantic fallbacks render a table as a Markdown table, never a cell as its own paragraph", () => {
  const { document } = parseHTML(`<html><head><title>Tables</title></head><body><article>
    <p>Before the table.</p>${spanOneTable}<p>After the table.</p>
  </article></body></html>`);
  Object.defineProperty(document, "location", { value: { href: "https://example.com/tables" } });
  const swift = fs.readFileSync("App/SpokenMarginsApp/Sources/SpokenMarginsApp/AppOwnedReadablePageExtractor.swift", "utf8");
  const script = swift.split('private static let semanticFallbackJavaScript = #"""')[1].split('"""#')[0];
  const native = new Function("document", script)(document);
  const expected = [
    "| Checkpoint | Method | WMDP-cyber accuracy |",
    "| --- | --- | --- |",
    "| Zephyr RMU | RMU | 0.27 |",
    "| Llama-3 TAR | TAR | 0.24 |"
  ].join("\n");
  for (const [name, text] of [["native", native.text], ["bundled", fallbackReadableMarkdown(document)]]) {
    assert.ok(text.includes(`Before the table.\n\n`), name);
    assert.ok(text.includes(expected), `${name}: ${text}`);
    assert.doesNotMatch(text, /\n\nZephyr RMU\n\n/, name);
    assert.ok(text.indexOf("Before the table.") < text.indexOf(expected) && text.indexOf(expected) < text.indexOf("After the table."), name);
  }
});

test("#5364 audit: both semantic fallbacks still read an article laid out in a layout table, paragraph by paragraph", () => {
  // A layout table (one cell per row, or a nested table) is not data: Defuddle flattens it to its text, and so must
  // the fallbacks, or an older page built from layout tables is announced as "Table not read." instead of read.
  const swift = fs.readFileSync("App/SpokenMarginsApp/Sources/SpokenMarginsApp/AppOwnedReadablePageExtractor.swift", "utf8");
  const script = swift.split('private static let semanticFallbackJavaScript = #"""')[1].split('"""#')[0];
  const layouts = {
    "one column": "<table><tr><td><h1>Essay</h1><p>Para one.</p><p>Para two.</p></td></tr></table>",
    "two columns over a nested table": "<table><tr><td><table><tr><td><p>Nav</p></td></tr></table></td>"
      + "<td><h1>Essay</h1><p>Para one.</p><p>Para two.</p></td></tr></table>",
    // Audit of 3ac974e: the common old layout, a sidebar cell beside the content cell, with no nested table.
    "sidebar beside the content": "<table><tr><td><a>Home</a><br><a>About</a></td>"
      + "<td><h1>Essay</h1><p>Para one.</p><p>Para two.</p></td></tr></table>",
    "logo and search above the content": "<table><tr><td><a>Logo</a></td><td><a>Search</a></td></tr>"
      + "<tr><td colspan=\"2\"><h1>Essay</h1><p>Para one.</p><p>Para two.</p></td></tr></table>"
  };
  for (const [layout, html] of Object.entries(layouts)) {
    const { document } = parseHTML(`<html><head><title>Old page</title></head><body>${html}</body></html>`);
    Object.defineProperty(document, "location", { value: { href: "https://example.com/old" } });
    const native = new Function("document", script)(document);
    for (const [name, text] of [["native", native.text], ["bundled", fallbackReadableMarkdown(document)]]) {
      assert.doesNotMatch(text, /\|/, `${layout}, ${name}: ${text}`);
      assert.ok(text.includes("# Essay\n\nPara one.\n\nPara two."), `${layout}, ${name}: ${text}`);
    }
  }
  // A data table inside a layout table is still a Markdown table.
  const { document } = parseHTML(`<html><head><title>Old page</title></head><body><table><tr><td>
    <p>Intro.</p><table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table></td></tr></table></body></html>`);
  Object.defineProperty(document, "location", { value: { href: "https://example.com/old" } });
  const native = new Function("document", script)(document);
  for (const [name, text] of [["native", native.text], ["bundled", fallbackReadableMarkdown(document)]]) {
    assert.ok(text.includes("Intro.\n\n| A | B |\n| --- | --- |\n| 1 | 2 |"), `${name}: ${text}`);
  }
});

test("#5364 audit of baddf60: a layout table whose content cell uses <br>, <div> or one <p> is read, not \"Table not read.\"", () => {
  // The content cell of an old table-layout page is often marked up with <br><br>, <div>s or a single <p>, with no
  // heading. Both fallbacks must still read the essay rather than make the whole page one Markdown table.
  const swift = fs.readFileSync("App/SpokenMarginsApp/Sources/SpokenMarginsApp/AppOwnedReadablePageExtractor.swift", "utf8");
  const script = swift.split('private static let semanticFallbackJavaScript = #"""')[1].split('"""#')[0];
  const nav = "<td><a>Home</a><br><a>About</a></td>";
  const longProse = Array.from({ length: 45 }, (_, index) => `word${index}`).join(" ");
  const layouts = {
    "br breaks, one row": `<table><tr>${nav}<td><b>Essay</b><br>Para one.<br><br>Para two.</td></tr></table>`,
    "divs, one row": `<table><tr>${nav}<td><div>Para one.</div><div>Para two.</div></td></tr></table>`,
    "one paragraph, one row": `<table><tr>${nav}<td><p>Para one. Para two.</p></td></tr></table>`,
    "br breaks under a logo and search row": "<table><tr><td><a>Logo</a></td><td><a>Search</a></td></tr>"
      + `<tr>${nav}<td><b>Essay</b><br>Para one.<br> <br>Para two.</td></tr></table>`,
    "divs under a logo and search row": "<table><tr><td><a>Logo</a></td><td><a>Search</a></td></tr>"
      + `<tr>${nav}<td><div>Para one.</div><div>Para two.</div></td></tr></table>`,
    "long plain text under a logo and search row": "<table><tr><td><a>Logo</a></td><td><a>Search</a></td></tr>"
      + `<tr>${nav}<td>Para one. Para two. ${longProse}</td></tr></table>`
  };
  for (const [layout, html] of Object.entries(layouts)) {
    const { document } = parseHTML(`<html><head><title>Old page</title></head><body>${html}</body></html>`);
    Object.defineProperty(document, "location", { value: { href: "https://example.com/old" } });
    const native = new Function("document", script)(document);
    for (const [name, text] of [["native", native.text], ["bundled", fallbackReadableMarkdown(document)]]) {
      assert.doesNotMatch(text, /\|/, `${layout}, ${name}: ${text}`);
      assert.match(text, /Para one\.[\s\S]*Para two\./, `${layout}, ${name}: ${text}`);
    }
  }
  // Short data tables stay tables: a single <br> in a cell (an address line) and a header plus one body row.
  const { document } = parseHTML(`<html><head><title>Data</title></head><body><p>Intro.</p>
    <table><tr><th>Name</th><th>Address</th></tr><tr><td>Ada</td><td>1 Lane<br>London</td></tr></table></body></html>`);
  Object.defineProperty(document, "location", { value: { href: "https://example.com/data" } });
  const native = new Function("document", script)(document);
  for (const [name, text] of [["native", native.text], ["bundled", fallbackReadableMarkdown(document)]]) {
    assert.ok(text.includes("| Name | Address |\n| --- | --- |\n| Ada | 1 Lane London |"), `${name}: ${text}`);
  }
});

test("readable capture speaks a social card as a sentence, not as link and view-count markup", () => {
  const document = browserLikePage({
    head: "<title>Retirement Guide</title>",
    body: `<article><h2>First section</h2>${articleProse}
      <a href="https://x.com/netflix/status/2087192315823538471"><div><p>Netflix@netflix</p></div>
      <div><p>DANG! A new adult animated series premieres September 8.</p></div>
      <div>3:00 PM · Aug 11, 2026 · 29.7M Views</div>
      <div>1.42K Replies · 975 Reposts · 23.3K Likes</div></a>${articleProse}</article>`
  });
  const payload = withGlobalDocument(document, () =>
    captureReadablePage({ crypto: { randomUUID: () => "test-id" }, navigator: {} }, document)
  );

  assert.equal(payload.metadata.extractor, "defuddle");
  assert.match(payload.text, /\n\nPost from Netflix\. DANG! A new adult animated series premieres September 8\.\n\n/);
  assert.doesNotMatch(payload.text, /29\.7M|Replies|Reposts|Likes|x\.com|Netflix@netflix|\[|\]/);
});

test("source details come from the extractor first, then the page's meta tags, then plain defaults", () => {
  const meta = (name, value) => `<meta ${name.startsWith("og:") || name.startsWith("article:") ? "property" : "name"}="${name}" content="${value}">`;
  const page = (head, body = "") => browserLikePage({ head, body });

  // Extractor values beat every meta tag; whitespace is collapsed.
  assert.deepEqual(
    sourceMetadata(
      page(`<title>Tab Title</title>${meta("og:title", "OG Title")}${meta("author", "Meta Author")}${meta("date", "2020-01-01")}`),
      { title: "  Extracted \n Title ", author: " Extracted  Author", published: "2026-01-02" }
    ),
    { url: "https://example.com/guide", title: "Extracted Title", author: "Extracted Author", publishedAt: "2026-01-02" }
  );

  // Title: og:title, then twitter:title, then the tab title, then "Browser Text".
  assert.equal(sourceMetadata(page(`<title>Tab</title>${meta("og:title", "OG")}${meta("twitter:title", "Tw")}`)).title, "OG");
  assert.equal(sourceMetadata(page(`<title>Tab</title>${meta("twitter:title", "Tw")}`)).title, "Tw");
  assert.equal(sourceMetadata(page("<title>  Tab   Title </title>")).title, "Tab Title");
  assert.equal(sourceMetadata(page("")).title, "Browser Text");

  // Author: name=author, then article:author, then byl; none is null.
  assert.equal(sourceMetadata(page(`${meta("author", "A")}${meta("article:author", "B")}${meta("byl", "C")}`)).author, "A");
  assert.equal(sourceMetadata(page(`${meta("article:author", "B")}${meta("byl", "C")}`)).author, "B");
  assert.equal(sourceMetadata(page(`${meta("byl", "C")}`)).author, "C");
  assert.equal(sourceMetadata(page("")).author, null);

  // Published: article:published_time, then name=date, then citation_publication_date, then <time datetime>.
  const published = `${meta("article:published_time", "2026-03-01")}${meta("date", "2026-03-02")}${meta("citation_publication_date", "2026-03-03")}`;
  assert.equal(sourceMetadata(page(published, `<time datetime="2026-03-04">March</time>`)).publishedAt, "2026-03-01");
  assert.equal(sourceMetadata(page(`${meta("date", "2026-03-02")}${meta("citation_publication_date", "2026-03-03")}`)).publishedAt, "2026-03-02");
  assert.equal(sourceMetadata(page(meta("citation_publication_date", "2026-03-03"))).publishedAt, "2026-03-03");
  assert.equal(sourceMetadata(page("", `<time datetime="2026-03-04">March</time>`)).publishedAt, "2026-03-04");
  assert.equal(sourceMetadata(page("")).publishedAt, null);

  // Address: location.href, then document.URL, then about:blank.
  const bare = { querySelector: () => null, title: "" };
  assert.equal(sourceMetadata({ ...bare, location: { href: "https://a.example/x" }, URL: "https://b.example/y" }).url, "https://a.example/x");
  assert.equal(sourceMetadata({ ...bare, URL: "https://b.example/y" }).url, "https://b.example/y");
  assert.equal(sourceMetadata(bare).url, "about:blank");
});

test("semantic DOM fallback preserves article headings and excludes surrounding navigation", () => {
  const document = articleDocument();
  const markdown = fallbackReadableMarkdown(document);

  assert.match(markdown, /## First section/i);
  assert.match(markdown, /### Second section/i);
  assert.doesNotMatch(markdown, /Navigation noise|Footer noise/);
});

test("popup capture returns the injected result without tabs messaging", async () => {
  const payload = {
    captureMode: "readable_page",
    contentFormat: "markdown",
    source: { url: "https://example.com/guide", title: "Guide" },
    text: "Readable page text."
  };
  const calls = [];
  const extensionAPI = {
    tabs: {
      query: async () => [{ id: 42 }]
    },
    scripting: {
      executeScript: async (request) => {
        calls.push(request);
        if (request.files) {
          return [{ frameId: 0 }];
        }
        return [{ frameId: 0, result: { ok: true, payload } }];
      }
    }
  };

  assert.deepEqual(await capturePage(extensionAPI), { payload });
  assert.equal(calls.length, 2);
  assert.deepEqual(calls[0], {
    target: { tabId: 42 },
    files: ["browserTextCapture.js"]
  });
  assert.equal(calls[1].func, invokeInjectedCapture);
  assert.deepEqual(calls[1].args, []);
  assert.equal(extensionAPI.tabs.sendMessage, undefined);
});

test("popup capture reports the injected failure instead of a generic missing response", async () => {
  const extensionAPI = {
    tabs: {
      query: async () => [{ id: 9 }]
    },
    scripting: {
      executeScript: async (request) => request.files
        ? [{ frameId: 0 }]
        : [{ frameId: 0, result: { ok: false, error: "No readable article was found." } }]
    }
  };

  await assert.rejects(
    capturePage(extensionAPI),
    /No readable article was found\./
  );
});

test("injected dispatcher invokes the initialized page capture directly", () => {
  const previousCapture = globalThis.SpokenMarginsBrowserTextCapture;
  const previousDocument = globalThis.document;
  const documentRef = { title: "Direct Capture" };
  globalThis.document = documentRef;
  globalThis.SpokenMarginsBrowserTextCapture = {
    captureReadablePage: (document) => ({ title: document.title })
  };
  try {
    assert.deepEqual(invokeInjectedCapture(), {
      ok: true,
      payload: { title: "Direct Capture" }
    });
  } finally {
    globalThis.SpokenMarginsBrowserTextCapture = previousCapture;
    globalThis.document = previousDocument;
  }
});

function withInjectedPage(documentRef, run) {
  const previousCapture = globalThis.SpokenMarginsBrowserTextCapture;
  const previousDocument = globalThis.document;
  let textCaptures = 0;
  globalThis.document = documentRef;
  globalThis.SpokenMarginsBrowserTextCapture = {
    captureReadablePage: () => {
      textCaptures += 1;
      return { title: "#annotationContainer { overflow: hidden; }" };
    }
  };
  try {
    return run(() => textCaptures);
  } finally {
    globalThis.SpokenMarginsBrowserTextCapture = previousCapture;
    globalThis.document = previousDocument;
  }
}

test("on a PDF tab the injected dispatcher hands back the PDF's address, not the viewer's text (#658)", () => {
  const arxiv = "https://arxiv.org/pdf/2609.31218v1";
  // arXiv serves the PDF without a .pdf suffix, so the content type decides.
  withInjectedPage({ contentType: "application/pdf", location: { href: arxiv } }, (textCaptures) => {
    assert.deepEqual(invokeInjectedCapture(), { ok: true, pdfURL: arxiv });
    assert.equal(textCaptures(), 0);
  });
  // Safari's PDF viewer document, recognised by WebKit's annotation container.
  const viewer = parseHTML(`<html><head><style>#annotationContainer { overflow: hidden; }</style></head>
    <body><div id="annotationContainer"></div></body></html>`).document;
  Object.defineProperty(viewer, "location", { value: { href: "https://example.org/download?id=7" } });
  withInjectedPage(viewer, (textCaptures) => {
    assert.deepEqual(invokeInjectedCapture(), { ok: true, pdfURL: "https://example.org/download?id=7" });
    assert.equal(textCaptures(), 0);
  });
  withInjectedPage({ contentType: "text/html", location: { href: "https://example.org/paper.PDF" } }, () => {
    assert.deepEqual(invokeInjectedCapture(), { ok: true, pdfURL: "https://example.org/paper.PDF" });
  });
});

test("an ordinary page and a non-HTTPS PDF still go through text capture", () => {
  const page = articleDocument();
  withInjectedPage(page, (textCaptures) => {
    assert.equal(invokeInjectedCapture().pdfURL, undefined);
    assert.equal(textCaptures(), 1);
  });
  withInjectedPage({ contentType: "application/pdf", location: { href: "http://example.org/a.pdf" } }, (textCaptures) => {
    assert.equal(invokeInjectedCapture().pdfURL, undefined);
    assert.equal(textCaptures(), 1);
  });
});

// An ordinary article that embeds a PDF (#689). Safari's viewer is the whole
// document; here the embed is one element among the prose.
const MIXED_ARTICLE_URL = "https://example.org/report";
function articleWithEmbeddedPDF() {
  const prose = "<p>" + "The report's findings, explained in plain prose. ".repeat(40) + "</p>";
  return browserLikePage({
    url: MIXED_ARTICLE_URL,
    head: "<title>Annual Report</title>",
    body: `<nav>Home</nav><article><h1>Annual Report</h1>${prose}
      <embed type="application/pdf" src="/attachment.pdf" width="600" height="800">
      <div id="annotationContainer"></div>${prose}</article><footer>Footer</footer>`
  });
}

test("#689: an article that embeds a PDF goes through text capture, not the PDF import", () => {
  withInjectedPage(articleWithEmbeddedPDF(), (textCaptures) => {
    const result = invokeInjectedCapture();
    assert.equal(result.pdfURL, undefined);
    assert.equal(result.ok, true);
    assert.equal(textCaptures(), 1);
  });
});

test("#689: a page that is only a PDF embed hands over the embed's own address", () => {
  const wrapper = browserLikePage({
    url: "https://example.org/view?doc=7",
    head: "<style>body { margin: 0 }</style>",
    body: `<embed type="application/pdf" src="/files/report.pdf?v=2" width="100%" height="100%">`
  });
  withInjectedPage(wrapper, (textCaptures) => {
    assert.deepEqual(invokeInjectedCapture(), { ok: true, pdfURL: "https://example.org/files/report.pdf?v=2" });
    assert.equal(textCaptures(), 0);
  });
  // A relative src follows the page's <base>, as the browser resolves it.
  const based = browserLikePage({
    url: "https://example.org/view?doc=8",
    head: `<base href="https://files.example.org/reports/">`,
    body: `<embed type="application/pdf" src="q3.pdf">`
  });
  withInjectedPage(based, () => {
    assert.deepEqual(invokeInjectedCapture(), { ok: true, pdfURL: "https://files.example.org/reports/q3.pdf" });
  });
  // WebKit's own PDF document points its embed at the tab's address.
  const pluginDocument = browserLikePage({
    url: "https://example.org/download?id=7",
    body: `<embed type="application/pdf" name="plugin" src="https://example.org/download?id=7"><div id="annotationContainer"></div>`
  });
  withInjectedPage(pluginDocument, () => {
    assert.deepEqual(invokeInjectedCapture(), { ok: true, pdfURL: "https://example.org/download?id=7" });
  });
  // An embed that points at a non-https address can't go to the PDF import.
  const insecure = browserLikePage({
    url: "https://example.org/view",
    body: `<embed type="application/pdf" src="http://files.example.org/a.pdf">`
  });
  withInjectedPage(insecure, (textCaptures) => {
    assert.equal(invokeInjectedCapture().pdfURL, undefined);
    assert.equal(textCaptures(), 1);
  });
});

test("popup capture passes a PDF address through instead of a text payload", async () => {
  const extensionAPI = {
    tabs: { query: async () => [{ id: 3 }] },
    scripting: {
      executeScript: async (request) => request.files
        ? [{ frameId: 0 }]
        : [{ frameId: 0, result: { ok: true, pdfURL: "https://arxiv.org/pdf/2609.31218v1" } }]
    }
  };
  assert.deepEqual(await capturePage(extensionAPI), { pdfURL: "https://arxiv.org/pdf/2609.31218v1" });
});

// Safari refuses scripting.executeScript on a tab the extension has no access
// to, such as a PDF opened straight in Safari (#1143).
const SAFARI_REFUSAL = "Invalid call to scripting.executeScript(). This extension does not have access to this tab.";

function refusedTabAPI(tab, { refuse = SAFARI_REFUSAL, calls = [], ErrorType = Error } = {}) {
  return {
    tabs: { query: async () => [{ id: 11, ...tab }] },
    scripting: {
      executeScript: async (request) => {
        calls.push(request);
        throw typeof refuse === "string" ? new ErrorType(refuse) : refuse;
      }
    }
  };
}

const SHARE_SHEET_ADVICE = /Tap Share in Safari and choose Spoken Margins\./;

test("a refused PDF tab is sent through the PDF import from the tab's own address", async () => {
  const calls = [];
  const api = refusedTabAPI({ url: "https://www.cam.ac.uk/casp/what-if.pdf" }, { calls });
  assert.deepEqual(await capturePage(api), { pdfURL: "https://www.cam.ac.uk/casp/what-if.pdf" });
  assert.equal(calls.length, 1, "no second injection is attempted on a tab Safari refused");
});

test("a refused page that is not a PDF names the Share sheet and offers no retry", async () => {
  const api = refusedTabAPI({ url: "https://example.com/guide" });
  await assert.rejects(capturePage(api), (error) => {
    assert.match(error.message, /Can’t import this page from the Safari extension\./);
    assert.match(error.message, SHARE_SHEET_ADVICE);
    assert.doesNotMatch(error.message, /could not access|executeScript/i);
    assert.equal(canRetry(error), false);
    return true;
  });
});

test("a refused tab whose address Safari withholds names the Share sheet", async () => {
  for (const tab of [{}, { url: undefined }, { url: null }, { url: "" }, { url: 42 }]) {
    await assert.rejects(capturePage(refusedTabAPI(tab)), (error) => {
      assert.match(error.message, SHARE_SHEET_ADVICE);
      assert.equal(canRetry(error), false);
      return true;
    });
  }
});

test("a refused tab's address decides between the PDF import and the Share sheet", async () => {
  const rows = [
    // [tab address, address handed to the PDF import, or null for the Share sheet advice, "PDF" or "page" wording]
    ["https://example.org/a.pdf", "https://example.org/a.pdf"],
    ["https://example.org/A.PDF", "https://example.org/A.PDF"],
    ["https://example.org/a.pdf?download=1", "https://example.org/a.pdf?download=1"],
    ["https://example.org/a.pdf#page=3", "https://example.org/a.pdf#page=3"],
    ["  https://example.org/a.pdf  ", "https://example.org/a.pdf"],
    ["HTTPS://Example.ORG/a.pdf", "https://example.org/a.pdf"],
    ["https://example.org/" + "a".repeat(5000) + ".pdf", "https://example.org/" + "a".repeat(5000) + ".pdf"],
    // The PDF import takes https addresses only, so these go to the Share sheet.
    ["http://example.org/a.pdf", null, "PDF"],
    ["file:///var/mobile/a.pdf", null, "PDF"],
    // Lookalikes: the path must end in .pdf.
    ["https://example.org/a.pdf/", null, "page"],
    ["https://example.org/a.pdf.html", null, "page"],
    ["https://example.org.pdf/", null, "page"],
    ["https://example.org/pdf/2609.31218v1", null, "page"],
    ["https://example.org/", null, "page"],
    ["blob:https://example.org/3f1c", null, "page"],
    ["not a url", null, "page"]
  ];
  for (const [url, handedOver, wording] of rows) {
    const label = JSON.stringify(url.length > 80 ? `${url.slice(0, 40)}…` : url);
    if (handedOver) {
      assert.deepEqual(await capturePage(refusedTabAPI({ url })), { pdfURL: handedOver }, label);
      continue;
    }
    await assert.rejects(capturePage(refusedTabAPI({ url })), (error) => {
      assert.match(error.message, new RegExp(`Can’t import this ${wording} from the Safari extension\\.`), label);
      assert.match(error.message, SHARE_SHEET_ADVICE, label);
      assert.equal(canRetry(error), false, label);
      return true;
    });
  }
});

test("only Safari's no-access refusals are told apart from other injection errors", async () => {
  const refusals = [
    SAFARI_REFUSAL,
    "This extension does not have access to this tab",
    "THIS EXTENSION DOES NOT HAVE ACCESS TO THIS TAB.",
    "  Invalid call to scripting.executeScript().\n\tThis extension does not have access to this tab.  ",
    { message: SAFARI_REFUSAL }
  ];
  for (const refusal of refusals) {
    const label = JSON.stringify(refusal);
    await assert.rejects(capturePage(refusedTabAPI({ url: "https://example.com/x" }, { refuse: refusal })), (error) => {
      assert.match(error.message, SHARE_SHEET_ADVICE, label);
      assert.equal(canRetry(error), false, label);
      return true;
    });
  }
  const transient = [
    new Error("The network connection was lost."),
    new Error("Script execution timed out."),
    // Same "Invalid call" prefix, different reason: Try Again may fix these.
    new Error("Invalid call to scripting.executeScript(). No tab with id 11."),
    new Error("Invalid call to scripting.executeScript(). The file browserTextCapture.js was not found."),
    new Error("Cannot access contents of the page."),
    new Error(""),
    "plain string failure",
    null
  ];
  for (const failure of transient) {
    await assert.rejects(
      capturePage(refusedTabAPI({ url: "https://example.org/a.pdf" }, { refuse: failure })),
      (error) => {
        assert.match(error.message, /^Safari could not access this page: /);
        assert.doesNotMatch(error.message, /Share/);
        assert.equal(canRetry(error), true, String(failure));
        return true;
      }
    );
  }
});

test("a refusal on the capture call, after the script loaded, is handled the same way", async () => {
  const api = {
    tabs: { query: async () => [{ id: 4, url: "https://example.org/a.pdf" }] },
    scripting: {
      executeScript: async (request) => {
        if (request.files) { return [{ frameId: 0 }]; }
        throw new Error(SAFARI_REFUSAL);
      }
    }
  };
  assert.deepEqual(await capturePage(api), { pdfURL: "https://example.org/a.pdf" });
  const page = { ...api, tabs: { query: async () => [{ id: 4, url: "https://example.org/guide" }] } };
  await assert.rejects(capturePage(page), (error) => SHARE_SHEET_ADVICE.test(error.message) && !canRetry(error));
});

test("a tab the extension can read still goes through page capture whatever its address", async () => {
  const payload = { captureMode: "readable_page", text: "Readable page text." };
  const api = {
    tabs: { query: async () => [{ id: 5, url: "https://example.org/looks-like.pdf" }] },
    scripting: {
      executeScript: async (request) => request.files
        ? [{ frameId: 0 }]
        : [{ frameId: 0, result: { ok: true, payload } }]
    }
  };
  assert.deepEqual(await capturePage(api), { payload });
});

test("other popup failures keep Try Again", () => {
  assert.equal(canRetry(new Error("The page capture returned no content.")), true);
  assert.equal(canRetry(new Error("Unable to send this PDF to Spoken Margins.")), true);
  assert.equal(canRetry("a string"), true);
  assert.equal(canRetry(undefined), true);
});

// Runs the built popup.js against a stand-in popup page and extension API.
// `makeAPI` gets the popup's own Error class so `instanceof Error` behaves as in Safari.
async function runBuiltPopup(makeAPI) {
  const source = fs.readFileSync("App/SpokenMarginsBrowserTextExtension/Resources/Scripts/popup.js", "utf8");
  const status = { textContent: "" };
  const button = { disabled: false, hidden: true, addEventListener: () => {} };
  const elements = { status, readablePageButton: button };
  const context = vm.createContext({ console, URL, document: { getElementById: (id) => elements[id] } });
  context.browser = makeAPI(vm.runInContext("Error", context));
  vm.runInContext(source, context);
  await new Promise((resolve) => setTimeout(resolve, 20));
  return { status: status.textContent, tryAgainShown: !button.hidden, tryAgainEnabled: !button.disabled };
}

test("built popup: a refused page shows the Share sheet advice and no Try Again (#1143)", async () => {
  const shown = await runBuiltPopup((ErrorType) => {
    const api = refusedTabAPI({ url: "https://example.org/notes" }, { ErrorType });
    api.tabs.update = async () => { throw new Error("must not open the app"); };
    return api;
  });
  assert.equal(shown.status, "Can’t import this page from the Safari extension. Tap Share in Safari and choose Spoken Margins.");
  assert.equal(shown.tryAgainShown, false);
});

test("built popup: a refused .pdf tab is handed to the app's PDF import", async () => {
  const sent = [];
  const opened = [];
  const shown = await runBuiltPopup((ErrorType) => {
    const api = refusedTabAPI({ url: "https://www.cam.ac.uk/casp/what-if.pdf" }, { ErrorType });
    api.runtime = {
      sendNativeMessage: async (id, message) => {
        sent.push(message);
        return { ok: true, openURL: "spokenmargins://source-link?payloadId=abc" };
      }
    };
    api.tabs.update = async (id, change) => { opened.push([id, change.url]); };
    return api;
  });
  assert.deepEqual(JSON.parse(JSON.stringify(sent)), [{ action: "storeRemotePDFHandoff", url: "https://www.cam.ac.uk/casp/what-if.pdf" }]);
  assert.deepEqual(opened, [[11, "spokenmargins://source-link?payloadId=abc"]]);
  // #6520: Safari let nothing run in the page, so only the link went, and the popup says so.
  assert.equal(shown.status, PDF_LINK_NOTICE);
});

// A tab the extension can read. Like Safari, executeScript runs the shipped
// capture script and then the popup's function, from its source text, in the
// page's own context, and reports frame 0's result.
function readableTabAPI(page, url, sent, { fetch: pageFetch, nativeAnswer } = {}) {
  const pageContext = vm.createContext({
    document: page,
    location: { href: url, origin: new URL(url).origin },
    navigator: { userAgent: "test" },
    crypto: { randomUUID: () => "test-payload-id" },
    URL,
    Date,
    ...(pageFetch ? { fetch: pageFetch, btoa, AbortController, setTimeout, clearTimeout } : {})
  });
  return {
    tabs: { query: async () => [{ id: 12, url }], update: async () => {} },
    scripting: {
      executeScript: async (request) => {
        if (request.files) {
          vm.runInContext(fs.readFileSync("App/SharedResources/browserTextCapture.js", "utf8"), pageContext);
          return [{ frameId: 0 }];
        }
        pageContext.__args = JSON.parse(JSON.stringify(request.args || []));
        const result = await vm.runInContext(`(${request.func.toString()})(...__args)`, pageContext);
        return [{ frameId: 0, result }];
      }
    },
    runtime: {
      sendNativeMessage: async (id, message) => {
        sent.push(message);
        if (nativeAnswer) { return nativeAnswer(message); }
        return { ok: true, openURL: "spokenmargins://browser-text?payloadId=abc" };
      }
    }
  };
}

test("#689: built popup sends an article with an embedded PDF as page text, never its address as a PDF", async () => {
  const sent = [];
  const shown = await runBuiltPopup(() => readableTabAPI(articleWithEmbeddedPDF(), MIXED_ARTICLE_URL, sent));
  assert.equal(shown.status, "Opening Spoken Margins.");
  assert.deepEqual(sent.map((message) => message.action), ["storeBrowserTextPayload"]);
  assert.match(JSON.stringify(sent[0].payload), /findings, explained in plain prose/);
});

test("built popup: a PDF tab is still sent to the PDF import", async () => {
  const sent = [];
  const pdfTab = "https://example.org/download?id=7";
  const page = browserLikePage({ url: pdfTab, body: `<embed type="application/pdf" name="plugin" src="${pdfTab}">` });
  Object.defineProperty(page, "contentType", { value: "application/pdf" });
  const shown = await runBuiltPopup(() => readableTabAPI(page, pdfTab, sent));
  assert.deepEqual(JSON.parse(JSON.stringify(sent)), [{ action: "storeRemotePDFHandoff", url: pdfTab }]);
  // The page could not read the PDF (no fetch here), so the link went, and the popup says so (#6520).
  assert.equal(shown.status, PDF_LINK_NOTICE);
});

// #6520: the toolbar button hands over the PDF the tab has open, read with the page's own
// cookies, as the share sheet does (#271), instead of a link the app downloads again.
const PMC_PDF = "https://pmc.ncbi.nlm.nih.gov/articles/PMC13305550/pdf/f1000research-12-147832.pdf";

function pdfTabPage(url) {
  const page = browserLikePage({ url, body: `<embed type="application/pdf" name="plugin" src="${url}">` });
  Object.defineProperty(page, "contentType", { value: "application/pdf" });
  return page;
}

// The answer reports the address it came from, as a browser's does; an answer may set its
// own `url` to stand for a redirect.
function recordingFetch(answer) {
  const requests = [];
  const fetchImplementation = async (url, options) => {
    requests.push({ url: String(url), credentials: options?.credentials });
    const answered = await answer(url);
    if (answered && answered.url === undefined) { answered.url = String(url); }
    return answered;
  };
  return { requests, fetchImplementation };
}

function redirectedTo(finalURL, answered) {
  answered.url = finalURL;
  return answered;
}

const fileAnswer = () => ({ ok: true, sent: "file", openURL: "spokenmargins://source-link?payloadId=pdf" });

test("#6520: built popup sends a PDF tab's bytes, read in the page with its cookies, not its link", async () => {
  const sent = [];
  const pdfBytes = new TextEncoder().encode("%PDF-1.7 F1000Research 12:1146");
  const { requests, fetchImplementation } = recordingFetch(() => response(pdfBytes));
  const shown = await runBuiltPopup(() =>
    readableTabAPI(pdfTabPage(PMC_PDF), PMC_PDF, sent, { fetch: fetchImplementation, nativeAnswer: fileAnswer }));

  assert.deepEqual(requests, [{ url: PMC_PDF, credentials: "include" }]);
  assert.equal(sent.length, 1);
  assert.equal(sent[0].action, "storeRemotePDFHandoff");
  assert.equal(sent[0].url, PMC_PDF);
  assert.equal(Buffer.from(sent[0].pdfBase64, "base64").toString("latin1"), "%PDF-1.7 F1000Research 12:1146");
  assert.equal(shown.status, "Opening Spoken Margins.");
});

test("#6520: what the page answers decides between the PDF's bytes and its link", async () => {
  const pdf = new TextEncoder().encode("%PDF-1.7 ok");
  const rows = [
    // [label, tab address, the PDF address the page reports, fetch answer, bytes sent?, fetches expected]
    ["same-origin PDF", "https://example.org/a.pdf", null, () => response(pdf), true, 1],
    ["PDF with a query", "https://example.org/a.pdf?download=1", null, () => response(pdf), true, 1],
    ["PMC's HTML 'Preparing to download' page", PMC_PDF, null,
      () => response(new TextEncoder().encode("<html>Preparing to download ...</html>")), false, 1],
    ["a reCAPTCHA page", PMC_PDF, null,
      () => response(new TextEncoder().encode("<!doctype html><title>reCAPTCHA</title>")), false, 1],
    ["a login redirect answered 403", "https://journals.example.edu/a.pdf", null,
      () => response(pdf, { ok: false }), false, 1],
    ["an empty answer", "https://example.org/a.pdf", null, () => response(new Uint8Array()), false, 1],
    ["a declared length over 15 MB", "https://example.org/a.pdf", null,
      () => response(pdf, { contentLength: 16 * 1024 * 1024 }), false, 1],
    ["a network failure", "https://example.org/a.pdf", null, () => { throw new TypeError("Load failed"); }, false, 1],
    // A page that is only an embed from another origin: nothing goes to that origin.
    ["an embed from another origin", "https://example.org/view?doc=7", "https://files.example.net/r.pdf",
      () => response(pdf), false, 0],
    // Redirects: only an answer that ends on the page's own origin is read.
    ["a redirect within the page's origin", "https://example.org/a.pdf", null,
      () => redirectedTo("https://example.org/files/a-v2.pdf", response(pdf)), true, 1],
    ["a redirect to another origin", "https://example.org/a.pdf", null,
      () => redirectedTo("https://cdn.example.net/a.pdf", response(pdf)), false, 1],
    ["a redirect to a lookalike host", "https://example.org/a.pdf", null,
      () => redirectedTo("https://example.org.evil.test/a.pdf", response(pdf)), false, 1],
    ["a redirect down to http", "https://example.org/a.pdf", null,
      () => redirectedTo("http://example.org/a.pdf", response(pdf)), false, 1],
    ["an answer that reports no address", "https://example.org/a.pdf", null,
      () => redirectedTo("", response(pdf)), false, 1]
  ];
  for (const [label, tabURL, embedURL, answer, bytesSent, fetches] of rows) {
    const sent = [];
    const { requests, fetchImplementation } = recordingFetch(answer);
    const page = embedURL
      ? browserLikePage({ url: tabURL, body: `<embed type="application/pdf" src="${embedURL}">` })
      : pdfTabPage(tabURL);
    const shown = await runBuiltPopup(() =>
      readableTabAPI(page, tabURL, sent, { fetch: fetchImplementation, nativeAnswer: (message) =>
        message.pdfBase64 ? fileAnswer() : { ok: true, openURL: "spokenmargins://source-link?payloadId=link" } }));
    assert.equal(requests.length, fetches, `${label}: fetches`);
    assert.equal(sent.length, 1, `${label}: one message`);
    assert.equal(sent[0].url, embedURL || tabURL, label);
    assert.equal(typeof sent[0].pdfBase64 === "string", bytesSent, `${label}: bytes sent`);
    assert.equal(shown.status, bytesSent ? "Opening Spoken Margins." : PDF_LINK_NOTICE, `${label}: status`);
  }
});

test("#6520: an answer redirected to another origin is dropped before its body is read", async () => {
  const source = fs.readFileSync("App/SharedResources/browserTextCapture.js", "utf8");
  const { stats, response: endless } = endlessPDFResponse();
  endless.url = "https://cdn.example.net/a.pdf";
  const context = vm.createContext({
    location: { href: "https://example.org/a.pdf", origin: "https://example.org" },
    fetch: async () => endless,
    btoa, AbortController, setTimeout, clearTimeout, URL
  });
  vm.runInContext(source, context);
  assert.equal(await context.SpokenMarginsBrowserTextCapture.readPagePDF("https://example.org/a.pdf"), null);
  // A ReadableStream fills its own one-chunk queue when made; nothing past that is pulled.
  assert.ok(stats.chunksRead <= 1, `pulled ${stats.chunksRead} chunks`);
  assert.equal(endless.body.locked, false, "the body was never opened for reading");
  assert.equal(stats.arrayBufferCalled, false);
  assert.equal(stats.cancelled, true);
});

test("#271: the share sheet still reads a PDF whose answer came by redirect, as before", async () => {
  const bytes = new TextEncoder().encode("%PDF-1.7 redirected");
  const payload = await runPreprocessorOnPDF(async () => redirectedTo("https://cdn.example.net/a.pdf", response(bytes)));
  assert.equal(Buffer.from(payload.pdfBase64, "base64").toString("latin1"), "%PDF-1.7 redirected");
});

test("#6520: when the app can't take the bytes, the link still goes and the popup says so", async () => {
  const pdfBytes = new TextEncoder().encode("%PDF-1.7 big");
  for (const refusal of [
    async () => { throw new Error("Message exceeds maximum allowed size"); },
    async () => ({ ok: false, error: "Unable to save" }),
    // The handler kept the bytes off (not a PDF, or saving failed) and wrote the link itself.
    async () => ({ ok: true, sent: "link", openURL: "spokenmargins://source-link?payloadId=link" })
  ]) {
    const sent = [];
    const { fetchImplementation } = recordingFetch(() => response(pdfBytes));
    const shown = await runBuiltPopup(() => readableTabAPI(pdfTabPage(PMC_PDF), PMC_PDF, sent, {
      fetch: fetchImplementation,
      nativeAnswer: (message) => message.pdfBase64
        ? refusal()
        : { ok: true, openURL: "spokenmargins://source-link?payloadId=link" }
    }));
    assert.equal(sent[sent.length - 1].url, PMC_PDF);
    assert.equal(shown.status, PDF_LINK_NOTICE);
  }
});

test("#6520: storeRemotePDF sends the link alone when there are no bytes, and reports which it sent", async () => {
  const messages = [];
  const api = { runtime: { sendNativeMessage: async (id, message) => {
    messages.push(message);
    return { ok: true, sent: message.pdfBase64 ? "file" : "link", openURL: "spokenmargins://source-link?payloadId=x" };
  } } };
  assert.deepEqual(await storeRemotePDF(api, "id", "https://example.org/a.pdf"),
    { openURL: "spokenmargins://source-link?payloadId=x", sent: "link" });
  assert.deepEqual(messages, [{ action: "storeRemotePDFHandoff", url: "https://example.org/a.pdf" }]);
  assert.deepEqual(await storeRemotePDF(api, "id", "https://example.org/a.pdf", "JVBERi0="),
    { openURL: "spokenmargins://source-link?payloadId=x", sent: "file" });
  // An older handler that ignores the bytes answers without `sent`: that is a link.
  const older = { runtime: { sendNativeMessage: async () => ({ ok: true, openURL: "spokenmargins://source-link?payloadId=y" }) } };
  assert.equal((await storeRemotePDF(older, "id", "https://example.org/a.pdf", "JVBERi0=")).sent, "link");
});

test("#6520: the injected PDF read answers { ok: false } when the capture script is missing or throws", async () => {
  const previous = globalThis.SpokenMarginsBrowserTextCapture;
  try {
    delete globalThis.SpokenMarginsBrowserTextCapture;
    assert.deepEqual(await invokeInjectedPDFRead("https://example.org/a.pdf"), { ok: false });
    globalThis.SpokenMarginsBrowserTextCapture = { readPagePDF: async () => { throw new Error("boom"); } };
    assert.deepEqual(await invokeInjectedPDFRead("https://example.org/a.pdf"), { ok: false });
    globalThis.SpokenMarginsBrowserTextCapture = { readPagePDF: async () => null };
    assert.deepEqual(await invokeInjectedPDFRead("https://example.org/a.pdf"), { ok: false });
    globalThis.SpokenMarginsBrowserTextCapture = { readPagePDF: async (url) => `read:${url}` };
    assert.deepEqual(await invokeInjectedPDFRead("https://example.org/a.pdf"), { ok: true, pdfBase64: "read:https://example.org/a.pdf" });
  } finally {
    globalThis.SpokenMarginsBrowserTextCapture = previous;
  }
});

test("#6520: the page's PDF reader reads only https addresses on the page's own origin", async () => {
  const source = fs.readFileSync("App/SharedResources/browserTextCapture.js", "utf8");
  const pdf = new TextEncoder().encode("%PDF-1.7 ok");
  const rows = [
    // [address, fetched?]
    ["https://example.org/a.pdf", true],
    ["https://EXAMPLE.org/a.pdf#page=2", true],
    ["https://example.org:443/a.pdf", true],
    ["https://example.org.evil.test/a.pdf", false],
    ["https://evil.test/https://example.org/a.pdf", false],
    ["https://sub.example.org/a.pdf", false],
    ["https://example.org:8443/a.pdf", false],
    ["http://example.org/a.pdf", false],
    ["blob:https://example.org/3f1c", false],
    ["data:application/pdf;base64,JVBERi0=", false],
    ["not a url", false],
    ["", false]
  ];
  for (const [address, fetched] of rows) {
    const requests = [];
    const context = vm.createContext({
      location: { href: "https://example.org/view", origin: "https://example.org" },
      fetch: async (url, options) => {
        requests.push([String(url), options?.credentials]);
        return redirectedTo(String(url), response(pdf));
      },
      btoa, AbortController, setTimeout, clearTimeout, URL
    });
    vm.runInContext(source, context);
    const encoded = await context.SpokenMarginsBrowserTextCapture.readPagePDF(address);
    assert.equal(requests.length, fetched ? 1 : 0, JSON.stringify(address));
    assert.equal(Boolean(encoded), fetched, JSON.stringify(address));
    if (fetched) { assert.equal(requests[0][1], "include", JSON.stringify(address)); }
  }
});

test("built popup: a transient injection failure still offers Try Again", async () => {
  const shown = await runBuiltPopup((ErrorType) =>
    refusedTabAPI({ url: "https://example.org/notes" }, { refuse: "The network connection was lost.", ErrorType }));
  assert.match(shown.status, /^Safari could not access this page: The network connection was lost\.$/);
  assert.equal(shown.tryAgainShown, true);
  assert.equal(shown.tryAgainEnabled, true);
});

test("built resources contain the pinned extractor and Safari preprocessor", () => {
  const capture = fs.readFileSync("App/SharedResources/browserTextCapture.js", "utf8");
  const popup = fs.readFileSync("App/SpokenMarginsBrowserTextExtension/Resources/Scripts/popup.js", "utf8");
  const preprocessor = fs.readFileSync("App/SpokenMarginsShareExtension/Resources/SourceLinkPreprocessor.js", "utf8");
  assert.match(capture, /Bundled Defuddle 0\.19\.5/);
  assert.doesNotMatch(capture, /onMessage\.addListener/);
  assert.doesNotMatch(popup, /tabs\.sendMessage/);
  assert.match(popup, /scripting\.executeScript/);
  assert.match(popup, /does not have access to this tab/);
  assert.match(preprocessor, /Bundled Defuddle 0\.19\.5/);
  assert.match(preprocessor, /SourceLinkPreprocessor/);
  assert.match(preprocessor, /plain_text/);
});

test("Safari preprocessor identifies a PDF document even when it has no readable body", () => {
  const preprocessorSource = fs.readFileSync(
    "App/SpokenMarginsShareExtension/Resources/SourceLinkPreprocessor.js",
    "utf8"
  );
  const context = {
    console,
    document: {
      URL: "https://example.com/brief.pdf",
      contentType: "application/pdf",
      title: "Brief PDF",
      body: null,
      querySelector: () => null
    },
    window: { location: { href: "https://example.com/brief.pdf" } }
  };
  vm.runInNewContext(preprocessorSource, context);
  assert.ok(context.ExtensionPreprocessingJS);
  let payload;
  context.ExtensionPreprocessingJS.run({
    completionFunction: (value) => { payload = value; }
  });

  assert.equal(payload.contentType, "application/pdf");
  assert.equal(payload.isPDFDocument, true);
  assert.equal(payload.documentURL, "https://example.com/brief.pdf");
});

function runPreprocessorOnPDF(fetchImplementation) {
  const preprocessorSource = fs.readFileSync(
    "App/SpokenMarginsShareExtension/Resources/SourceLinkPreprocessor.js",
    "utf8"
  );
  const context = {
    console,
    fetch: fetchImplementation,
    btoa,
    AbortController,
    setTimeout,
    clearTimeout,
    document: {
      URL: "https://pmc.ncbi.nlm.nih.gov/articles/PMC13305550/pdf/f1000research-12-147832.pdf",
      contentType: "application/pdf",
      title: "f1000research-12-147832.pdf",
      body: null,
      querySelector: () => null
    },
    window: { location: { href: "https://pmc.ncbi.nlm.nih.gov/articles/PMC13305550/pdf/f1000research-12-147832.pdf" } }
  };
  vm.runInNewContext(preprocessorSource, context);
  return new Promise((resolve) => {
    context.ExtensionPreprocessingJS.run({ completionFunction: resolve });
  });
}

function response(bytes, { ok = true, contentLength = bytes.length } = {}) {
  return {
    ok,
    headers: { get: (name) => (name.toLowerCase() === "content-length" ? String(contentLength) : null) },
    body: new ReadableStream({
      start(controller) {
        controller.enqueue(bytes);
        controller.close();
      }
    }),
    arrayBuffer: async () => bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)
  };
}

// A PDF answer with no content-length that keeps sending 1 MB chunks, counting what was read.
function endlessPDFResponse({ ok = true } = {}) {
  const stats = { chunksRead: 0, cancelled: false, arrayBufferCalled: false };
  const chunk = new Uint8Array(1024 * 1024);
  chunk.set(new TextEncoder().encode("%PDF-1.7"));
  return {
    stats,
    response: {
      ok,
      headers: { get: () => null },
      body: new ReadableStream({
        pull(controller) {
          stats.chunksRead += 1;
          controller.enqueue(chunk.slice());
        },
        cancel() {
          stats.cancelled = true;
        }
      }),
      arrayBuffer: async () => {
        stats.arrayBufferCalled = true;
        throw new Error("the whole body must never be buffered");
      }
    }
  };
}

test("#271: Safari preprocessor hands over the PDF the page has open", async () => {
  const pdfBytes = new TextEncoder().encode("%PDF-1.7 F1000Research 12:1146");
  let requested;
  const payload = await runPreprocessorOnPDF(async (url, options) => {
    requested = { url, credentials: options.credentials };
    return response(pdfBytes);
  });

  assert.equal(payload.isPDFDocument, true);
  assert.deepEqual(requested, {
    url: "https://pmc.ncbi.nlm.nih.gov/articles/PMC13305550/pdf/f1000research-12-147832.pdf",
    credentials: "include"
  });
  assert.equal(Buffer.from(payload.pdfBase64, "base64").toString("latin1"), "%PDF-1.7 F1000Research 12:1146");
});

test("#271: an HTML answer, a failed fetch or an oversized PDF leaves only the link", async () => {
  const html = new TextEncoder().encode("<html>Preparing to download ...</html>");
  const htmlPayload = await runPreprocessorOnPDF(async () => response(html));
  assert.equal(htmlPayload.pdfBase64, undefined);
  assert.equal(htmlPayload.documentURL, "https://pmc.ncbi.nlm.nih.gov/articles/PMC13305550/pdf/f1000research-12-147832.pdf");

  const failedPayload = await runPreprocessorOnPDF(async () => { throw new Error("offline"); });
  assert.equal(failedPayload.pdfBase64, undefined);

  const oversized = new TextEncoder().encode("%PDF-1.7");
  const oversizedPayload = await runPreprocessorOnPDF(async () => response(oversized, { contentLength: 16 * 1024 * 1024 }));
  assert.equal(oversizedPayload.pdfBase64, undefined);
});

test("#271: an oversized PDF without a declared length is cut off at the cap", async () => {
  const { stats, response: endless } = endlessPDFResponse();
  const payload = await runPreprocessorOnPDF(async () => endless);

  assert.equal(payload.pdfBase64, undefined);
  assert.equal(stats.cancelled, true);
  assert.equal(stats.arrayBufferCalled, false);
  assert.ok(stats.chunksRead <= 17, `read ${stats.chunksRead} MB before stopping`);
});

test("#271: a rejected answer releases its body without reading it", async () => {
  const failed = endlessPDFResponse({ ok: false });
  const failedPayload = await runPreprocessorOnPDF(async () => failed.response);
  assert.equal(failedPayload.pdfBase64, undefined);
  assert.equal(failed.stats.cancelled, true);
  assert.equal(failed.stats.arrayBufferCalled, false);

  const declared = endlessPDFResponse();
  declared.response.headers = { get: (name) => (name.toLowerCase() === "content-length" ? String(16 * 1024 * 1024) : null) };
  const declaredPayload = await runPreprocessorOnPDF(async () => declared.response);
  assert.equal(declaredPayload.pdfBase64, undefined);
  assert.equal(declared.stats.cancelled, true);
});

test("#271: a web page share never fetches its page again", async () => {
  const preprocessorSource = fs.readFileSync(
    "App/SpokenMarginsShareExtension/Resources/SourceLinkPreprocessor.js",
    "utf8"
  );
  let fetched = false;
  const context = {
    console,
    fetch: async () => { fetched = true; return response(new Uint8Array()); },
    btoa,
    document: {
      URL: "https://example.com/article",
      contentType: "text/html",
      title: "Article",
      body: null,
      querySelector: () => null
    },
    window: { location: { href: "https://example.com/article" } }
  };
  vm.runInNewContext(preprocessorSource, context);
  let payload;
  context.ExtensionPreprocessingJS.run({ completionFunction: (value) => { payload = value; } });

  assert.equal(payload.isPDFDocument, false);
  assert.equal(payload.pdfBase64, undefined);
  assert.equal(fetched, false);
});

const preprocessorPath = "App/SpokenMarginsShareExtension/Resources/SourceLinkPreprocessor.js";

test("Safari preprocessor hands over an article page as Markdown with its source details", () => {
  const prose = "<p>" + "Useful article prose. ".repeat(40) + "</p>";
  const page = browserLikePage({
    url: "https://example.com/guide",
    head: `<title>Retirement Guide</title><meta name="author" content="A. Writer">
      <meta property="article:published_time" content="2026-09-01">
      <link rel="canonical" href="https://example.com/canonical">`,
    body: `<nav>Navigation noise</nav><article><h2>First section</h2>${prose}
      <h3>Second section</h3>${prose}</article><footer>Footer noise</footer>`
  });
  Object.defineProperty(page, "contentType", { value: "text/html" });
  const context = {
    console,
    URL,
    document: page,
    window: { location: { href: "https://example.com/guide?utm_source=newsletter" } }
  };
  vm.runInNewContext(fs.readFileSync(preprocessorPath, "utf8"), context);
  let payload;
  context.ExtensionPreprocessingJS.run({ completionFunction: (value) => { payload = JSON.parse(JSON.stringify(value)); } });

  const { markdown, ...rest } = payload;
  assert.deepEqual(rest, {
    url: "https://example.com/guide?utm_source=newsletter",
    documentURL: "https://example.com/guide",
    canonicalURL: "https://example.com/canonical",
    contentType: "text/html",
    isPDFDocument: false,
    title: "Retirement Guide",
    author: "A. Writer",
    publishedAt: "2026-09-01",
    contentFormat: "markdown",
    extractor: "defuddle",
    extractorVersion: "0.19.5",
    networkFallback: false,
    opening: "whole"
  });
  assert.match(markdown, /^## First section\n\nUseful article prose\./);
  assert.match(markdown, /\n\n### Second section\n\nUseful article prose\./);
  assert.doesNotMatch(markdown, /Navigation noise|Footer noise/);
});

// Safari turns the preprocessor's result into a property list before the share
// extension sees it. A property list has no null, so one JavaScript null (a page
// with no author or date, such as alignment.anthropic.com, metr.org or
// example.com) makes the whole result fail to arrive: the extension's
// loadItem returns nil ("no_item") and the share is refused (#5338).
function plistUnsafePaths(value, path = "payload") {
  if (value === null || value === undefined) return [path];
  if (typeof value === "number") return Number.isFinite(value) ? [] : [path];
  if (typeof value === "string" || typeof value === "boolean") return [];
  if (Array.isArray(value)) return value.flatMap((item, index) => plistUnsafePaths(item, `${path}[${index}]`));
  if (typeof value === "object") {
    return Object.entries(value).flatMap(([key, item]) => plistUnsafePaths(item, `${path}.${key}`));
  }
  return [path];
}

function runPreprocessorOn(page, href) {
  const context = { console, URL, document: page, window: { location: { href } } };
  vm.runInNewContext(fs.readFileSync(preprocessorPath, "utf8"), context);
  let payload;
  context.ExtensionPreprocessingJS.run({ completionFunction: (value) => { payload = value; } });
  return payload;
}

test("#5338: a page with no author, date or canonical link hands Safari a result with no null in it", () => {
  const prose = "<p>" + "Alignment research prose. ".repeat(40) + "</p>";
  const page = browserLikePage({
    url: "https://alignment.example/2026/post/",
    head: "<title>A post with no byline</title>",
    body: `<article><h2>Setup</h2>${prose}</article>`
  });
  Object.defineProperty(page, "contentType", { value: "text/html" });

  const payload = runPreprocessorOn(page, "https://alignment.example/2026/post/");

  assert.deepEqual(plistUnsafePaths(payload), []);
  assert.equal(payload.title, "A post with no byline");
  assert.equal(payload.documentURL, "https://alignment.example/2026/post/");
  assert.match(payload.markdown, /Alignment research prose\./);
  assert.equal("author" in payload, false);
  assert.equal("publishedAt" in payload, false);
});

test("#5338: the fallback after an extraction error also hands Safari no null", () => {
  const page = {
    URL: "https://example.com/broken",
    contentType: "text/html",
    title: "",
    body: { innerText: "Some page text." },
    querySelector: () => { throw new Error("broken document"); }
  };

  const payload = runPreprocessorOn(page, "https://example.com/broken");

  assert.deepEqual(plistUnsafePaths(payload), []);
  assert.equal(payload.text, "Some page text.");
  assert.equal(payload.url, "https://example.com/broken");
});

// #5522: darioamodei.com ("We Must Pace the Frontier, Part 2") names a date but no
// author. Run in Chromium on the live page, the bundle before #5391 returned
// author: null, which is the #5338 fault, and the bundle on main returns no null.
// The #5338 tests above cover "neither"; this table covers every mix of the
// details a page may or may not name, so one missing field can't come back.
test("#5522: every mix of author, date, canonical link and title hands Safari a result with no null in it", () => {
  const prose = "<p>" + "Essay prose about pacing the frontier. ".repeat(40) + "</p>";
  const options = {
    author: '<meta name="author" content="A Writer">',
    date: '<meta property="article:published_time" content="2026-11-30">',
    canonical: '<link rel="canonical" href="https://essay.example/post/part-2">',
    title: "<title>An essay, part 2</title>"
  };
  const names = Object.keys(options);
  for (let mask = 0; mask < 1 << names.length; mask += 1) {
    const present = names.filter((_, index) => mask & (1 << index));
    const page = browserLikePage({
      url: "https://essay.example/post/part-2",
      head: present.map((name) => options[name]).join(""),
      body: `<article>${prose}</article>`
    });
    Object.defineProperty(page, "contentType", { value: "text/html" });

    const payload = runPreprocessorOn(page, "https://essay.example/post/part-2");
    const label = present.join("+") || "nothing";

    assert.deepEqual(plistUnsafePaths(payload), [], `page naming ${label}`);
    assert.match(payload.markdown, /Essay prose about pacing the frontier\./, `page naming ${label}`);
    assert.equal(payload.url, "https://essay.example/post/part-2", `page naming ${label}`);
    assert.equal("author" in payload, present.includes("author"), `page naming ${label}`);
    assert.equal("publishedAt" in payload, present.includes("date"), `page naming ${label}`);
  }
});

// Timers that record themselves instead of running; the handle is the record,
// since the page code treats a falsy handle as "no timer".
function fakeTimers(timers) {
  return {
    setTimeout: (callback, milliseconds) => {
      const timer = { callback, milliseconds, cleared: false };
      timers.push(timer);
      return timer;
    },
    clearTimeout: (timer) => { timer.cleared = true; }
  };
}

// A PDF fetch that never answers must not hold the share sheet open: the
// preprocessor aborts it after eight seconds and hands over the link alone.
function runPreprocessorWithHungFetch() {
  const pdfURL = "https://example.com/slow.pdf";
  const timers = [];
  const seen = {};
  const context = {
    console,
    btoa,
    AbortController,
    ...fakeTimers(timers),
    fetch: (_url, options) => new Promise((_resolve, reject) => {
      seen.signal = options.signal;
      options.signal.addEventListener("abort", () => reject(new Error("aborted")));
    }),
    document: { URL: pdfURL, contentType: "application/pdf", title: "slow.pdf", body: null, querySelector: () => null },
    window: { location: { href: pdfURL } }
  };
  vm.runInNewContext(fs.readFileSync(preprocessorPath, "utf8"), context);
  const done = new Promise((resolve) => context.ExtensionPreprocessingJS.run({ completionFunction: resolve }));
  return { pdfURL, timers, seen, done };
}

test("#271: a PDF fetch that never answers is aborted after eight seconds and the link still goes through", async () => {
  const { pdfURL, timers, seen, done } = runPreprocessorWithHungFetch();

  assert.equal(timers.length, 1, "the fetch has no timeout");
  assert.equal(timers[0].milliseconds, 8000);
  assert.ok(seen.signal, "the fetch is not given an abort signal");
  assert.equal(seen.signal.aborted, false);
  timers[0].callback();
  assert.equal(seen.signal.aborted, true);

  const payload = await done;
  assert.equal(payload.isPDFDocument, true);
  assert.equal(payload.documentURL, pdfURL);
  assert.equal(payload.pdfBase64, undefined);
  assert.equal(timers[0].cleared, true, "the timeout is left running after the fetch ended");
});

test("#271: the abort timeout is cancelled once the PDF has arrived", async () => {
  const timers = [];
  const bytes = new TextEncoder().encode("%PDF-1.7 small");
  const pdfURL = "https://example.com/quick.pdf";
  const context = {
    console,
    btoa,
    AbortController,
    ...fakeTimers(timers),
    fetch: async () => response(bytes),
    document: { URL: pdfURL, contentType: "application/pdf", title: "quick.pdf", body: null, querySelector: () => null },
    window: { location: { href: pdfURL } }
  };
  vm.runInNewContext(fs.readFileSync(preprocessorPath, "utf8"), context);
  const payload = await new Promise((resolve) => context.ExtensionPreprocessingJS.run({ completionFunction: resolve }));

  assert.equal(Buffer.from(payload.pdfBase64, "base64").toString("latin1"), "%PDF-1.7 small");
  assert.equal(timers.length, 1);
  assert.equal(timers[0].cleared, true);
});

function captureJournalPage(options) {
  const document = browserLikePage({
    url: "https://example.com/series/1/essay",
    head: "<title>A Placeholder Essay</title>",
    body: journalArticleBody(options)
  });
  const payload = withGlobalDocument(document, () =>
    captureReadablePage({ crypto: { randomUUID: () => "test-id" }, navigator: {} }, document)
  );
  return { document, payload };
}

// #796: e-flux keeps the essay in "article__body article__body--with-ad". Defuddle
// strips any element whose class ends in "-ad" as an advertisement, so the essay
// went and the capture began at "Notes" with the footnotes.
test("readable capture of a journal page whose body class ends in -ad starts with the essay and keeps its section headings in order", () => {
  const { payload } = captureJournalPage();

  assert.equal(payload.metadata.extractor, "defuddle");
  assert.match(payload.text, /^This is sentence 1 of a paragraph about the opening argument/);
  const headings = payload.text.split("\n").filter(line => /^## /.test(line)).map(line => line.slice(3));
  assert.deepEqual(headings, JOURNAL_SECTIONS);
  // The footnotes follow the body; they do not replace it.
  const notes = payload.text.indexOf("\nNotes\n");
  assert.ok(notes > payload.text.lastIndexOf(`## ${JOURNAL_SECTIONS.at(-1)}`), "the notes come after the last section");
  assert.ok(!payload.text.split("\n").some(line => /^#+\s*Notes\s*$/.test(line)));
  assert.ok(!payload.text.split("\n").some(line => line.includes(JOURNAL_BYLINE) && /^#/.test(line)), "the byline is not a heading");
  // The Category and Subject labels are lower-level headings the chapter step ignores
  // (ChapterCorpusScorerTests, journal-footnotes-block); none is a section heading.
  assert.deepEqual(payload.text.split("\n").filter(line => /^#{1,3}\s/.test(line)).length, JOURNAL_SECTIONS.length);
  assert.ok(payload.text.length > 8000, `the whole essay is there (${payload.text.length} characters)`);
});

test("the journal fixture's capture is the Markdown the chapter corpus checks (Contracts/fixtures/chapters)", () => {
  const { payload } = captureJournalPage();
  const committed = fs.readFileSync(
    new URL("../../Contracts/fixtures/chapters/journal-footnotes-block.md", import.meta.url), "utf8"
  );
  assert.equal(payload.text + "\n", committed, "regenerate the fixture if the capture changed on purpose");
});

test("capturing a page leaves its class and id names as the publisher wrote them", () => {
  const body = `<article id="story-ad"><div class="ad-body wide"><h2>Heading</h2>${articleProse}${articleProse}${articleProse}</div></article>`;
  const document = browserLikePage({ head: "<title>Names</title>", body });
  const before = document.documentElement.outerHTML;
  withGlobalDocument(document, () =>
    captureReadablePage({ crypto: { randomUUID: () => "test-id" }, navigator: {} }, document)
  );
  assert.equal(document.documentElement.outerHTML, before);
});

test("ad-looking names on article bodies are neighbours of the e-flux case; real ad blocks still go", () => {
  const advertisement = "<aside class=\"%CLASS%\"><p>Buy a placeholder subscription today and save on placeholder offers.</p></aside>";
  const wide = `<h2>Section</h2>${articleProse}${articleProse}${articleProse}`;
  const contains = (payload, text) => payload.text.includes(text);
  // Something has to be left when the wrapper is dropped, or Defuddle gives up and the
  // semantic fallback reads the essay anyway and hides the bug.
  const capture = (wrapper) => {
    const document = browserLikePage({
      head: "<title>Names</title>",
      body: `<article><h1>Title</h1>${wrapper}<div class="footnotes"><p>Placeholder footnote text, long enough to be kept.</p></div></article>`
    });
    const payload = withGlobalDocument(document, () =>
      captureReadablePage({ crypto: { randomUUID: () => "test-id" }, navigator: {} }, document)
    );
    assert.equal(payload.metadata.extractor, "defuddle");
    return payload;
  };
  const essay = "Useful article prose.";

  // Essay containers named like an ad: the essay stays.
  for (const attributes of [
    'class="article__body article__body--with-ad"',   // e-flux
    'class="body-ad"',                                // the whole name ends in -ad
    'class="ad-body"',                                // starts with ad-
    'class="AD-BODY"',                                // case does not matter
    'class="story Story--With-AD"',
    'id="story-ad"',                                  // ids are tested the same way
    'id="ad-story"',
    'class="x-ad" id="y-ad"',                         // both attributes at once
    'class="ad-story-ad"'                             // starts and ends like an ad
  ]) {
    const payload = capture(`<div ${attributes}>${wide}</div>`);
    assert.ok(contains(payload, essay), `${attributes} keeps the essay`);
    assert.ok(contains(payload, "## Section"), `${attributes} keeps the heading`);
  }

  // Names that only look similar were never touched.
  for (const attributes of ['class="bread"', 'class="reader"', 'class="download-area"', 'class="headline-body"']) {
    const payload = capture(`<div ${attributes}>${wide}</div>`);
    assert.ok(contains(payload, essay), `${attributes} is plain content`);
  }

  // A real ad block, however it is named, is short and has no body paragraphs: still removed.
  for (const name of ["ad-slot", "sidebar-ad", "top-AD", "ad-"]) {
    const payload = capture(`${advertisement.replace("%CLASS%", name)}${articleProse}${articleProse}`);
    assert.ok(!contains(payload, "Buy a placeholder subscription"), `${name} is still dropped`);
    assert.ok(contains(payload, essay), `${name} leaves the essay`);
  }

  // A long text with few paragraphs is not prose enough to protect: a promo that rambles stays dropped.
  const promo = `<div class="promo-ad"><p>${"Sponsored placeholder words. ".repeat(60)}</p></div>`;
  assert.ok(!contains(capture(`${promo}${articleProse}${articleProse}`), "Sponsored placeholder words."));
});

// #5365: alignment.anthropic.com/2026/neuron-basis-applications draws 8 of its
// 11 figures as interactive charts, each with the same figure as a hidden
// <img class="ix-static"> beside the <svg>. The capture kept 3 pictures and
// read each chart's legend aloud as run-together words. Markup below is that
// page's, cut down: legend, chart, tooltip, hidden static picture, caption.
function interactiveFigure({ id, legend, picture, caption, chart = '<svg role="group" aria-label="Dot plot"><g><text>0.5</text><text>Toxic</text></g></svg>' }) {
  const legendHTML = legend.map(label => `<span><i class="dot" style="--c:#1b9e77"></i>${label}</span>`).join("");
  const pictureHTML = picture
    ? `<img alt="${picture.alt}" src="${picture.src}" class="ix-static" style="display: none;">`
    : "";
  return `<figure id="${id}"><div class="ix"><div class="ix-legend">${legendHTML}</div>`
    + `<div class="ix-chart">${chart}<div class="ix-tip" role="status" hidden="">Tooltip words</div></div></div>`
    + `${pictureHTML}<figcaption><span style="font-weight: 700;">${caption}</span> More caption.</figcaption></figure>`;
}

function captureFigures(figures) {
  const document = browserLikePage({
    url: "https://alignment.anthropic.com/2026/neuron-basis-applications/",
    head: "<title>Figures</title>",
    body: `<article><h1>Title</h1>${articleProse}${figures.join(articleProse)}${articleProse}</article>`
  });
  const before = markupInAttributeOrder(document);
  const nodesBefore = Array.from(document.querySelectorAll("*"));
  let nodesDuringParse;
  const payload = whileDefuddleParses(
    () => { nodesDuringParse = Array.from(document.querySelectorAll("*")); },
    () => withGlobalDocument(document, () =>
      captureReadablePage({ crypto: { randomUUID: () => "test-id" }, navigator: {} }, document))
  );
  assert.equal(payload.metadata.extractor, "defuddle");
  assert.equal(markupInAttributeOrder(document), before, "the page is left as it was found");
  // While Defuddle reads the page it holds the same element objects in the same
  // places: nothing was moved, copied or detached, so an embed or player in a
  // figure keeps its state on the live page.
  assert.deepEqual(nodesDuringParse, nodesBefore, "no node of the page is swapped out during the capture");
  return payload.text;
}

function whileDefuddleParses(observe, run) {
  const parse = Defuddle.prototype.parse;
  Defuddle.prototype.parse = function (...args) {
    observe();
    return parse.apply(this, args);
  };
  try {
    return run();
  } finally {
    Defuddle.prototype.parse = parse;
  }
}

// Taking `hidden` off a picture and putting it back moves it to the end of
// the element's attributes. Order carries no meaning, so the page's markup is
// compared with each element's attributes sorted.
function markupInAttributeOrder(document) {
  const copy = document.documentElement.cloneNode(true);
  for (const element of [copy, ...copy.querySelectorAll("*")]) {
    const attributes = Array.from(element.attributes, ({ name, value }) => [name, value])
      .sort(([a], [b]) => a.localeCompare(b));
    attributes.forEach(([name]) => element.removeAttribute(name));
    attributes.forEach(([name, value]) => element.setAttribute(name, value));
  }
  return copy.outerHTML;
}

const pictureCount = (text) => (text.match(/!\[[^\]]*\]\([^)]+\)/g) || []).length;

test("#5365: an interactive chart with a hidden static picture is captured as that picture and its caption, never its legend", () => {
  const text = captureFigures([
    interactiveFigure({
      id: "figure-1",
      legend: ["neurons, no labels", "best text search", "probe, 40 labels", "probe, 400 labels"],
      picture: { alt: "Dot plot comparing label-free neuron probes.", src: "fig1.png" },
      caption: "Figure 1. Neurons chosen without labels beat text search."
    }),
    interactiveFigure({
      id: "figure-d1",
      legend: ["RMU", "RMU-LAT", "circuit breakers", "ELM"],
      picture: { alt: "Unlearning scores by method.", src: "fig10.png" },
      caption: "Figure D1. Unlearning results.",
      chart: "<svg></svg>"
    }),
    `<figure id="figure-4"><img alt="Line chart showing finetuning raises activation." src="fig4.png"><figcaption>Figure 4. Plain picture.</figcaption></figure>`
  ]);

  assert.equal(pictureCount(text), 3, text);
  assert.match(text, /!\[Dot plot comparing label-free neuron probes\.\]\(https:\/\/alignment\.anthropic\.com\/2026\/neuron-basis-applications\/fig1\.png\)/);
  assert.match(text, /!\[Unlearning scores by method\.\]\([^)]*fig10\.png\)/);
  assert.match(text, /!\[Line chart showing finetuning raises activation\.\]\([^)]*fig4\.png\)/);
  for (const caption of ["Figure 1. Neurons chosen without labels beat text search.", "Figure D1. Unlearning results.", "Figure 4. Plain picture."]) {
    assert.ok(text.includes(caption), caption);
  }
  for (const noise of ["neurons, no labels", "best text search", "probe, 40 labels", "RMU-LAT", "circuit breakers", "Tooltip words", "Toxic", "<svg"]) {
    assert.ok(!text.includes(noise), `${noise} is not read`);
  }
});

test("#5365: neighbours of the interactive figure: chart only, canvas, an icon in the caption, two pictures", () => {
  // A chart with no hidden picture beside it is left alone: its caption stays,
  // and its legend is read as before, because nothing tells a legend apart
  // from a figure's own words (#5384 audit).
  let text = captureFigures([interactiveFigure({
    id: "figure-x", legend: ["series one", "series two"], caption: "Figure X. Chart with no picture."
  })]);
  assert.equal(pictureCount(text), 0);
  assert.ok(text.includes("Figure X. Chart with no picture."));

  // A <canvas> chart is the same case as an <svg> one.
  text = captureFigures([interactiveFigure({
    id: "figure-c", legend: ["canvas series"], picture: { alt: "Canvas chart.", src: "c.png" },
    caption: "Figure C. Canvas chart.", chart: "<canvas width=\"10\" height=\"10\"></canvas>"
  })]);
  assert.equal(pictureCount(text), 1);
  assert.ok(text.includes("Figure C. Canvas chart.") && !text.includes("canvas series"));

  // An <svg> icon inside the caption is not a chart: the figure is left alone.
  text = captureFigures([`<figure><img alt="Plain photo." src="photo.png"><figcaption><svg><path d="M0 0"/></svg>Figure P. A photo with an icon.</figcaption></figure>`]);
  assert.equal(pictureCount(text), 1);
  assert.ok(text.includes("Figure P. A photo with an icon."));

  // Two hidden pictures in one chart figure come out as the same figure written
  // plainly would (Defuddle itself keeps only the first picture of a figure).
  const panels = `<img alt="Left panel." src="left.png"><img alt="Right panel." src="right.png">`;
  const plain = captureFigures([`<figure>${panels}<figcaption>Figure T. Two panels.</figcaption></figure>`]);
  text = captureFigures([`<figure><div class="ix"><div class="ix-legend"><span>legend word</span></div><svg></svg></div>`
    + `${panels.replace('src="left.png"', 'src="left.png" hidden').replace('src="right.png"', 'src="right.png" style="display:none"')}`
    + `<figcaption>Figure T. Two panels.</figcaption></figure>`]);
  assert.equal(text, plain);

  // A code block with an <svg> copy button is not a chart figure to empty: the
  // code and the caption stay.
  text = captureFigures([`<figure class="code"><pre><code>npm install placeholder-package</code></pre>`
    + `<button><svg><path d="M0 0"/></svg></button><figcaption>Figure K. Install it.</figcaption></figure>`]);
  assert.ok(text.includes("npm install placeholder-package"), text);
  assert.ok(text.includes("Figure K. Install it."));

  // A picture hidden by its wrapper rather than by itself comes out too.
  text = captureFigures([`<figure><div class="ix"><div class="ix-legend"><span>wrapper legend</span></div><svg></svg></div>`
    + `<div class="ix-static" style="display: none"><picture hidden><img alt="Wrapped static." src="ws.png"></picture></div>`
    + `<figcaption>Figure H. Hidden by its wrapper.</figcaption></figure>`]);
  assert.equal(pictureCount(text), 1, text);
  assert.ok(text.includes("Figure H. Hidden by its wrapper.") && !text.includes("wrapper legend"));

  // A caption wrapped below the chart is kept, and the chart's own words are not.
  text = captureFigures([`<figure><div class="ix"><div class="ix-legend"><span>wrapped legend</span></div><svg></svg></div>`
    + `<img alt="Wrapped." src="w.png" style="display:none"><div class="caption-wrap"><figcaption>Figure W. Wrapped caption.</figcaption></div></figure>`]);
  assert.equal(pictureCount(text), 1);
  assert.ok(text.includes("Figure W. Wrapped caption.") && !text.includes("wrapped legend"));
  assert.ok(!text.includes("legend word"));
});

test("#5365 audit: content that shares a figure with an icon or a chart is never removed as the chart's block", () => {
  // A comparison table with tick icons in its cells keeps every cell.
  let text = captureFigures([`<figure class="table"><table><tr><th>Plan</th><th>Offline</th></tr>`
    + `<tr><td>Basic plan row</td><td><svg viewBox="0 0 10 10"><path d="M0 0"/></svg></td></tr></table>`
    + `<figcaption>Table 2. Plans.</figcaption></figure>`]);
  assert.ok(text.includes("Basic plan row"), text);
  assert.ok(text.includes("Table 2. Plans."));

  // A copy button inside the <pre>, or beside it in a wrapper, leaves the code.
  text = captureFigures([`<figure><pre><code>npm install inside-pre</code><button><svg><path d="M0 0"/></svg></button></pre>`
    + `<figcaption>Figure K1. Copy inside.</figcaption></figure>`]);
  assert.ok(text.includes("npm install inside-pre"), text);
  text = captureFigures([`<figure><div class="code-wrap"><pre><code>npm install in-wrapper</code></pre><button><svg><path d="M0 0"/></svg></button></div>`
    + `<figcaption>Figure K2. Copy in a wrapper.</figcaption></figure>`]);
  assert.ok(text.includes("npm install in-wrapper"), text);

  // A pull quote with a quote-mark <svg> keeps its words.
  text = captureFigures([`<figure><blockquote><p>Quoted words stay in the capture.</p><svg class="quote-mark"><path d="M0 0"/></svg></blockquote>`
    + `<figcaption>Quote author</figcaption></figure>`]);
  assert.ok(text.includes("Quoted words stay in the capture."), text);

  // A quote whose words sit in a plain <div>/<span> beside a quote-mark <svg>:
  // no hidden picture, so the figure is not touched (#5384 audit).
  text = captureFigures([`<figure class="quote"><div class="quote-body"><svg class="quote-mark"><path d="M0 0"/></svg>`
    + `<span>Quoted words in a span.</span></div><figcaption>Quote author</figcaption></figure>`]);
  assert.ok(text.includes("Quoted words in a span."), text);

  // A chart figure that hides a picture but also holds a table, list, code or
  // "show data" block is left as main reads it, so that content is written out
  // (Defuddle writes a figure with a visible picture as picture and caption only).
  const chartWith = (content) => `<figure><div class="ix"><div class="ix-legend"><span>side legend</span></div><svg></svg></div>`
    + `<img alt="Chart static." src="cs.png" style="display: none">${content}`
    + `<figcaption>Figure CT. Chart and content.</figcaption></figure>`;
  for (const [content, words] of [
    [`<table><tr><th>Plan</th><th>Offline</th></tr><tr><td>Charted plan row</td><td><svg><path d="M0 0"/></svg></td></tr></table>`, "Charted plan row"],
    [`<ul><li>Source list item</li></ul>`, "Source list item"],
    [`<pre><code>plotted values 1 2 3</code></pre>`, "plotted values 1 2 3"],
    [`<details><summary>Show data</summary><table><tr><td>Hidden data cell</td></tr></table></details>`, "Hidden data cell"],
    // Plain words beside the chart count too (#5384 audit of c8fef4a): a credit
    // in a <div> or <span>, a link, a bare text node.
    [`<div class="credit">Source: Bureau of Labor Statistics</div>`, "Source: Bureau of Labor Statistics"],
    [`<span>Credit in a span</span>`, "Credit in a span"],
    [`<a href="data.csv">Download the data</a>`, "Download the data"],
    [`Bare words beside the chart`, "Bare words beside the chart"]
  ]) {
    text = captureFigures([chartWith(content)]);
    assert.ok(text.includes(words), `${words}: ${text}`);
    assert.ok(text.includes("Figure CT. Chart and content."), text);
  }

  // Figure 6 of the #5365 page: a note paragraph sits beside the chart inside
  // the widget. Defuddle drops a paragraph beside a visible picture, so the
  // figure is left as main reads it: the note and caption are read, and the
  // picture stays out.
  text = captureFigures([`<figure id="figure-6"><div class="ix"><div class="ix-chart"><svg><path d="M0 0"/></svg>`
    + `<div class="ix-tip" role="status" hidden=""></div></div><p class="ix-note">Colored: cyber text. Gray: retain text.</p></div>`
    + `<img alt="Log-scale bar chart." src="fig6.png" class="ix-static" style="display: none;">`
    + `<figcaption>Figure 6. Note beside the chart.</figcaption></figure>`]);
  for (const words of ["Colored: cyber text. Gray: retain text.", "Figure 6. Note beside the chart."]) {
    assert.ok(text.includes(words), `${words}: ${text}`);
  }

  // A video in a wrapper with an <svg> play button: the wrapper is not the chart's block.
  const document = browserLikePage({
    url: "https://example.com/video",
    head: "<title>Video</title>",
    body: `<article><h1>Title</h1>${articleProse}<figure><div class="video-wrap"><video src="clip.mp4" controls></video>`
      + `<button><svg><path d="M0 0"/></svg></button></div><figcaption>Figure V. A clip.</figcaption></figure>${articleProse}</article>`
  });
  const wrap = document.querySelector(".video-wrap");
  const hiddenDuringCapture = [];
  whileDefuddleParses(
    () => hiddenDuringCapture.push(wrap.getAttribute("style"), document.querySelector("video").getAttribute("style")),
    () => withGlobalDocument(document, () =>
      captureReadablePage({ crypto: { randomUUID: () => "test-id" }, navigator: {} }, document))
  );
  assert.deepEqual(hiddenDuringCapture, [null, null], "only the play button's own block is hidden");
});

// The app ships the built scripts, and the tests above that import the
// sources never see them. A source edit with no rebuild would otherwise pass.
test("every shipped script is exactly what its source builds to", async () => {
  for (const configuration of BUNDLES) {
    const result = await build({ ...esbuildOptions(configuration), write: false });
    // build.mjs strips trailing whitespace from each line after bundling.
    const built = result.outputFiles[0].text.split("\n").map((line) => line.replace(/[ \t]+$/g, "")).join("\n");
    const shipped = fs.readFileSync(configuration.outfile, "utf8");
    assert.ok(shipped === built, `${configuration.outfile} is stale; run npm run build:browser-extraction`);
  }
});

// #5810: the page Cole shared (gatesnotes.com, an open letter to Congress), as its server sends it to a reader that
// runs none of its scripts. Trimmed to one stylesheet and three of its sixteen script tags; the body is verbatim.
const SCRIPT_DRAWN_PAGE = `<!DOCTYPE html><html><head><meta charSet="utf-8"/><meta name="viewport" content="width=device-width"/><meta name="next-head-count" content="2"/><link rel="stylesheet" href="/_next/static/css/8b7eab2a3da3d51f.css" data-n-g=""/><noscript data-n-css=""></noscript><script defer="" nomodule="" src="/_next/static/chunks/polyfills-c67a75d1b6f99dc8.js"></script><script src="/_next/static/chunks/main-d2a793b6dc23a82a.js" defer=""></script><script src="/_next/static/chunks/pages/%5B...page%5D-ba3172a16288564d.js" defer=""></script></head><body><div id="__next"></div><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{}},"page":"/[...page]","query":{},"buildId":"w7BA8p2y-2O5b1K01MPxn","nextExport":true,"autoExport":true,"isFallback":false,"scriptLoader":[]}</script></body></html>`;

function quietly(work) {
  const originalError = console.error;
  const originalLog = console.log;
  console.error = () => {};
  console.log = () => {};
  try {
    return work();
  } finally {
    console.error = originalError;
    console.log = originalLog;
  }
}

test("a page drawn by its own scripts is never captured as its script's JSON (#5810)", () => {
  const { document } = parseHTML(SCRIPT_DRAWN_PAGE);
  withHTMLImplementation(document);
  assert.throws(
    () => quietly(() => captureReadablePage({ crypto: { randomUUID: () => "test-id" }, navigator: {} }, document)),
    /No readable page text/
  );
});

test("readable text leaves out script, style, noscript and template text (#5810)", () => {
  const rows = [
    ["<article><p>First.</p><script>{\"a\":1}</script><p>Second.</p></article>", "First. Second."],
    ["<article><style>p{color:red}</style><p>Styled prose.</p></article>", "Styled prose."],
    ["<article><noscript>You need to enable JavaScript to run this app.</noscript><p>Body.</p></article>", "Body."],
    ["<article><template><p>Hidden copy</p></template><p>Shown copy.</p></article>", "Shown copy."],
    ["<article><p>Only <script>var x = 1;</script>words.</p></article>", "Only words."]
  ];
  for (const [body, expected] of rows) {
    const { document } = parseHTML(`<!doctype html><html><body>${body}</body></html>`);
    // A page WebKit never laid out (the app reads pages in an unshown view) has an empty innerText, which is
    // when the old code fell to textContent. linkedom's innerText is textContent, so stand in for WebKit here.
    for (const element of [document.body, ...document.querySelectorAll("*")]) {
      Object.defineProperty(element, "innerText", { value: "", configurable: true });
    }
    assert.equal(readableText(document.querySelector("article")), expected, body);
    assert.equal(fallbackReadableMarkdown(document).replace(/\s+/g, " "), expected, body);
  }
});

test("only a whole JSON object or array counts as a script's data (#5810)", () => {
  const rows = [
    ['{"props":{"pageProps":{}}}', true],
    ['[{"id":1},{"id":2}]', true],
    ["  {}  ", true],
    ["{curly} prose that opens with a brace and ends with one {too}", false],
    ["[citation needed] the claim stands.", false],
    ["[1]", true],
    ['"just a string"', false],
    ["42", false],
    ["", false],
    ["Ordinary article prose.", false]
  ];
  for (const [text, expected] of rows) {
    assert.equal(isDataBlob(text), expected, JSON.stringify(text));
  }
});

// The share extension's fallback when Defuddle throws on a page Safari has laid out: innerText holds the page's
// paragraph breaks, and the share path saves the text as plain_text, so a collapsed body lands as one paragraph.
function runPreprocessorFallback(body) {
  const context = {
    console: { ...console, error: () => {}, log: () => {} },
    URL,
    document: {
      URL: "https://example.com/letter",
      contentType: "text/html",
      title: "Letter",
      body,
      // Defuddle throws on this document, which sends the preprocessor down its fallback path.
      querySelector: () => null,
      querySelectorAll: () => { throw new Error("no DOM"); }
    },
    window: { location: { href: "https://example.com/letter" } }
  };
  vm.runInNewContext(fs.readFileSync(preprocessorPath, "utf8"), context);
  let payload;
  context.ExtensionPreprocessingJS.run({ completionFunction: (value) => { payload = JSON.parse(JSON.stringify(value)); } });
  return payload;
}

test("the share fallback keeps a drawn page's paragraph breaks (#5810 audit)", () => {
  const payload = runPreprocessorFallback({
    innerText: "\n  First paragraph of the letter.\n\nSecond paragraph.\nA line of its own.  \n",
    childNodes: []
  });
  assert.equal(payload.contentFormat, "plain_text");
  assert.ok(payload.extractionError);
  assert.equal(payload.text, "First paragraph of the letter.\n\nSecond paragraph.\nA line of its own.");
});

test("the share fallback on an unshown page keeps block breaks and never reads a script (#5810 audit)", () => {
  const { document } = parseHTML(
    "<!doctype html><html><body><h1>Title</h1><p>First   paragraph.</p><script>{\"a\":1}</script>"
      + "<div><p>Second <b>paragraph</b>.</p><p>Third.</p></div></body></html>"
  );
  for (const element of [document.body, ...document.querySelectorAll("*")]) {
    Object.defineProperty(element, "innerText", { value: "", configurable: true });
  }
  assert.equal(readableParagraphs(document.body), "Title\n\nFirst paragraph.\n\nSecond paragraph.\n\nThird.");
  const blob = parseHTML("<!doctype html><html><body><div id=\"__next\"></div><script type=\"application/json\">{\"a\":1}</script></body></html>").document;
  Object.defineProperty(blob.body, "innerText", { value: "", configurable: true });
  assert.equal(readableParagraphs(blob.body), "");
});

// The shape of a themarginalian.org essay (#6901): no <article> or <main>, the menu and a sidebar whose first
// heading is "Archives" come before the essay, and donation asides follow it.
function sidebarFirstPage({ essayWords = 80, wrapper = "" } = {}) {
  const essay = "<p>" + "The essay goes on. ".repeat(essayWords / 4) + "</p>";
  const appeal = "<p>" + "Please consider a donation. ".repeat(60) + "</p>";
  const { document } = parseHTML(`<html><head><title>The Essay Title</title></head><body ${wrapper}>
    <header><nav><ul><li>Home</li><li>About</li></ul></nav></header>
    <div id="sidebar"><aside><h3>donating = loving</h3>${appeal}</aside>
      <aside><h1>Archives</h1></aside></div>
    <div id="main_body"><h1>The Essay Title</h1><h2>By A. Writer</h2><div class="entry_content">${essay}</div>
      <aside><h1>sunday newsletter</h1>${appeal}</aside></div>
  </body></html>`);
  Object.defineProperty(document, "location", { value: { href: "https://example.com/essay" } });
  return document;
}

// What the share extension saves when Defuddle throws (#6932). `drawn` gives the page an innerText that leaves
// out what is not displayed, as Safari's does; without it the page was never laid out.
function sharedWhenTheReaderGivesUp(document, { drawn }) {
  if (!drawn) {
    for (const element of [document.body, ...document.querySelectorAll("*")]) {
      Object.defineProperty(element, "innerText", { value: "", configurable: true });
    }
  } else {
    const text = node => node.nodeType === 3 ? node.nodeValue
      : /display:\s*none/.test(node.getAttribute?.("style") || "") ? ""
        : Array.from(node.childNodes).map(text).join("") + "\n\n";
    Object.defineProperty(document.body, "innerText", { get: () => text(document.body), configurable: true });
  }
  Object.defineProperty(document, "URL", { value: "https://example.com/essay" });
  // No querySelector for the canonical link is reached once the reader throws.
  Object.defineProperty(document, "implementation", { get: () => { throw new Error("gave up"); }, configurable: true });
  let payload;
  const context = { console, URL, document, window: { location: { href: "https://example.com/essay" } } };
  vm.runInNewContext(fs.readFileSync(preprocessorPath, "utf8"), context);
  context.ExtensionPreprocessingJS.run({ completionFunction: (value) => { payload = value; } });
  assert.equal(payload.contentFormat, "plain_text");
  assert.ok(payload.extractionError);
  return payload.text;
}

test("Safari preprocessor's fallback keeps an article's own asides and an essay titled inside a sidebar", () => {
  const prose = "<p>" + "The essay goes on. ".repeat(100) + "</p>";
  const notes = "<p>" + "A reader writes back. ".repeat(50) + "</p>";
  const marked = `<nav><p>Home</p></nav><article><h1>My Essay</h1>${prose}<aside>Sidenote</aside><footer>Footnote one</footer></article>`;
  const titledInSidebar = `<h1>Site Name</h1><div class="sidebar"><h1>My Essay</h1>${prose}</div><div>${notes}</div>`;
  for (const drawn of [true, false]) {
    const page = body => parseHTML(`<html><head><title>My Essay - Site Name</title></head><body>${body}</body></html>`).document;
    const text = sharedWhenTheReaderGivesUp(page(marked), { drawn });
    assert.match(text, /^\s*My Essay[\s\S]*Sidenote\s+Footnote one/, `drawn ${drawn}`);
    assert.doesNotMatch(text, /Home/, `drawn ${drawn}`);
    assert.match(sharedWhenTheReaderGivesUp(page(titledInSidebar), { drawn }), /The essay goes on/, `drawn ${drawn}`);
  }
});

test("Safari preprocessor's fallback never hides a main or titled article inside a box named sidebar", () => {
  const prose = "<p>" + "The essay goes on. ".repeat(100) + "</p>";
  const short = "<p>" + "The essay goes on. ".repeat(40) + "</p>";
  const comments = "<p>" + "A reader writes back. ".repeat(50) + "</p>";
  const shapes = [
    `<main><h1>My Essay</h1>${prose}</main>`,
    `<article><h1>My Essay</h1>${prose}</article>`,
    // Comments longer than the essay: only leaving the wrapper in keeps it.
    `<main><h1>My Essay</h1>${short}</main>`
  ];
  for (const drawn of [true, false]) {
    for (const inside of shapes) {
      const { document } = parseHTML(`<html><head><title>My Essay</title></head><body>
        <nav><p>Home</p></nav><div class="sidebar">${inside}</div><section>${comments}</section></body></html>`);
      const text = sharedWhenTheReaderGivesUp(document, { drawn });
      assert.match(text, /The essay goes on/, `drawn ${drawn}: ${inside.slice(0, 20)}`);
      assert.doesNotMatch(text, /Home/, `drawn ${drawn}`);
    }
  }
});

test("Safari preprocessor's fallback starts with the essay, not its menu or sidebar", () => {
  for (const drawn of [true, false]) {
    for (const wrapper of ["", 'class="sidebar"']) {
      const page = sidebarFirstPage({ essayWords: 400, wrapper });
      const before = page.body.innerHTML;
      const text = sharedWhenTheReaderGivesUp(page, { drawn });
      assert.match(text, /^\s*The Essay Title\s+By A\. Writer\s+The essay goes on\./, `drawn ${drawn}: ${text.slice(0, 80)}`);
      assert.doesNotMatch(text, /Home|Archives|donat|newsletter/, `drawn ${drawn}`);
      assert.equal(page.body.innerHTML, before, "the listener's page is put back");
    }
    const short = sharedWhenTheReaderGivesUp(sidebarFirstPage({ essayWords: 40 }), { drawn });
    assert.match(short, /Home[\s\S]*Archives[\s\S]*The essay goes on/, `drawn ${drawn}`);
  }
});

function bothFallbacks(document) {
  const swift = fs.readFileSync("App/SpokenMarginsApp/Sources/SpokenMarginsApp/AppOwnedReadablePageExtractor.swift", "utf8");
  const script = swift.split('private static let semanticFallbackJavaScript = #"""')[1].split('"""#')[0];
  return [["native", new Function("document", script)(document).text], ["bundled", fallbackReadableMarkdown(document)]];
}

test("fallbacks on a page with no article element start with the essay, not its menu or sidebar", () => {
  for (const wrapper of ["", 'class="sidebar"']) {
    for (const [name, text] of bothFallbacks(sidebarFirstPage({ essayWords: 400, wrapper }))) {
      assert.ok(text.startsWith("# The Essay Title\n\n## By A. Writer\n\nThe essay goes on."), `${name}: ${text.slice(0, 80)}`);
      assert.doesNotMatch(text, /Home|Archives|donat|newsletter/, name);
    }
  }
});

test("fallbacks keep the whole page when too little is left outside its menus and sidebars", () => {
  for (const [name, text] of bothFallbacks(sidebarFirstPage({ essayWords: 40 }))) {
    assert.match(text, /Home[\s\S]*Archives[\s\S]*The essay goes on/, name);
  }
});

test("fallbacks keep an essay whose own wrapper is named sidebar, though other text lies outside it", () => {
  const essay = "<p>" + "The essay goes on. ".repeat(150) + "</p>";
  const comments = "<p>" + "A reader writes back. ".repeat(50) + "</p>";
  const { document } = parseHTML(`<html><head><title>The Essay Title - A Site</title></head><body>
    <div class="sidebar"><h1>The Essay Title</h1>${essay}</div><div>${comments}</div></body></html>`);
  Object.defineProperty(document, "location", { value: { href: "https://example.com/essay" } });
  for (const [name, text] of bothFallbacks(document)) {
    assert.match(text, /The essay goes on/, name);
  }
});

// #7148: a page that gave only its free opening says so, from the built script the app runs. Trimmed stand-ins for
// the page shapes: Substack's data, Ghost's upgrade box and structured data. A wrong "cut" on a whole page is the
// costlier mistake, so most rows are whole.
test("a cut article is marked from the page's own signals, and a whole one is not", () => {
  const bundle = fs.readFileSync("App/SharedResources/browserTextCapture.js", "utf8");
  const prose = count => Array.from({ length: count / 10 }, (_, i) => `<p>Paragraph ${i} holds exactly ten plain words of prose.</p>`
    .replace("holds exactly ten plain words of prose", "holds exactly eight more plain words of prose")).join("");
  const substack = (audience, wordcount, older = false) => {
    const data = JSON.stringify({ post: { audience, wordcount } });
    return older
      ? `<script>window._preloads        = JSON.parse(${JSON.stringify(data)})</script>`
      : `<script id="preloads-json" type="application/json">${data}</script>`;
  };
  const ld = object => `<script type="application/ld+json">${typeof object === "string" ? object : JSON.stringify(object)}</script>`;
  const ghost = '<meta name="generator" content="Ghost 6.0">';
  const rows = [
    ["a paid Substack opening", substack("only_paid", 2000), "", 300, "cut"],
    ["a sign-up Substack opening, older page data", substack("only_free", 2000, true), "", 300, "cut"],
    ["a Substack paywall box just short", substack("only_paid", 340), '<div data-testid="paywall">Subscribe</div>', 300, "cut"],
    ["a paid Substack post a subscriber sees whole", substack("only_paid", 300), "", 300, "whole"],
    ["a free Substack post", substack("everyone", 2000), "", 300, "whole"],
    ["a Ghost members page", ghost, '<aside class="gh-post-upgrade-cta">This post is for paid members only</aside>', 300, "cut"],
    ["a free Ghost post", ghost, "", 300, "whole"],
    ["an upgrade box that isn't Ghost", "", '<aside class="gh-post-upgrade-cta">Join</aside>', 300, "whole"],
    ["structured data, short of its count", ld({ "@graph": [{ "@type": "NewsArticle", isAccessibleForFree: false, wordCount: 2000 }] }), "", 300, "cut"],
    ["structured data, False as text", ld([{ "@type": "Article", isAccessibleForFree: "False", wordCount: "2000" }]), "", 300, "cut"],
    ["a whole page marked not free, count matching", ld({ "@type": "Article", isAccessibleForFree: false, wordCount: 310 }), "", 300, "whole"],
    ["marked not free with no count", ld({ "@type": "Article", isAccessibleForFree: false }), "", 300, "whole"],
    ["a short free post", ld({ "@type": "Article", wordCount: 2000 }), "", 30, "whole"],
    ["broken page data", ld("{not json") + '<script id="preloads-json" type="application/json">{oops</script>', "", 300, "whole"]
  ];
  for (const [name, head, extra, words, expected] of rows) {
    const { document } = parseHTML(`<!doctype html><html><head><title>${name}</title>${head}</head>
      <body><article><h1>${name}</h1>${prose(words)}</article>${extra}</body></html>`);
    Object.defineProperty(document, "location", { value: { href: "https://example.com/p/post" } });
    const context = vm.createContext({ document, console, URL });
    vm.runInContext(bundle, context);
    const payload = context.SpokenMarginsBrowserTextCapture.captureReadablePage(document);
    assert.equal(payload.metadata.opening, expected, name);
  }
});
