#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The sender's manage secret for one share link (#6274): 32 random bytes, kept only on the sender's phone as 64
/// lowercase hex characters, never in the link. The server keeps only its SHA-256 (`hash`), sent once as the
/// `Sm-Manage-Hash` header when the link is made; the secret itself goes to the server only to withdraw the link, as a
/// Bearer token. The same shapes as a club's proof and its hash; held to
/// `research/B4/contracts/fixtures/share-link-manage-secret.json`.
public struct ShareLinkManageSecret: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The upload's header for the hash. A header, not a multipart part: a server from before #6274 refuses unknown
    /// parts but ignores an unknown header, so a link is still made against it (it just can't be withdrawn).
    public static let header = "Sm-Manage-Hash"
    static let byteCount = 32

    /// 64 lowercase hex characters.
    public let secret: String
    /// SHA-256 of the 32 secret bytes, in lowercase hex: what the server keeps.
    public let hash: String

    /// A secret read back from the phone's file; nil for anything that is not 64 lowercase hex characters.
    public init?(hex: String) {
        guard Self.isHex64(hex), let bytes = Self.bytes(hex) else { return nil }
        secret = hex
        hash = Self.hex(Data(SHA256.hash(data: bytes)))
    }

    /// A new secret for a new link.
    public static func random() -> ShareLinkManageSecret {
        let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        // 32 bytes always make 64 hex characters.
        return ShareLinkManageSecret(hex: hex(bytes))!
    }

    /// Never prints the secret, so a stray `print` or log line can't leak it.
    public var description: String { "ShareLinkManageSecret(…)" }
    public var debugDescription: String { description }

    static func isHex64(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    private static func bytes(_ hex: String) -> Data? {
        var data = Data(capacity: hex.utf8.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    static func hex(_ bytes: Data) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// What the server answered a withdrawal (#6274), and the friend's side of it.
public enum ShareLinkWithdrawal {
    /// What the sender's row says after asking. Only `.withdrawn` ever says the link no longer opens.
    public enum Outcome: Equatable, Sendable {
        /// 200 `{"withdrawn":true}`: the server ended the link (or had already). It no longer opens.
        case withdrawn
        /// The server's own 404 (`{"error":"not_found"}`): it keeps no hash for this link (made before #6274 reached
        /// the server) or not this secret. The link is untouched and ends on its own day.
        case cantWithdraw
        /// Any other 404 or a 405: no withdraw route there (a server from before #6274, or something in between). The
        /// same words as `cantWithdraw`, but the secret is kept, so it can be tried again once the server knows the route.
        case noRoute
        /// 429: the per-network hour is used up.
        case tooManyTries
        /// 503: share links are switched off on the server for now. Nothing changed.
        case switchedOff
        /// No answer, a timeout, a 5xx, or anything else the phone can't read as the server's own answer. Nothing is
        /// claimed: the link may still open.
        case couldNotConnect
    }

    /// The outcome for one answer of `POST /api/v1/links/{id}/withdraw`.
    public static func outcome(status: Int, body: Data) -> Outcome {
        switch status {
        case 200:
            struct Answer: Decodable { let withdrawn: Bool }
            // A 200 that isn't the server's answer (a captive portal's page) is never read as done.
            return (try? JSONDecoder().decode(Answer.self, from: body))?.withdrawn == true ? .withdrawn : .couldNotConnect
        case 404:
            return errorCode(body) == "not_found" ? .cantWithdraw : .noRoute
        case 405:
            return .noRoute
        case 429:
            return .tooManyTries
        case 503:
            return .switchedOff
        default:
            return .couldNotConnect
        }
    }

    /// Whether a 410's body says the sender withdrew the link (`{"error":"withdrawn"}`), for the friend's words.
    public static func saysWithdrawn(_ body: Data) -> Bool {
        errorCode(body) == "withdrawn"
    }

    private static func errorCode(_ body: Data) -> String? {
        struct Failure: Decodable { let error: String }
        return (try? JSONDecoder().decode(Failure.self, from: body))?.error
    }
}

/// Asks the link server to withdraw one link (#6274). One request, nothing retried on its own: the sender taps again.
public struct ShareLinkWithdrawClient: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (status: Int, body: Data)

    private let host: String
    private let transport: Transport

    public init(host: String = ProductServer.host, transport: @escaping Transport) {
        self.host = host
        self.transport = transport
    }

    func url(id: String) -> URL {
        ProductServer.url(host: host, path: "\(ShareLinkClient.linksPath)/\(id)/withdraw")
    }

    public func withdraw(id: String, secret: ShareLinkManageSecret) async -> ShareLinkWithdrawal.Outcome {
        guard ShareLinkURL.isID(id) else { return .cantWithdraw }
        var request = URLRequest(url: url(id: id))
        request.httpMethod = "POST"
        request.setValue("Bearer \(secret.secret)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        guard let response = try? await transport(request) else { return .couldNotConnect }
        return ShareLinkWithdrawal.outcome(status: response.status, body: response.body)
    }

    #if !canImport(FoundationNetworking)
    /// The anonymous public transport: no cookies, no cache, no redirects, the pinned host only.
    public static let live = ShareLinkWithdrawClient(transport: { try await BridgePublicTransport.send($0) })
    #endif
}

/// The manage secrets' file: `Application Support/sent-share-link-secrets.json`, beside the sent-link records,
/// `{linkID: secret}`. Its own file, not a field of `sent-share-links.json`, because the previous build rewrites that
/// file and would drop a field it doesn't know (#6274, Default 2). It follows the records through backups and deletes.
/// A corrupt file reads as empty; entries that are not a link id and a secret are dropped.
public struct SentShareLinkSecretFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The file beside `records`.
    public init(besideRecords records: SentShareLinkFile) {
        url = records.url.deletingLastPathComponent().appendingPathComponent("sent-share-link-secrets.json")
    }

    public func load() -> [String: ShareLinkManageSecret] {
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        var secrets: [String: ShareLinkManageSecret] = [:]
        for (id, hex) in stored where ShareLinkURL.isID(id) {
            if let secret = ShareLinkManageSecret(hex: hex) { secrets[id] = secret }
        }
        return secrets
    }

    public func save(_ secrets: [String: ShareLinkManageSecret]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(secrets.mapValues(\.secret))
        #if os(iOS) || os(watchOS) || os(tvOS) || os(visionOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }
}

/// One row of the "Links you sent" sheet (#6274): the day and time the link was sent, what is known about it, and
/// whether it can be withdrawn. Rows never reorder, leave or change height while the sheet is open; only the second
/// line and the button change.
public struct SentLinksSheetRow: Equatable, Sendable, Identifiable {
    /// Where one row's withdrawal stands.
    public enum Step: Equatable, Sendable {
        case ready
        case working
        case done(ShareLinkWithdrawal.Outcome)
    }

    /// How the app draws the second line.
    public enum Tone: Equatable, Sendable {
        /// Secondary text; with `showsOpenedIcon`, an open envelope first.
        case plain
        /// A check mark first, primary text: the link no longer opens.
        case withdrawn
        /// A warning sign first, the warning colour: nothing changed, try again.
        case warning
    }

    public let id: String
    /// "Today, 9:14 PM", "Yesterday, 8:50 AM", "Dec 2, 6:05 PM".
    public let headline: String
    public let detail: String
    public let tone: Tone
    public let showsOpenedIcon: Bool
    /// The Withdraw button is there (as a spinner while `isWorking`).
    public let offersWithdraw: Bool
    public let isWorking: Bool
    /// VoiceOver: "Withdraw the link sent yesterday at 9:14 PM".
    public let withdrawAccessibilityLabel: String

    public static let withdrawnWords = "Withdrawn · no longer opens"
    /// The confirmation's message: the link stops opening and its content is deleted for good, said before the tap.
    public static let confirmMessage = "It stops opening, for everyone, and what it holds is deleted from the server for good. Anyone who already opened it, or got the file with it, keeps what they have."
    public static let couldNotConnectWords = "Couldn't connect. Try again."
    public static let tooManyTriesWords = "Too many tries. Try again in an hour."
    public static let switchedOffWords = "Links are switched off for now. Try again later."

    public static func make(record: SentShareLink, canWithdraw: Bool, step: Step, receiptsOn: Bool, now: Date,
                            calendar: Calendar = .current, locale: Locale = .current) -> SentLinksSheetRow {
        let (shown, spoken) = SentLinkLine.sentWords(record.createdAt, now: now, calendar: calendar, locale: locale)
        let time = timeWords(record.createdAt, calendar: calendar, locale: locale)
        let headline = "\(shown.prefix(1).uppercased())\(shown.dropFirst()), \(time)"
        let ends = "ends " + dayWords(record.expiresAt, now: now, calendar: calendar, locale: locale)
        let opened = receiptsOn && record.opened
        let plain = opened ? "Opened · \(ends)" : ends
        var detail = plain, tone = Tone.plain, offers = canWithdraw, icon = opened
        switch step {
        case .ready, .working:
            // A link with no secret was made on a server that keeps no hash for it: no button, and no words
            // about withdrawing at all, so the row reads as the line did before (#6274).
            break
        case .done(.withdrawn):
            (detail, tone, offers, icon) = (withdrawnWords, .withdrawn, false, false)
        case .done(.cantWithdraw):
            (detail, offers, icon) = ("Can't be withdrawn · \(ends)", false, false)
        case .done(.couldNotConnect), .done(.noRoute):
            // No route: the server that stored the hash no longer knows withdrawals (rolled back). The secret is
            // kept, so the row says try again, never a lasting "can't".
            (detail, tone, icon) = (couldNotConnectWords, .warning, false)
        case .done(.tooManyTries):
            (detail, tone, icon) = (tooManyTriesWords, .warning, false)
        case .done(.switchedOff):
            (detail, tone, icon) = (switchedOffWords, .warning, false)
        }
        return SentLinksSheetRow(
            id: record.id, headline: headline, detail: detail, tone: tone, showsOpenedIcon: icon,
            offersWithdraw: offers, isWorking: offers && step == .working,
            withdrawAccessibilityLabel: "Withdraw the link sent \(spoken) at \(time)"
        )
    }

    /// The rows for `itemID`'s live links, newest first.
    public static func rows(records: [SentShareLink], itemID: String, withdrawable: Set<String>, steps: [String: Step],
                            receiptsOn: Bool, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> [SentLinksSheetRow] {
        records.filter { $0.itemID == itemID && $0.isLive(at: now) }
            .sorted { $0.createdAt > $1.createdAt }
            .map {
                make(record: $0, canWithdraw: withdrawable.contains($0.id), step: steps[$0.id] ?? .ready,
                     receiptsOn: receiptsOn, now: now, calendar: calendar, locale: locale)
            }
    }

    static func timeWords(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// "Jan 20": a link ends at most 30 days ahead, so the year is shown only for a date over half a year away.
    static func dayWords(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        let near = abs(date.timeIntervalSince(now)) < 183 * 24 * 60 * 60
        formatter.setLocalizedDateFormatFromTemplate(near ? "MMMd" : "MMMdy")
        return formatter.string(from: date)
    }
}
