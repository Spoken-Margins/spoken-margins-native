import SessionKit
import SwiftUI

/// The open item's Margins for the Margins tab, the arrival preview and the Next Margin pill: the control centre's rows
/// (`MarginsControlCenter.rows`) plus the app rows each one opens and plays. Built from what the model already
/// publishes; it keeps no state and moves nothing. Every jump goes through the actions the old Margins list used:
/// `MarginMomentTap.start` for your own, and `goToSharedMargin` for a friend's, which plays the lead-in and the Margin,
/// a passage of an article or PDF and then the Margin (#4447), or goes there silently when it is never read aloud (#4934).
@MainActor
struct MarginsTabSource {
    let rows: [MarginsControlCenter.Row]
    /// The rows that open the arrival preview or the Margins tab, that "Start with unheard Margins" and Next Margin go
    /// to: a turned-off or wrong-source friend's rows are shown in `rows` but left out here (`countedRows`).
    let countedRows: [MarginsControlCenter.Row]
    let own: [String: MarginRow]
    let shared: [String: SharedMarginRow]

    init(model: Gate1AppModel) {
        let itemId = model.selectedItem.id
        let ownRows = model.marginRows.filter { $0.interjection.itemId == itemId && $0.interjection.status == "active" }
        let sharedRows = model.sharedMarginRows.filter { $0.layer.itemId == itemId && $0.layer.deletedAt == nil }
        var layers: [ImportedCommentaryLayer] = []
        for row in sharedRows where !layers.contains(where: { $0.id == row.layer.id }) { layers.append(row.layer) }
        if ownRows.isEmpty && sharedRows.isEmpty {
            // The Margins list reads an item after it opens, so on a just-opened item it can hold none yet. The item
            // screen's own state already has them; without this the arrival preview's gate saw no Margins at all
            // (lane T4 on 5bdcb06, step 1). The rows can't open or jump until the list arrives.
            let item = model.selectedItem
            rows = MarginsControlCenter.rows(item: item, hiddenSenders: model.hiddenSenders.current)
            countedRows = MarginsControlCenter.countedRows(
                rows, layers: item.importedCommentaryLayers, importedMargins: item.importedCommentaryInterjections.values.flatMap { $0 })
        } else {
            rows = MarginsControlCenter.rows(
                itemId: itemId, localMargins: ownRows.map(\.interjection), layers: layers,
                importedMargins: sharedRows.map(\.interjection))
            countedRows = MarginsControlCenter.countedRows(rows, layers: layers, importedMargins: sharedRows.map(\.interjection))
        }
        own = MarginsControlCenter.ownIndex(ownRows) { $0.interjection }
        shared = Dictionary(sharedRows.map { ($0.interjection.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func ownRow(_ row: MarginsControlCenter.Row) -> MarginRow? {
        if case .local(let id) = row.reference { return own[id] }
        return nil
    }

    func sharedRow(_ row: MarginsControlCenter.Row) -> SharedMarginRow? {
        if case .imported(let id) = row.reference { return shared[id] }
        return nil
    }

    /// Whether the row's start control can do anything: a placed Margin whose voice (or reading) can be offered. Your
    /// own Margin asks `MarginPlacePresentation.offersPlay`, as its row tap does: a Margin with no place has no moment
    /// (#4233), and one on an article or PDF has a place but no time.
    func canJump(_ row: MarginsControlCenter.Row) -> Bool {
        if let shared = sharedRow(row) { return shared.canPlayFromMarginsList || shared.goesToFromList }
        return ownRow(row).map { MarginPlacePresentation.offersPlay($0.interjection) } ?? false
    }

    /// Whether the start control goes to the place with nothing read aloud: a friend's Margin never read aloud, or your
    /// own written one (`SilentMarginWords`, #4934).
    func goesTo(_ row: MarginsControlCenter.Row) -> Bool {
        if let shared = sharedRow(row) { return shared.goesToFromList }
        if let own = ownRow(row) { return SilentMarginWords.ownWrittenGoesTo(own.interjection) }
        return false
    }

    /// Where the Margin sits when the row has no m:ss time to show, as the old rows said it: your own Margin's place line
    /// (chapter, paragraph or percent, and the day, #777) and a friend's position, on an article or PDF. Nil when the row
    /// shows its time, or for your own Margin with no place, which says "No place" instead.
    func placeText(_ row: MarginsControlCenter.Row) -> String? {
        guard row.timeMs == nil else { return nil }
        if let own = ownRow(row) { return own.interjection.hasPlace ? own.placeDescription() : nil }
        if let shared = sharedRow(row) {
            let position = shared.positionDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return position.isEmpty ? nil : position
        }
        return nil
    }

    /// Why your own voice Margin has no words yet (Speech Recognition off, transcription failed, the recording missing,
    /// #268), said where a friend's row says "No transcript yet." Nil when nothing needs the listener.
    func attention(_ row: MarginsControlCenter.Row) -> String? {
        guard let own = ownRow(row), own.needsAttention else { return nil }
        return own.attentionDescription
    }

    /// The identifier the old list gave this row, kept so journeys and UI tests still find it.
    func identifier(_ row: MarginsControlCenter.Row) -> String {
        if let own = ownRow(row) { return "margins.row.\(own.id)" }
        if let shared = sharedRow(row) { return "margins.shared.row.\(shared.id)" }
        return "margins.row.\(row.id)"
    }

    /// Whether this row's Margin is the one playing now (its voice, or its moment's lead-in).
    func isPlaying(_ row: MarginsControlCenter.Row, model: Gate1AppModel) -> Bool {
        if let shared = sharedRow(row) {
            if model.playingImportedCommentary?.interjection.id == shared.interjection.id { return true }
            return model.marginMoment?.target.marginId == shared.id
        }
        if let own = ownRow(row) { return model.marginMoment?.target.marginId == own.id } // `marginIdentity`: session::id
        return false
    }

    /// "Jump to this Margin" / "Start with this Margin": the lead-in, then the Margin, as the old row's Play did.
    func jump(to row: MarginsControlCenter.Row, model: Gate1AppModel) {
        if let shared = sharedRow(row) {
            model.goToSharedMargin(shared)
        } else if let own = ownRow(row) {
            MarginMomentTap.start(own, model: model)
        }
    }

    /// Next Margin from the playhead, from `NextMarginSkip`: the next thread (the next one with something unheard
    /// under Autoplay Unheard), the countdown to its first Margin, and the Margin that plays first there.
    func nextSkip(playheadMs: Int, autoplay: MarginsControlCenter.Autoplay) -> NextMarginSkip? {
        NextMarginSkip.next(playheadMs: playheadMs, rows: countedRows, autoplay: autoplay)
    }

    /// The Next Margin press (`NextMarginSkip.press`). Before the lead-in it jumps to the lead-in, as a row does. Once the
    /// playhead is inside the lead-in its moment would start with, it never goes back: a friend's Margin plays straight away,
    /// a moment already running plays its Margin now, a Margin whose go-to lands on it (a friend's never read aloud, your own
    /// written one) takes that go-to, and your own spoken Margin's moment starts and plays it now.
    func pressNext(_ skip: NextMarginSkip, model: Gate1AppModel) {
        let target = skip.firstToPlay.flatMap { reference in countedRows.first { $0.reference == reference } }
        guard let row = target ?? countedRows.first(where: { $0.depth == 0 && $0.timeMs == skip.marginTimeMs }) else { return }
        let shared = sharedRow(row)
        let own = ownRow(row)
        let prompt = shared.flatMap { shared in
            model.importedCommentaryPrompts(includeAnnounced: true).first { $0.interjection.id == shared.interjection.id }
        }
        let momentId = shared?.id ?? own?.id
        let goTo: NextMarginSkip.Target.GoTo
        let momentLeadInMs: Int
        if goesTo(row) || (own.map { !$0.interjection.isSpokenItemMargin } ?? false) {
            goTo = .landsOnMargin // your own Margin that isn't spoken plays from its place, with no lead-in
            momentLeadInMs = 0
        } else if let shared {
            goTo = .friendsMoment
            momentLeadInMs = MarginMomentSequence.effectiveLeadInMs(
                of: MarginMomentAnchor(marginId: shared.id, mediaTimeMs: skip.marginTimeMs, leadInMs: shared.interjection.senderLeadInMs),
                momentLeadInMs: MarginMomentSequence.defaultLeadInMs)
        } else {
            goTo = .yourMoment
            momentLeadInMs = MarginMomentSequence.defaultLeadInMs
        }
        switch skip.press(
            playheadMs: model.snapshot.currentMediaTimeMs ?? 0,
            target: NextMarginSkip.Target(
                goTo: goTo, momentLeadInMs: momentLeadInMs, friendsMarginCanPlayNow: prompt != nil,
                momentRunsForTarget: momentId != nil && model.marginMoment?.target.marginId == momentId)) {
        case .startFromLeadIn, .goToMargin: jump(to: row, model: model)
        case .playFriendsMarginNow: if let prompt { model.playSharedMarginNow(prompt) }
        case .playMomentNow: model.playMarginMomentNow()
        case .startMomentAtMargin: if let own { MarginMomentTap.start(own, model: model, playingTheMarginNow: true) }
        case .seek(let ms):
            // The jumps refuse while a Margin is being recorded; this seek does too.
            guard !model.rejectNavigationOrSessionMutationWhileRecording("next_margin_seek") else { return }
            model.seekMedia(toMediaTimeMs: ms)
        }
    }
}
