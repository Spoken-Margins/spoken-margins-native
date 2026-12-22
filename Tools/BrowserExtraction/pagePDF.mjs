// #271: Safari has the PDF it is showing, but a fresh download of the same link can
// return something else (PubMed Central answers with an HTML "Preparing to download" page).
// Read the bytes from inside the page, with its cookies, so the app never downloads it again.
// Shared by the share sheet's preprocessor and the Safari extension's toolbar button.
// Over the cap, or on any error, the answer is null and the caller sends only the link.
export const maximumPagePDFBytes = 15 * 1024 * 1024;
const pagePDFTimeoutMs = 8000;

function hasPDFSignature(bytes) {
  const signature = [0x25, 0x50, 0x44, 0x46, 0x2d]; // "%PDF-"
  const limit = Math.min(bytes.length - signature.length, 1024);
  for (let start = 0; start <= limit; start += 1) {
    if (signature.every((value, offset) => bytes[start + offset] === value)) return true;
  }
  return false;
}

function base64FromBytes(bytes) {
  let binary = "";
  const chunkSize = 0x8000;
  for (let start = 0; start < bytes.length; start += chunkSize) {
    binary += String.fromCharCode.apply(null, bytes.subarray(start, start + chunkSize));
  }
  return btoa(binary);
}

function cancelQuietly(stream) {
  try {
    stream?.cancel?.()?.catch?.(() => {});
  } catch {
    // Already closed or locked: nothing left to release.
  }
}

// Reads at most the cap, so an oversized or endless answer never fills the page's memory.
async function boundedBody(response) {
  const body = response.body;
  if (!body || typeof body.getReader !== "function") {
    // No stream to count while reading: trust only a declared length under the cap.
    const declaredLength = Number(response.headers?.get?.("content-length") || 0);
    if (declaredLength <= 0 || declaredLength > maximumPagePDFBytes) return null;
    const bytes = new Uint8Array(await response.arrayBuffer());
    return bytes.length > maximumPagePDFBytes ? null : bytes;
  }
  const reader = body.getReader();
  const chunks = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > maximumPagePDFBytes) {
      cancelQuietly(reader);
      return null;
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return bytes;
}

// `acceptFinalURL`, when given, sees the address the answer finally came from (after any
// redirect) and refuses it before a byte is read. The share sheet passes none.
export async function pagePDFBase64(documentURL, { acceptFinalURL } = {}) {
  if (typeof fetch !== "function" || typeof btoa !== "function") return null;
  const controller = typeof AbortController === "function" ? new AbortController() : null;
  const timer = controller ? setTimeout(() => controller.abort(), pagePDFTimeoutMs) : null;
  try {
    const response = await fetch(documentURL, {
      credentials: "include",
      cache: "force-cache",
      signal: controller?.signal
    });
    const declaredLength = Number(response.headers?.get?.("content-length") || 0);
    const refusedFinalURL = typeof acceptFinalURL === "function" && !acceptFinalURL(String(response.url || ""));
    if (!response.ok || declaredLength > maximumPagePDFBytes || refusedFinalURL) {
      cancelQuietly(response.body);
      return null;
    }
    const bytes = await boundedBody(response);
    if (!bytes || bytes.length === 0 || !hasPDFSignature(bytes)) return null;
    return base64FromBytes(bytes);
  } catch {
    return null;
  } finally {
    if (timer) clearTimeout(timer);
  }
}
