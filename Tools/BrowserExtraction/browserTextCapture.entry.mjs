import {
  captureReadablePage,
  normalizeWhitespace,
  sourceMetadata
} from "./browserExtractionCore.mjs";
import { pagePDFBase64 } from "./pagePDF.mjs";

// #6520: the toolbar button reads the PDF the tab has open, as the share sheet does (#271),
// but only from the page's own origin, asked for and answered: a PDF embedded from another
// origin is never requested, and an answer redirected to another origin is dropped unread
// (the request still went, as the browser's own redirect). Either way the link goes instead.
function readSameOriginPagePDF(globalRef, pdfURL) {
  let target;
  try {
    target = new URL(String(pdfURL));
  } catch {
    return Promise.resolve(null);
  }
  const pageOrigin = String(globalRef.location?.origin || "");
  if (target.protocol !== "https:" || target.origin !== pageOrigin) {
    return Promise.resolve(null);
  }
  return pagePDFBase64(target.href, {
    acceptFinalURL: (finalURL) => {
      try {
        return new URL(finalURL).origin === pageOrigin;
      } catch {
        return false;
      }
    }
  });
}

(function attachSpokenMarginsBrowserTextCapture(globalRef) {
  "use strict";

  globalRef.SpokenMarginsBrowserTextCapture = {
    normalizeWhitespace,
    sourceMetadata,
    captureReadablePage: (documentRef) => captureReadablePage(globalRef, documentRef),
    readPagePDF: (pdfURL) => readSameOriginPagePDF(globalRef, pdfURL)
  };
})(globalThis);
