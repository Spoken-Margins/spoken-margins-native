import Foundation
import SafariServices

final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    #if SPOKEN_MARGINS_LEGACY
    private static let appGroupIdentifier = "group.com.spokenmargins.native.legacy"
    private static let appURLScheme = "spokenmargins-legacy"
    #else
    private static let appGroupIdentifier = "group.com.spokenmargins.native"
    private static let appURLScheme = "spokenmargins"
    #endif
    private static let payloadDirectoryName = "BrowserTextHandoffs"

    func beginRequest(with context: NSExtensionContext) {
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: responseMessage(for: context)]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }

    private func responseMessage(for context: NSExtensionContext) -> [String: Any] {
        guard let item = context.inputItems.first as? NSExtensionItem,
              let message = item.userInfo?[SFExtensionMessageKey] as? [String: Any] else {
            return errorResponse("Unsupported browser text extension message.")
        }
        if message["action"] as? String == "storeRemotePDFHandoff" {
            return storeRemotePDFHandoff(urlString: message["url"] as? String, pdfBase64: message["pdfBase64"] as? String)
        }
        guard message["action"] as? String == "storeBrowserTextPayload",
              var payload = message["payload"] as? [String: Any] else {
            return errorResponse("Unsupported browser text extension message.")
        }

        let payloadID = sanitizedPayloadID(payload["id"] as? String)
        payload["id"] = payloadID
        payload["schemaVersion"] = payload["schemaVersion"] as? String ?? "browser-text-handoff.v1"
        payload["createdAt"] = payload["createdAt"] as? String ?? ISO8601DateFormatter().string(from: Date())

        do {
            guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier) else {
                return errorResponse("App Group container is unavailable.")
            }
            let directoryURL = containerURL.appendingPathComponent(Self.payloadDirectoryName, isDirectory: true)
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let payloadURL = directoryURL.appendingPathComponent(payloadID).appendingPathExtension("json")
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: payloadURL, options: [.atomic])
            return [
                "ok": true,
                "payloadId": payloadID,
                "openURL": "\(Self.appURLScheme)://browser-text?payloadId=\(payloadID)"
            ]
        } catch {
            return errorResponse(ListenerErrorText.line(prefix: "Unable to store browser text payload:", error: error))
        }
    }

    /// A PDF tab is handed to the app's PDF import (#658). When the page read the PDF with its own cookies, its bytes
    /// are saved to the App Group and handed off as a file, as the share sheet does (#271, #6520), so the app never
    /// downloads a link that needs Safari's sign-in. Otherwise, or when the bytes aren't a PDF or can't be saved, the
    /// link goes as before. `sent` tells the popup which, so it can say when the app will download the link again.
    private func storeRemotePDFHandoff(urlString: String?, pdfBase64: String?) -> [String: Any] {
        guard let urlString,
              let url = URL(string: urlString),
              url.scheme?.lowercased() == "https",
              url.host != nil else {
            return errorResponse("Only PDFs on an https:// address can be sent to Spoken Margins.")
        }
        do {
            let store = try SourceLinkHandoffStore.appGroup()
            if let fileHandoff = pagePDFHandoff(pdfBase64, from: url, store: store) {
                do {
                    let payloadID = try store.save(fileHandoff.handoff)
                    return handoffResponse(payloadID: payloadID, sent: "file")
                } catch {
                    store.deleteManagedPDF(at: fileHandoff.fileURL)
                }
            }
            let handoff = SourceLinkHandoff(
                id: "source-link-\(UUID().uuidString)",
                inputURL: url.absoluteString,
                sourceSurface: SourceLinkHandoff.safariExtensionPDFSurface,
                startSession: true
            )
            let payloadID = try store.save(handoff)
            return handoffResponse(payloadID: payloadID, sent: "link")
        } catch {
            return errorResponse(ListenerErrorText.line(prefix: "Unable to send this PDF to Spoken Margins:", error: error))
        }
    }

    /// The page's PDF saved to the App Group, with the handoff the app's shared-PDF import reads. Nil when the page sent
    /// none, the text is longer than the 15 MB cap allows (refused before decoding), the bytes aren't a PDF, or saving
    /// failed. The file is named from the address's last part only. The handoff keeps the page's address, the one the
    /// link route sent, so the item records it as its source (#6520); an older app ignores it and imports the file.
    private func pagePDFHandoff(
        _ pdfBase64: String?, from url: URL, store: SourceLinkHandoffStore
    ) -> (handoff: SourceLinkHandoff, fileURL: URL)? {
        guard let data = ToolbarPDFHandoff.pdfData(fromBase64: pdfBase64) else { return nil }
        let name = url.lastPathComponent
        guard let fileURL = try? store.savePDF(data: data, suggestedFilename: name.isEmpty || name == "/" ? nil : name) else {
            return nil
        }
        let handoff = SourceLinkHandoff(
            id: "source-link-\(UUID().uuidString)",
            inputURL: fileURL.absoluteString,
            sourceSurface: "share_sheet_pdf_file",
            startSession: true,
            sourceAddress: ToolbarPDFHandoff.webSourceAddress(url.absoluteString)
        )
        return (handoff, fileURL)
    }

    private func handoffResponse(payloadID: String, sent: String) -> [String: Any] {
        [
            "ok": true,
            "payloadId": payloadID,
            "sent": sent,
            "openURL": SourceLinkHandoffURL.url(forPayloadID: payloadID).absoluteString
        ]
    }

    private func sanitizedPayloadID(_ rawID: String?) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let cleaned = rawID?
            .unicodeScalars
            .filter { allowed.contains($0) }
            .map(String.init)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return cleaned.isEmpty ? UUID().uuidString : cleaned
    }

    private func errorResponse(_ message: String) -> [String: Any] {
        [
            "ok": false,
            "error": message
        ]
    }
}
