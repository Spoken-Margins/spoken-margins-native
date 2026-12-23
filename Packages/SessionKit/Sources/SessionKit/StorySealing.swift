#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// The phone's half of a private story (#851, `docs/design/story-protocol.md`): the poster's signed statements,
/// invites and join notes, the story key sealed for each follower with HPKE, and items sealed under per-item keys.
///
/// The server stores what this makes and checks the signatures; it never holds a key, a name or a Margin.
/// `research/B4/contracts/fixtures/story-sealing-vector.json` pins every deterministic value byte for byte, and the
/// Go server and the web opener check the same file.
public enum StorySealing {
    /// Anything wrong with a story's bytes, from a short frame to a bad signature, reads as this.
    public enum Failure: Error, Equatable, Sendable {
        case incompleteOrDamaged
    }

    public static let idByteCount = 16
    public static let keyByteCount = 32

    // MARK: - Frames

    /// `SMLINK` parts the stories add to the share link's 1, 2, 3 and 4.
    public enum Part: UInt8, Sendable {
        case item = 5
        case wrappedKey = 6
        case joinNote = 7
    }

    private static let magic = Data("SMLINK".utf8)
    private static let frameVersion: UInt8 = 1
    private static let nonceByteCount = 12
    private static let tagByteCount = 16

    static func header(_ part: Part) -> Data {
        var header = magic
        header.append(frameVersion)
        header.append(part.rawValue)
        return header
    }

