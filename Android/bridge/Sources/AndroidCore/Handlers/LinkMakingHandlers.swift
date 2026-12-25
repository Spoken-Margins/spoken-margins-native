import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// Making share links on Android (#6991). Kotlin proves the install to the server (Play Integrity and a Keystore
/// key) and gets the sender check's answer; everything about the link itself is SessionKit's, as on the iPhone.
enum LinkMakingHandlers {
    struct Consent: Encodable { let agreed: Bool; let title: String; let message: String; let accept: String; let decline: String }
    struct Answer: Decodable { let status: Int; let body: String }
    struct Standing: Encodable { let permit: String?; let message: String?; let notice: String? }
    struct Make: Decodable { let export: PacketHandlers.Export; let permit: String }
    /// `url` when a link was made; `message` says why not. `attachFile`: the friend also needs the file.
    struct Made: Encodable { let url: String?; let message: String?; let attachFile: Bool; let packetPath: String? }
    struct Sent: Decodable { let itemId: String; let timeZone: String; let ask: Bool }
    struct Row: Encodable { let id: String; let headline: String; let detail: String; let canStop: Bool; let confirm: String }
    struct LinkID: Decodable { let id: String }
    struct Stopped: Encodable { let stopped: Bool; let message: String }
    struct Collected: Encodable { let message: String?; let itemId: String? }

    /// Bump when the words below, or what a link sends, change.
    static let consentVersion = 1

    static let consentMessage = """
        A link puts your Margins on our server so your friend can open them in a browser. Before anything leaves \
        your phone, the Margins, their audio and text, a short excerpt of the source around each one, the source's \
        title and address, and your name if you typed one are locked with a key that is only in the link. We can't \
        read them. Anyone who has the link can. The link stops working after 30 days.

        Your friend can answer through the link. Their answers are locked the same way, wait on our server until your \
        phone collects them or the link ends, and only your phone can open them.

        When your friend opens the Margins, their browser or app can tell our server the link was opened, and you \
        see "Opened" here. It is deleted with the link.

        To make a link, this app makes a key on your phone and asks Google to confirm that the app and phone are \
        genuine. Google sees each of those checks. Our server keeps the key's public half, which holds no name, to \
        tie each link to this install, limit how many it makes a day, and count reports of its links. It is \
        forgotten after 90 days without use.

        It also sends a scrambled form of the ID Android gives this app on your phone, so that reports of your links \
        still count after the app is deleted and installed again. It holds no name. Our server keeps it only while a \
        link lasts, unless one was reported: then a note of that stays.

        You can send the file instead. It goes straight to your friend and never touches our server.
        """

    static let table: [String: CoreHandler] = [
        "links.consent": method { (_: Nothing) in
            Consent(agreed: try agreed(), title: ShareLinkConsentCopy.title, message: consentMessage,
                    accept: ShareLinkConsentCopy.accept, decline: ShareLinkConsentCopy.decline)
        },
        "links.agree": method { (_: Nothing) in
            let file = try folder().appendingPathComponent("link-consent")
            try String(consentVersion).write(to: file, atomically: true, encoding: .utf8)
            return Nothing()
        },
        "links.standing": method { (input: Answer) in standing(input) },
        "links.make": method { (input: Make) in try await make(input) },
        "links.sent": method { (input: Sent) in try await sent(input) },
        "links.stop": method { (input: LinkID) in try await stop(input.id) },
        "links.collect": method { (_: Nothing) in try await collect() },
    ]

    // MARK: Files

