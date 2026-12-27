import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// Book clubs (#6948). The rules and words are SessionKit's (`ClubActions`, `ClubPickup`, `ClubFeed`, `ClubWords`);
/// this wires them to the Library and the network as the iPhone's `ClubCoordinator` does.
enum ClubHandlers {
    static let table: [String: CoreHandler] = {
        var table: [String: CoreHandler] = [
            "clubs.words": method { (_: Nothing) in ClubSheetWords() },
            "clubs.hideMargin": method { (input: Hide) in try ClubPosting.hide(layerId: input.layerId, marginId: input.marginId); return Nothing() },
            "clubs.hideSender": method { (input: Hide) in try ClubPosting.hide(layerId: input.layerId, marginId: nil); return Nothing() },
            "clubs.overview": method { (input: Device) in try await ClubRuntime.shared.overview(input) },
            "clubs.agree": method { (_: Nothing) in try ClubRuntime.shared.agree(); return Nothing() },
            "clubs.link": method { (input: LinkText) in try await ClubRuntime.shared.read(link: input.text) },
            "clubs.start": method { (input: Start) in try await ClubRuntime.shared.start(input) },
            "clubs.join": method { (input: Join) in try await ClubRuntime.shared.join(input) },
            "clubs.check": method { (input: Check) in try await ClubRuntime.shared.check(input) },
            "clubs.stopChecks": method { (_: Nothing) in ClubRuntime.shared.stopChecks(); return Nothing() },
            "clubs.progress": method { (input: ClubID) in ClubRuntime.shared.progress(input.clubId) },
            "clubs.screen": method { (input: Screen) in try await ClubRuntime.shared.screen(input) },
            "clubs.postSheet": method { (input: ClubID) in try ClubPosting.sheet(clubId: input.clubId) },
            "clubs.post": method { (input: Post) in try await ClubRuntime.shared.post(input) },
            "clubs.leave": method { (input: ClubID) in
                try await ClubRuntime.shared.actions().leave(input.clubId)
                return Nothing()
            },
            "clubs.mute": method { (input: Mute) in
                try await ClubRuntime.shared.actions().setMuted(input.muted, clubId: input.clubId)
                return Nothing()
            },
            "clubs.report": method { (input: Report) in try await ClubRuntime.shared.report(input) },
        ]
        #if !os(Android)
        // JVM and Swift tests only: a phone build has no such method, so nothing on a phone can point clubs elsewhere.
        table["clubs.useTestServer"] = method { (input: LinkText) in
            ClubTransportConfiguration.shared.testServer = input.text.isEmpty ? nil : URL(string: input.text)
            ClubRuntime.shared.reset()
            return Nothing()
        }
        #endif
        return table
    }()

    // MARK: Inputs