    static func seal(_ plaintext: Data, part: Part, key: Data, context: Data, nonce: Data? = nil) throws -> Data {
        guard key.count == keyByteCount else { throw Failure.incompleteOrDamaged }
        let header = header(part)
        let gcmNonce = try nonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce()
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: gcmNonce, authenticating: header + context)
        var sealed = header
        sealed.append(contentsOf: box.nonce)
        sealed.append(box.ciphertext)
        sealed.append(box.tag)
        return sealed
    }

    static func open(_ sealed: Data, part: Part, key: Data, context: Data) throws(Failure) -> Data {
        let header = header(part)
        let bytes = Data(sealed)
        guard key.count == keyByteCount,
              bytes.count >= header.count + nonceByteCount + tagByteCount,
              bytes.prefix(header.count) == header else { throw .incompleteOrDamaged }
        let body = bytes.dropFirst(header.count)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: body.prefix(nonceByteCount)),
                ciphertext: body.dropFirst(nonceByteCount).dropLast(tagByteCount),
                tag: body.suffix(tagByteCount)
            )
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: header + context)
        } catch {
            throw .incompleteOrDamaged
        }
    }

    // MARK: - Small helpers

    static func hkdf(_ key: Data, _ info: String, _ count: Int) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: Data(), info: Data(info.utf8), outputByteCount: count)
            .withUnsafeBytes { Data($0) }
    }

    static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static func u64(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    public static func randomBytes(_ count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    public static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    public static func bytes(hex: String) -> Data? {
        guard hex.count.isMultiple(of: 2) else { return nil }
        var out = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }

    // MARK: - Story id

    /// The story id: the first 16 bytes of `SHA-256("sm-story-id-v1" ‖ poster public key)`.
    public static func storyID(posterPublicKey: Data) -> Data {
        sha256(Data("sm-story-id-v1".utf8) + posterPublicKey).prefix(idByteCount)
    }

    /// The story id written as a UUID, the `appAccountToken` an unlock purchase carries.
    public static func accountToken(storyID: Data) -> UUID? {
        guard storyID.count == idByteCount else { return nil }
        let raw = Array(storyID)
        return UUID(uuid: (raw[0], raw[1], raw[2], raw[3], raw[4], raw[5], raw[6], raw[7],
                           raw[8], raw[9], raw[10], raw[11], raw[12], raw[13], raw[14], raw[15]))
    }

    // MARK: - Signed statements

    /// One signed statement: `utf8(label) ‖ 0x00 ‖ (u32be(length) ‖ field)*`, signed with Ed25519.
    public struct Statement: Equatable, Sendable {
        public let label: String
        public let fields: [Data]

        public init(label: String, fields: [Data]) {
            self.label = label
            self.fields = fields
        }

        public var bytes: Data {
            var out = Data(label.utf8)
            out.append(0)
            for field in fields {
                withUnsafeBytes(of: UInt32(field.count).bigEndian) { out.append(contentsOf: $0) }
                out.append(field)
            }
            return out
        }

        public static func create(storyID: Data, posterPublicKey: Data) -> Statement {
            Statement(label: "sm-story-create-v1", fields: [storyID, posterPublicKey])
        }

        public static func invite(storyID: Data, inviteID: Data, proofHash: Data, expiryHour: UInt64) -> Statement {
            Statement(label: "sm-story-invite-v1", fields: [storyID, inviteID, proofHash, u64(expiryHour)])
        }

        public static func seat(storyID: Data, seatID: Data, inviteID: Data, followerPublicKey: Data) -> Statement {
            Statement(label: "sm-story-seat-v1", fields: [storyID, seatID, inviteID, followerPublicKey])
        }

        public static func decline(storyID: Data, inviteID: Data) -> Statement {
            Statement(label: "sm-story-decline-v1", fields: [storyID, inviteID])
        }

        /// The copies are sorted by seat id, so the phone and the server build the same bytes from any order.
        public static func keys(storyID: Data, epoch: UInt64, copies: [KeyCopy]) -> Statement {
            var fields = [storyID, u64(epoch)]
            for copy in copies.sorted(by: { $0.seatID.lexicographicallyPrecedes($1.seatID) }) {
                fields.append(copy.seatID)
                fields.append(copy.sealed)
            }
            return Statement(label: "sm-story-keys-v1", fields: fields)
        }

        public static func item(storyID: Data, itemID: Data, epoch: UInt64, wrappedKey: Data, body: Data) -> Statement {
            Statement(label: "sm-story-item-v1", fields: [storyID, itemID, u64(epoch), sha256(wrappedKey), sha256(body)])
        }

        public static func remove(storyID: Data, seatID: Data) -> Statement {
            Statement(label: "sm-story-remove-v1", fields: [storyID, seatID])
        }

        public static func read(storyID: Data, unixMinute: UInt64) -> Statement {
            Statement(label: "sm-story-read-v1", fields: [storyID, u64(unixMinute)])
        }
    }

    /// The poster's signing key. On a phone its raw bytes live in iCloud Keychain; tests make one from a seed.
    public struct PosterKey: Sendable {
        // The raw 32 bytes, not the key object: swift-crypto's private keys (Linux) are not Sendable, so the
        // key is rebuilt from bytes the initialisers already checked whenever it is used.
        public let rawRepresentation: Data

        public init() { rawRepresentation = Curve25519.Signing.PrivateKey().rawRepresentation }

        public init(rawRepresentation: Data) throws {
            do { _ = try Curve25519.Signing.PrivateKey(rawRepresentation: rawRepresentation) } catch { throw Failure.incompleteOrDamaged }
            self.rawRepresentation = rawRepresentation
        }

        var key: Curve25519.Signing.PrivateKey {
            // Cannot fail: both initialisers only keep bytes this initialiser accepted.
            try! Curve25519.Signing.PrivateKey(rawRepresentation: rawRepresentation)
        }
        public var publicKey: Data { key.publicKey.rawRepresentation }
        public var storyID: Data { StorySealing.storyID(posterPublicKey: publicKey) }

        public func sign(_ statement: Statement) throws -> Data { try key.signature(for: statement.bytes) }
    }

    /// Checks a statement against the poster's public key, as the server and a follower both do.
    public static func verify(_ statement: Statement, signature: Data, posterPublicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: posterPublicKey) else { return false }
        return key.isValidSignature(signature, for: statement.bytes)
    }

    // MARK: - Invites

    /// What an invite's secret becomes. The secret travels only in the link's `#` part.
    public struct Invite: Equatable, Sendable {
        public let secret: Data
        public let id: Data
        public let proof: Data
        public let joinKey: Data

        public init?(secret: Data) {
            guard secret.count == keyByteCount else { return nil }
            self.secret = secret
            id = hkdf(secret, "sm-story-invite-id-v1", idByteCount)
            proof = hkdf(secret, "sm-story-invite-proof-v1", keyByteCount)
            joinKey = hkdf(secret, "sm-story-join-v1", keyByteCount)
        }

        public static func random() -> Invite { Invite(secret: randomBytes(keyByteCount))! }

        public var proofHash: Data { sha256(proof) }

        /// `https://<host>/s/<story id>#<secret>`.
        public func link(host: String, storyID: Data) -> String {
            "https://\(host)/s/\(hex(storyID))#\(ShareLinkSealing.Key(bytes: secret)!.fragment)"
        }
    }

    /// The note a joiner seals for the poster: the name they typed, and whether this seat is a browser.
    public struct JoinNote: Codable, Equatable, Sendable {
        public static let schemaValue = "spokenmargins.story-join.v1"
        public var schema: String
        public var name: String
        public var browser: Bool

        public init(name: String, browser: Bool) {
            schema = Self.schemaValue
            self.name = name
            self.browser = browser
        }
    }

    public static func sealJoinNote(_ note: JoinNote, invite: Invite, storyID: Data, nonce: Data? = nil) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try seal(encoder.encode(note), part: .joinNote, key: invite.joinKey, context: storyID + invite.id, nonce: nonce)
    }

    public static func openJoinNote(_ sealed: Data, invite: Invite, storyID: Data) throws(Failure) -> JoinNote {
        let plain = try open(sealed, part: .joinNote, key: invite.joinKey, context: storyID + invite.id)
        guard let note = try? JSONDecoder().decode(JoinNote.self, from: plain), note.schema == JoinNote.schemaValue else {
            throw .incompleteOrDamaged
        }
        return note
    }

    // MARK: - Story keys, sealed for each follower

    /// A follower's key pair. The private half never leaves the device that made it.
    public struct FollowerKey: Sendable {
        // The raw 32 bytes, not the key object: swift-crypto's private keys (Linux) are not Sendable, so the
        // key is rebuilt from bytes the initialisers already checked whenever it is used.
        public let rawRepresentation: Data

        public init() { rawRepresentation = Curve25519.KeyAgreement.PrivateKey().rawRepresentation }

        public init(rawRepresentation: Data) throws {
            do { _ = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawRepresentation) } catch { throw Failure.incompleteOrDamaged }
            self.rawRepresentation = rawRepresentation
        }

        var key: Curve25519.KeyAgreement.PrivateKey {
            // Cannot fail: both initialisers only keep bytes this initialiser accepted.
            try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawRepresentation)
        }
        public var publicKey: Data { key.publicKey.rawRepresentation }
    }

    /// One seat's copy of a story key: HPKE `enc (32) ‖ ciphertext (48)`.
    public struct KeyCopy: Equatable, Sendable {
        public let seatID: Data
        public let sealed: Data

        public init(seatID: Data, sealed: Data) {
            self.seatID = seatID
            self.sealed = sealed
        }
    }

    // Computed, not stored: swift-crypto's Ciphersuite (Linux) is not Sendable, so a stored static is refused.
    static var hpkeSuite: HPKE.Ciphersuite { HPKE.Ciphersuite(kem: .Curve25519_HKDF_SHA256, kdf: .HKDF_SHA256, aead: .AES_GCM_256) }
    private static let encapsulatedKeyByteCount = 32

    static func keyInfo(storyID: Data, seatID: Data, epoch: UInt64) -> Data {
        Data("sm-story-key-v1".utf8) + storyID + seatID + u64(epoch)
    }

    public static func sealStoryKey(_ storyKey: Data, for followerPublicKey: Data, storyID: Data, seatID: Data, epoch: UInt64) throws -> KeyCopy {
        guard storyKey.count == keyByteCount else { throw Failure.incompleteOrDamaged }
        let recipient: Curve25519.KeyAgreement.PublicKey
        do { recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: followerPublicKey) } catch { throw Failure.incompleteOrDamaged }
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: hpkeSuite, info: keyInfo(storyID: storyID, seatID: seatID, epoch: epoch))
        let ciphertext = try sender.seal(storyKey)
        return KeyCopy(seatID: seatID, sealed: sender.encapsulatedKey + ciphertext)
    }

    public static func openStoryKey(_ copy: KeyCopy, follower: FollowerKey, storyID: Data, epoch: UInt64) throws(Failure) -> Data {
        guard copy.sealed.count > encapsulatedKeyByteCount else { throw .incompleteOrDamaged }
        do {
            var recipient = try HPKE.Recipient(
                privateKey: follower.key,
                ciphersuite: hpkeSuite,
                info: keyInfo(storyID: storyID, seatID: copy.seatID, epoch: epoch),
                encapsulatedKey: copy.sealed.prefix(encapsulatedKeyByteCount)
            )
            let key = try recipient.open(copy.sealed.dropFirst(encapsulatedKeyByteCount))
            guard key.count == keyByteCount else { throw Failure.incompleteOrDamaged }
            return key
        } catch {
            throw .incompleteOrDamaged
        }
    }

    // MARK: - Items

    /// One posted item: the packet sealed under its own key, and that key wrapped under the epoch's story key.
    public struct SealedItem: Equatable, Sendable {
        public let itemID: Data
        public let epoch: UInt64
        public let wrappedKey: Data
        public let body: Data

        public init(itemID: Data, epoch: UInt64, wrappedKey: Data, body: Data) {
            self.itemID = itemID
            self.epoch = epoch
            self.wrappedKey = wrappedKey
            self.body = body
        }
    }

    static func wrapKey(storyKey: Data) -> Data { hkdf(storyKey, "sm-story-wrap-v1", keyByteCount) }

    static func wrapContext(storyID: Data, itemID: Data, epoch: UInt64) -> Data { storyID + itemID + u64(epoch) }

    public static func sealItem(
        packet: Data,
        storyID: Data,
        storyKey: Data,
        epoch: UInt64,
        itemID: Data = randomBytes(idByteCount),
        itemKey: Data = randomBytes(keyByteCount),
        bodyNonce: Data? = nil,
        wrapNonce: Data? = nil
    ) throws -> SealedItem {
        let body = try seal(packet, part: .item, key: itemKey, context: storyID + itemID, nonce: bodyNonce)
        let wrapped = try seal(itemKey, part: .wrappedKey, key: wrapKey(storyKey: storyKey),
                               context: wrapContext(storyID: storyID, itemID: itemID, epoch: epoch), nonce: wrapNonce)
        return SealedItem(itemID: itemID, epoch: epoch, wrappedKey: wrapped, body: body)
    }

    /// Opens an item with the story key of its epoch. A key from another epoch, story or item fails.
    public static func openItem(_ item: SealedItem, storyID: Data, storyKey: Data) throws(Failure) -> Data {
        let itemKey = try open(item.wrappedKey, part: .wrappedKey, key: wrapKey(storyKey: storyKey),
                               context: wrapContext(storyID: storyID, itemID: item.itemID, epoch: item.epoch))
        return try open(item.body, part: .item, key: itemKey, context: storyID + item.itemID)
    }
}