    private static func folder() throws -> URL {
        let folder = try CoreContext.current().files.appendingPathComponent("SpokenMargins/ShareLinks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func agreed() throws -> Bool {
        (try? String(contentsOf: folder().appendingPathComponent("link-consent"), encoding: .utf8)) == String(consentVersion)
    }

    private static func records() throws -> SentShareLinkFile {
        SentShareLinkFile(url: try folder().appendingPathComponent("sent-share-links.json"))
    }

    // MARK: The sender check

    private static let notNow = "Links aren't available right now. Send a file instead."

    private static func standing(_ answer: Answer) -> Standing {
        func no(_ message: String, notice: String? = nil) -> Standing { Standing(permit: nil, message: message, notice: notice) }
        let body = Data(answer.body.utf8)
        switch answer.status {
        case 0: return no("This phone can't reach the server. Try again, or send a file.")
        case 200: break
        case 429: return no("Couldn't make a link right now. Try again in a little while, or send a file.")
        case 401, 403: return no("Links can't be made from this phone right now. You can still send a file.")
        default: return no(notNow)
        }
        struct Limit: Decodable { let dailyLimit: Bool? }
        if (try? JSONDecoder().decode(Limit.self, from: body))?.dailyLimit == true {
            return no("This phone has made as many links as it can today. Send a file, or try again tomorrow.")
        }
        guard let standing = ShareLinkSenderCheck.standing(from: body) else { return no(notNow) }
        let notice = standing.hasTakedownNotice ? ShareLinkTakedownNotice.text : nil
        if let permit = standing.permit { return Standing(permit: permit, message: nil, notice: notice) }
        return no(standing.sharingEnded ? "Sharing links isn't available on this phone any more. You can still send a file."
                  : "Sharing links is paused for a while. You can still send a file.", notice: notice)
    }

    // MARK: Making

    private static func make(_ input: Make) async throws -> Made {
        func no(_ message: String) -> Made { Made(url: nil, message: message, attachFile: false, packetPath: nil) }
        guard try agreed() else { return no("Agree to how share links work first.") }
        let context = try CoreContext.current()
        let scratch = context.cache.appendingPathComponent("share-link/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Nothing is marked shared until the server has the packet.
        let written = try PacketHandlers.write(input.export)
        let packetURL = URL(fileURLWithPath: written.exported.path)
        var sent = false
        defer { if !sent { try? FileManager.default.removeItem(at: packetURL) } }
        let itemId = input.export.itemId
        let packet = try Data(contentsOf: packetURL)
        let package = try SpokenMarginsPackageArchive.read(from: packetURL, extractingAssetsTo: scratch)
        guard let digest = package.manifest.contentDigest else { return no(notNow) }
        let preview: ShareLinkPreview
        do { preview = try ShareLinkPacketPreview.preview(of: package) } catch {
            return no(ShareLinkFallback.nothingToSay.message)
        }
        let client = ShareLinkClient(
            consent: { true },
            senderCheck: { .standing(ShareLinkSenderStanding(
                permit: input.permit, sharingPausedUntil: nil, sharingEnded: false, hasTakedownNotice: false)) },
            post: { url, contentType, headers, body in
                var all = headers
                all["Content-Type"] = contentType
                return try await ClubHTTP.perform("POST", path: url.path, headers: all, body: body, maximumBytes: 64 << 10)
            })
        let made = await client.makeLink(
            packet: packet, preview: preview, linksState: .on, faultPolicy: .refuse,
            replyBox: .random(), manageSecret: .random())
        switch made.result {
        case .needsConsent: return no("Agree to how share links work first.")
        case .useFile(let fallback): return no(words(fallback))
        case .link(let url, let expiresAt):
            sent = true
            // The box's key lives only in its record, so a link that promises answers is offered only once it's kept.
            if let record = made.replyBoxRecord(itemId: itemId, sharedPackageDigest: digest) {
                do { try context.store.saveReplyBox(record) } catch { return no(notNow) }
            }
            // Last, so a failure above marks nothing.
            try? written.record()
            if let record = SentShareLink(link: url, serverExpiresAt: expiresAt, itemID: itemId, createdAt: Date()) {
                let file = try records()
                try? file.save(file.load(now: Date()) + [record])
                if let secret = made.manageSecret {
                    let secrets = SentShareLinkSecretFile(besideRecords: file)
                    var all = secrets.load()
                    all[record.id] = secret
                    try? secrets.save(all)
                }
            }
            return Made(url: url.absoluteString, message: nil,
                        attachFile: ShareLinkPacketPreview.needsCompanionFile(of: package, preview: preview),
                        packetPath: written.exported.path)
        }
    }

    /// The iPhone's sentences name the iPhone; these are the same outcomes for this phone.
    private static func words(_ fallback: ShareLinkFallback) -> String {
        switch fallback {
        case .tooLarge, .nothingToSay, .busy, .sharingPaused, .unavailable, .offline, .failed: fallback.message
        case .sharingEnded: "Sharing links isn't available on this phone any more. You can still send a file."
        case .clockWrong: "Check your phone's date and time, then try again. You can still send a file."
        case .updateNeeded: "Update Spoken Margins to share links. You can still send a file."
        case .notVerified, .cantVerify, .phoneCantMakeLinks: "Links can't be made from this phone right now. You can still send a file."
        }
    }

    // MARK: Sent links

    private static func sent(_ input: Sent) async throws -> [Row] {
        let file = try records()
        var all = file.load(now: Date())
        if input.ask {
            let client = ShareLinkOpenedClient(transport: transport)
            for record in ShareLinkOpenedPolicy.checksToRun(all.filter { $0.itemID == input.itemId }, receiptsOn: true, now: Date()) {
                guard let opened = await client.isOpened(id: record.id, token: record.token),
                      let index = all.firstIndex(where: { $0.id == record.id }) else { continue }
                all[index].opened = opened
                all[index].lastCheckedAt = Date()
            }
            try? file.save(all)
        }
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: input.timeZone) ?? calendar.timeZone
        let secrets = SentShareLinkSecretFile(besideRecords: file).load()
        return SentLinksSheetRow.rows(
            records: all, itemID: input.itemId, withdrawable: Set(secrets.keys), steps: [:], receiptsOn: true,
            now: Date(), calendar: calendar
        ).map { Row(id: $0.id, headline: $0.headline, detail: $0.detail, canStop: $0.offersWithdraw,
                      confirm: SentLinksSheetRow.confirmMessage) }
    }

    private static let transport: @Sendable (URLRequest) async throws -> (status: Int, body: Data) = { request in
        guard let url = request.url else { throw URLError(.badURL) }
        return try await ClubHTTP.perform(
            request.httpMethod ?? "GET", path: url.path, headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody, maximumBytes: 64 << 10)
    }

    private static func stop(_ id: String) async throws -> Stopped {
        let file = try records()
        let secrets = SentShareLinkSecretFile(besideRecords: file)
        var all = secrets.load()
        guard let secret = all[id] else { return Stopped(stopped: false, message: "This link can't be stopped.") }
        switch await ShareLinkWithdrawClient(transport: transport).withdraw(id: id, secret: secret) {
        case .withdrawn:
            all[id] = nil
            try? secrets.save(all)
            try? file.save(file.load(now: Date()).filter { $0.id != id })
            return Stopped(stopped: true, message: "The link is stopped. Friends can no longer open it.")
        case .couldNotConnect: return Stopped(stopped: false, message: "Couldn't connect. Try again.")
        case .tooManyTries: return Stopped(stopped: false, message: "Too many tries. Try again later.")
        case .cantWithdraw: return Stopped(stopped: false, message: "This link can't be stopped.")
        }
    }

    // MARK: Answers

    /// One pickup for the run of the app, so its two-minute pause between checks holds.
    private static let pickup = ReplyBoxPickup(
        client: ClubClient(send: ClubHTTP.clubSend),
        store: { try CoreContext.current().store },
        importer: AnswerImporter())

    private static func collect() async throws -> Collected {
        guard try agreed() else { return Collected(message: nil, itemId: nil) }
        let banner = await pickup.check(.becameActive).banner
        var item: String?
        if case .item(let id) = banner?.destination { item = id }
        return Collected(message: banner?.text, itemId: item)
    }

    /// The iPhone's quiet import: only an answer that lands on the shared item gets in (`ReplyBoxQuietImport`).
    private struct AnswerImporter: ReplyBoxImporting {
        func importAnswer(_ answer: ReplyBoxAnswer) async -> ReplyBoxImportOutcome {
            guard let context = try? CoreContext.current() else { return .notNow }
            let folder = context.cache.appendingPathComponent("answers/\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let path = folder.appendingPathComponent("answer.spokenmargins")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try answer.packet.write(to: path, options: .atomic)
            } catch { return .notNow }
            guard let contents = try? PacketHandlers.readPacket(path.path, into: folder.appendingPathComponent("assets")),
                  let digest = contents.manifest.contentDigest else { return .dropped(.unreadable) }
            do {
                let store = context.store
                var earlier: ReplyBoxQuietImport.EarlierImport?
                if let item = try PacketHandlers.alreadyImported(contents, store: store),
                   let layer = try store.loadImportedCommentaryLayer(packageDigest: digest) {
                    earlier = .init(layerId: layer.id, itemId: item)
                }
                let matching = earlier == nil ? try PacketHandlers.matchingItemId(for: contents, store: store) : nil
                let isMap = ListeningMapPacket.isMapPacket(contents.manifest)
                let decision = ReplyBoxQuietImport.decide(
                    record: answer.record, earlier: earlier, matchingItemId: matching, isListeningMap: isMap,
                    requiresRecipientItem: contents.manifest.itemTransport.kind == .recipientSupplied && matching == nil,
                    parentPackageDigests: contents.conversations.flatMap { $0.replies.map(\.parentPackageDigest) })
                let title = (try? store.loadItem(id: answer.record.itemId).title) ?? ""
                let sender = contents.manifest.senderDisplayLabel
                switch decision {
                case .drop(let reason): return .dropped(reason)
                case .alreadyIn(let layerId):
                    return .imported(.init(layerId: layerId, senderLabel: sender, itemTitle: title, newMarginCount: 0))
                case .importOnto(let itemId):
                    let layer = try await PacketHandlers.accept(.init(path: path.path, itemId: itemId, shareLinkId: nil))
                    return .imported(.init(
                        layerId: layer.id, senderLabel: sender, itemTitle: title,
                        newMarginCount: contents.commentaryLayers.reduce(0) { $0 + $1.interjections.count }))
                }
            } catch { return .dropped(.rejected) }
        }

        func layerIsInLibrary(id: String) async -> Bool {
            // A read that fails answers "still there", so the retention rule keeps the record.
            guard let store = try? CoreContext.current().store else { return true }
            do { return try store.loadImportedCommentaryLayer(id: id).map { $0.deletedAt == nil } ?? false } catch { return true }
        }
    }
}