    struct Hide: Decodable { let layerId: String; let marginId: String? }
    struct ClubSheetWords: Encodable {
        let consentTitle = ClubConsentCopy.title, consent = ClubConsentCopy.message, serverKeepsLink = ClubWords.serverKeepsLink
        let keyLine = ClubWords.keyLine, removeLine = ClubWords.removeLine, hearAllLine = ClubWords.hearAllLine
        let postWarning = ClubWords.postWarning, followRowTitle = ClubWords.followRowTitle
        let followRowNote = ClubWords.followRowFootnote
        let followPasteLabel = ClubWords.followPasteLabel, followFieldPlaceholder = ClubWords.followFieldPlaceholder
        let startTitle = ClubWords.startTitle, clubNameLabel = ClubWords.clubNameLabel
        let clubNamePlaceholder = ClubWords.clubNamePlaceholder, yourNameLabel = ClubWords.yourNameLabel
        let startButton = ClubWords.startButton, joinEyebrow = ClubWords.joinEyebrow, joinTitle = ClubWords.joinTitle
        let joinButton = ClubWords.joinButton, notNow = ClubWords.notNow, agreeButton = ClubConsentCopy.accept
        let hideMarginMessage = FriendArrivalWords.hideMarginMessage
        let reportMarginTitle = ClubWords.reportMarginTitle, reportClubTitle = ClubWords.reportClubTitle
        let reportMarginFootnote = ClubWords.reportMarginFootnote, reportClubFootnote = ClubWords.reportClubFootnote
        let reportCategoryLabel = ReplyArrivalWords.reportCategorySection, reportReasonLabel = ReplyArrivalWords.reportReasonSection
        let reportSend = ReplyArrivalWords.reportSend
        let reportCategories = ReplyReportCategory.allCases.map { Category(id: $0.rawValue, title: $0.title) }
    }
    struct Category: Encodable { let id: String; let title: String }
    struct Device: Decodable { let appBuild: Int }
    struct ClubID: Decodable { let clubId: String }
    struct LinkText: Decodable { let text: String }
    struct Start: Decodable { let appBuild: Int; let name: String; let yourName: String? }
    struct Join: Decodable { let appBuild: Int; let link: String }
    struct Check: Decodable { let appBuild: Int; let clubId: String?; let pull: Bool }
    struct Screen: Decodable { let appBuild: Int; let clubId: String }
    struct Mute: Decodable { let clubId: String; let muted: Bool }
    struct PostItem: Decodable { let itemId: String; let marginIds: [String] }
    /// `durations` holds each recording's length by Margin id, which Android reads from the file.
    struct Post: Decodable {
        let appBuild: Int; let clubId: String; let yourName: String?
        let items: [PostItem]; let durations: [String: Int]
    }
    struct Report: Decodable {
        let clubId: String; let marginId: String?; let category: String?; let reason: String?
        /// Set to send the written reason the server asked for after the first send.
        let reference: String?
    }
}

/// Where club requests go. A phone always uses the product server; tests must name their own.
final class ClubTransportConfiguration: @unchecked Sendable {
    static let shared = ClubTransportConfiguration()
    private let lock = NSLock()
    private var server: URL?
    private var stub: Stub?

    /// Tests only: answers requests in memory instead of opening a connection.
    typealias Stub = @Sendable (_ method: String, _ path: String, _ headers: [String: String], _ body: Data?) async throws -> (status: Int, body: Data)

    var testStub: Stub? {
        get { lock.withLock { stub } }
        set { lock.withLock { stub = newValue } }
    }

    var testServer: URL? {
        get { lock.withLock { server } }
        set { lock.withLock { server = newValue } }
    }

    /// The server's origin, or nil on a computer with no test server named: a test never reaches the live one.
    var origin: URL? {
        #if os(Android) && SM_CLUB_TEST_SERVER
        return URL(string: "http://10.0.2.2:8795") // the emulator's name for the computer it runs on
        #elseif os(Android)
        return URL(string: "https://\(ProductServer.productionHost)")
        #else
        return testServer
        #endif
    }
}

/// The club transport: the same rules as SessionKit's `ClubTransport`, which is Apple-only. One host, the club routes
/// only, no cookies, no redirects, a size cap, and no identity beyond the request's bearer proof.
enum ClubHTTP {
    static let routeRoot = "/api/v1/clubs"
    static let configPath = "/api/v1/config.json"

