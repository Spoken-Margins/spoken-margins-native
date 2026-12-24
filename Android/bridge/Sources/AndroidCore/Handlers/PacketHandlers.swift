import Foundation
import SessionKit
import SessionKitSharing

/// `.spokenmargins` packets: reading, placing and writing them.
enum PacketHandlers {
    struct Read: Decodable { let path: String; let extractTo: String }
    struct Packet: Encodable {
        let manifest: SpokenMarginsPackageManifest
        let layers: [SharedCommentaryLayerArtifact]
        /// Each packed file's path in the packet, and where it was extracted.
        let assets: [String: String]
    }

    static let table: [String: CoreHandler] = [
        "packets.read": method { (input: Read) in
            let destination = URL(fileURLWithPath: input.extractTo)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let packet = try SpokenMarginsPackageArchive.read(from: URL(fileURLWithPath: input.path), extractingAssetsTo: destination)
            return Packet(manifest: packet.manifest, layers: packet.commentaryLayers,
                          assets: packet.extractedAssetURLs.mapValues(\.path))
        },
    ]
}
