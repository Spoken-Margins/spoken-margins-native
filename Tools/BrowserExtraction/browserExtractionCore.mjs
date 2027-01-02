import Defuddle from "defuddle/full";

export function normalizeWhitespace(text) {
  return String(text || "").replace(/\s+/g, " ").trim();
}

const SOCIAL_CARD_LINK_PATTERN = /^[ \t]*\[[ \t]*\r?\n([\s\S]*?)\r?\n\]\((https?:\/\/(?:www\.)?(?:x\.com|twitter\.com|bsky\.app|threads\.net|instagram\.com)\/[^)\r\n\s]+)\)[ \t]*$/gim;
const SOCIAL_AUTHOR_PATTERN = /^(.*?)\s*@([A-Za-z0-9_]{1,30})$/;
const SOCIAL_METRIC_PATTERN = /^\d[\d,.]*[KMBT]?\s+(?:views?|replies?|reposts?|likes?|bookmarks?|quotes?)$/i;
const SOCIAL_TIME_PATTERN = /^\d{1,2}:\d{2}(?::\d{2})?\s*(?:am|pm)?$/i;
const SOCIAL_DATE_PATTERN = /^(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\s+\d{1,2},\s+\d{4}$/i;

function isSocialMetadataLine(line) {
  const atoms = line.split(/[·•]/).map(part => part.trim()).filter(Boolean);
  if (!atoms.length || !atoms.some(atom => SOCIAL_METRIC_PATTERN.test(atom))) {
    return false;
  }
  return atoms.every(atom =>
    SOCIAL_METRIC_PATTERN.test(atom)
      || SOCIAL_TIME_PATTERN.test(atom)
      || SOCIAL_DATE_PATTERN.test(atom)
  );
}

function renderSocialCard(content) {
  const withoutMedia = content
    .replace(/<\s*(?:video|audio|iframe)\b[^>]*>[\s\S]*?<\s*\/\s*(?:video|audio|iframe)\s*>/gi, "\nMedia attached.\n")
    .replace(/<\s*(?:video|audio|iframe)\b[^>]*\/?\s*>/gi, "\nMedia attached.\n")
    .replace(/!\[[^\]]*\]\([^\n)]*\)/g, "\n")
    .replace(/<[^>]+>/g, " ");
  let authorCount = 0;
  const parts = [];
  const punctuatePreviousPart = () => {
    const previous = parts.at(-1);
    if (previous && !/[.!?][\"')\]]?$/.test(previous)) {
      parts[parts.length - 1] = `${previous}.`;
    }
  };
  for (const rawLine of withoutMedia.split(/\r?\n/)) {
    const line = normalizeWhitespace(rawLine);
    if (!line || /^(?:---|___|\*\*\*)$/.test(line) || isSocialMetadataLine(line)) {
      continue;
    }
    const author = line.match(SOCIAL_AUTHOR_PATTERN);
    if (author) {
      if (authorCount > 0) {
        punctuatePreviousPart();
      }
      const name = normalizeWhitespace(author[1]) || `@${author[2]}`;
      parts.push(`${authorCount++ === 0 ? "Post" : "Quoted post"} from ${name}.`);
      continue;
    }
    if (line === "Media attached." && parts.at(-1) === line) {
      continue;
    }
    if (line === "Media attached.") {
      punctuatePreviousPart();
    }
    parts.push(line);
  }
  let rendered = parts.join(" ").trim();
  if (rendered && !/[.!?][\"')\]]?$/.test(rendered)) {
    rendered += ".";
  }
  return rendered;
}

export function normalizeSocialEmbedsForReading(markdown) {
  return String(markdown || "").replace(
    SOCIAL_CARD_LINK_PATTERN,
    (_match, content) => renderSocialCard(content)
  );
}

function metaContent(documentRef, selectors) {
  for (const selector of selectors) {
    const node = documentRef.querySelector(selector);
    const value = node && (node.getAttribute("content") || node.getAttribute("datetime"));
    if (value && normalizeWhitespace(value)) {
      return normalizeWhitespace(value);
    }
  }
  return null;
}

function documentURL(documentRef) {
  return documentRef.location?.href || documentRef.URL || "about:blank";
}

export function sourceMetadata(documentRef, extraction = {}) {
  const title = normalizeWhitespace(extraction.title)
    || metaContent(documentRef, ["meta[property='og:title']", "meta[name='twitter:title']"])
    || normalizeWhitespace(documentRef.title)
    || "Browser Text";
  return {
    url: documentURL(documentRef),
    title,
    author: normalizeWhitespace(extraction.author) || metaContent(documentRef, [
      "meta[name='author']",
      "meta[property='article:author']",
      "meta[name='byl']"
    ]),
    publishedAt: normalizeWhitespace(extraction.published) || metaContent(documentRef, [
      "meta[property='article:published_time']",
      "meta[name='date']",
      "meta[name='citation_publication_date']",
      "time[datetime]"
    ])
  };
}

function payloadID(globalRef) {
  return globalRef.crypto && typeof globalRef.crypto.randomUUID === "function"
    ? globalRef.crypto.randomUUID()
    : `browser-text-${Date.now()}-${Math.floor(Math.random() * 100000)}`;
}

// #7148: did the page give only its free opening? Read from what the page itself says, and only from signals that
// name this page as cut: a measured shortfall against the post's own word count (Substack, structured data), or the
// site's own upgrade box (Ghost). Anything unsure reads as whole: a false notice on a complete article costs more
// than a missed one. "isAccessibleForFree: false" alone is never enough; complete pages carry it too.
const GHOST_UPGRADE_BOXES = ".gh-post-upgrade-cta, .gh-upgrade-cta, .post-access-cta, .content-cta.paid, .content-cta.members";
const ARTICLE_TYPES = /(Article|BlogPosting|Posting|Report)$/;

export function countWords(text) {
  return String(text || "")
    .replace(/!?\[([^\]]*)\]\([^)\s]*\)/g, "$1")
    .split(/\s+/)
    .filter(word => /[\p{L}\p{N}]/u.test(word))
    .length;
}

