import Foundation

/// #6410: before #6409, a spoken thought saved while the weekly Listen Back played was never handed to transcription
/// (the post-save step looked in the week's session, not the source's). The next launch's settle (#942) then stored it as
/// "failed", so on a listener's phone it reads as a failed transcription with Retry.
///
/// One pass, once per install, hands each such thought to transcription again, through the same path a Retry tap uses.
/// The stored row says nothing about why a transcription failed, so the pass can't tell a settled thought from one that
/// failed for real: a thought that failed for real gets this one more try and, failing again, stays failed with Retry.
/// The pass never runs twice, so nothing loops. Whether "stop margin" ended the thought was never recorded, so its words
/// and audio are kept whole (any doubt keeps everything, #3940).
public enum StrandedListenBackThought {
    /// Set in the app's defaults once the pass has read the store and handed its thoughts on.
    public static let requeuedDefaultsKey = "listenBackStrandedThoughtsRequeued"

    /// Whether the Margin is a Listen Back thought with a recording, no words, and a failed transcription.
    public static func isStranded(_ margin: Interjection) -> Bool {
        ListenBackItem.isThought(marginId: margin.id)
            && margin.transcriptionStatus == "failed"
            && margin.status != "deleted"
            && margin.captureKind != .written
            && margin.audioPath != nil
            && margin.alignedTranscript == nil
            && (margin.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The thoughts to hand to transcription, or [] when the pass already ran. `read` returns the stored thoughts; when it
    /// throws, the pass is not marked as run, so the next launch tries again. When it returns, the pass is marked as run
    /// before anything is transcribed, so a launch that is killed mid-way never hands the same thoughts on again.
    public static func takeOnce(defaults: UserDefaults, read: () throws -> [Interjection]) rethrows -> [Interjection] {
        guard !defaults.bool(forKey: requeuedDefaultsKey) else { return [] }
        let stranded = try read().filter(isStranded).sorted { $0.createdAt < $1.createdAt }
        defaults.set(true, forKey: requeuedDefaultsKey)
        return stranded
    }
}
