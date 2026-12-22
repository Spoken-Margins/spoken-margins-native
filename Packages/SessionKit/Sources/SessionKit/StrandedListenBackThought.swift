import Foundation

/// #6410: before #6409, a spoken thought saved while the weekly Listen Back played was never handed to transcription
/// (the post-save step looked in the week's session, not the source's). The next launch's settle (#942) then stored it as
/// "failed", so on a listener's phone it reads as a failed transcription with Retry.
///
/// One pass, once per install, hands each such thought to transcription again, through the same path a Retry tap uses.
/// The stored row says nothing about why a transcription failed, so the pass tells the two kinds apart by when the thought
/// was made: only one made before `fixedBuildsReachListeners` can be stranded, because before #6409 no thought was ever
/// sent to transcription, so its "failed" can only have come from the settle. A thought made after it went to
/// transcription, and a "failed" there is a real failure, which the pass leaves alone with its Retry. The pass never runs
/// twice, so nothing loops. Whether "stop margin" ended the thought was never recorded, so its words
/// and audio are kept whole (any doubt keeps everything, #3940).
public enum StrandedListenBackThought {
    /// Set in the app's defaults once the pass has read the store and handed its thoughts on.
    public static let requeuedDefaultsKey = "listenBackStrandedThoughtsRequeued"

    /// No listener build carried #6409 before this moment. #6409 merged at 2026-12-19T03:16Z, but no owner TestFlight
    /// build was uploaded after it up to 2026-12-20T03:00Z (testflight-owner runs at 10:07Z and 22:07Z skipped the upload;
    /// testflight-upload runs failed), and the next scheduled upload is at 10:07Z. A thought made before this on a listener's
    /// device came from a build without #6409. A thought made on an older build after it is missed, and keeps its Retry.
    public static let fixedBuildsReachListeners = Date(timeIntervalSince1970: 1_797_760_800) // 2026-12-20T10:00:00Z

    /// Whether the Margin is a Listen Back thought, made before #6409 reached listeners, with a recording, no words, and a
    /// failed transcription.
    public static func isStranded(_ margin: Interjection) -> Bool {
        ListenBackItem.isThought(marginId: margin.id)
            && margin.createdAt < fixedBuildsReachListeners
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

    /// What a launch's settle and this pass did. `stranded` is nil when the pass didn't run because the settle threw.
    public struct LaunchOutcome {
        public var settled: Result<Int, Error>
        public var stranded: Result<[Interjection], Error>?
    }

    /// The launch settle (#942), then this pass. The pass runs only after the settle succeeds: a thought the last run left
    /// "pending" is "failed" only once the settle has stored it, so a settle that throws leaves the pass for the next launch
    /// instead of marking it run without that thought.
    public static func settleThenTakeOnce(
        defaults: UserDefaults, settle: () throws -> Int, read: () throws -> [Interjection]
    ) -> LaunchOutcome {
        let settled = Result { try settle() }
        guard case .success = settled else { return LaunchOutcome(settled: settled, stranded: nil) }
        return LaunchOutcome(settled: settled, stranded: Result { try takeOnce(defaults: defaults, read: read) })
    }
}
