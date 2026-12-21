import {
  PDF_LINK_NOTICE,
  canRetry,
  capturePage,
  openNativeApp,
  storePayload,
  storeRemotePDF
} from "./popupCore.mjs";

(function attachSpokenMarginsPopup(globalRef) {
  "use strict";

  const extensionAPI = globalRef.browser || globalRef.chrome;
  const nativeApplicationID = "com.spokenmargins.native.browsertext";
  const status = globalRef.document.getElementById("status");
  const readablePageButton = globalRef.document.getElementById("readablePageButton");

  function setStatus(message) {
    status.textContent = message || "";
  }

  async function run() {
    readablePageButton.disabled = true;
    readablePageButton.hidden = true;
    setStatus("Sending to Spoken Margins...");
    try {
      const capture = await capturePage(extensionAPI);
      if (capture.pdfURL) {
        const stored = await storeRemotePDF(extensionAPI, nativeApplicationID, capture.pdfURL, capture.pdfBase64);
        // #6520: a link is downloaded again without Safari's sign-in, so say so.
        setStatus(stored.sent === "file" ? "Opening Spoken Margins." : PDF_LINK_NOTICE);
        await openNativeApp(extensionAPI, stored.openURL);
        return;
      }
      const openURL = await storePayload(extensionAPI, nativeApplicationID, capture.payload);
      await openNativeApp(extensionAPI, openURL);
      setStatus("Opening Spoken Margins.");
    } catch (error) {
      setStatus(error instanceof Error ? error.message : String(error));
      readablePageButton.disabled = false;
      readablePageButton.hidden = !canRetry(error);
    }
  }

  readablePageButton.addEventListener("click", () => { void run(); });
  void run();
})(globalThis);
