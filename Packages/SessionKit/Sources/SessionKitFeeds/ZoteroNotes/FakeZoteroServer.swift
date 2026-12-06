import Foundation
import SessionKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// #4342: an in-memory Zotero "My Library" that answers every call `ZoteroNotesAPI` makes, for host tests and for the
// app's Debug launch argument `-ZoteroFakeServer YES`. In the library, with no `#if DEBUG`, so both can reach it; it
// makes no request of its own. Switches stand in for Zotero's failures and the phone's network.

public final class FakeZoteroServer: @unchecked Sendable {
    /// A key with library, notes and write access. Letters only, so Connect's `ZoteroConnectionInput.validate(apiKey:)`
    /// accepts it when a Debug build is launched with `-ZoteroFakeServer YES` (the Design's `fake-key` has a hyphen,
    /// which Connect refuses before any request).
    public static let writeKey = "fakekey"
    /// A key that reads My Library but can't add notes (what every #4341 listener made); the Design's `fake-read-key`.
    public static let readKey = "fakereadkey"

    public let userID: Int
    public let username: String?

    /// A note as the fake holds it.
    public struct Note: Equatable, Sendable {
        public var key: String
        public var parentKey: String?
        public var html: String
        public var tags: [String]
        public var version: Int
    }

    /// One request as it arrived. The key header is left out.
    public struct Request: Equatable, Sendable {
        public var method: String
        public var path: String
        public var query: [String: String]
        /// Header names lower-cased (Foundation spells them differently on each platform).
        public var headers: [String: String]
        public var isWrite: Bool { method != "GET" }
        /// A header, by any spelling of its name.
        public func header(_ name: String) -> String? { headers[name.lowercased()] }
    }

    private struct Item {
        var key: String
        var version: Int
        var itemType: String
        var fields: [String: String]
        var tags: [String]
        var parentKey: String?
        var deleted = false
        /// In the trash: still in the library (`data.deleted` 1), left out of reads that don't ask for trashed items.
        var trashed = false
    }

    private struct State {
        var items: [String: Item] = [:]
        var order: [String] = []
        var libraryVersion = 1
        var deletions: [(key: String, version: Int)] = []
        var writeTokens: Set<String> = []
        var requests: [Request] = []
        var nextKey = 0
        // Switches
        var refuseKey = false
        var rateLimitRetryAfter: TimeInterval?
        var backoff: Int?
        var serverError: Int?
        var transportError: URLError.Code?
        var refuseNextObjects = 0
        var refusedObjectCode = 413
        var dropWriteResponses = false
        var refusedUpdates: [String: Int] = [:]
        var beforeEachRequest: (@Sendable (URLRequest) -> Void)?
    }

    private let lock = NSLock()
    private var state = State()

