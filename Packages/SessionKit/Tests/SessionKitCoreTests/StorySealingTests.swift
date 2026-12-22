import Foundation
import XCTest
@testable import SessionKit
import SessionKitTestInputs

/// A private story's keys, statements and sealing (#851, `docs/design/story-protocol.md`).
final class StorySealingTests: XCTestCase {
    private typealias S = StorySealing

    // MARK: - The shared vector

    func testVectorDerivationsMatch() throws {
        let v = try Vector.load()
        let poster = try S.PosterKey(rawRepresentation: hex(v.posterSeedHex))
        XCTAssertEqual(S.hex(poster.publicKey), v.posterPublicKeyHex)
        XCTAssertEqual(S.hex(poster.storyID), v.storyIDHex)
        XCTAssertEqual(S.accountToken(storyID: poster.storyID)?.uuidString.lowercased(), v.accountToken)

        let invite = try XCTUnwrap(S.Invite(secret: hex(v.invite.secretHex)))
        XCTAssertEqual(S.hex(invite.id), v.invite.idHex)
        XCTAssertEqual(S.hex(invite.proof), v.invite.proofHex)
        XCTAssertEqual(S.hex(invite.proofHash), v.invite.proofHashHex)
        XCTAssertEqual(S.hex(invite.joinKey), v.invite.joinKeyHex)
        XCTAssertEqual(invite.link(host: "spokenmargins.proximitytoprogress.com", storyID: poster.storyID), v.invite.link)

        let follower = try S.FollowerKey(rawRepresentation: hex(v.follower.privateKeyHex))
        XCTAssertEqual(S.hex(follower.publicKey), v.follower.publicKeyHex)
    }

    func testVectorStatementsHaveTheSameBytesAndTheirSignaturesVerify() throws {
        let v = try Vector.load()
        let poster = try S.PosterKey(rawRepresentation: hex(v.posterSeedHex))
        let storyID = poster.storyID
        let invite = try XCTUnwrap(S.Invite(secret: hex(v.invite.secretHex)))
        let seatID = try hex(v.seatIDHex)
        let follower = try S.FollowerKey(rawRepresentation: hex(v.follower.privateKeyHex))
        let copy = S.KeyCopy(seatID: seatID, sealed: try b64(v.keyCopy.sealedBase64))
        let item = S.SealedItem(itemID: try hex(v.item.itemIDHex), epoch: v.epoch,
                                wrappedKey: try b64(v.item.wrappedKeyBase64), body: try b64(v.item.bodyBase64))
        let built: [S.Statement] = [
            .create(storyID: storyID, posterPublicKey: poster.publicKey),
            .invite(storyID: storyID, inviteID: invite.id, proofHash: invite.proofHash, expiryHour: v.expiryHour),
            .seat(storyID: storyID, seatID: seatID, inviteID: invite.id, followerPublicKey: follower.publicKey),
            .decline(storyID: storyID, inviteID: invite.id),
            .keys(storyID: storyID, epoch: v.epoch, copies: [copy]),
            .item(storyID: storyID, itemID: item.itemID, epoch: item.epoch, wrappedKey: item.wrappedKey, body: item.body),
            .remove(storyID: storyID, seatID: seatID),
            .read(storyID: storyID, unixMinute: v.unixMinute),
        ]
        XCTAssertEqual(built.count, v.statements.count)
        for (statement, expected) in zip(built, v.statements) {
            XCTAssertEqual(statement.label, expected.label)
            XCTAssertEqual(S.hex(statement.bytes), expected.bytesHex, expected.label)
            XCTAssertTrue(S.verify(statement, signature: try hex(expected.signatureHex), posterPublicKey: poster.publicKey), expected.label)
            // CryptoKit's Ed25519 signatures are not deterministic, so a fresh one is checked by verifying it.
            XCTAssertTrue(S.verify(statement, signature: try poster.sign(statement), posterPublicKey: poster.publicKey), expected.label)
        }
    }

    func testVectorFramesSealAndOpenByteForByte() throws {
        let v = try Vector.load()
        let storyID = try hex(v.storyIDHex)
        let invite = try XCTUnwrap(S.Invite(secret: hex(v.invite.secretHex)))

        let note = try S.openJoinNote(b64(v.joinNote.sealedBase64), invite: invite, storyID: storyID)
        XCTAssertEqual(note, S.JoinNote(name: "Ben", browser: false))
        XCTAssertEqual(try S.sealJoinNote(note, invite: invite, storyID: storyID, nonce: hex(v.joinNote.nonceHex)),
                       try b64(v.joinNote.sealedBase64))

        let item = try S.sealItem(packet: b64(v.item.packetBase64), storyID: storyID, storyKey: hex(v.storyKeyHex), epoch: v.epoch,
                                  itemID: hex(v.item.itemIDHex), itemKey: hex(v.item.itemKeyHex),
                                  bodyNonce: hex(v.item.bodyNonceHex), wrapNonce: hex(v.item.wrapNonceHex))
        XCTAssertEqual(item.body, try b64(v.item.bodyBase64))
        XCTAssertEqual(item.wrappedKey, try b64(v.item.wrappedKeyBase64))
        XCTAssertEqual(S.hex(S.wrapKey(storyKey: try hex(v.storyKeyHex))), v.item.wrapKeyHex)
        XCTAssertEqual(try S.openItem(item, storyID: storyID, storyKey: hex(v.storyKeyHex)), try b64(v.item.packetBase64))
    }

