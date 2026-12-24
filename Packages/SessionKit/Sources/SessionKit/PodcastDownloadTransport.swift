import Foundation

public enum PodcastDownloadTransportURLPolicy {
    /// Returns a transport URL that can be used without weakening App Transport Security.
    /// The publisher URL remains on the item as provenance; only the download transport is upgraded.
    public static func secureURL(for url: URL) -> URL? {
        SecureWebLink.secureURL(for: url)
    }
}

/// Why a finished download was refused. The text becomes the record's failure reason (#919).
public enum PodcastDownloadFailure: LocalizedError, Equatable {
    case notAudio
    case hostRefused(statusCode: Int)

    public var errorDescription: String? {
        switch self {
        case .notAudio: "The server sent a web page or text instead of the episode's audio."
        case .hostRefused(let statusCode): "The episode's host refused the download (HTTP \(statusCode))."
        }
    }
}

/// Stored by URLSession with the task, so process reconstruction preserves ownership.
public struct PodcastDownloadAttempt: Codable, Equatable, Sendable {
    public let itemId: String
    public let generation: String
    public let reservationId: String
    public let userInitiated: Bool

    public init(itemId: String, generation: String, reservationId: String, userInitiated: Bool) {
        self.itemId = itemId
        self.generation = generation
        self.reservationId = reservationId
        self.userInitiated = userInitiated
    }

    public var taskDescription: String { String(decoding: try! JSONEncoder().encode(self), as: UTF8.self) }
    public static func decode(_ value: String?) -> Self? {
        guard let value, let data = value.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