    private func locked<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }

    public init(userID: Int = 1_234_567, username: String? = "fake-listener") {
        self.userID = userID
        self.username = username
    }

    /// A fake whose My Library holds one journal article for each DOI (`-ZoteroFakeLibraryDOIs a,b`).
    public convenience init(seedDOIs: [String], userID: Int = 1_234_567) {
        self.init(userID: userID)
        for (index, doi) in seedDOIs.enumerated() { addPaper(doi: doi, title: "Paper \(index + 1)") }
    }

    // MARK: Switches

    /// Every request gets 403 ("Invalid key"), as when the key is deleted on zotero.org.
    public var refuseKey: Bool { get { locked { $0.refuseKey } } set { locked { $0.refuseKey = newValue } } }
    /// Every request gets 429 with this `Retry-After`.
    public var rateLimitRetryAfter: TimeInterval? {
        get { locked { $0.rateLimitRetryAfter } } set { locked { $0.rateLimitRetryAfter = newValue } }
    }
    /// Every successful reply carries `Backoff: <seconds>`.
    public var backoff: Int? { get { locked { $0.backoff } } set { locked { $0.backoff = newValue } } }
    /// Every request gets this status (a 5xx).
    public var serverError: Int? { get { locked { $0.serverError } } set { locked { $0.serverError = newValue } } }
    /// Every request fails in the transport with this error, as when the phone is offline.
    public var transportError: URLError.Code? { get { locked { $0.transportError } } set { locked { $0.transportError = newValue } } }
    /// Offline: `transportError` set to `.notConnectedToInternet`, or cleared.
    public var offline: Bool {
        get { transportError == .notConnectedToInternet }
        set { transportError = newValue ? .notConnectedToInternet : nil }
    }
    /// The next this-many created objects are refused in the batch reply, with `refusedObjectCode`.
    public var refuseNextObjects: Int { get { locked { $0.refuseNextObjects } } set { locked { $0.refuseNextObjects = newValue } } }
    public var refusedObjectCode: Int { get { locked { $0.refusedObjectCode } } set { locked { $0.refusedObjectCode = newValue } } }
    /// Writes are kept, but the reply is lost (`networkConnectionLost`), as when the app leaves mid-batch.
    public var dropWriteResponses: Bool { get { locked { $0.dropWriteResponses } } set { locked { $0.dropWriteResponses = newValue } } }
    /// Every update (PATCH) of this note is answered with `status` (a 4xx such as 400 or 413), as when Zotero refuses
    /// one note's new words; `nil` takes the switch off.
    public func refuseUpdates(of key: String, status: Int?) {
        locked { $0.refusedUpdates[key] = status }
    }

    /// Called with each request before it is answered.
    public var beforeEachRequest: (@Sendable (URLRequest) -> Void)? {
        get { locked { $0.beforeEachRequest } } set { locked { $0.beforeEachRequest = newValue } }
    }

    // MARK: The library

    /// Adds a top-level entry and returns its key.
    @discardableResult
    public func addPaper(
        doi: String? = nil, extra: String? = nil, archiveID: String? = nil, title: String = "A paper",
        itemType: String = "journalArticle", abstract: String? = nil
    ) -> String {
        var fields = ["title": title]
        fields["DOI"] = doi
        fields["extra"] = extra
        fields["archiveID"] = archiveID
        fields["abstractNote"] = abstract
        return locked { state in insert(&state, itemType: itemType, fields: fields, tags: [], parentKey: nil) }
    }

    /// Adds a child note, as if written in Zotero, and returns its key.
    @discardableResult
    public func addNote(parent: String, html: String, tags: [String] = [ZoteroNoteBody.tag]) -> String {
        locked { state in insert(&state, itemType: "note", fields: ["note": html], tags: tags, parentKey: parent) }
    }

    /// The listener edits a note in Zotero.
    public func editNote(_ key: String, html: String) {
        locked { state in
            state.libraryVersion += 1
            state.items[key]?.fields["note"] = html
            state.items[key]?.version = state.libraryVersion
        }
    }

    /// The note's version moves on with its words unchanged (a sync from another device).
    public func touch(_ key: String) {
        locked { state in
            state.libraryVersion += 1
            state.items[key]?.version = state.libraryVersion
        }
    }

    /// Deletes an item, and its child notes with it.
    public func deleteItem(_ key: String) {
        locked { state in
            state.libraryVersion += 1
            let doomed = [key] + state.items.values.filter { $0.parentKey == key }.map(\.key)
            for item in doomed where state.items[item] != nil {
                state.items[item]?.deleted = true
                state.deletions.append((item, state.libraryVersion))
            }
        }
    }

    /// Moves an item to the trash, as the listener does in Zotero: its version moves on, it is not in `/deleted`, and
    /// only reads with `includeTrashed=1` return it (with `"deleted": 1`).
    public func trashItem(_ key: String) {
        locked { state in
            guard state.items[key] != nil else { return }
            state.libraryVersion += 1
            state.items[key]?.trashed = true
            state.items[key]?.version = state.libraryVersion
        }
    }

    /// Takes an item out of the trash, as the listener does in Zotero: its version moves on, so a `since` read returns
    /// it again, without `"deleted"`.
    public func restoreItem(_ key: String) {
        locked { state in
            guard state.items[key]?.trashed == true else { return }
            state.libraryVersion += 1
            state.items[key]?.trashed = false
            state.items[key]?.version = state.libraryVersion
        }
    }

    /// Merges a duplicate into `master`, as Zotero's Merge Items does: the duplicate's child notes move to the master
    /// (their versions move on), the fields named in `fields` are copied to the master, and the duplicate goes to the
    /// trash.
    public func mergeItem(_ duplicate: String, into master: String, fields: [String] = []) {
        locked { state in
            guard let source = state.items[duplicate], state.items[master] != nil else { return }
            state.libraryVersion += 1
            let version = state.libraryVersion
            for child in state.items.values where child.parentKey == duplicate {
                state.items[child.key]?.parentKey = master
                state.items[child.key]?.version = version
            }
            for name in fields { state.items[master]?.fields[name] = source.fields[name] }
            state.items[master]?.version = version
            state.items[duplicate]?.trashed = true
            state.items[duplicate]?.version = version
        }
    }

    /// Every live note, in the order made.
    public var notes: [Note] {
        locked { state in
            state.order.compactMap { state.items[$0] }.filter { $0.itemType == "note" && !$0.deleted }.map {
                Note(key: $0.key, parentKey: $0.parentKey, html: $0.fields["note"] ?? "", tags: $0.tags, version: $0.version)
            }
        }
    }

    public func notes(parent: String) -> [Note] { notes.filter { $0.parentKey == parent } }

    public var requests: [Request] { locked { $0.requests } }
    public var writeRequests: [Request] { requests.filter(\.isWrite) }
    public func resetRequests() { locked { $0.requests = [] } }

    // MARK: Transport

    public var transport: ZoteroNotesAPI.Transport {
        { [self] request in try self.handle(request) }
    }

    private func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        locked { $0.beforeEachRequest }?(request)
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        var headers: [String: String] = [:]
        for (name, value) in request.allHTTPHeaderFields ?? [:] { headers[name.lowercased()] = value }
        let key = headers.removeValue(forKey: ZoteroPaperAPI.keyHeader.lowercased())
        let path = components?.path ?? url.path
        let switches: (URLError.Code?, Bool, Int?, TimeInterval?, Bool, Int?) = locked { state in
            state.requests.append(Request(method: method, path: path, query: query, headers: headers))
            return (state.transportError, state.refuseKey, state.serverError, state.rateLimitRetryAfter, state.dropWriteResponses,
                    state.backoff)
        }
        if let code = switches.0 { throw URLError(code) }
        if switches.1 { return respond(url, 403, text: "Invalid key") }
        if let code = switches.2 { return respond(url, code, text: "Service Unavailable") }
        if let seconds = switches.3 { return respond(url, 429, text: "Too Many Requests", headers: ["Retry-After": String(Int(seconds))]) }

        if path == "/keys/current" { return keyReply(url, key: key) }
        let prefix = "/users/\(userID)"
        guard path.hasPrefix(prefix), key == Self.writeKey || key == Self.readKey else { return respond(url, 403, text: "Forbidden") }
        let rest = String(path.dropFirst(prefix.count))
        let canWrite = key == Self.writeKey
        let reply: (Data, HTTPURLResponse)
        switch (method, rest) {
        case ("GET", "/items/top"): reply = topItems(url, query: query, ifModifiedSince: headers["if-modified-since-version"].flatMap { Int($0) })
        case ("GET", "/deleted"): reply = deleted(url, query: query)
        case ("GET", "/items"): reply = taggedNotes(url, query: query)
        case ("GET", _) where rest.hasPrefix("/items/"): reply = item(url, key: String(rest.dropFirst("/items/".count)))
        case ("POST", "/items"):
            guard canWrite else { return respond(url, 403, text: "Write access denied") }
            reply = create(url, body: request.httpBody ?? Data(), token: headers["zotero-write-token"])
        case ("PATCH", _) where rest.hasPrefix("/items/"):
            guard canWrite else { return respond(url, 403, text: "Write access denied") }
            reply = patch(url, key: String(rest.dropFirst("/items/".count)), body: request.httpBody ?? Data(),
                          version: headers["if-unmodified-since-version"].flatMap { Int($0) })
        default: reply = respond(url, 404, text: "Not found")
        }
        if method != "GET", switches.4, (200..<300).contains(reply.1.statusCode) { throw URLError(.networkConnectionLost) }
        guard let backoff = switches.5, (200..<300).contains(reply.1.statusCode) else { return reply }
        var fields: [String: String] = [:]
        for (name, value) in reply.1.allHeaderFields { if let name = name as? String, let value = value as? String { fields[name] = value } }
        fields["Backoff"] = String(backoff)
        return (reply.0, HTTPURLResponse(url: url, statusCode: reply.1.statusCode, httpVersion: "HTTP/1.1", headerFields: fields)!)
    }

    private func keyReply(_ url: URL, key: String?) -> (Data, HTTPURLResponse) {
        guard key == Self.writeKey || key == Self.readKey else { return respond(url, 403, text: "Invalid key") }
        let write = key == Self.writeKey
        var object: [String: Any] = [
            "key": key ?? "", "userID": userID,
            "access": ["user": ["library": true, "files": true, "notes": write, "write": write],
                       "groups": ["all": ["library": true, "write": false]]],
        ]
        if let username { object["username"] = username; object["displayName"] = username }
        return json(url, object)
    }

    private func topItems(_ url: URL, query: [String: String], ifModifiedSince: Int?) -> (Data, HTTPURLResponse) {
        locked { state in
            if let since = ifModifiedSince, state.libraryVersion <= since {
                return respond(url, 304, text: "", version: state.libraryVersion)
            }
            let since = query["since"].flatMap { Int($0) } ?? -1
            let includeTrashed = query["includeTrashed"] == "1"
            // `order` is the order items were added, which is `sort=dateAdded&direction=asc`, the only order asked for.
            let rows = state.order.compactMap { state.items[$0] }.filter {
                $0.parentKey == nil && !$0.deleted && (includeTrashed || !$0.trashed) && $0.version > since
            }
            return page(url, rows: rows, query: query, state: state)
        }
    }

    private func deleted(_ url: URL, query: [String: String]) -> (Data, HTTPURLResponse) {
        let object: [String: Any] = locked { state in
            let since = query["since"].flatMap { Int($0) } ?? 0
            return ["items": state.deletions.filter { $0.version > since }.map(\.key), "collections": [String](),
                    "searches": [String](), "tags": [String](), "settings": [String](), "version": state.libraryVersion]
        }
        return json(url, object, version: locked { $0.libraryVersion })
    }

    private func taggedNotes(_ url: URL, query: [String: String]) -> (Data, HTTPURLResponse) {
        locked { state in
            let rows = state.order.compactMap { state.items[$0] }.filter { item in
                !item.deleted && (query["includeTrashed"] == "1" || !item.trashed) && (query["itemType"] == nil || item.itemType == query["itemType"])
                    && (query["tag"] == nil || item.tags.contains(query["tag"]!))
            }
            return page(url, rows: rows, query: query, state: state)
        }
    }

    private func item(_ url: URL, key: String) -> (Data, HTTPURLResponse) {
        locked { state in
            guard let item = state.items[key], !item.deleted else { return respond(url, 404, text: "Not found") }
            return json(url, record(item), version: item.version)
        }
    }

    private func create(_ url: URL, body: Data, token: String?) -> (Data, HTTPURLResponse) {
        guard let objects = (try? JSONSerialization.jsonObject(with: body)) as? [[String: Any]] else {
            return respond(url, 400, text: "Uploaded data must be a JSON array")
        }
        guard objects.count <= ZoteroNotesAPI.maximumBatch else { return respond(url, 413, text: "Too many objects submitted") }
        return locked { state in
            if let token {
                guard state.writeTokens.insert(token).inserted else { return respond(url, 412, text: "Write token already used") }
            }
            state.libraryVersion += 1
            let version = state.libraryVersion
            var successful: [String: Any] = [:]
            var success: [String: String] = [:]
            var failed: [String: Any] = [:]
            for (index, object) in objects.enumerated() {
                let parent = object["parentItem"] as? String
                if state.refuseNextObjects > 0 {
                    state.refuseNextObjects -= 1
                    failed[String(index)] = ["key": "", "code": state.refusedObjectCode, "message": "Refused by the fake"]
                    continue
                }
                guard object["itemType"] as? String == "note" else {
                    failed[String(index)] = ["key": "", "code": 400, "message": "Only notes here"]
                    continue
                }
                if let parent {
                    guard let host = state.items[parent], !host.deleted, host.parentKey == nil, host.itemType != "note" else {
                        failed[String(index)] = ["key": "", "code": 400, "message": "Parent \(parent) doesn't exist"]
                        continue
                    }
                }
                let tags = ((object["tags"] as? [[String: Any]]) ?? []).compactMap { $0["tag"] as? String }
                let key = insert(&state, itemType: "note", fields: ["note": object["note"] as? String ?? ""], tags: tags,
                                 parentKey: parent, version: version)
                successful[String(index)] = record(state.items[key]!)
                success[String(index)] = key
            }
            let reply: [String: Any] = ["successful": successful, "success": success, "unchanged": [String: String](), "failed": failed]
            return json(url, reply, version: version)
        }
    }

    private func patch(_ url: URL, key: String, body: Data, version: Int?) -> (Data, HTTPURLResponse) {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return respond(url, 400, text: "Invalid JSON")
        }
        return locked { state in
            guard var item = state.items[key], !item.deleted else { return respond(url, 404, text: "Not found") }
            if let status = state.refusedUpdates[key] { return respond(url, status, text: "Refused by the fake") }
            guard let version else { return respond(url, 428, text: "If-Unmodified-Since-Version not provided") }
            guard version == item.version else { return respond(url, 412, text: "Modified since the version given") }
            if let note = object["note"] as? String { item.fields["note"] = note }
            if let parent = object["parentItem"] as? String {
                guard let host = state.items[parent], !host.deleted, host.parentKey == nil else {
                    return respond(url, 400, text: "Parent \(parent) doesn't exist")
                }
                item.parentKey = parent
            }
            state.libraryVersion += 1
            item.version = state.libraryVersion
            state.items[key] = item
            return respond(url, 204, text: "", version: state.libraryVersion)
        }
    }

    // MARK: Helpers

    private func insert(
        _ state: inout State, itemType: String, fields: [String: String], tags: [String], parentKey: String?, version: Int? = nil
    ) -> String {
        if version == nil { state.libraryVersion += 1 }
        let alphabet = Array("23456789ABCDEFGHIJKLMNPQRSTUVWXYZ")
        var number = state.nextKey
        state.nextKey += 1
        var key = ""
        for _ in 0..<8 {
            key.append(alphabet[number % alphabet.count])
            number /= alphabet.count
        }
        let item = Item(key: key, version: version ?? state.libraryVersion, itemType: itemType, fields: fields, tags: tags, parentKey: parentKey)
        state.items[key] = item
        state.order.append(key)
        return key
    }

    private func record(_ item: Item) -> [String: Any] {
        var data: [String: Any] = ["key": item.key, "version": item.version, "itemType": item.itemType,
                                   "tags": item.tags.map { ["tag": $0] }]
        for (name, value) in item.fields { data[name] = value }
        if let parent = item.parentKey { data["parentItem"] = parent }
        if item.trashed { data["deleted"] = 1 }
        return ["key": item.key, "version": item.version,
                "library": ["type": "user", "id": userID, "name": username ?? ""], "data": data]
    }

    private func page(_ url: URL, rows: [Item], query: [String: String], state: State) -> (Data, HTTPURLResponse) {
        let limit = min(100, max(1, query["limit"].flatMap { Int($0) } ?? 25))
        let start = max(0, query["start"].flatMap { Int($0) } ?? 0)
        let slice = start < rows.count ? Array(rows[start..<min(rows.count, start + limit)]) : []
        return json(url, slice.map(record), version: state.libraryVersion, extra: ["Total-Results": String(rows.count)])
    }

    private func json(_ url: URL, _ object: Any, version: Int? = nil, extra: [String: String] = [:]) -> (Data, HTTPURLResponse) {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        var headers = extra
        headers["Content-Type"] = "application/json"
        return respond(url, 200, data: data, version: version, headers: headers)
    }

    private func respond(
        _ url: URL, _ status: Int, text: String = "", data: Data? = nil, version: Int? = nil, headers: [String: String] = [:]
    ) -> (Data, HTTPURLResponse) {
        var all = headers
        if let version { all["Last-Modified-Version"] = String(version) }
        return (data ?? Data(text.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: all)!)
    }
}
