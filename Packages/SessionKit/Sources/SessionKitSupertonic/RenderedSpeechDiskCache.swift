import AVFoundation
import CryptoKit
import Foundation
import SessionKit

/// The rendered-speech files Supertonic keeps between plays, named by a digest of what was rendered and
/// trimmed least-recently-used to a byte limit.
public final class RenderedSpeechDiskCache: @unchecked Sendable {
    private let directory: URL
    private var limitBytes: Int
    private let fileManager: FileManager
    private let lock = NSLock()
    /// The names of the files each player still plans to play, by player. A trim never removes one.
    private var pinnedNames: [ObjectIdentifier: Set<String>] = [:]
    /// Files a player read or stored and is still handing to its rendered list, by player, counted: a render's result
    /// between `store` (or a `cachedAudio` hit) and the moment the player lists it. A trim never removes one.
    private var heldNames: [ObjectIdentifier: [String: Int]] = [:]
    /// Told after `removeAll` (Clear Audio), outside the lock, so each player renders again what it still plans to play.
    private var removeAllObservers: [ObjectIdentifier: @Sendable () -> Void] = [:]

    /// `trimsOnInit: false` leaves the first trim to the caller's `setLimitBytes`, which lists the whole
    /// directory and so belongs off the main actor (#2510).
    public init(directory: URL, limitBytes: Int, trimsOnInit: Bool = true, fileManager: FileManager = .default) throws {
        self.directory = directory.standardizedFileURL
        self.limitBytes = max(1, limitBytes)
        self.fileManager = fileManager
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableDirectory = directory
        try? mutableDirectory.setResourceValues(resourceValues)
        if trimsOnInit { enforceLimit(protecting: nil) }
    }

    public func cachedAudio(
        text: String,
        voice: SupertonicVoiceID,
        language: String,
        speed: Float,
        synthesisSteps: Int,
        holdingFor owner: ObjectIdentifier? = nil
    ) -> SupertonicNarrationResult? {
        lock.withLock {
            let url = cacheURL(
                text: text,
                voice: voice,
                language: language,
                speed: speed,
                synthesisSteps: synthesisSteps
            )
            guard fileManager.fileExists(atPath: url.path),
                  let audio = try? AVAudioFile(forReading: url),
                  audio.processingFormat.sampleRate > 0,
                  audio.length > 0 else {
                try? fileManager.removeItem(at: url)
                return nil
            }
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            if let owner { hold(url, for: owner) }
            return SupertonicNarrationResult(
                audioURL: url,
                duration: Double(audio.length) / audio.processingFormat.sampleRate,
                sampleRate: Int(audio.processingFormat.sampleRate.rounded()),
                renderDuration: 0,
                sessionLoadCount: 0,
                engine: SupertonicNarrationResult.supertonicEngine
            )
        }
    }

    public func store(
        _ result: SupertonicNarrationResult,
        text: String,
        voice: SupertonicVoiceID,
        language: String,
        speed: Float,
        synthesisSteps: Int,
        holdingFor owner: ObjectIdentifier? = nil
    ) throws -> SupertonicNarrationResult {
        try lock.withLock {
            let destination = cacheURL(
                text: text,
                voice: voice,
                language: language,
                speed: speed,
                synthesisSteps: synthesisSteps
            )
            if !fileManager.fileExists(atPath: destination.path) {
                try fileManager.copyItem(at: result.audioURL, to: destination)
            }
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
            enforceLimit(protecting: destination)
            // Held before the lock is let go: the next store's trim, on another render's thread, can't reach it
            // before the player lists it.
            if let owner { hold(destination, for: owner) }
            return SupertonicNarrationResult(
                audioURL: destination,
                duration: result.duration,
                sampleRate: result.sampleRate,
                renderDuration: result.renderDuration,
                sessionLoadCount: result.sessionLoadCount,
                engine: result.engine,
                trimmedSilence: result.trimmedSilence
            )
        }
    }

    public func owns(_ url: URL) -> Bool {
        url.standardizedFileURL.deletingLastPathComponent() == directory
    }

    public func invalidate(_ url: URL) {
        guard owns(url) else { return }
        lock.withLock {
            try? fileManager.removeItem(at: url)
        }
    }

