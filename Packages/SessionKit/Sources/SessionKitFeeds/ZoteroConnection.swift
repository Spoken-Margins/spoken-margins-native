import Foundation
import SessionKit

// #4341, slice 3: the listener connects their own Zotero library with an API key they make on zotero.org (#4342: the
// key check supplies the user ID). The key is kept in the Keychain by the app; these are the rules and words around it, host-tested.

/// The listener's connected library, as the screens show it. It never holds the key.
public struct ZoteroConnection: Equatable, Sendable {
    public var userID: Int
    /// What Zotero calls the library, read from its records; nil when it said nothing.
    public var libraryName: String?

    public init(userID: Int, libraryName: String?) {
        self.userID = userID
        self.libraryName = libraryName
    }

    /// "Connected as <name>", or "Connected to Zotero" when the library gave no name.
    public var statusLine: String {
        if let libraryName, !libraryName.isEmpty { return "Connected as \(libraryName)" }
        return "Connected to Zotero"
    }
}

public enum ZoteroConnectionInput {
    /// Where Zotero lists a person's user ID and API keys (its web API docs point here).
    public static let keysPage = URL(string: "https://www.zotero.org/settings/keys")!

    /// Where a new key is made (#4342): the Connect page's "Make a key on zotero.org".
    public static let newKeyPage = URL(string: "https://www.zotero.org/settings/keys/new")!

    public enum Problem: Error, Equatable, Sendable {
        case keyMissing
        /// Something was typed, but it can't be a Zotero key (#4342): a space inside it, a symbol, too long.
        case keyMalformed

        public var message: String {
            switch self {
            case .keyMissing: return "Enter your Zotero API key."
            case .keyMalformed: return "That doesn\u{2019}t look like a Zotero key. Check that you copied all of it."
            }
        }
    }

    /// The typed key alone, trimmed (#4342: the key check supplies the user ID, so Connect has one field). A key is one
    /// word of ASCII letters and digits, at most 64 long, as Zotero makes them. Nothing is sent for a key this refuses.
    public static func validate(apiKey: String) -> Result<String, Problem> {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failure(.keyMissing) }
        guard key.count <= 64, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return .failure(.keyMalformed)
        }
        return .success(key)
    }
}

/// What a key may do, from Zotero's `GET /keys/current` (#4342). Kept by the app in `UserDefaults` in this struct's own
/// flat Codable form; `init(keyResponse:)` reads Zotero's reply, whose `key` field (the key itself) is never read or kept.
public struct ZoteroKeyAccess: Codable, Equatable, Sendable {
    public var userID: Int
    /// The account's name on zotero.org; nil when the reply gave none.
    public var username: String?
    /// `access.user.library`: the key reads My Library.
    public var library: Bool
    /// `access.user.notes`: the key reads and writes notes.
    public var notes: Bool
    /// `access.user.write`: the key may change My Library.
    public var write: Bool

    public init(userID: Int, username: String?, library: Bool, notes: Bool, write: Bool) {
        self.userID = userID
        self.username = username
        self.library = library
        self.notes = notes
        self.write = write
    }

    /// Sending Margins as notes needs all three.
    public var canSendNotes: Bool { library && notes && write }

    public enum ReadError: Error, Equatable, Sendable {
        /// Not a key record: no positive `userID`.
        case notAKeyRecord
    }

    /// Reads `GET /keys/current`'s JSON. A permission Zotero leaves out, or writes as anything but `true`, counts as
    /// not granted, so an odd reply can only make the page say a key can't add notes, never send with a key that can't.
    public init(keyResponse data: Data) throws {
        guard data.count <= 1_024 * 1_024, let reply = try? JSONDecoder().decode(KeyReply.self, from: data),
              let id = reply.userID, id > 0
        else { throw ReadError.notAKeyRecord }
        let user = reply.access?.user
        let name = reply.username?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            userID: id, username: name?.isEmpty == false ? name : nil,
            library: user?.library == true, notes: user?.notes == true, write: user?.write == true
        )
    }

    /// As little of the reply as is read. Each field is read on its own, so one of an odd type reads as absent.
    private struct KeyReply: Decodable {
        var userID: Int?
        var username: String?
        var access: Access?

        struct Access: Decodable { var user: User? }
        struct User: Decodable {
            var library: Bool?
            var notes: Bool?
            var write: Bool?
            init(from decoder: Decoder) throws {
                let box = try decoder.container(keyedBy: Key.self)
                library = (try? box.decodeIfPresent(Bool.self, forKey: .library)) ?? nil
                notes = (try? box.decodeIfPresent(Bool.self, forKey: .notes)) ?? nil
                write = (try? box.decodeIfPresent(Bool.self, forKey: .write)) ?? nil
            }
            private enum Key: String, CodingKey { case library, notes, write }
        }

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: Key.self)
            if let number = (try? box.decodeIfPresent(Int.self, forKey: .userID)) ?? nil {
                userID = number
            } else {
                userID = ((try? box.decodeIfPresent(String.self, forKey: .userID)) ?? nil).flatMap { Int($0) }
            }
            username = (try? box.decodeIfPresent(String.self, forKey: .username)) ?? nil
            access = (try? box.decodeIfPresent(Access.self, forKey: .access)) ?? nil
        }
        private enum Key: String, CodingKey { case userID, username, access }
    }
}
