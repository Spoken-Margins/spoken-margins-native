export async function activeTab(extensionAPI) {
  const tabs = await extensionAPI.tabs.query({ active: true, currentWindow: true });
  if (!tabs.length || tabs[0].id === undefined) {
    throw new Error("No active Safari tab is available.");
  }
  return tabs[0];
}

// Runs in the page, so it must not reference anything outside its own body.
// On a PDF, Safari's tab document is its built-in PDF viewer, whose only text
// is the viewer's own CSS (#658). Hand back the PDF's address instead.
// The viewer markup counts only when it is the whole page: an article that
// embeds a PDF among its prose is read as a page, and a page that is nothing
// but a PDF embed hands over the embed's address, not its own (#689).
export function invokeInjectedCapture() {
  try {
    const documentRef = globalThis.document;
    const href = String(documentRef?.location?.href || documentRef?.URL || "");
    let path = "";
    try { path = new URL(href).pathname; } catch { path = ""; }
    let pdfURL = "";
    if (String(documentRef?.contentType || "").toLowerCase() === "application/pdf" || /\.pdf$/i.test(path)) {
      pdfURL = href;
    } else {
      const nodes = Array.from(documentRef?.body?.childNodes || []);
      const viewers = nodes.filter((node) => node.nodeType === 1
        && Boolean(node.matches?.('embed[type="application/pdf"], #annotationContainer')));
      const isViewerOnly = viewers.length > 0 && nodes.every((node) => viewers.includes(node)
        || (node.nodeType === 1 && /^(style|script|link|meta|template)$/i.test(String(node.tagName || "")))
        || node.nodeType === 8
        || (node.nodeType === 3 && !String(node.textContent || "").trim()));
      if (isViewerOnly) {
        const source = viewers.find((node) => /^embed$/i.test(String(node.tagName || "")))?.getAttribute?.("src");
        const base = /^https?:/i.test(String(documentRef?.baseURI || "")) ? String(documentRef.baseURI) : href;
        try { pdfURL = source ? new URL(source, base).href : href; } catch { pdfURL = ""; }
      }
    }
    if (/^https:\/\//i.test(pdfURL)) {
      return { ok: true, pdfURL };
    }
    const capture = globalThis.SpokenMarginsBrowserTextCapture;
    if (!capture) {
      return { ok: false, error: "The page capture script did not initialize." };
    }
    const captureFunction = capture.captureReadablePage;
    if (typeof captureFunction !== "function") {
      return { ok: false, error: "The requested page capture action is unavailable." };
    }
    const payload = captureFunction(documentRef);
    return payload
      ? { ok: true, payload }
      : { ok: false, error: "The page capture returned no content." };
  } catch (error) {
    return {
      ok: false,
      error: error instanceof Error ? error.message : String(error)
    };
  }
}

// Safari refuses scripting.executeScript on a tab the extension has no access
// to, such as a PDF opened straight in Safari (#1143). Trying again can't help,
// so the popup shows this error without Try Again.
export class TabAccessError extends Error {
  constructor(message) {
    super(message);
    this.name = "TabAccessError";
    this.retryable = false;
  }
}

export function canRetry(error) {
  return !(error instanceof TabAccessError);
}

// Safari words it "Invalid call to scripting.executeScript(). This extension
// does not have access to this tab." The "Invalid call" prefix alone also covers
// other reasons (no such tab, a bad target) that Try Again may fix, so match the
// no-access sentence only.
const TAB_ACCESS_REFUSAL = /does not have access to this tab/i;

function isTabAccessRefusal(error) {
  const message = typeof error?.message === "string" ? error.message : String(error);
  return TAB_ACCESS_REFUSAL.test(message);
}

// The PDF import takes https addresses only, and a PDF's path ends in .pdf.
function pdfPathAddress(address) {
  if (typeof address !== "string") { return null; }
  let url;
  try { url = new URL(address.trim()); } catch { return null; }
  return /\.pdf$/i.test(url.pathname) ? url : null;
}

// Safari won't run the capture script here, but the tab's own address may
// still say it is a PDF, which the app can fetch without the page.
function recoverFromRefusedTab(tab) {
  const pdf = pdfPathAddress(tab.url);
  if (pdf?.protocol === "https:" && pdf.host) {
    return { pdfURL: pdf.href };
  }
  throw new TabAccessError(
    `Can’t import this ${pdf ? "PDF" : "page"} from the Safari extension. Tap Share in Safari and choose Spoken Margins.`
  );
}

