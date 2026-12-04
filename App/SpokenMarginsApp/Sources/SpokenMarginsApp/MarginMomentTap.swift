import Foundation
import SessionKit
import SessionKitPersistence

/// What `playMarginMoment` needs from the store: the Margin's session and the item's detail (#2505).
struct MarginMomentLoad: Sendable {
    let target: MarginMomentTarget
    let detail: ItemDetailState

    static let unavailable = SessionKitError.invalidCommandForState("This Margin's listening session is unavailable.")

    /// The same reads on the calling thread, for callers that use the result on the next line.
    static func read(row: MarginRow, store: SQLiteSessionStore, detail: (String) throws -> ItemDetailState) throws -> MarginMomentLoad {
        let i = row.interjection
        guard let target = try MarginMomentTarget.find(store: store, sessionId: i.sessionId, itemId: i.itemId, interjectionId: i.id) else { throw unavailable }
        return MarginMomentLoad(target: target, detail: try detail(target.session.itemId))
    }
}

/// A listener's tap on a Margin's moment (#2505). The reads run off the main thread, and the screen the tap came from
/// stays until they are done, as for `openItemFromTap`; a newer open, leaving that screen, or a recording starting
/// meanwhile drops the late result.
@MainActor
enum MarginMomentTap {
    /// What was playing when the tap was made. Playing a shared Margin, starting an item, Skim and transport don't
    /// touch the open gate, so a late read must also see that playback is what the tap saw.
    @MainActor private struct Playing: Equatable {
        let itemId: String?
        let sessionId: String?
        let momentId: String?
        init(_ model: Gate1AppModel) {
            itemId = model.snapshot.itemId
            sessionId = model.snapshot.sessionId
            momentId = model.marginMoment?.target.marginId
        }
    }

    /// `playingTheMarginNow`: once the moment has started, play the Margin itself at once rather than after its lead-in
    /// (Next Margin pressed inside the lead-in, which never moves the playhead back; #5680 audit on e3f9af2).
    /// `fromLeadIn`: a written Margin starts its lead-in before its place too, as a spoken one's moment does; without it a
    /// written Margin lands on its place with "Your Margin is here" (#4938). "Skip to your Margins" passes it (#5637).
    /// `ifPassageMissing`: what a row does for a Margin whose passage a written-over text no longer has (#5523), read with
    /// the item here, so a row of any item can open its details instead of the engine's refusal (audit on 873e4b0).
    static func start(
        _ row: MarginRow, model: Gate1AppModel, playingTheMarginNow: Bool = false, fromLeadIn: Bool = false,
        ifPassageMissing: (() -> Void)? = nil
    ) {
        guard !model.rejectNavigationOrSessionMutationWhileRecording("play_margin_moment") else { return model.recordMarginTap(.own, .refused(.recordingInProgress)) }
        // A Margin with no place has no moment (#4233). The rows route it to its details; any other caller is told why.
        guard MarginRowTap.action(for: row.interjection) == .playMoment else {
            model.recordMarginTap(.own, .refused(.noPosition))
            return model.reportFailure(MarginPlaceError.noPlace, context: "Could not play this Margin's position")
        }
        model.endQuietListenOnExplicitStart(itemId: row.interjection.itemId) // a Margin the listener started turns Margins on (#5689)
        let store: SQLiteSessionStore
        do { store = try model.requireStore() } catch {
            model.recordMarginTap(.own, .refused(.storeUnavailable))
            return model.reportFailure(error, context: "Could not play this Margin's position")
        }
        let generation = model.backgroundRefresh.beginOpen()
        let from = model.screen
        let playing = Playing(model)
        model.backgroundRefresh.holdOpen(Task { [weak model] in
            guard let model else { return }
            let i = row.interjection
            let loaded: Result<MarginMomentLoad, Error>
            do {
                let found = try await StoreReader(store).read(priority: .userInitiated) {
                    try MarginMomentTarget.find(store: $0, sessionId: i.sessionId, itemId: i.itemId, interjectionId: i.id)
                }
                guard let found else { throw MarginMomentLoad.unavailable }
                loaded = .success(MarginMomentLoad(target: found, detail: try await model.loadItemDetailOffMain(id: found.session.itemId, store: store)))
            } catch { loaded = .failure(error) }
            // Each way a late result is thrown away is named, so a tap that did nothing leaves a reason (#4447).
            if let reason = MarginTapLateResult.dropReason(
                cancelled: Task.isCancelled, openIsCurrent: model.backgroundRefresh.isCurrentOpen(generation),
                stillOnTheScreenTheTapCameFrom: model.screen == from, playbackIsWhatTheTapSaw: Playing(model) == playing,
                recordingLocked: model.recordingNavigationIsLocked) {
                return model.recordMarginTap(.own, .dropped(reason))
            }
            switch loaded {
            case .success(let load) where load.detail.drafts.placement(of: load.target.interjection.id) == .missing && false: // MUTATION
                model.recordMarginTap(.own, .refused(.passageMissing))
                if let ifPassageMissing { return ifPassageMissing() }
                model.reportFailure(MarginPlaceError.passageMissing, context: "Could not play this Margin's position")
            case .success(let load):
                let played = model.hangTelemetry.labels.scoped("playMarginMomentTap") { model.playMarginMoment(row, loaded: load) }
                model.recordMarginTap(.own, played ? .started : .refused(.playFailed)) // playMarginMoment told the listener why
                if played, fromLeadIn, let leadIn = OwnWrittenLeadIn.startMs(row.interjection) {
                    // "Skip to your Margins" on a written Margin: back to its lead-in, as a spoken Margin's moment starts
                    // (Test Desk on #5717: from 5:00 it landed at 1:23 for a Margin at 1:21).
                    _ = model.seekMedia(toMediaTimeMs: leadIn)
                } else if played {
                    // Your own written Margin: the card says "Your Margin is here", as after a Skim press to it (#4938).
                    model.landOnOwnWrittenMargin(row)
                }
                if played, playingTheMarginNow, model.marginMoment?.target.marginId == Gate1AppModel.marginIdentity(load.target.interjection) {
                    model.playMarginMomentNow()
                }
            case .failure(let error):
                model.recordMarginTap(.own, .refused(.marginUnavailable))
                model.reportFailure(error, context: "Could not play this Margin's position")
            }
        })
    }
}
