import Foundation

/// A failure Kotlin can switch on: `code` is stable, `message` is for the listener or a log.
public struct CoreFailure: Error {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
}

typealias CoreHandler = @Sendable (Data) async throws -> Data

struct Nothing: Codable, Sendable {}

enum CoreJSON {
    /// The store and packets write ISO 8601 dates, so the bridge does too.
    static var encoder: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
    static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

/// Wraps a typed function as a handler: decodes its input, encodes its output.
func method<Input: Decodable, Output: Encodable>(_ run: @escaping @Sendable (Input) async throws -> Output) -> CoreHandler {
    { data in
        let input = try CoreJSON.decoder.decode(Input.self, from: data)
        return try CoreJSON.encoder.encode(try await run(input))
    }
}

/// Every method Kotlin can call. Each area owns one file in Handlers/ and names its methods "area.verb".
enum CoreMethods {
    static let all: [String: CoreHandler] = {
        var table: [String: CoreHandler] = [:]
        for area in [
            CoreHandlers.table, LibraryHandlers.table, ImportHandlers.table, FeedHandlers.table, MarginHandlers.table,
            ListeningHandlers.table, PacketHandlers.table, BackupRestore.table, ShareLinkHandlers.table, LinkMakingHandlers.table, SpeechHandlers.table, MapHandlers.table,
            NotesHandlers.table, ClubHandlers.table,
            PlayerHandlers.table,
            SettingsHandlers.table,
        ] {
            table.merge(area) { _, _ in preconditionFailure("two handlers share a method name") }
        }
        return table
    }()
}
