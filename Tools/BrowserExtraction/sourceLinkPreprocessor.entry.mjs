import { extractReadableMarkdown, isDataBlob, openingMark, readableParagraphsOutsideChrome, sourceMetadata } from "./browserExtractionCore.mjs";
import { pagePDFBase64 } from "./pagePDF.mjs";

// #5338: Safari hands the result to the share extension as a property list, and a
// property list has no null. One null (a page with no author or date) and the whole
// result never arrives: the extension's loadItem gets nil and refuses the share.
// So only strings, finite numbers, booleans, arrays and plain objects go across;
// a missing value is left out, which the extension already reads as "none".
function propertyListSafe(value) {
  if (value === null || value === undefined) return undefined;
  if (typeof value === "string" || typeof value === "boolean") return value;
  if (typeof value === "number") return Number.isFinite(value) ? value : undefined;
  if (Array.isArray(value)) {
    return value.map(propertyListSafe).filter((item) => item !== undefined);
  }
  if (typeof value === "object") {
    const safe = {};
    for (const [key, item] of Object.entries(value)) {
      const kept = propertyListSafe(item);
      if (kept !== undefined) safe[key] = kept;
    }
    return safe;
  }
  return undefined;
}

function complete(argumentsObject, payload) {
  argumentsObject.completionFunction(propertyListSafe(payload));
}

function completeWithPagePDF(argumentsObject, payload) {
  if (!payload.isPDFDocument || typeof fetch !== "function") {
    complete(argumentsObject, payload);
    return;
  }
  pagePDFBase64(payload.documentURL).then(
    (encoded) => {
      if (encoded) payload.pdfBase64 = encoded;
      complete(argumentsObject, payload);
    },
    () => complete(argumentsObject, payload)
  );
}

globalThis.SourceLinkPreprocessor = function SourceLinkPreprocessor() {};

globalThis.SourceLinkPreprocessor.prototype = {
  run(argumentsObject) {
    try {
      const { markdown, result } = extractReadableMarkdown(document);
      const source = sourceMetadata(document, result);
      const canonicalElement = document.querySelector("link[rel='canonical']");
      completeWithPagePDF(argumentsObject, {
        url: window.location.href,
        documentURL: document.URL,
        canonicalURL: canonicalElement?.href || "",
        contentType: document.contentType || "",
        isPDFDocument: String(document.contentType || "").toLowerCase() === "application/pdf",
        title: source.title,
        author: source.author,
        publishedAt: source.publishedAt,
        markdown,
        contentFormat: "markdown",
        opening: openingMark(document, markdown),
        extractor: "defuddle",
        extractorVersion: "0.19.5",
        networkFallback: false
      });
    } catch (error) {
      // Never a script's text: a script-drawn page's body can be only its JSON (#5810).
      // Paragraphs kept: this is saved as plain_text, one paragraph per break.
      const bodyText = readableParagraphsOutsideChrome(document);
      const fallbackText = isDataBlob(bodyText) ? "" : bodyText;
      completeWithPagePDF(argumentsObject, {
        url: window.location.href,
        documentURL: document.URL,
        contentType: document.contentType || "",
        isPDFDocument: String(document.contentType || "").toLowerCase() === "application/pdf",
        title: document.title || "Shared Web Page",
        text: fallbackText,
        contentFormat: "plain_text",
        extractionError: String(error?.message || error)
      });
    }
  },

  finalize() {}
};

// Safari looks up this exact global instance after evaluating the configured
// NSExtensionJavaScriptPreprocessingFile.
globalThis.ExtensionPreprocessingJS = new globalThis.SourceLinkPreprocessor();
