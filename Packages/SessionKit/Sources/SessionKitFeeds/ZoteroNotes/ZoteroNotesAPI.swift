import Foundation
import SessionKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// #4342: the Zotero web API v3 calls that send Margins as notes, for the listener's own library only (`/users/<id>`).
// It writes only notes with a `parentItem` and updates only the app's own notes: it never creates or changes an entry.
// The key travels in the `Zotero-API-Key` header, never in an address, and no error carries it.

/// How a Zotero call failed.
public enum ZoteroAPIError: Error, Equatable, Sendable {
    /// 403: the key was refused (deleted on zotero.org, or lacks the access asked for).
    case keyRefused
    /// 429, with `Retry-After` in seconds when Zotero sent it.
    case rateLimited(retryAfter: TimeInterval?)
    /// Any other status the call doesn't expect.
    case http(Int)
    /// The phone is offline, or the connection was lost.
    case offline
    /// 412: the note changed since the version sent.
    case preconditionFailed
    /// 404.
    case notFound
    /// A 2xx reply the app can't read.
    case unreadableReply
}

/// One item of My Library as the DOI index reads it.
public struct ZoteroLibraryRecord: Equatable, Sendable {
    public var key: String
    public var itemType: String
    public var doi: String?
    public var extra: String?
    public var archiveID: String?
    /// In the trash (`data.deleted`). Only a `since` read asks for trashed items; the index drops them like deleted ones.
    public var deleted: Bool

    public init(key: String, itemType: String, doi: String? = nil, extra: String? = nil, archiveID: String? = nil, deleted: Bool = false) {
        self.key = key
        self.itemType = itemType
        self.doi = doi
        self.extra = extra
        self.archiveID = archiveID
        self.deleted = deleted
    }
}

/// A note as Zotero holds it.
public struct ZoteroNoteRecordReply: Equatable, Sendable {
    public var key: String
    public var version: Int?
    public var html: String
    public var parentItem: String?
    public var tags: [String]
    /// In the trash (`data.deleted`). The key read with `note(key:)` may be any item, an entry included.
    public var deleted: Bool
}

/// A page of a list call.
public struct ZoteroPage<Row: Equatable & Sendable>: Equatable, Sendable {
    public var rows: [Row]
    /// `Total-Results`.
    public var total: Int?
    /// `Last-Modified-Version`: the library's version.
    public var libraryVersion: Int?
    /// 304 to `If-Modified-Since-Version`: nothing changed.
    public var notModified: Bool
    /// `Backoff`, in seconds.
    public var backoff: TimeInterval?
}

/// A note to create.
public struct ZoteroNewNote: Equatable, Sendable {
    public var parentKey: String
    public var html: String
    public init(parentKey: String, html: String) {
        self.parentKey = parentKey
        self.html = html
    }
}

/// Zotero's answer to a create batch, by index in the batch.
public struct ZoteroCreateReply: Equatable, Sendable {
    public struct Created: Equatable, Sendable {
        public var key: String
        public var version: Int?
    }

    public struct Failed: Equatable, Sendable {
        public var code: Int
        public var message: String
    }

    public var created: [Int: Created]
    public var failed: [Int: Failed]
    public var backoff: TimeInterval?
}

public struct ZoteroNotesAPI: Sendable {
    public typealias Transport = ReadLaterClient.Transport
    public static let base = "https://api.zotero.org"
    /// Zotero takes at most 50 objects in one write.
    public static let maximumBatch = 50
    public static let pageSize = 100

    let transport: Transport
    let apiKey: String
    public let userID: Int
    let writeToken: @Sendable () -> String