    static func isClubRoute(_ path: String) -> Bool {
        let route = String(path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])
        guard !path.contains("#"), !path.contains("\\"), route == routeRoot || route.hasPrefix(routeRoot + "/") else { return false }
        return route.dropFirst(routeRoot.count).split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("%") }
    }

    static func send(_ request: ClubClient.Request, maximumBytes: Int) async throws -> (status: Int, body: Data) {
        guard isClubRoute(request.path) else { throw URLError(.unsupportedURL) }
        var headers: [String: String] = [:]
        if let bearer = request.bearer { headers["Authorization"] = "Bearer \(bearer)" }
        if let type = request.contentType { headers["Content-Type"] = type }
        return try await perform(request.method, path: request.path, headers: headers, body: request.body, maximumBytes: maximumBytes)
    }

    static func perform(
        _ method: String, path: String, headers: [String: String], body: Data?, maximumBytes: Int
    ) async throws -> (status: Int, body: Data) {
        #if !os(Android)
        if let stub = ClubTransportConfiguration.shared.testStub { return try await stub(method, path, headers, body) }
        #endif
        guard let origin = ClubTransportConfiguration.shared.origin,
              let url = URL(string: origin.absoluteString + path) else { throw URLError(.notConnectedToInternet) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 180
        let collector = Collector(maximumBytes: maximumBytes)
        let session = URLSession(configuration: configuration, delegate: collector, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                collector.finish = { continuation.resume(with: $0) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let maximumBytes: Int
        /// Set before the task starts; the delegate queue is serial.
        var finish: ((Result<(status: Int, body: Data), Error>) -> Void)?
        private var data = Data()
        private var tooLarge = false

        init(maximumBytes: Int) { self.maximumBytes = maximumBytes }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            guard !tooLarge else { return }
            guard data.count + chunk.count <= maximumBytes else {
                tooLarge = true
                dataTask.cancel()
                return
            }
            data.append(chunk)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let done = finish
            finish = nil
            if tooLarge {
                done?(.failure(URLError(.dataLengthExceedsMaximum)))
            } else if let response = task.response as? HTTPURLResponse, error == nil || (300..<400).contains(response.statusCode) {
                done?(.success((response.statusCode, data)))
            } else {
                done?(.failure((error as? URLError) ?? URLError(.unknown)))
            }
        }
    }

    /// `ClubClient` reads a thrown `URLError` as offline or unexpected.
    static let clubSend: ClubClient.Send = { request, maximumBytes in
        try await send(request, maximumBytes: maximumBytes)
    }
}

/// The state that outlives one call: the running check, its progress, what the server last said, and the config.
final class ClubRuntime: @unchecked Sendable {
    static let shared = ClubRuntime()

    private let lock = NSLock()
    private var connection: ClubFeed.Connection = .ok
    private var progressByClub: [String: ClubCheckProgress] = [:]
    private var pickup: ClubPickup?
    private var clubActions: ClubActions?
    private var switchReader: (appBuild: Int, reader: ClubSwitch)?
    private var switchedOn: Bool?
    private var checks: Set<Task<ClubCheckResult, Never>> = []

    func reset() {
        lock.withLock {
            connection = .ok
            progressByClub = [:]
            pickup = nil
            clubActions = nil
            switchReader = nil
            switchedOn = nil
        }
    }

    // MARK: Consent

    private static func consentFile() throws -> URL {
        try CoreContext.current().files.appendingPathComponent("SpokenMargins/club-consent")
    }

    /// The listener agreed to the club words at the version this build shows.
    var hasConsent: Bool {
        guard let file = try? Self.consentFile(), let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        return Int(text) == ServerSendConsent.disclosureVersion(repliesOffered: false)
    }

    func agree() throws {
        let file = try Self.consentFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try String(ServerSendConsent.disclosureVersion(repliesOffered: false)).write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: Shared pieces

    static func store() throws -> SQLiteSessionStore { try CoreContext.current().store }

    /// Every club request goes through here: none leaves the phone without the consent.
    private var consentedSend: ClubClient.Send {
        { request, maximumBytes in
            guard ClubRuntime.shared.hasConsent else { throw URLError(.userAuthenticationRequired) }
            return try await ClubHTTP.send(request, maximumBytes: maximumBytes)
        }
    }

    func actions() -> ClubActions {
        let send = consentedSend
        return lock.withLock {
            if let clubActions { return clubActions }
            let made = ClubActions(client: ClubClient(send: send), store: { try ClubRuntime.store() })
            clubActions = made
            return made
        }
    }

    // MARK: The server's switch

    private func reader(appBuild: Int) throws -> ClubSwitch {
        let directory = try CoreContext.current().files.appendingPathComponent("SpokenMargins/ClubConfig")
        return lock.withLock {
            if let switchReader, switchReader.appBuild == appBuild { return switchReader.reader }
            let production = BridgeManifestPolicy.production
            // The config store reads only its pinned address; the fetch sends that path to the transport's origin.
            let config = BridgeManifestStore(cacheDirectory: directory, appBuild: appBuild, policy: production) { _, maximumBytes in
                try await ClubHTTP.perform("GET", path: ClubHTTP.configPath, headers: [:], body: nil, maximumBytes: maximumBytes)
            }
            let made = ClubSwitch(
                state: { await config.state(of: ServerService.clubs) },
                refreshConfig: { await config.refreshConfigOnly() })
            switchReader = (appBuild, made)
            return made
        }
    }

    /// Reads the switch, fetching the config when there is none or it's stale. A config that can't be read (offline)
    /// leaves it unread rather than off.
    @discardableResult
    func refreshSwitch(appBuild: Int) async throws -> Bool? {
        let reading = await (try reader(appBuild: appBuild)).read()
        lock.withLock {
            switchedOn = reading.isOn
            if case .off(.buildTooOld) = reading.state {
                connection = .buildTooOld
            } else if reading.isOn == false {
                connection = .paused
            } else if reading.isOn == true, connection == .paused || connection == .buildTooOld {
                connection = .ok
            }
        }
        return reading.isOn
    }

    /// Start, Join and Post: a fresh read of the switch. Nil when they may go ahead.
    private func closed(appBuild: Int) async throws -> ClubClient.Failure? {
        switch try await refreshSwitch(appBuild: appBuild) {
        case true?: nil
        case nil: .offline
        case false?: .disabled
        }
    }

    var currentConnection: ClubFeed.Connection {
        let known = lock.withLock { connection }
        return hasConsent || (try? Self.store().loadClubs().isEmpty) != false ? known : .needsConsent
    }

    // MARK: Overview and links

    struct Overview: Encodable {
        /// Whether Start shows: the server's switch read as on.
        let offered: Bool
        let consented: Bool
        let clubs: [ClubViews.Row]
    }

    func overview(_ input: ClubHandlers.Device) async throws -> Overview {
        // The config every listener reads the same way: no consent, no identifier, no club data.
        let on = try await refreshSwitch(appBuild: input.appBuild)
        return Overview(offered: on == true, consented: hasConsent, clubs: try ClubViews.rows())
    }

    struct Link: Encodable {
        /// "none" (not a club link), "damaged" or "invite".
        let kind: String
        let clubId: String?
        let link: String?
        let joined: Bool
        let message: String?
    }

    func read(link text: String) async throws -> Link {
        switch ClubIncomingLink.parse(pasted: text) {
        case .notAClubLink:
            return Link(kind: "none", clubId: nil, link: nil, joined: false, message: nil)
        case .incompleteOrDamaged:
            return Link(kind: "damaged", clubId: nil, link: nil, joined: false, message: ClubWords.damagedLink)
        case .invite(let invite):
            let joined = try Self.store().loadClubs().contains { $0.clubId == invite.id }
            return Link(kind: "invite", clubId: invite.id, link: invite.url().absoluteString, joined: joined, message: nil)
        }
    }

    // MARK: Start and join

    struct Joined: Encodable { let clubId: String; let name: String; let link: String; let inviteMessage: String }

    private static func joined(_ record: ClubRecord) throws -> Joined {
        guard let invite = record.invite else { throw CoreFailure("damaged", ClubWords.damagedLink) }
        return Joined(clubId: record.clubId, name: record.name, link: invite.url().absoluteString,
                      inviteMessage: ClubWords.inviteMessage(clubName: record.name))
    }

    private static func failure(_ failure: ClubActions.Failure, joining: Bool) -> CoreFailure {
        CoreFailure("club_action", ClubWords.actionFailure(failure, joining: joining))
    }

    func start(_ input: ClubHandlers.Start) async throws -> Joined {
        try agree() // the button is the agreement, as Share as Link's is
        if let closed = try await closed(appBuild: input.appBuild) { throw Self.failure(.client(closed), joining: false) }
        do {
            return try Self.joined(try await actions().start(name: input.name, creatorLabel: input.yourName.flatMap(FriendName.usable)))
        } catch let failure as ClubActions.Failure {
            throw Self.failure(failure, joining: false)
        }
    }

    func join(_ input: ClubHandlers.Join) async throws -> Joined {
        guard case .invite(let invite) = ClubIncomingLink.parse(pasted: input.link) else {
            throw CoreFailure("damaged", ClubWords.damagedLink)
        }
        try agree()
        if let closed = try await closed(appBuild: input.appBuild) { throw Self.failure(.client(closed), joining: true) }
        do {
            return try Self.joined(try await actions().join(invite))
        } catch let failure as ClubActions.Failure {
            throw Self.failure(failure, joining: true)
        }
    }

    // MARK: Checks

    struct Checked: Encodable {
        let checked: Bool
        let newMargins: Int
    }

    private func checker() -> ClubPickup {
        let send = consentedSend
        return lock.withLock {
            if let pickup { return pickup }
            let made = ClubPickup(
                client: ClubClient(send: send),
                store: { try ClubRuntime.store() },
                importer: ClubImporter(),
                isAllowed: { ClubRuntime.shared.mayContactServer })
            pickup = made
            return made
        }
    }

    var mayContactServer: Bool { hasConsent && lock.withLock { switchedOn } != false }

    func check(_ input: ClubHandlers.Check) async throws -> Checked {
        // A listener with no club still open sends nothing, not even the config read.
        let open = try Self.store().loadClubs().contains { $0.isOpenForChecks && (input.clubId == nil || $0.clubId == input.clubId) }
        guard open, hasConsent else { return Checked(checked: false, newMargins: 0) }
        try await refreshSwitch(appBuild: input.appBuild)
        let pickup = checker()
        let task = Task {
            await pickup.check(
                input.pull ? .pullToRefresh : .becameActive, only: input.clubId,
                progress: { update in ClubRuntime.shared.note(update) })
        }
        lock.withLock { _ = checks.insert(task) }
        let result = await task.value
        lock.withLock {
            checks.remove(task)
            progressByClub = [:]
            if result.status == .checked, switchedOn != false { connection = ClubFeed.connection(after: result.stoppedBy) }
        }
        return Checked(checked: result.status == .checked, newMargins: result.newMarginsByClub.values.reduce(0, +))
    }

    /// The app left the front, as the iPhone cancels its check: a request in flight may finish, nothing more is asked.
    func stopChecks() {
        lock.withLock { checks }.forEach { $0.cancel() }
    }

    private func note(_ update: ClubCheckProgress) {
        lock.withLock { progressByClub[update.clubId] = update.done < update.total ? update : nil }
    }

    struct Progress: Encodable { let words: String? }

    func progress(_ clubId: String) -> Progress {
        Progress(words: lock.withLock { progressByClub[clubId] }.map { ClubWords.joining(done: $0.done, total: $0.total) })
    }

    func screen(_ input: ClubHandlers.Screen) async throws -> ClubViews.Screen {
        if lock.withLock({ switchedOn }) == nil { try await refreshSwitch(appBuild: input.appBuild) }
        return try ClubViews.screen(clubId: input.clubId, connection: currentConnection, progress: progress(input.clubId).words)
    }

    // MARK: Posting

    struct Posted: Encodable {
        /// What stopped the post, or nil when every packet went.
        let message: String?
        let confirmation: String?
        let postedItemIds: [String]
    }

    func post(_ input: ClubHandlers.Post) async throws -> Posted {
        if let closed = try await closed(appBuild: input.appBuild) {
            return Posted(message: closed.message, confirmation: nil, postedItemIds: [])
        }
        var built: [ClubPosting.Built] = []
        for item in input.items {
            do {
                built.append(try ClubPosting.build(
                    itemId: item.itemId, marginIds: item.marginIds, clubId: input.clubId,
                    senderName: input.yourName, durations: input.durations))
            } catch ClubPosting.Failure.nothingToPost {
                return Posted(message: ClubWords.nothingToPost, confirmation: nil, postedItemIds: [])
            } catch {
                return Posted(message: ClubPostResult.notBuilt(error).message, confirmation: nil, postedItemIds: [])
            }
        }
        let result = await actions().post(built.map(\.outgoing), to: input.clubId)
        // Marked shared only once the server took the packet, so replies find their parent.
        let posted = Set(result.postedItemIds)
        for packet in built where posted.contains(packet.outgoing.itemId) { try ClubPosting.recordShared(packet) }
        let name = try Self.store().loadClubs().first { $0.clubId == input.clubId }?.name
        let confirmation = result.message == nil && !posted.isEmpty ? name.map { ClubWords.posted(clubName: $0) } : nil
        return Posted(message: result.message, confirmation: confirmation, postedItemIds: result.postedItemIds)
    }

    // MARK: Reporting

    struct Reported: Encodable {
        /// Set when the sheet closes.
        let banner: String?
        /// Set when the server wants a written reason: send again with it and a reason.
        let reference: String?
        let footer: String?
    }

    /// A report about one friend's Margin, or about the whole club when `marginId` is nil.
    func report(_ input: ClubHandlers.Report) async throws -> Reported {
        let store = try Self.store()
        guard let record = try store.loadClubs().first(where: { $0.clubId == input.clubId }), let invite = record.invite,
              let category = input.category.flatMap(ReplyReportCategory.init(rawValue:)) else {
            return Reported(banner: nil, reference: nil, footer: ReplyArrivalWords.reportFailed)
        }
        var layer: ImportedCommentaryLayer?
        var post: Int?
        if let marginId = input.marginId {
            layer = try store.loadImportedCommentaryLayers().first { candidate in
                guard record.ownedLayerIds.contains(candidate.id) else { return false }
                return try store.loadImportedCommentaryInterjections(layerId: candidate.id).contains { $0.id == marginId }
            }
            post = layer.flatMap { ClubReportActions.post(carrying: $0, in: record) }
            guard post != nil else { return Reported(banner: nil, reference: nil, footer: ReplyArrivalWords.reportFailed) }
        }
        let reports = ClubReportActions(send: consentedSend, host: ProductServer.productionHost)
        var form = ReplyReportForm(purpose: input.marginId == nil ? .club : .clubMargin)
        form.category = category
        form.reason = input.reason ?? ""
        _ = form.beginSending()
        let completion: ReplyReportForm.Completion?
        if let reference = input.reference {
            let sent = await reports.sendReason(invite, post: post, reference: reference, reason: form.trimmedReason ?? "")
            completion = form.finishReason(succeeded: sent, reference: reference, closeFailed: false)
        } else {
            completion = form.finishReport(await reports.report(invite, post: post, category: category, reason: form.trimmedReason))
        }
        guard let completion else {
            if case .reasonOwed(let reference, _) = form.phase {
                return Reported(banner: nil, reference: reference, footer: form.footer)
            }
            return Reported(banner: nil, reference: nil, footer: form.footer)
        }
        if completion.hidesAnswer, let layer, let post {
            try await actions().markReported(post: post, clubId: input.clubId)
            // Hidden through the Hide-this-Margin store, so it stays hidden after Leave drops the club's record.
            var keeper = try ClubPosting.hiddenSenders()
            for margin in try store.loadImportedCommentaryInterjections(layerId: layer.id) {
                _ = keeper.hideMargin(margin.id, senderLabel: layer.displayLabel, text: margin.approvedTranscript)
            }
        }
        return Reported(banner: completion.banner, reference: nil, footer: nil)
    }
}