    func testVectorKeyCopyOpensWithTheFollowersKey() throws {
        let v = try Vector.load()
        let follower = try S.FollowerKey(rawRepresentation: hex(v.follower.privateKeyHex))
        let copy = S.KeyCopy(seatID: try hex(v.seatIDHex), sealed: try b64(v.keyCopy.sealedBase64))
        XCTAssertEqual(S.hex(S.keyInfo(storyID: try hex(v.storyIDHex), seatID: copy.seatID, epoch: v.epoch)), v.keyCopy.infoHex)
        XCTAssertEqual(S.hex(try S.openStoryKey(copy, follower: follower, storyID: hex(v.storyIDHex), epoch: v.epoch)), v.storyKeyHex)
        XCTAssertThrowsError(try S.openStoryKey(copy, follower: follower, storyID: hex(v.storyIDHex), epoch: v.epoch + 1))
        XCTAssertThrowsError(try S.openStoryKey(copy, follower: S.FollowerKey(), storyID: hex(v.storyIDHex), epoch: v.epoch))
    }

    // MARK: - Removal (Done when 3)

    /// A removed follower keeps the story keys they already had, but the poster's next key set leaves them out and
    /// every later item is wrapped under the new key, so the item posted after removal stays shut to them. Real HPKE,
    /// real sealing.
    func testRemovedFollowerCannotOpenAnItemPostedAfterRemoval() throws {
        let poster = S.PosterKey()
        let storyID = poster.storyID
        let ana = S.FollowerKey(), ben = S.FollowerKey()
        let anaSeat = S.randomBytes(16), benSeat = S.randomBytes(16)

        let key1 = S.randomBytes(32)
        let copies1 = [try S.sealStoryKey(key1, for: ana.publicKey, storyID: storyID, seatID: anaSeat, epoch: 1),
                       try S.sealStoryKey(key1, for: ben.publicKey, storyID: storyID, seatID: benSeat, epoch: 1)]
        let before = try S.sealItem(packet: Data("before".utf8), storyID: storyID, storyKey: key1, epoch: 1)

        let benKey1 = try S.openStoryKey(copies1[1], follower: ben, storyID: storyID, epoch: 1)
        XCTAssertEqual(try S.openItem(before, storyID: storyID, storyKey: benKey1), Data("before".utf8))

        // Ben is removed: a new key at a higher epoch, sealed for Ana only.
        let key2 = S.randomBytes(32)
        let copies2 = [try S.sealStoryKey(key2, for: ana.publicKey, storyID: storyID, seatID: anaSeat, epoch: 2)]
        XCTAssertFalse(copies2.contains { $0.seatID == benSeat })
        let after = try S.sealItem(packet: Data("after".utf8), storyID: storyID, storyKey: key2, epoch: 2)

        let anaKey2 = try S.openStoryKey(copies2[0], follower: ana, storyID: storyID, epoch: 2)
        XCTAssertEqual(try S.openItem(after, storyID: storyID, storyKey: anaKey2), Data("after".utf8))

        // Everything Ben holds fails on the new item: his old key, and Ana's copy, which isn't sealed to him.
        XCTAssertThrowsError(try S.openItem(after, storyID: storyID, storyKey: benKey1))
        XCTAssertThrowsError(try S.openStoryKey(copies2[0], follower: ben, storyID: storyID, epoch: 2))
        // A copy re-labelled as Ben's seat doesn't open either: the seat id is in the HPKE info.
        XCTAssertThrowsError(try S.openStoryKey(S.KeyCopy(seatID: benSeat, sealed: copies2[0].sealed), follower: ana, storyID: storyID, epoch: 2))
    }

    // MARK: - Neighbours