    /// `writeToken` makes each create's `Zotero-Write-Token` (32 characters); tests may fix it.
    public init(
        transport: @escaping Transport, apiKey: String, userID: Int,
        writeToken: @escaping @Sendable () -> String = { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
    ) {
        self.transport = transport
        self.apiKey = apiKey
        self.userID = userID
        self.writeToken = writeToken
    }

    // MARK: Key check

    /// `GET /keys/current`: who the key belongs to and what it may do. 403 is `keyRefused`.
    public static func checkKey(_ apiKey: String, transport: Transport) async throws -> ZoteroKeyAccess {
        var request = URLRequest(url: URL(string: base + "/keys/current")!)
        request.setValue(apiKey, forHTTPHeaderField: ZoteroPaperAPI.keyHeader)
        let (data, response) = try await send(request, transport: transport)
        guard response.statusCode == 200 else { throw failure(response) }
        do { return try ZoteroKeyAccess(keyResponse: data) } catch { throw ZoteroAPIError.unreadableReply }
    }

    // MARK: Reads

    /// A page of My Library's top-level items, for the DOI index: all of them, or those changed since `since`.
    /// `ifModifiedSince` makes an unchanged library answer 304 with no body.
    ///
    /// Pages are read in a stable order (oldest added first), so paging by `start` neither skips nor repeats an entry
    /// when another changes meanwhile. A `since` read also asks for trashed items (`includeTrashed=1`): moving an entry
    /// to the trash only changes it, and `/deleted` lists only entries emptied from the trash, so without them a trashed
    /// entry would go on matching. Such a record comes back with `deleted` set.
    public func libraryItems(since: Int?, start: Int, ifModifiedSince: Int? = nil) async throws -> ZoteroPage<ZoteroLibraryRecord> {
        var query = [URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "limit", value: String(Self.pageSize)),
                     URLQueryItem(name: "start", value: String(start)),
                     URLQueryItem(name: "sort", value: "dateAdded"), URLQueryItem(name: "direction", value: "asc")]
        if let since {
            query.append(URLQueryItem(name: "since", value: String(since)))
            query.append(URLQueryItem(name: "includeTrashed", value: "1"))
        }
        var request = request(path: "/items/top", query: query)
        if let ifModifiedSince { request.setValue(String(ifModifiedSince), forHTTPHeaderField: "If-Modified-Since-Version") }
        let (data, response) = try await Self.send(request, transport: transport)
        if response.statusCode == 304 {
            return ZoteroPage(rows: [], total: 0, libraryVersion: ifModifiedSince, notModified: true, backoff: Self.backoff(response))
        }
        guard response.statusCode == 200 else { throw Self.failure(response) }
        guard let rows = try? JSONDecoder().decode([ZoteroPaperReader.Lossy<ItemRecord>].self, from: data) else {
            throw ZoteroAPIError.unreadableReply
        }
        return page(response, rows: rows.compactMap(\.value).map {
            ZoteroLibraryRecord(
                key: $0.key, itemType: $0.data.itemType, doi: $0.data.DOI, extra: $0.data.extra, archiveID: $0.data.archiveID,
                deleted: $0.data.deleted
            )
        })
    }

    /// The keys of items deleted from My Library since `since` (`/deleted`).
    public func deletedItems(since: Int) async throws -> ZoteroPage<String> {
        let request = request(path: "/deleted", query: [URLQueryItem(name: "since", value: String(since))])
        let (data, response) = try await Self.send(request, transport: transport)
        guard response.statusCode == 200 else { throw Self.failure(response) }
        struct Deleted: Decodable { var items: [String]? }
        guard let deleted = try? JSONDecoder().decode(Deleted.self, from: data) else { throw ZoteroAPIError.unreadableReply }
        return page(response, rows: deleted.items ?? [])
    }