function parsedJSON(text) {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

// Substack's page data. The page's scripts don't run, so it is read from the script's text.
function substackPost(documentRef) {
  const holder = documentRef.querySelector("script#preloads-json");
  const direct = holder ? parsedJSON(holder.textContent || "") : null;
  if (direct?.post) return direct.post;
  for (const script of Array.from(documentRef.querySelectorAll("script"))) {
    const match = /window\._preloads\s*=\s*JSON\.parse\(("(?:[^"\\]|\\.)*")\)/.exec(script.textContent || "");
    const data = match ? parsedJSON(parsedJSON(match[1])) : null;
    if (data?.post) return data.post;
  }
  return null;
}

function structuredArticles(value, found = [], depth = 0) {
  if (!value || typeof value !== "object" || depth > 4) return found;
  if (Array.isArray(value)) {
    value.forEach(entry => structuredArticles(entry, found, depth + 1));
    return found;
  }
  if ([value["@type"]].flat().some(type => ARTICLE_TYPES.test(String(type || "")))) found.push(value);
  structuredArticles(value["@graph"], found, depth + 1);
  return found;
}

function measuredShort(documentRef, words) {
  return Array.from(documentRef.querySelectorAll('script[type="application/ld+json"]'))
    .flatMap(script => structuredArticles(parsedJSON(script.textContent || "")))
    .some(article => {
      const free = article.isAccessibleForFree;
      const total = Number(article.wordCount);
      return (free === false || String(free).toLowerCase() === "false") && total > 0 && words < 0.60 * total;
    });
}

export function openingOnly(documentRef, words) {
  const post = substackPost(documentRef);
  const total = Number(post?.wordcount);
  if (post?.audience && post.audience !== "everyone" && total > 0) {
    if (words < 0.80 * total) return true;
    if (words < 0.95 * total && documentRef.querySelector('[data-testid="paywall"]')) return true;
  }
  const generator = documentRef.querySelector("meta[name='generator']")?.getAttribute("content") || "";
  if (generator.startsWith("Ghost") && documentRef.querySelector(GHOST_UPGRADE_BOXES)) return true;
  return measuredShort(documentRef, words);
}

// "cut" or "whole": the page was checked either way. A page that can't be read for it stays "whole".
export function openingMark(documentRef, text) {
  try {
    return openingOnly(documentRef, countWords(text)) ? "cut" : "whole";
  } catch {
    return "whole";
  }
}

function buildPayload(globalRef, documentRef, captureMode, contentFormat, text, extraction = {}, metadata = {}) {
  return {
    id: payloadID(globalRef),
    schemaVersion: "browser-text-handoff.v1",
    captureMode,
    contentFormat,
    source: sourceMetadata(documentRef, extraction),
    text: String(text || "").trim(),
    selection: null,
    requestedContinuation: {
      startSession: false,
      preferredPlaybackOwner: "app"
    },
    createdAt: new Date().toISOString(),
    metadata: {
      extractor: metadata.extractor || "defuddle",
      extractorVersion: metadata.extractorVersion || "0.19.5",
      networkFallback: false,
      userAgent: globalRef.navigator ? globalRef.navigator.userAgent : null,
      ...(captureMode === "readable_page" ? { opening: openingMark(documentRef, text) } : {}),
      ...(metadata.extractionError ? { extractionError: metadata.extractionError } : {})
    }
  };
}

export function captureSelectedText(globalRef, documentRef) {
  const selection = documentRef.getSelection ? documentRef.getSelection() : globalRef.getSelection?.();
  const text = normalizeWhitespace(selection ? selection.toString() : "");
  if (!text) {
    throw new Error("Select text on the page before sending selected text.");
  }
  return buildPayload(globalRef, documentRef, "selected_text", "plain_text", text);
}

// A table's cells as a Markdown table, so speech announces it once ("Table not
// read.") and Timeline draws it, instead of reading every cell as a sentence
// (#5364). Spans are laid out on a grid: a cell's text fills every column and
// row it covers. The first row is the header, whatever its cells are tagged.
const TABLE_CELL_BREAKS = new Set(["td", "th", "tr", "p", "div", "br", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre"]);
const MAX_TABLE_SPAN = 1000;

function tableSpan(cell, attribute) {
  const value = Number.parseInt(String(cell.getAttribute(attribute) ?? "").trim(), 10);
  return Number.isFinite(value) && value >= 1 ? Math.min(value, MAX_TABLE_SPAN) : 1;
}

// Elements whose text is code or markup, never words a reader sees. A page
// drawn by its own scripts (a Next.js shell, say) sends a body that holds
// nothing but an empty <div> and a JSON <script>; textContent would read that
// JSON aloud as the article, and the app blocks the page's scripts, so the
// page never fills in (#5810).
const NON_READABLE_TAGS = new Set(["script", "style", "noscript", "template"]);

// Block elements beyond a table cell's breaks that start a new paragraph when
// a whole page is read as plain text.
const PARAGRAPH_BREAKS = new Set(["article", "section", "main", "header", "footer", "aside", "nav", "figure", "figcaption", "dl", "dt", "dd", "hr", "table", "form", "fieldset", "address", "details", "summary"]);

// A newline-joined marker no page text holds, so the walk's breaks survive
// whitespace normalization inside each paragraph.
const PARAGRAPH_MARK = "\u2029";

// The node's words, with a space where a paragraph or line break separates
// them. Read only: the fallback path runs on the listener's live page.
// The paragraph walk passes a newline as the break instead.
function cellWords(node, parts, breakText = " ", skipped = null) {
  if (node.nodeType === 3) {
    parts.push(node.nodeValue);
    return;
  }
  const tag = String(node.tagName || "").toLowerCase();
  if (NON_READABLE_TAGS.has(tag) || skipped?.has(node)) {
    return;
  }
  const breaks = TABLE_CELL_BREAKS.has(tag) || (breakText !== " " && PARAGRAPH_BREAKS.has(tag));
  if (breaks) {
    parts.push(breakText);
  }
  for (const child of Array.from(node.childNodes || [])) {
    cellWords(child, parts, breakText, skipped);
  }
  if (breaks) {
    parts.push(breakText);
  }
}

// The words a reader sees in an element. innerText comes first: it leaves out
// scripts and anything the page hides. On a page whose body is only scripts it
// is empty, and the old second choice, textContent, then read the scripts'
// JSON as the article (#5810). The walk that replaces it skips them.
export function readableText(element) {
  const rendered = normalizeWhitespace(element.innerText || "");
  if (rendered) {
    return rendered;
  }
  const parts = [];
  for (const child of Array.from(element.childNodes || [])) {
    cellWords(child, parts);
  }
  return normalizeWhitespace(parts.join(""));
}

// A whole page as plain text, paragraphs kept: the share extension saves this
// as the item's text when Defuddle throws, so a page collapsed to one line
// would land as one paragraph. innerText already carries the breaks a reader
// sees; only its ends are trimmed. When it is empty (a page never laid out),
// the walk skips scripts like readableText and breaks at every block.
// `skipped` elements are left out either way. innerText can only leave out what
// is not drawn, so they are hidden for the one read and put back.
export function readableParagraphs(element, skipped = null) {
  const rendered = String(element?.innerText || "").trim();
  if (rendered) {
    // A drawn page whose every word is skipped reads as nothing: the walk would
    // bring back what the page hides.
    return skipped ? renderedWithout(element, skipped) : rendered;
  }
  const parts = [];
  for (const child of Array.from(element?.childNodes || [])) {
    cellWords(child, parts, PARAGRAPH_MARK, skipped);
  }
  return parts.join("")
    .split(PARAGRAPH_MARK)
    .map(normalizeWhitespace)
    .filter(Boolean)
    .join("\n\n");
}

// `display` is set through the style object, which a page's content security
// policy does not block as it can a `style` attribute.
function renderedWithout(element, skipped) {
  const restores = [];
  try {
    for (const node of skipped) {
      const attribute = node.getAttribute("style");
      const display = node.style.getPropertyValue("display");
      const priority = typeof node.style.getPropertyPriority === "function" ? node.style.getPropertyPriority("display") : "";
      restores.push(() => {
        if (display) {
          node.style.setProperty("display", display, priority);
        } else {
          node.style.removeProperty?.("display");
        }
        if (attribute === null) {
          // Read first: Chromium otherwise leaves style="" behind.
          node.getAttribute("style");
          node.removeAttribute("style");
        }
      });
      node.style.setProperty("display", "none", "important");
    }
    return String(element.innerText || "").trim();
  } finally {
    restores.reverse().forEach(undo => undo());
  }
}

// A page's whole text that is one JSON value is a script's data, not an
// article. Prose that merely starts with a brace is not valid JSON.
export function isDataBlob(text) {
  const trimmed = String(text || "").trim();
  if (!/^[\[{]/.test(trimmed) || !/[\]}]$/.test(trimmed)) {
    return false;
  }
  try {
    const value = JSON.parse(trimmed);
    return value !== null && typeof value === "object";
  } catch {
    return false;
  }
}

function tableCellText(cell) {
  const parts = [];
  for (const child of Array.from(cell.childNodes || [])) {
    cellWords(child, parts);
  }
  return normalizeWhitespace(parts.join("")).replace(/\|/g, "\\|");
}

function ownTableRows(table) {
  return Array.from(table.querySelectorAll("tr")).filter(row => row.closest("table") === table);
}

// A data table (#5364 audits): no nested table, at least two of its own rows with two or more cells (a header and a
// body row, so a one-row table never takes over a page), and no cell that reads like a page's content: a heading, two
// or more paragraphs, list items, quotes, code blocks or divs, a pair of line breaks, or more than 40 words. That
// test looks at what a content cell holds, not at how it is marked up, so a sidebar beside text laid out with <p>s,
// <div>s or <br><br> is a layout table. A layout table's text is read as the page's own blocks.
export const DATA_TABLE_CELL_WORD_LIMIT = 40;

function hasLineBreakPair(cell) {
  let previousWasBreak = false;
  for (const node of walkNodes(cell)) {
    if (node.nodeType === 3) {
      if (String(node.nodeValue || "").trim()) {
        previousWasBreak = false;
      }
      continue;
    }
    if (node.nodeType !== 1) {
      continue;
    }
    if (String(node.tagName || "").toLowerCase() === "br") {
      if (previousWasBreak) {
        return true;
      }
      previousWasBreak = true;
    }
  }
  return false;
}

function walkNodes(root) {
  const nodes = [];
  const visit = node => {
    for (const child of Array.from(node.childNodes || [])) {
      nodes.push(child);
      visit(child);
    }
  };
  visit(root);
  return nodes;
}

export function isLayoutCell(cell) {
  if (cell.querySelector("h1,h2,h3,h4,h5,h6") || cell.querySelectorAll("p,li,blockquote,pre,div").length >= 2) {
    return true;
  }
  if (hasLineBreakPair(cell)) {
    return true;
  }
  return normalizeWhitespace(cell.textContent || "").split(" ").filter(Boolean).length > DATA_TABLE_CELL_WORD_LIMIT;
}

export function isDataTable(table) {
  if (table.querySelector("table")) {
    return false;
  }
  const cells = row => Array.from(row.children).filter(cell => /^(td|th)$/i.test(String(cell.tagName || "")));
  const rows = ownTableRows(table);
  if (rows.filter(row => cells(row).length >= 2).length < 2) {
    return false;
  }
  return !rows.some(row => cells(row).some(isLayoutCell));
}

export function tableToMarkdown(table) {
  const grid = [];
  const tableRows = ownTableRows(table);
  tableRows.forEach((row, rowIndex) => {
    grid[rowIndex] ??= [];
    let column = 0;
    for (const cell of Array.from(row.children)) {
      const tag = String(cell.tagName || "").toLowerCase();
      if (tag !== "td" && tag !== "th") {
        continue;
      }
      while (grid[rowIndex][column] !== undefined) {
        column += 1;
      }
      const text = tableCellText(cell);
      const columns = tableSpan(cell, "colspan");
      // A row span never makes rows the table doesn't have.
      const rows = Math.min(tableSpan(cell, "rowspan"), tableRows.length - rowIndex);
      for (let down = 0; down < rows; down += 1) {
        grid[rowIndex + down] ??= [];
        for (let across = 0; across < columns; across += 1) {
          grid[rowIndex + down][column + across] = text;
        }
      }
      column += columns;
    }
  });
  const rows = grid.filter(row => row && row.some(cell => cell));
  const width = Math.max(0, ...rows.map(row => row.length));
  if (!rows.length || width === 0) {
    return "";
  }
  // A <caption> names the table; keep it as a line above the rows.
  const caption = Array.from(table.children).find(child => String(child.tagName || "").toLowerCase() === "caption");
  const captionText = caption ? tableCellText(caption).replace(/\\\|/g, "|") : "";
  const line = row => `| ${Array.from({ length: width }, (_, index) => row[index] ?? "").join(" | ")} |`;
  const markdown = [line(rows[0]), `| ${Array(width).fill("---").join(" | ")} |`, ...rows.slice(1).map(line)].join("\n");
  return captionText ? `${captionText}\n\n${markdown}` : markdown;
}

// Defuddle keeps a table as HTML when any cell has a colspan or rowspan
// attribute, even colspan="1" (alignment.anthropic.com marks every cell so),
// and the app turns each cell's paragraph into a line of its own. Give every
// such table back as Markdown. A table that won't parse is left as it was.
// Defuddle writes a table it keeps as HTML on lines of its own, so only a
// "<table" that opens a line, outside a code fence, starts one: a code sample
// or a mention of <table> in prose is left as written. A table with no
// closing tag is left too, and the scan goes on after it.
const FENCE_LINE = /^ {0,3}(`{3,}|~{3,})/;
const TABLE_LINE = /^ {0,3}<table\b/i;

function htmlTableBlocks(markdown) {
  const blocks = [];
  const tokens = /<table\b[^>]*>|<\/table\s*>/gi;
  let fence = null;
  let offset = 0;
  while (offset < markdown.length) {
    const lineEnd = markdown.indexOf("\n", offset);
    const next = lineEnd === -1 ? markdown.length : lineEnd + 1;
    const line = markdown.slice(offset, lineEnd === -1 ? markdown.length : lineEnd);
    const fenceMark = line.match(FENCE_LINE);
    if (fence) {
      if (fenceMark && fenceMark[1][0] === fence[0] && fenceMark[1].length >= fence.length) {
        fence = null;
      }
    } else if (fenceMark) {
      fence = fenceMark[1];
    } else if (TABLE_LINE.test(line)) {
      tokens.lastIndex = offset;
      let depth = 0;
      let end = -1;
      for (let match = tokens.exec(markdown); match; match = tokens.exec(markdown)) {
        depth += match[0][1] === "/" ? -1 : 1;
        if (depth === 0) {
          end = match.index + match[0].length;
          break;
        }
      }
      if (end !== -1) {
        blocks.push([offset + line.length - line.trimStart().length, end]);
        const after = markdown.indexOf("\n", end);
        offset = after === -1 ? markdown.length : after + 1;
        continue;
      }
    }
    offset = next;
  }
  return blocks;
}

export function htmlTablesAsMarkdown(markdown, documentRef) {
  const blocks = htmlTableBlocks(markdown);
  if (!blocks.length || !documentRef?.createElement) {
    return markdown;
  }
  let result = "";
  let previous = 0;
  for (const [start, end] of blocks) {
    // A template parses without loading the pictures or running anything in it.
    const holder = documentRef.createElement("template");
    holder.innerHTML = markdown.slice(start, end);
    const table = (holder.content || holder).querySelector("table");
    const converted = table ? tableToMarkdown(table) : "";
    if (!converted) {
      result += markdown.slice(previous, end);
    } else {
      // Only the blank lines around the table are tidied, never the rest.
      const before = markdown.slice(previous, start).replace(/\s*$/, "");
      result += `${before}${before ? "\n\n" : ""}${converted}\n\n`;
      // Skip the blank lines that followed the HTML table.
      const rest = markdown.slice(end).match(/^\s*/)[0].length;
      previous = end + rest;
      continue;
    }
    previous = end;
  }
  return (result + markdown.slice(previous)).replace(/\n\n$/, previous >= markdown.length ? "" : "\n\n");
}

// Defuddle strips every element whose class or id starts with "ad-" or ends
// with "-ad" as an advertisement. A few publishers name the article body that
// way (e-flux: "article__body article__body--with-ad"), and then the essay
// disappears and only the footnotes are left. Defuddle copies the page before
// it cleans, so rename the ad-looking names on a prose container while it
// runs and put them back straight after, leaving the page as it was found.
const AD_NAMED_SELECTOR = [
  '[class^="ad-" i]', '[class$="-ad" i]', '[id^="ad-" i]', '[id$="-ad" i]'
].join(",");
const PROSE_CONTAINER_MIN_WORDS = 150;
const PROSE_CONTAINER_MIN_PARAGRAPHS = 3;

function isProseContainer(element) {
  const words = normalizeWhitespace(element.textContent).split(" ").length;
  return words >= PROSE_CONTAINER_MIN_WORDS
    && element.querySelectorAll("p").length >= PROSE_CONTAINER_MIN_PARAGRAPHS;
}

function withoutAdLookingName(name) {
  const unprefixed = /^ad-/i.test(name) ? `sm-${name}` : name;
  return /-ad$/i.test(unprefixed) ? `${unprefixed}-sm` : unprefixed;
}

function shieldProseFromAdSelectors(documentRef) {
  const restores = [];
  for (const element of documentRef.querySelectorAll(AD_NAMED_SELECTOR)) {
    if (!isProseContainer(element)) {
      continue;
    }
    for (const attribute of ["class", "id"]) {
      const original = element.getAttribute(attribute);
      if (original === null) {
        continue;
      }
      const renamed = original.split(/\s+/).map(withoutAdLookingName).join(" ");
      if (renamed !== original) {
        element.setAttribute(attribute, renamed);
        restores.push(() => element.setAttribute(attribute, original));
      }
    }
  }
  return () => restores.forEach(restore => restore());
}

// Some pages draw a figure as an interactive chart: a legend, an <svg> (or
// <canvas>) and a tooltip, with the same figure as a plain picture hidden
// beside it for print and for readers without script (#5365). Defuddle drops
// the hidden picture, the app strips the <svg>, and what is left is the
// legend's words run together and read aloud. While Defuddle runs, hide each
// such figure's chart block (the widest wrapper around the chart that holds
// nothing a listener reads) and unhide its pictures, then put every attribute
// back. Only attributes change: no node of the page is moved, copied or
// detached, so an embed or player in the figure keeps its state. `loading` is
// kept, so a lazy picture the page never loaded is not fetched.
const CHART_SELECTOR = "svg, canvas";
// A chart block never grows into or past one of these: it is content a
// listener reads (a table holding tick icons, a code block holding a copy
// button, a quote holding a quote mark), or a picture or embed of its own.
// Buttons, links and labels are not on the list: an interactive legend is
// made of them, and the block they sit in still stops at the code or table.
const READABLE_SELECTOR = [
  "figcaption", "img", "picture", "video", "audio", "iframe", "object", "embed",
  "table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption",
  "pre", "code", "blockquote", "p", "ul", "ol", "li", "dl", "dt", "dd",
  "h1", "h2", "h3", "h4", "h5", "h6", "math", "mjx-assistive-mml"
].join(", ");
const HIDDEN_STYLE_DECLARATION = /^\s*(?:display\s*:\s*none|visibility\s*:\s*hidden|opacity\s*:\s*0)\s*(?:!important)?\s*$/i;
const HIDDEN_CLASS_TOKEN = /^(?:hidden|invisible|[^[\s]*:(?:hidden|invisible))$/;

function holdsReadableOutside(parent, block) {
  return Array.from(parent.querySelectorAll(READABLE_SELECTOR))
    .some(element => !block.contains(element) && !element.contains(block));
}

function chartBlock(chart, figure) {
  let block = chart;
  for (let parent = block.parentElement;
    parent && parent !== figure && !parent.matches(READABLE_SELECTOR)
      && !holdsReadableOutside(parent, block);
    parent = block.parentElement) {
    block = parent;
  }
  return block;
}

function chartsOutsideCaption(figure) {
  return Array.from(figure.querySelectorAll(CHART_SELECTOR))
    .filter(element => !element.closest("figcaption"));
}

function setAttributeWhileCapturing(element, name, value, restores) {
  const original = element.getAttribute(name);
  if (original === value) {
    return;
  }
  if (value === null) {
    element.removeAttribute(name);
  } else {
    element.setAttribute(name, value);
  }
  restores.push(() => original === null
    ? element.removeAttribute(name)
    : element.setAttribute(name, original));
}

function hideWhileCapturing(element, restores) {
  const style = (element.getAttribute("style") || "").trim().replace(/;\s*$/, "");
  setAttributeWhileCapturing(element, "style", style ? `${style}; display: none` : "display: none", restores);
}

// Attributes are changed in place where they can be, so the page's own markup
// keeps its attribute order; only `hidden` has to go and come back.
function unhideWhileCapturing(element, restores) {
  if (element.hasAttribute("hidden")) {
    setAttributeWhileCapturing(element, "hidden", null, restores);
  }
  if (element.getAttribute("aria-hidden") === "true") {
    setAttributeWhileCapturing(element, "aria-hidden", "false", restores);
  }
  const style = element.getAttribute("style");
  if (style !== null) {
    const kept = style.split(";").filter(part => part.trim() && !HIDDEN_STYLE_DECLARATION.test(part));
    setAttributeWhileCapturing(element, "style", kept.join(";"), restores);
  }
  const className = element.getAttribute("class");
  if (className !== null) {
    const kept = className.split(/\s+/).filter(token => token && !HIDDEN_CLASS_TOKEN.test(token));
    if (kept.length !== className.split(/\s+/).filter(Boolean).length) {
      setAttributeWhileCapturing(element, "class", kept.join(" "), restores);
    }
  }
}

function hiddenByAttributes(element) {
  return element.hasAttribute("hidden")
    || element.getAttribute("aria-hidden") === "true"
    || (element.getAttribute("style") || "").split(";").some(part => HIDDEN_STYLE_DECLARATION.test(part))
    || (element.getAttribute("class") || "").split(/\s+/).some(token => token && HIDDEN_CLASS_TOKEN.test(token));
}

// Only the #5365 shape is touched: a chart beside a picture the page hides
// (by itself or by a wrapper inside the figure). Any other figure holding an
// <svg> is left alone, because its words (a quote, a card, code drawn as rows)
// can't be told apart from a legend.
function holdsHiddenPicture(figure) {
  return Array.from(figure.querySelectorAll("img")).some(image => {
    if (image.closest("figcaption")) {
      return false;
    }
    for (let element = image; element && element !== figure; element = element.parentElement) {
      if (hiddenByAttributes(element)) {
        return true;
      }
    }
    return false;
  });
}

// Once a figure has a visible picture, Defuddle writes it as just the picture
// and its caption and drops every other child, a paragraph included (checked
// against defuddle 0.19.5). So a chart figure that also holds a paragraph,
// table, list, code, quote or other content beside the chart is left exactly
// as main reads it: its picture stays hidden and its words are written out
// (#5384 audit of 584f63d). Words are never traded for a picture.
const CONTENT_SELECTOR = `${READABLE_SELECTOR}, details, summary`;

// Plain words count too: a "Source: …" credit in a <div>, a <span>, a
// "Download the data" <a> or a bare text node beside the chart is dropped by
// the same figure rule (#5384 audit of c8fef4a). A legend that sits outside
// the chart's block is kept as words too: losing a picture costs less than
// losing words.
const NOT_READ = new Set(["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE", "FIGCAPTION"]);

function holdsWordsBesideChart(node, blocks) {
  for (const child of node.childNodes) {
    if (child.nodeType === 3) {
      if (child.textContent.trim()) {
        return true;
      }
    } else if (child.nodeType === 1 && !NOT_READ.has(child.tagName.toUpperCase()) && !blocks.has(child)) {
      if (holdsWordsBesideChart(child, blocks)) {
        return true;
      }
    }
  }
  return false;
}

function holdsContentBesideChart(figure, blocks) {
  return Array.from(figure.querySelectorAll(CONTENT_SELECTOR)).some(element =>
    !element.matches("figcaption, img, picture")
      && !element.closest("figcaption")
      && ![...blocks].some(block => block.contains(element)))
    || holdsWordsBesideChart(figure, blocks);
}

function pictureInteractiveFigures(documentRef) {
  const restores = [];
  const restore = () => restores.reverse().forEach(undo => undo());
  try {
    for (const figure of documentRef.querySelectorAll("figure")) {
      if (figure.parentElement?.closest("figure")) {
        continue;
      }
      const charts = chartsOutsideCaption(figure);
      if (!charts.length || !holdsHiddenPicture(figure)) {
        continue;
      }
      const blocks = new Set(charts.map(chart => chartBlock(chart, figure)));
      if (holdsContentBesideChart(figure, blocks)) {
        continue;
      }
      for (const block of blocks) {
        if (![...blocks].some(other => other !== block && other.contains(block))) {
          hideWhileCapturing(block, restores);
        }
      }
      // A picture can be hidden by a wrapper (`<picture hidden>`, a
      // `display: none` div) as well as by itself; unhide the whole path.
      const unhidden = new Set();
      for (const image of figure.querySelectorAll("img")) {
        if (image.closest("figcaption")) {
          continue;
        }
        for (let element = image; element && element !== figure; element = element.parentElement) {
          if (!unhidden.has(element)) {
            unhidden.add(element);
            unhideWhileCapturing(element, restores);
          }
        }
      }
    }
  } catch (error) {
    restore();
    throw error;
  }
  return restore;
}

export function extractReadableMarkdown(documentRef) {
  let restoreAdNames = () => {};
  let restoreFigures = () => {};
  let result;
  try {
    restoreAdNames = shieldProseFromAdSelectors(documentRef);
    restoreFigures = pictureInteractiveFigures(documentRef);
    result = new Defuddle(documentRef, {
      markdown: true,
      useAsync: false,
      url: documentURL(documentRef)
    }).parse();
  } finally {
    restoreFigures();
    restoreAdNames();
  }
  const markdown = htmlTablesAsMarkdown(normalizeSocialEmbedsForReading(
    String(result.contentMarkdown || result.content || "")
  ), documentRef).trim();
  if (!markdown || markdown.startsWith("Partial conversion completed with errors.") || isDataBlob(markdown)) {
    throw new Error("No readable page text was found.");
  }
  return { markdown, result };
}

// What surrounds an article on a page that marks none: menus, sidebars and footers.
const PAGE_CHROME_SELECTOR = [
  "nav", "aside", "footer", '[role="navigation"]', '[role="complementary"]',
  '[role="contentinfo"]', "#sidebar", ".sidebar"
].join(", ");
// Fewer words than this outside the chrome and it was not chrome: keep the whole page.
const WORDS_OUTSIDE_CHROME_MIN = 150;

function isOutsidePageChrome(element, root) {
  for (let node = element; node && node !== root; node = node.parentElement) {
    if (node.matches?.(PAGE_CHROME_SELECTOR)) {
      return false;
    }
  }
  return true;
}

// Whether the page without its chrome is still the article. A theme can name the article's own wrapper
// "sidebar". So what is left must hold the page's title heading, or be at least half the page's words.
function isChromeSafeToDrop(headings, outside, kept, all, documentRef) {
  const pageTitle = metaContent(documentRef, ["meta[property='og:title']"]) || normalizeWhitespace(documentRef.title);
  // A title heading left inside the chrome too (a site name outside it, the essay's own title in a "sidebar")
  // says nothing about which side holds the article.
  const titled = headings.filter(element => /^h[12]$/i.test(element.tagName)
    && readableText(element) && pageTitle.includes(readableText(element)));
  const holdsTitle = titled.length > 0 && titled.every(element => outside.includes(element));
  return kept >= WORDS_OUTSIDE_CHROME_MIN && (holdsTitle || kept * 2 >= all);
}

function withoutPageChrome(blocks, root, documentRef) {
  const outside = blocks.filter(element => isOutsidePageChrome(element, root));
  const words = list => list.reduce((sum, element) => sum + readableText(element).split(" ").length, 0);
  return isChromeSafeToDrop(blocks, outside, words(outside), words(blocks), documentRef) ? outside : blocks;
}

// The whole body as plain text without its menus and sidebars (#6932), for the
// share extension when Defuddle throws. It keeps every other word, and all of an
// <article> or <main>: an aside or footer in there is the author's.
export function readableParagraphsOutsideChrome(documentRef) {
  const body = documentRef.body;
  if (!body) {
    return "";
  }
  const all = readableParagraphs(body);
  const chrome = new Set(Array.from(body.querySelectorAll?.(PAGE_CHROME_SELECTOR) || [])
    // Nor a box that holds the article, whatever the theme named it.
    .filter(element => element.style && !element.closest("article, main") && !element.querySelector("main, article h1")));
  if (!chrome.size) {
    return all;
  }
  const words = text => text.split(/\s+/).filter(Boolean).length;
  const headings = Array.from(body.querySelectorAll("h1,h2"));
  // Kept means not left out, by the same set the text is read with.
  const kept = headings.filter(element => {
    for (let node = element; node && node !== body; node = node.parentElement) {
      if (chrome.has(node)) {
        return false;
      }
    }
    return true;
  });
  const outside = readableParagraphs(body, chrome);
  return isChromeSafeToDrop(headings, kept, words(outside), words(all), documentRef) ? outside : all;
}

export function fallbackReadableMarkdown(documentRef) {
  const marked = documentRef.querySelector("article") || documentRef.querySelector("main");
  const root = marked || documentRef.body;
  if (!root) {
    throw new Error("No article, main content, or page body was available.");
  }

  const selector = "h1,h2,h3,h4,h5,h6,p,li,blockquote,pre,table";
  // Parent block text includes all descendants, including nested lists and
  // quotations. Never deduplicate by prose: repeated sibling text is authored.
  // A layout table is no block: its headings and paragraphs are (#5364 audit).
  const dataTables = new Map();
  const isBlock = element => {
    if (String(element.tagName || "").toLowerCase() !== "table") {
      return true;
    }
    if (!dataTables.has(element)) {
      dataTables.set(element, isDataTable(element));
    }
    return dataTables.get(element);
  };
  const insideBlock = element => {
    for (let parent = element.parentElement; parent; parent = parent.parentElement) {
      if (parent.matches?.(selector) && isBlock(parent)) {
        return true;
      }
    }
    return false;
  };
  const blocks = Array.from(root.querySelectorAll(selector))
    .filter(element => isBlock(element) && !insideBlock(element));
  const kept = marked ? blocks : withoutPageChrome(blocks, root, documentRef);
  const rendered = kept.map(renderFallbackBlock).filter(Boolean);
  const markdown = rendered.join("\n\n").trim();
  const fallbackText = readableText(root);
  const text = markdown || fallbackText;
  if (!text || isDataBlob(text)) {
    throw new Error("No readable page text was found in the article, main content, or page body.");
  }
  return text;
}

function renderFallbackBlock(element) {
  const tagName = String(element.tagName || "").toLowerCase();
  if (tagName === "p" && element.closest?.("li,blockquote")) {
    return null;
  }
  if (tagName === "table") {
    // A cell's paragraphs are not sentences of their own (#5364).
    return tableToMarkdown(element) || null;
  }
  const text = readableText(element);
  if (!text) {
    return null;
  }
  if (/^h[1-6]$/.test(tagName)) {
    return `${"#".repeat(Number(tagName.slice(1)))} ${text}`;
  }
  if (tagName === "li") {
    return `- ${text}`;
  }
  if (tagName === "blockquote") {
    return `> ${text}`;
  }
  if (tagName === "pre") {
    return `\`\`\`\n${text}\n\`\`\``;
  }
  return text;
}

export function captureReadablePage(globalRef, documentRef) {
  try {
    const { markdown, result } = extractReadableMarkdown(documentRef);
    return buildPayload(globalRef, documentRef, "readable_page", "markdown", markdown, result);
  } catch (error) {
    const markdown = fallbackReadableMarkdown(documentRef);
    return buildPayload(
      globalRef,
      documentRef,
      "readable_page",
      "markdown",
      markdown,
      {},
      {
        extractor: "semantic_dom_fallback",
        extractorVersion: "1",
        extractionError: error instanceof Error ? error.message : String(error)
      }
    );
  }
}
