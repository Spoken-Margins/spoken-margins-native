import Foundation
import SessionKitSharing
import Testing

@testable import AndroidCore

/// A `.spokenmargins` file handed to Add or the share sheet goes to the arrival screen, by its name or, when a
/// provider gives no extension, by its declared type (audit 2027-01-02). The per-pull-request check runs these;
/// the Kotlin test that covers the same route does not run there.
@Suite
struct PacketFileRouteTests {
    @Test func aPacketFileByNameIsHandedToTheArrivalScreen() async throws {
        let outcome = try await ImportHandlers.file(
            ImportHandlers.PickedFile(path: "/nowhere/from-sam.spokenmargins", displayName: "from-sam.spokenmargins", mimeType: nil))
        #expect(outcome.status == "packet")
        #expect(outcome.path == "/nowhere/from-sam.spokenmargins")
    }

    @Test func aPacketFileWithNoExtensionIsKnownByItsType() async throws {
        let outcome = try await ImportHandlers.file(
            ImportHandlers.PickedFile(path: "/nowhere/document-17", displayName: "document-17", mimeType: InterjectionPackageArchive.mimeType))
        #expect(outcome.status == "packet")
    }
}