    /// A page of the notes in My Library tagged "Spoken Margins": the app's own, found again by their `ref`.
    public func taggedNotes(start: Int) async throws -> ZoteroPage<ZoteroNoteRecordReply> {
        let request = request(path: "/items", query: [
            URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "itemType", value: "note"),
            URLQueryItem(name: "tag", value: ZoteroNoteBody.tag), URLQueryItem(name: "limit", value: String(Self.pageSize)),
            URLQueryItem(name: "start", value: String(start)),
        ])
        let (data, response) = try await Self.send(request, transport: transport)
        guard response.statusCode == 200 else { throw Self.failure(response) }
        guard let rows = try? JSONDecoder().decode([ZoteroPaperReader.Lossy<NoteRecord>].self, from: data) else {
            throw ZoteroAPIError.unreadableReply
        }
        return page(response, rows: rows.compactMap(\.value).map(\.reply))
    }

    /// One note.
    public func note(key: String) async throws -> ZoteroNoteRecordReply {
        let request = request(path: "/items/" + Self.pathKey(key), query: [URLQueryItem(name: "format", value: "json")])
        let (data, response) = try await Self.send(request, transport: transport)
        guard response.statusCode == 200 else { throw Self.failure(response) }
        guard let record = try? JSONDecoder().decode(NoteRecord.self, from: data) else { throw ZoteroAPIError.unreadableReply }
        var reply = record.reply
        reply.version = reply.version ?? Self.version(response)
        return reply
    }

    // MARK: Writes

    /// Creates up to 50 child notes, each tagged "Spoken Margins". Zotero answers per object: a refused object is in
    /// `failed` and the rest are still created.
    public func createNotes(_ notes: [ZoteroNewNote]) async throws -> ZoteroCreateReply {
        precondition(notes.count <= Self.maximumBatch, "Zotero takes at most 50 objects in one write")
        var request = request(path: "/items", query: [])
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(writeToken(), forHTTPHeaderField: "Zotero-Write-Token")
        let body: [[String: Any]] = notes.map {
            ["itemType": "note", "parentItem": $0.parentKey, "note": $0.html, "tags": [["tag": ZoteroNoteBody.tag]]]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (data, response) = try await Self.send(request, transport: transport)
        guard response.statusCode == 200 else { throw Self.failure(response) }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ZoteroAPIError.unreadableReply
        }
        let libraryVersion = Self.version(response)
        var created: [Int: ZoteroCreateReply.Created] = [:]
        for (index, value) in (object["successful"] as? [String: Any]) ?? [:] {
            guard let index = Int(index), let saved = value as? [String: Any], let key = saved["key"] as? String else { continue }
            created[index] = .init(key: key, version: Self.int(saved["version"]) ?? libraryVersion)
        }
        // Older replies carry only `success` (index to key).
        for (index, value) in (object["success"] as? [String: Any]) ?? [:] {
            guard let index = Int(index), created[index] == nil, let key = value as? String else { continue }
            created[index] = .init(key: key, version: libraryVersion)
        }
        for (index, value) in (object["unchanged"] as? [String: Any]) ?? [:] {
            guard let index = Int(index), created[index] == nil, let key = value as? String else { continue }
            created[index] = .init(key: key, version: nil)
        }
        var failed: [Int: ZoteroCreateReply.Failed] = [:]
        for (index, value) in (object["failed"] as? [String: Any]) ?? [:] {
            guard let index = Int(index), let detail = value as? [String: Any] else { continue }
            failed[index] = .init(code: Self.int(detail["code"]) ?? 0, message: detail["message"] as? String ?? "")
        }
        return ZoteroCreateReply(created: created, failed: failed, backoff: Self.backoff(response))
    }

    /// Replaces a note's words, only if it is still at `version`. Returns the new version (from `Last-Modified-Version`)
    /// and `Backoff`. `parentKey`, when given, also moves the note to that entry.
    public func updateNote(key: String, html: String, version: Int, parentKey: String? = nil) async throws -> (version: Int?, backoff: TimeInterval?) {
        var request = request(path: "/items/" + Self.pathKey(key), query: [])
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(String(version), forHTTPHeaderField: "If-Unmodified-Since-Version")
        var body: [String: Any] = ["note": html]
        if let parentKey { body["parentItem"] = parentKey }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (_, response) = try await Self.send(request, transport: transport)
        guard response.statusCode == 204 || response.statusCode == 200 else { throw Self.failure(response) }
        return (Self.version(response), Self.backoff(response))
    }

    // MARK: Plumbing

    private func request(path: String, query: [URLQueryItem]) -> URLRequest {
        var components = URLComponents(string: Self.base + "/users/\(userID)" + path)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.setValue(apiKey, forHTTPHeaderField: ZoteroPaperAPI.keyHeader)
        return request
    }

    private func page<Row>(_ response: HTTPURLResponse, rows: [Row]) -> ZoteroPage<Row> {
        ZoteroPage(
            rows: rows, total: Self.header(response, "Total-Results").flatMap { Int($0) },
            libraryVersion: Self.version(response), notModified: false, backoff: Self.backoff(response)
        )
    }

    /// The errors that mean "no network right now". Any other transport error is passed on as it is.
    public static let offlineErrors: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
        .dataNotAllowed, .internationalRoamingOff, .dnsLookupFailed,
    ]

    private static func send(_ request: URLRequest, transport: Transport) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.timeoutInterval = 30
        for (name, value) in ZoteroPaperAPI.requestHeaders { request.setValue(value, forHTTPHeaderField: name) }
        do {
            return try await transport(request)
        } catch let error as URLError where offlineErrors.contains(error.code) {
            throw ZoteroAPIError.offline
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }

    static func failure(_ response: HTTPURLResponse) -> ZoteroAPIError {
        switch response.statusCode {
        case 403: return .keyRefused
        case 404: return .notFound
        case 412: return .preconditionFailed
        case 429: return .rateLimited(retryAfter: header(response, "Retry-After").flatMap { TimeInterval($0) })
        default: return .http(response.statusCode)
        }
    }

    static func header(_ response: HTTPURLResponse, _ name: String) -> String? {
        if let value = response.value(forHTTPHeaderField: name) { return value.trimmingCharacters(in: .whitespaces) }
        let lower = name.lowercased()
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, key.lowercased() == lower, let value = value as? String {
                return value.trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    static func backoff(_ response: HTTPURLResponse) -> TimeInterval? {
        header(response, "Backoff").flatMap { TimeInterval($0) }.flatMap { $0 > 0 ? $0 : nil }
    }

    static func version(_ response: HTTPURLResponse) -> Int? { header(response, "Last-Modified-Version").flatMap { Int($0) } }

    private static func int(_ value: Any?) -> Int? {
        switch value {
        case let number as Int: return number
        case let number as NSNumber: return number.intValue
        case let text as String: return Int(text)
        default: return nil
        }
    }

    /// Zotero keys are 8 letters and digits; anything else is escaped so it stays one path segment.
    private static func pathKey(_ key: String) -> String {
        key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
    }

    // MARK: The JSON, as little of it as is read

    struct ItemRecord: Decodable {
        var key: String
        var data: Fields
        struct Fields: Decodable {
            var itemType: String
            var DOI: String?
            var extra: String?
            var archiveID: String?
            /// Zotero writes `"deleted": 1` (some clients `true`) on a trashed item, and leaves it out otherwise.
            var deleted: Bool
            init(from decoder: Decoder) throws {
                let box = try decoder.container(keyedBy: Key.self)
                itemType = try box.decode(String.self, forKey: .itemType)
                DOI = (try? box.decodeIfPresent(String.self, forKey: .DOI)) ?? nil
                extra = (try? box.decodeIfPresent(String.self, forKey: .extra)) ?? nil
                archiveID = (try? box.decodeIfPresent(String.self, forKey: .archiveID)) ?? nil
                deleted = ZoteroNotesAPI.trashFlag(in: box, forKey: .deleted)
            }
            private enum Key: String, CodingKey { case itemType, DOI, extra, archiveID, deleted }
        }
    }

    /// Zotero writes `"deleted": 1` (some clients `true`) on a trashed item, and leaves it out otherwise.
    static func trashFlag<K: CodingKey>(in box: KeyedDecodingContainer<K>, forKey key: K) -> Bool {
        if let number = (try? box.decodeIfPresent(Int.self, forKey: key)) ?? nil { return number != 0 }
        if let flag = (try? box.decodeIfPresent(Bool.self, forKey: key)) ?? nil { return flag }
        if let text = (try? box.decodeIfPresent(String.self, forKey: key)) ?? nil { return text == "1" || text.lowercased() == "true" }
        return false
    }

    struct NoteRecord: Decodable {
        var key: String
        var version: Int?
        var data: Fields
        struct Fields: Decodable {
            var note: String?
            var parentItem: String?
            var tags: [Tag]?
            var deleted: Bool
            struct Tag: Decodable { var tag: String }
            init(from decoder: Decoder) throws {
                let box = try decoder.container(keyedBy: Key.self)
                note = (try? box.decodeIfPresent(String.self, forKey: .note)) ?? nil
                parentItem = (try? box.decodeIfPresent(String.self, forKey: .parentItem)) ?? nil
                tags = (try? box.decodeIfPresent([Tag].self, forKey: .tags)) ?? nil
                deleted = ZoteroNotesAPI.trashFlag(in: box, forKey: .deleted)
            }
            private enum Key: String, CodingKey { case note, parentItem, tags, deleted }
        }

        var reply: ZoteroNoteRecordReply {
            ZoteroNoteRecordReply(
                key: key, version: version, html: data.note ?? "", parentItem: data.parentItem, tags: (data.tags ?? []).map(\.tag),
                deleted: data.deleted
            )
        }
    }
}