    func testAnItemCannotBeMovedToAnotherStoryItemOrEpoch() throws {
        let storyID = S.randomBytes(16), key = S.randomBytes(32)
        let item = try S.sealItem(packet: Data("p".utf8), storyID: storyID, storyKey: key, epoch: 3)
        XCTAssertThrowsError(try S.openItem(item, storyID: S.randomBytes(16), storyKey: key))
        XCTAssertThrowsError(try S.openItem(S.SealedItem(itemID: S.randomBytes(16), epoch: 3, wrappedKey: item.wrappedKey, body: item.body),
                                            storyID: storyID, storyKey: key))
        XCTAssertThrowsError(try S.openItem(S.SealedItem(itemID: item.itemID, epoch: 4, wrappedKey: item.wrappedKey, body: item.body),
                                            storyID: storyID, storyKey: key))
        var flipped = item.body
        flipped[flipped.count - 1] ^= 1
        XCTAssertThrowsError(try S.openItem(S.SealedItem(itemID: item.itemID, epoch: 3, wrappedKey: item.wrappedKey, body: flipped),
                                            storyID: storyID, storyKey: key))
        XCTAssertThrowsError(try S.openItem(S.SealedItem(itemID: item.itemID, epoch: 3, wrappedKey: Data(), body: item.body),
                                            storyID: storyID, storyKey: key))
    }

    func testAStatementSignedByAnotherKeyOrChangedDoesNotVerify() throws {
        let poster = S.PosterKey(), stranger = S.PosterKey()
        let statement = S.Statement.remove(storyID: poster.storyID, seatID: S.randomBytes(16))
        XCTAssertFalse(S.verify(statement, signature: try stranger.sign(statement), posterPublicKey: poster.publicKey))
        let other = S.Statement.remove(storyID: poster.storyID, seatID: S.randomBytes(16))
        XCTAssertFalse(S.verify(other, signature: try poster.sign(statement), posterPublicKey: poster.publicKey))
        XCTAssertFalse(S.verify(statement, signature: Data(), posterPublicKey: poster.publicKey))
        XCTAssertFalse(S.verify(statement, signature: try poster.sign(statement), posterPublicKey: Data([1, 2, 3])))
    }

    func testKeySetBytesDoNotDependOnCopyOrder() {
        let a = S.KeyCopy(seatID: Data(repeating: 1, count: 16), sealed: Data([1]))
        let b = S.KeyCopy(seatID: Data(repeating: 2, count: 16), sealed: Data([2]))
        let id = S.randomBytes(16)
        XCTAssertEqual(S.Statement.keys(storyID: id, epoch: 1, copies: [a, b]).bytes, S.Statement.keys(storyID: id, epoch: 1, copies: [b, a]).bytes)
    }

    func testAJoinNoteOnlyOpensWithItsOwnInviteAndStory() throws {
        let invite = S.Invite.random(), storyID = S.randomBytes(16)
        let sealed = try S.sealJoinNote(S.JoinNote(name: "Dee 🌊", browser: true), invite: invite, storyID: storyID)
        XCTAssertEqual(try S.openJoinNote(sealed, invite: invite, storyID: storyID), S.JoinNote(name: "Dee 🌊", browser: true))
        XCTAssertThrowsError(try S.openJoinNote(sealed, invite: S.Invite.random(), storyID: storyID))
        XCTAssertThrowsError(try S.openJoinNote(sealed, invite: invite, storyID: S.randomBytes(16)))
        XCTAssertNil(S.Invite(secret: Data(repeating: 0, count: 31)))
    }

    // MARK: - Vector file

    private func hex(_ string: String) throws -> Data { try XCTUnwrap(S.bytes(hex: string), string) }
    private func b64(_ string: String) throws -> Data { try XCTUnwrap(Data(base64Encoded: string), string) }

    private struct Vector: Decodable {
        struct Invite: Decodable { let secretHex, idHex, proofHex, proofHashHex, joinKeyHex, link: String }
        struct Note: Decodable { let plaintext, nonceHex, sealedBase64: String }
        struct Follower: Decodable { let privateKeyHex, publicKeyHex: String }
        struct Copy: Decodable { let infoHex, sealedBase64: String }
        struct Item: Decodable {
            let itemIDHex, itemKeyHex, wrapKeyHex, packetBase64, bodyNonceHex, wrapNonceHex, bodyBase64, wrappedKeyBase64: String
        }
        struct Signed: Decodable { let label: String; let fieldsHex: [String]; let bytesHex, signatureHex: String }

        let posterSeedHex, posterPublicKeyHex, storyIDHex, accountToken, seatIDHex, storyKeyHex: String
        let epoch, expiryHour, unixMinute: UInt64
        let invite: Invite
        let joinNote: Note
        let follower: Follower
        let keyCopy: Copy
        let item: Item
        let statements: [Signed]

        static func load() throws -> Vector {
            try JSONDecoder().decode(Vector.self, from: TestInputs.data(.research, "B4/contracts/fixtures/story-sealing-vector.json"))
        }
    }
}