// Runs in the page, so it must not reference anything outside its own body.
// #6520: reads the PDF the tab has open with the page's own cookies, through the
// same reader the share sheet uses (#271). Any failure answers { ok: false }, and
// the popup sends the link instead.
export async function invokeInjectedPDFRead(pdfURL) {
  try {
    const read = globalThis.SpokenMarginsBrowserTextCapture?.readPagePDF;
    if (typeof read !== "function") {
      return { ok: false };
    }
    const pdfBase64 = await read(pdfURL);
    return typeof pdfBase64 === "string" && pdfBase64
      ? { ok: true, pdfBase64 }
      : { ok: false };
  } catch {
    return { ok: false };
  }
}

// The PDF's bytes as base64, or null when the page could not read them.
async function readPDFInPage(extensionAPI, target, pdfURL) {
  try {
    const results = await extensionAPI.scripting.executeScript({
      target,
      func: invokeInjectedPDFRead,
      args: [pdfURL]
    });
    const response = results?.find((entry) => entry.frameId === 0)?.result
      || results?.[0]?.result;
    return response?.ok && typeof response.pdfBase64 === "string" && response.pdfBase64
      ? response.pdfBase64
      : null;
  } catch {
    return null;
  }
}

// Returns { payload } for page text, or { pdfURL } when the tab shows a PDF,
// with { pdfBase64 } too when the page could hand over the PDF itself (#6520).
export async function capturePage(extensionAPI) {
  const tab = await activeTab(extensionAPI);
  const target = { tabId: tab.id };
  try {
    await extensionAPI.scripting.executeScript({
      target,
      files: ["browserTextCapture.js"]
    });
  } catch (error) {
    if (isTabAccessRefusal(error)) { return recoverFromRefusedTab(tab); }
    throw new Error(`Safari could not access this page: ${error instanceof Error ? error.message : String(error)}`);
  }

  let results;
  try {
    results = await extensionAPI.scripting.executeScript({
      target,
      func: invokeInjectedCapture,
      args: []
    });
  } catch (error) {
    if (isTabAccessRefusal(error)) { return recoverFromRefusedTab(tab); }
    throw new Error(`Safari could not run page capture: ${error instanceof Error ? error.message : String(error)}`);
  }

  const response = results?.find((entry) => entry.frameId === 0)?.result
    || results?.[0]?.result;
  if (response?.ok && response.pdfURL) {
    const pdfBase64 = await readPDFInPage(extensionAPI, target, response.pdfURL);
    return pdfBase64 ? { pdfURL: response.pdfURL, pdfBase64 } : { pdfURL: response.pdfURL };
  }
  if (!response || !response.ok || !response.payload) {
    throw new Error(response?.error || "The page capture returned no result.");
  }
  return { payload: response.payload };
}

export async function storePayload(extensionAPI, nativeApplicationID, payload) {
  const response = await extensionAPI.runtime.sendNativeMessage(nativeApplicationID, {
    action: "storeBrowserTextPayload",
    payload
  });
  if (!response || !response.ok || !response.openURL) {
    throw new Error(response?.error || "Unable to store browser text payload.");
  }
  return response.openURL;
}

// Sends the PDF's bytes when the page read them, else its link. Answers
// { openURL, sent: "file" | "link" }, so the popup can say when the app will
// download the link again without Safari's sign-in (#6520).
export async function storeRemotePDF(extensionAPI, nativeApplicationID, url, pdfBase64) {
  if (pdfBase64) {
    try {
      const response = await extensionAPI.runtime.sendNativeMessage(nativeApplicationID, {
        action: "storeRemotePDFHandoff",
        url,
        pdfBase64
      });
      if (response?.ok && response.openURL) {
        return { openURL: response.openURL, sent: response.sent === "file" ? "file" : "link" };
      }
    } catch {
      // Too big for the message or refused: the link still goes through below.
    }
  }
  const response = await extensionAPI.runtime.sendNativeMessage(nativeApplicationID, {
    action: "storeRemotePDFHandoff",
    url
  });
  if (!response || !response.ok || !response.openURL) {
    throw new Error(response?.error || "Unable to send this PDF to Spoken Margins.");
  }
  return { openURL: response.openURL, sent: "link" };
}

// What the popup says before it opens the app for a PDF sent by link.
export const PDF_LINK_NOTICE = "Sent this PDF’s link. Spoken Margins downloads it again without Safari’s sign-in, "
  + "so if it doesn’t arrive, tap Share in Safari and choose Spoken Margins.";

export async function openNativeApp(extensionAPI, openURL) {
  const tab = await activeTab(extensionAPI);
  await extensionAPI.tabs.update(tab.id, { url: openURL });
}
