import Foundation
import SessionKit

/// A direct audio link is added without any fetch, so one shared as plain `http` from a site with no https would leave
/// an episode that never plays (#6533). The secure address is asked for its first byte first: any answer adds it, and
/// a failure is handled as for any other link.
enum SecureAudioProbe {
    /// Replaced by app tests.
    @MainActor static var ask: @Sendable (URL) async throws -> Void = { url in
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.timeoutInterval = 30
        // Only the response's headers are waited for, so a server that ignores the range sends no episode.
        let (bytes, _) = try await URLSession.shared.bytes(for: request)
        bytes.task.cancel()
    }

    @MainActor static func check(_ link: SecureWebLink, sharedAsPlainHTTP: Bool) async throws {
        guard sharedAsPlainHTTP || link.wasPlainHTTP, SecureWebLink.isDirectAudio(link.url) else { return }
        try await ask(link.url)
    }
}
