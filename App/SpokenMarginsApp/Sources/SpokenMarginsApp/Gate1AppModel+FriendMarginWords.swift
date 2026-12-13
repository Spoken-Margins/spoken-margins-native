import Foundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence

/// A friend's voice Margin that arrived without words (the sender's device wrote none, so the packet carries blank or
/// placeholder words) is written out on this phone from its own voice, on the device, once (Cole, 2026-12-11, #6155).
/// The words are stored on the Margin's record as `localTranscript`, local only: the sender's words and the packet are
/// never changed. It runs whenever an item's detail is shown, so Margins imported before this build get words too.
///
/// One Margin at a time, off the main thread. Speech Recognition not yet answered holds the work quietly until Allow
/// (`HeldTranscription.friendMarginWords`). Any other failure (no on-device recogniser, the audio file gone) is not
/// stored and is not tried again until the next launch. A recording with no words heard (the client throws, `TranscriptionHeardNothing`) stores blank
/// words, so it is tried once.
@MainActor
final class FriendMarginWords {
    typealias Transcribe = @Sendable (_ audioPath: String) async throws -> String
    typealias Held = @MainActor (_ key: String, _ retry: @escaping @MainActor () -> Void) -> Void

    private let transcribe: Transcribe
    private let resolve: @Sendable (_ storedPath: String) -> String?
    private let held: Held
    private var queued: [ImportedCommentaryInterjection] = []
    private var queuedIds: Set<String> = []
    /// Written out, or failed, this launch: not tried again until the next one, even when a read that began before the
    /// words landed shows the Margin without them.
    private var settledThisLaunch: Set<String> = []
    /// Waiting for the listener's answer on Speech Recognition: tried again only by the retry after Allow.
    private var heldIds: Set<String> = []
    private var running = false

    init(
        transcribe: @escaping Transcribe = { try await SystemSpeechTranscriptionClient().transcribe(audioPath: $0, for: .friendMarginWords) },
        held: @escaping Held = { SpeechAskController.shared.transcriptionHeld(.friendMarginWords, key: $0, retry: $1) },
        resolve: @escaping @Sendable (_ storedPath: String) -> String? = { FriendMarginWords.playableFile($0) }
    ) {
        self.transcribe = transcribe
        self.resolve = resolve
        self.held = held
    }

    /// The Margins among these that still need words and aren't queued, failed this launch or running.
    func dueMargins(_ margins: [ImportedCommentaryInterjection]) -> [ImportedCommentaryInterjection] {
        margins.filter { $0.needsWordsWrittenHere && !queuedIds.contains($0.id) && !settledThisLaunch.contains($0.id) && !heldIds.contains($0.id) }
    }

    /// Queues each of these Margins that needs words; `landed` gets the stored copy once its words are saved.
    func writeOut(
        _ margins: [ImportedCommentaryInterjection],
        store: SQLiteSessionStore,
        landed: @escaping @MainActor (ImportedCommentaryInterjection) -> Void
    ) {
        let due = dueMargins(margins)
        guard !due.isEmpty else { return }
        queued.append(contentsOf: due)
        queuedIds.formUnion(due.map(\.id))
        guard !running else { return }
        running = true
        Task { [weak self] in await self?.drain(store: store, landed: landed) }
    }

    private func drain(store: SQLiteSessionStore, landed: @escaping @MainActor (ImportedCommentaryInterjection) -> Void) async {
        while !queued.isEmpty {
            let margin = queued.removeFirst()
            await writeOne(margin, store: store, landed: landed)
            queuedIds.remove(margin.id)
        }
        running = false
    }

    private func writeOne(
        _ margin: ImportedCommentaryInterjection,
        store: SQLiteSessionStore,
        landed: @escaping @MainActor (ImportedCommentaryInterjection) -> Void
    ) async {
        // The same file the Margin's voice plays from, wherever this install keeps it; gone means nothing to write out.
        guard let stored = margin.audioPath, let path = resolve(stored) else {
            settledThisLaunch.insert(margin.id)
            return
        }
        let words: String
        do {
            words = try await transcribe(path)
        } catch where TranscriptionHeardNothing.matches(error) {
            words = "" // silence: stored blank, so it is tried once (the client throws rather than return no words)
        } catch {
            if HeldTranscription.isHold(error) {
                heldIds.insert(margin.id)
                held(margin.id) { [weak self] in
                    self?.heldIds.remove(margin.id)
                    self?.writeOut([margin], store: store, landed: landed)
                }
            } else {
                settledThisLaunch.insert(margin.id)
            }
            return
        }
        let saved = try? await StoreReader(store).read { try $0.saveImportedCommentaryLocalTranscript(id: margin.id, words: words) }
        settledThisLaunch.insert(margin.id)
        if let saved { landed(saved) }
    }

    /// The path of the Margin's recording that exists on this phone, resolved the way its voice is played.
    nonisolated static func playableFile(_ storedPath: String) -> String? {
        let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        guard let url = Gate1AppModel.resolvedInterjectionAudioURL(for: storedPath, applicationSupportDirectory: support),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url.path
    }
}

extension Gate1AppModel {
    /// Writes out the friend's voice Margins of the shown item that arrived without words (#6155), and shows each one's
    /// words on the screen as they land.
    func writeOutFriendMarginWords(in item: ItemDetailState) {
        guard let store else { return }
        let margins = item.importedCommentaryInterjections.values.flatMap { $0 }
        guard margins.contains(where: \.needsWordsWrittenHere) else { return }
        friendMarginWords.writeOut(margins, store: store) { [weak self] stored in
            self?.showSharedMarginHeard(stored)
        }
    }
}
