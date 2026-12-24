import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SessionKit
import SessionKitFeeds

/// Readwise and Zotero. Kotlin keeps the token in Android Keystore and passes it with each call; it is never written here.
extension NotesHandlers {
    /// Tests replace this with a fake server.
    nonisolated(unsafe) static var transport: ReadLaterClient.Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    struct Token: Decodable { let token: String }
    struct Sent: Encodable { let sent: Int; let message: String; let failed: Bool }
    struct ZoteroAccount: Encodable { let userID: Int; let username: String?; let canSendNotes: Bool }
    struct ZoteroUser: Decodable { let key: String; let userID: Int }
    struct ZoteroUserOnly: Decodable { let userID: Int }
    struct SkippedPaper: Encodable { let itemId: String; let title: String; let reason: String; let canAddDOI: Bool }
    struct ZoteroStatus: Encodable { let notes: Int; let skipped: [SkippedPaper] }
    struct AddDOI: Decodable { let userID: Int; let itemId: String; let doi: String }
    struct Added: Encodable { let accepted: Bool }

    static func readwiseLedger() throws -> ReadwiseSentLedger {
        ReadwiseSentLedger(fileURL: try directory(CoreContext.current()).appendingPathComponent("readwise-sent.json"))
    }

    static func zoteroLedger() throws -> ZoteroSentLedger {
        ZoteroSentLedger(fileURL: ZoteroSentLedger.fileURL(applicationSupport: try CoreContext.current().files))
    }

    static func zoteroStatus(userID: Int) throws -> ZoteroStatus {
        let account = try zoteroLedger().account(userID: userID)
        let skipped = account.papers.compactMap { itemId, paper -> SkippedPaper? in
            guard let skip = paper.skip else { return nil }
            let reason = switch skip {
            case .notInMyLibrary: "Not in My Library"
            case .severalEntries: "Several entries share its DOI"
            case .noDOI: "The PDF has no DOI"
            case .refused: "Zotero refused the note"
            }
            return SkippedPaper(itemId: itemId, title: paper.title, reason: reason, canAddDOI: skip == .noDOI)
        }.sorted { ($0.title, $0.itemId) < ($1.title, $1.itemId) }
        return ZoteroStatus(notes: account.notes.values.filter(\.isInZotero).count, skipped: skipped)
    }

    static func zoteroMessage(_ outcome: ZoteroPassOutcome) -> String {
        switch outcome.stop {
        case .keyRefused?: return "Zotero refused the key. Disconnect and connect with a new one."
        case .rateLimited?, .backoff?: return "Zotero asked us to wait. Send again in a few minutes."
        case .offline?: return "No connection. Send again when you're online."
        case .http(let code)?: return "Zotero had a problem (\(code)). Send again later."
        case .unreadableReply?: return "Zotero's reply couldn't be read. Send again later."
        case nil:
            let count = outcome.created + outcome.updated
            return count == 0 ? "Nothing new to send." : "\(count) \(count == 1 ? "note" : "notes") sent to Zotero."
        }
    }

    static let serviceTable: [String: CoreHandler] = [
        "notes.readwise.send": method { (input: Token) async throws -> Sent in
            let store = try CoreContext.current().store
            let ledger = try readwiseLedger()
            let highlights = try ReadwiseHighlightGatherer.highlights(
                sessions: store.loadSessions(), repository: store, skipping: ledger.sentKeys())
            do {
                let report = try await ReadwiseHighlightSyncPass.run(
                    highlights, token: input.token, client: ReadwiseHighlightClient(transport: transport), ledger: ledger)
                let message = ReadwiseSyncReport.statusLine(lastSummary: report.summary, sentAt: nil, checkedAt: clock())
                return Sent(sent: report.sent, message: message, failed: false)
            } catch let error as ReadwiseHighlightError {
                return Sent(sent: 0, message: error.localizedDescription, failed: true)
            } catch is URLError {
                return Sent(sent: 0, message: "No connection. Send again when you're online.", failed: true)
            }
        },
        // A new connection starts with nothing sent to it (#1467).
        "notes.readwise.disconnect": method { (_: Nothing) in
            try readwiseLedger().startNewDestination()
            return Nothing()
        },
        "notes.zotero.check": method { (input: Token) async throws -> ZoteroAccount in
            switch ZoteroConnectionInput.validate(apiKey: input.token) {
            case .failure(let problem): throw CoreFailure("bad_key", problem.message)
            case .success(let key):
                do {
                    let access = try await ZoteroNotesAPI.checkKey(key, transport: transport)
                    return ZoteroAccount(userID: access.userID, username: access.username, canSendNotes: access.canSendNotes)
                } catch ZoteroAPIError.keyRefused {
                    throw CoreFailure("key_refused", "Zotero refused that key.")
                } catch {
                    throw CoreFailure("zotero_unreachable", "Zotero couldn't be reached. Try again when you're online.")
                }
            }
        },
        "notes.zotero.send": method { (input: ZoteroUser) async throws -> Sent in
            let store = try CoreContext.current().store
            let gathering = try ZoteroMarginGatherer.gather(sessions: store.loadSessions(), repository: store)
            let api = ZoteroNotesAPI(transport: transport, apiKey: input.key, userID: input.userID)
            do {
                let outcome = try await ZoteroNoteSyncPass.run(gathering: gathering, api: api, ledger: zoteroLedger())
                return Sent(sent: outcome.created + outcome.updated, message: zoteroMessage(outcome), failed: outcome.stop != nil)
            } catch ZoteroSentLedger.LedgerError.unreadable {
                return Sent(sent: 0, message: "The record of what was sent can't be read, so nothing was sent.", failed: true)
            }
        },
        "notes.zotero.status": method { (input: ZoteroUserOnly) in try zoteroStatus(userID: input.userID) },
        "notes.zotero.addDOI": method { (input: AddDOI) in
            Added(accepted: try zoteroLedger().addDOI(input.doi, itemId: input.itemId, userID: input.userID))
        },
    ]
}