    /// Replaces the files `owner` still plans to play: the chunks rendered ahead of the playhead and the one playing.
    /// A trim, whether a store past the limit or a lowered limit, never removes a pinned file, so a long article
    /// rendered ahead in front can hold the cache over its limit until those chunks play; its played chunks are not
    /// pinned and age out as before. Two players pinning the same file (two items reading the same words) both keep it.
    /// `removeAll` (Clear Audio) still removes every file: the player renders a chunk whose file is gone again
    /// instead of handing it to the iOS voice.
    public func setPinned(_ urls: some Sequence<URL>, for owner: ObjectIdentifier) {
        // Every cache file is in the one directory, named by its digest, so the name alone identifies it however the
        // directory is spelled (/var or /private/var).
        let names = Set(urls.filter(owns).map(\.lastPathComponent))
        lock.withLock {
            if names.isEmpty { pinnedNames[owner] = nil } else { pinnedNames[owner] = names }
        }
    }

    /// Lets go of one hold `cachedAudio` or `store` took for `owner`, once the player has listed the file (or let the
    /// result go). A file with no hold left trims as before unless a player pins it.
    public func releaseHold(on url: URL, for owner: ObjectIdentifier) {
        let name = url.lastPathComponent
        lock.withLock {
            guard let count = heldNames[owner]?[name] else { return }
            heldNames[owner]?[name] = count > 1 ? count - 1 : nil
            if heldNames[owner]?.isEmpty == true { heldNames[owner] = nil }
        }
    }

    /// `handler` runs after each `removeAll`, on the caller's thread and outside the cache's lock; nil stops it.
    public func observeRemoveAll(for owner: ObjectIdentifier, _ handler: (@Sendable () -> Void)?) {
        lock.withLock { removeAllObservers[owner] = handler }
    }

    /// Drops every pin, hold and observer `owner` has: the player is gone.
    public func forget(_ owner: ObjectIdentifier) {
        lock.withLock {
            pinnedNames[owner] = nil
            heldNames[owner] = nil
            removeAllObservers[owner] = nil
        }
    }

    public func setLimitBytes(_ limitBytes: Int) {
        lock.withLock {
            self.limitBytes = max(1, limitBytes)
            enforceLimit(protecting: nil)
        }
    }

    public var sizeBytes: Int {
        lock.withLock { cacheEntries().reduce(0) { $0 + $1.size } }
    }

    /// Deletes every cached file, pinned or held ones too, and returns the bytes freed. Each observing player then
    /// renders again the chunks it still plans to play (#6423).
    @discardableResult
    public func removeAll() -> Int64 {
        let (freed, observers) = lock.withLock {
            (Self.removeAll(in: directory, fileManager: fileManager), Array(removeAllObservers.values))
        }
        for observer in observers { observer() }
        return freed
    }

    /// The same, for a cache directory no instance has open.
    public static func removeAll(in directory: URL, fileManager: FileManager = .default) -> Int64 {
        RenderedSpeechCacheFiles.removeAll(in: directory, fileManager: fileManager)
    }

    private func cacheURL(
        text: String,
        voice: SupertonicVoiceID,
        language: String,
        speed: Float,
        synthesisSteps: Int
    ) -> URL {
        // v2: v1 entries can hold iOS-voice stand-ins cached as Supertonic before #311; they now
        // miss once and age out under the cache limit (#363 audit). v3: v2 entries still carry the
        // model's silence before and after the speech, so they miss once and render trimmed (#586).
        let payload = "supertonic-v3\u{1f}\(voice.rawValue)\u{1f}\(language)\u{1f}\(speed)\u{1f}\(synthesisSteps)\u{1f}\(text)"
        let digest = SHA256.hash(data: Data(payload.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return directory.appending(path: "\(digest).wav")
    }

    private func enforceLimit(protecting protectedURL: URL?) {
        var entries = cacheEntries().sorted { $0.modifiedAt < $1.modifiedAt }
        var total = entries.reduce(0) { $0 + $1.size }
        // The directory listing can spell the same file as /private/var/... where the stored URL says /var/...
        // (and the reverse), so the file just stored is matched by its standardized path.
        let protectedPath = protectedURL?.standardizedFileURL.path
        var pinned = pinnedNames.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        for held in heldNames.values { pinned.formUnion(held.keys) }
        let isPinned = { (url: URL) in pinned.contains(url.lastPathComponent) }
        while total > limitBytes, let index = entries.firstIndex(where: {
            $0.url.standardizedFileURL.path != protectedPath && !isPinned($0.url)
        }) {
            let entry = entries.remove(at: index)
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    /// Call with the lock held.
    private func hold(_ url: URL, for owner: ObjectIdentifier) {
        heldNames[owner, default: [:]][url.lastPathComponent, default: 0] += 1
    }

    private func cacheEntries() -> [RenderedSpeechCacheFiles.Entry] {
        RenderedSpeechCacheFiles.entries(in: directory, fileManager: fileManager)
    }
}

extension RenderedSpeechDiskCache: RenderedSpeechCacheClearing {}
