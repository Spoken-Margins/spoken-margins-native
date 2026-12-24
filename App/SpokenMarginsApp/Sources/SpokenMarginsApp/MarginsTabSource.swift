import SessionKit
import SwiftUI

/// The open item's Margins for the Margins tab, the arrival preview and the Next Margin pill: the control centre's rows
/// (`MarginsControlCenter.rows`) plus the app rows each one opens and plays. Built from what the model already
/// publishes; it keeps no state and moves nothing. Every jump goes through the actions the old Margins list used:
/// `MarginMomentTap.start` for your own, and `goToSharedMargin` for a friend's, which plays the lead-in and the Margin,
/// a passage of an article or PDF and then the Margin (#4447), or goes there silently when it is never read aloud (#4934).
@MainActor
struct MarginsTabSource {
    /// The item these rows belong to.
    let itemId: String
    let rows: [MarginsControlCenter.Row]
    /// The rows that open the arrival preview or the Margins tab, that "Start with unheard Margins" and Next Margin go
    /// to: a turned-off or wrong-source friend's rows are shown in `rows` but left out here (`countedRows`).
    let countedRows: [MarginsControlCenter.Row]
    let own: [String: MarginRow]
    let shared: [String: SharedMarginRow]
    /// Where a written-over item's Margins are in its text now (#5523): a Margin whose passage is missing has no moment,
    /// so it never starts a listen and its row offers no jump. The open item's always come from its detail, so "Skip to
    /// your Margins", the Next Margin pill and the playback Margins list can't start on one (audit on 873e4b0); another
    /// item's only when the caller passes them (the reading view does), and otherwise none.
    let drafts: DraftDetail
    /// The open item's length in characters and its chapters, so a friend's Margin or a stop placed in its text says
    /// where it sits ("12%") instead of "Placed here" (owner, 2026-12-18). Nil and empty for another item.
    let textLength: Int?
    let chapters: [Chapter]

    init(model: Gate1AppModel) {
        self.init(model: model, itemId: model.selectedItem.id)
    }

    /// The rows of any item in the Library, for the reading view opened from the Margins tab (#5685). Only the open item
    /// falls back to its own state while the Margins list is still being read.
    init(model: Gate1AppModel, itemId: String, drafts: DraftDetail? = nil) {
        let drafts = drafts ?? (itemId == model.selectedItem.id ? model.selectedItem.drafts : DraftDetail())
        let ownRows = model.marginRows.filter { $0.interjection.itemId == itemId && $0.interjection.status == "active" }
        let sharedRows = model.sharedMarginRows.filter { $0.layer.itemId == itemId && $0.layer.deletedAt == nil }
        var layers: [ImportedCommentaryLayer] = []
        for row in sharedRows where !layers.contains(where: { $0.id == row.layer.id }) { layers.append(row.layer) }
        var rows: [MarginsControlCenter.Row]
        let counted: [MarginsControlCenter.Row]
        let localMargins: [Interjection]
        // The playing source's clock, so a friend's text Margin on an article's narration threads by where it is heard (#6459).
        let sharedClock = model.engine?.sharedMarginClock(itemId: itemId)
        if ownRows.isEmpty && sharedRows.isEmpty && itemId == model.selectedItem.id {
            // The Margins list reads an item after it opens, so on a just-opened item it can hold none yet. The item
            // screen's own state already has them; without this the arrival preview's gate saw no Margins at all
            // (lane T4 on 5bdcb06, step 1). The rows can't open or jump until the list arrives.
            let item = model.selectedItem
            localMargins = item.everyListenOwnMargins
            rows = MarginsControlCenter.rows(item: item, hiddenSenders: model.hiddenSenders.current, sharedClock: sharedClock)
            counted = MarginsControlCenter.countedRows(
                rows, layers: item.importedCommentaryLayers, importedMargins: item.importedCommentaryInterjections.values.flatMap { $0 })
        } else {
            localMargins = ownRows.map(\.interjection)
            rows = MarginsControlCenter.rows(
                itemId: itemId, localMargins: localMargins, layers: layers,
                importedMargins: sharedRows.map(\.interjection), sharedClock: sharedClock)
            counted = MarginsControlCenter.countedRows(rows, layers: layers, importedMargins: sharedRows.map(\.interjection))
        }
        // A written-over article's own Margins count to where their moment plays them, their passage's new place (#6775).
        rows = MarginsControlCenter.placingOwnRows(rows, localMargins: localMargins, drafts: drafts)
        let placedCounted = MarginsControlCenter.placingOwnRows(counted, localMargins: localMargins, drafts: drafts)
        self.rows = rows
        self.itemId = itemId
        self.drafts = drafts
        let isOpenItem = itemId == model.selectedItem.id
        // The stored count, else the text itself (counted only when the count is missing, in the same Character units
        // as a placement's offset).
        textLength = !isOpenItem ? nil
            : model.selectedItem.lengthTextCharacterCount ?? (model.selectedItem.text.isEmpty ? nil : model.selectedItem.text.count)
        chapters = isOpenItem ? model.selectedItem.chapters : []
        let own = MarginsControlCenter.ownIndex(ownRows) { $0.interjection }
        self.own = own
        // A Margin whose passage is missing has no moment, so Next Margin and a second listen never go to it (#5523).
        countedRows = !drafts.hasMissingPassages ? placedCounted : placedCounted.filter { row in
            guard case .local(let id) = row.reference, let margin = own[id]?.interjection else { return true }
            return drafts.placement(of: margin.id) != .missing
        }
        shared = Dictionary(sharedRows.map { ($0.interjection.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// How many Margins the reading view lists for each of `itemIds` (#5685), so the Margins tab's "Read all N" agrees with
    /// it (hidden senders are already out of the published lists). Counted in one pass, with no threads built: the tab
    /// asks on every model publish (`MarginsReadingSections.readingCounts`).
    static func readingCounts(model: Gate1AppModel, itemIds: Set<String>) -> [String: Int] {
        guard !itemIds.isEmpty else { return [:] }
        return MarginsReadingSections.readingCounts(
            itemIds: itemIds,
            localMargins: model.marginRows.map(\.interjection),
            shared: model.sharedMarginRows.map { (layer: $0.layer, margin: $0.interjection) })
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
    /// A written-over item's Margin whose passage is missing has none (#5523).
    func canJump(_ row: MarginsControlCenter.Row) -> Bool {
        if let shared = sharedRow(row) { return shared.canPlayFromMarginsList || shared.goesToFromList }
        return ownRow(row).map {
            MarginPlacePresentation.offersPlay($0.interjection) && drafts.placement(of: $0.interjection.id) != .missing
        } ?? false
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
            if SharedMarginPrompts.isPlayable(shared.interjection.resolution),
               let place = StopCues.textPlace(
                   startChar: shared.interjection.resolution.localStartChar, textLength: textLength, chapters: chapters) {
                return place
            }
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

    /// Whether this row's Margin is the one playing now (its voice, or its moment's lead-in while the source is inside
    /// that lead-in). Being the moment's next target is not playing: a target far ahead keeps its row and jump (#6154).
    func isPlaying(_ row: MarginsControlCenter.Row, model: Gate1AppModel) -> Bool {
        if let shared = sharedRow(row) {
            if model.playingImportedCommentary?.interjection.id == shared.interjection.id { return true }
            return momentShowsPlaying(shared.id, model: model)
        }
        if let own = ownRow(row) { return momentShowsPlaying(own.id, model: model) } // `marginIdentity`: session::id
        return false
    }

    private func momentShowsPlaying(_ marginId: String, model: Gate1AppModel) -> Bool {
        guard let moment = model.marginMoment else { return false }
        return moment.showsPlaying(marginId: marginId, atPosition: model.marginMomentPositionMs(in: model.snapshot))
    }

    /// "Jump to this Margin" / "Start with this Margin": the lead-in, then the Margin, as the old row's Play did.
    func jump(to row: MarginsControlCenter.Row, model: Gate1AppModel) {
        if let shared = sharedRow(row) {
            model.goToSharedMargin(shared)
        } else if let own = ownRow(row) {
            MarginMomentTap.start(own, model: model)
        }
    }

    /// The Margin clock this item's rows count on (#6775): the playing source's (`reviewSourceClock`, narration time on an
    /// article read aloud on the device) when this item is the one playing, else media time as before.
    func marginClock(model: Gate1AppModel) -> MarginMomentClock {
        model.snapshot.itemId == itemId ? model.reviewSourceClock : .media
    }

    /// The playhead on `marginClock`: where the voice is reading, in narration time, on text read aloud.
    func clockPlayheadMs(model: Gate1AppModel) -> Int {
        guard model.snapshot.itemId == itemId else { return model.snapshot.currentMediaTimeMs ?? 0 }
        return model.reviewSourcePositionMs ?? 0
    }

    /// The pane row's jump arrow, on the same clock as the pill: on text every arrow read the playhead as 0:00 (#6775).
    func jumpDirection(_ row: MarginsControlCenter.Row, model: Gate1AppModel) -> MarginsTabList.JumpDirection {
        MarginsTabList.jumpDirection(row, playheadMs: clockPlayheadMs(model: model), clock: marginClock(model: model))
    }

    /// Next Margin from the playhead, from `NextMarginSkip`: the next thread (the next one with something unheard
    /// under Autoplay Unheard), the countdown to its first Margin, and the Margin that plays first there. `playheadMs` is
    /// on `clock` (#6775).
    func nextSkip(
        playheadMs: Int, autoplay: MarginsControlCenter.Autoplay, clock: MarginMomentClock = .media
    ) -> NextMarginSkip? {
        NextMarginSkip.next(playheadMs: playheadMs, rows: countedRows, autoplay: autoplay, clock: clock)
    }

    /// The Next Margin press (`NextMarginSkip.press`). Before the lead-in it jumps to the lead-in, as a row does. Once the
    /// playhead is inside the lead-in its moment would start with, it never goes back: a friend's Margin plays straight away,
    /// a moment already running plays its Margin now, a Margin whose go-to lands on it (a friend's never read aloud, your own
    /// written one) takes that go-to, and your own spoken Margin's moment starts and plays it now.
    ///
    /// The skip and the playhead are on the source's Margin clock (`marginClock`), so on an article read aloud on the device
    /// the press counts and seeks by narration time, by character (#6775).
    func pressNext(_ skip: NextMarginSkip, model: Gate1AppModel) {
        let clock = marginClock(model: model)
        let target = skip.firstToPlay.flatMap { reference in countedRows.first { $0.reference == reference } }
        guard let row = target ?? countedRows.first(where: { $0.depth == 0 && $0.clockMs(on: clock) == skip.marginTimeMs })
        else { return }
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
            playheadMs: clockPlayheadMs(model: model),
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
            // On text read aloud `ms` is narration time: the seek goes by character (#6775).
            if clock.isNarratedText { model.seekText(toCharOffset: clock.textOffset(forPosition: ms)) } else {
                model.seekMedia(toMediaTimeMs: ms)
            }
        }
    }

    // MARK: The second listen (#5689, #5637)

    /// The listener's own Margins a second listen goes through: on the item, with a place that has a moment, spoken or
    /// written. A written one has no voice to play, but its lead-in is still the place to start, and Skim and Next Margin
    /// stop at it, which is all #5637 asks ("skipping into the lead in of the first margin and then skim to the next").
    /// A written-over item's Margin whose passage is missing has no moment, so it isn't one (#5523).
    var ownVoicedRows: [MarginRow] {
        rows.compactMap { ownRow($0) }.filter {
            $0.interjection.status == "active" && $0.interjection.targetType == .item && MarginPlacePresentation.offersPlay($0.interjection)
                && drafts.placement(of: $0.interjection.id) != .missing
        }
    }

    /// The item screen's "Skip to your Margins" (#5794): your own voiced Margins that Play would still reach
    /// (`PlayRule.ownMarginsAhead`). Part way through, the ones behind the saved place are left out, so the button never
    /// sends the listener back and is gone when none is ahead; on a fresh or finished listen every one counts (#5637).
    func ownRowsAhead(model: Gate1AppModel) -> [MarginRow] {
        let voiced = ownVoicedRows
        guard itemId == model.selectedItem.id else { return voiced } // the saved place is known for the open item only
        let ahead = Set(PlayRule.ownMarginsAhead(
            voiced.map(\.interjection), sessions: model.selectedItem.sessions, addedAgainAt: model.addedAgainAt(forItem: itemId)
        ).map(MarginsControlCenter.localReferenceId))
        return voiced.filter { ahead.contains(MarginsControlCenter.localReferenceId($0.interjection)) }
    }

    /// Starts the item screen's "Skip to your Margins": the first of `ownRowsAhead`, from its lead-in (#5637, #5794).
    func startOwnAhead(model: Gate1AppModel) {
        let ahead = Set(ownRowsAhead(model: model).map { MarginsControlCenter.localReferenceId($0.interjection) })
        let among = countedRows.filter { row in
            if case .local(let id) = row.reference { return ahead.contains(id) }
            return false
        }
        guard let row = firstStart(.own, among: among), let own = ownRow(row) else { return }
        MarginMomentTap.start(own, model: model, fromLeadIn: true)
    }

    /// What a second listen of this item's Margins would be, by the Design's priority (`SecondListen.make`): friends'
    /// unheard Margins that count, else the listener's own voiced ones, else friends' already heard. Read from the rows
    /// already held, so it costs no store read while a view builds.
    var secondListen: ItemListeningChoices.SecondListen? {
        ItemListeningChoices.SecondListen.make(
            unheardFriendMargins: countedRows.filter { $0.hearing == .unheard }.compactMap { sharedRow($0) }.map(Self.waiting),
            ownMargins: ownVoicedRows.map(Self.ownWaiting),
            heardFriendMargins: countedRows.filter { $0.hearing == .heard }.compactMap { sharedRow($0) }.map(Self.waiting))
    }

    /// One of the listener's own voiced Margins as "Skip to your Margins" counts it: its words at the voice's pace (the
    /// row holds no recording length) and its moment's run-up.
    static func ownWaiting(_ row: MarginRow) -> ItemListeningChoices.WaitingMargin {
        .own(audioDurationMs: nil, transcript: row.fullText)
    }

    private static func waiting(_ row: SharedMarginRow) -> ItemListeningChoices.WaitingMargin {
        ItemListeningChoices.WaitingMargin(
            senderName: row.layer.displayLabel ?? "", audioDurationMs: row.interjection.audioDurationMs,
            transcript: row.interjection.approvedTranscript, leadInMs: row.interjection.senderLeadInMs)
    }

    /// Whether `listen` has a Margin that can start: the pill and "Hear them in order" hide otherwise, so a press never
    /// does nothing.
    func canStart(_ listen: ItemListeningChoices.SecondListen) -> Bool {
        switch listen.whose {
        case .unheardFriends: return countedRows.contains { $0.hearing == .unheard && canJump($0) }
        case .own, .heardFriends: return firstStart(listen.whose) != nil
        }
    }

    /// Starts `listen`: today's review for a friend's unheard Margins (20 s before each), otherwise the first Margin's
    /// moment, from which Next Margin or Skim goes on. Each start turns Margins back on (`endQuietListenOnExplicitStart`).
    func start(_ listen: ItemListeningChoices.SecondListen, model: Gate1AppModel) {
        start(listen.whose, model: model)
    }

    /// The same start by whose Margins: the item screen's "Skip to your Margins" passes `.own`.
    func start(_ whose: ItemListeningChoices.SecondListen.Whose, model: Gate1AppModel) {
        switch whose {
        case .unheardFriends:
            model.reviewNewMargins(itemId: itemId, thenContinue: false)
        case .own:
            // From the first Margin's lead-in, written or spoken (#5637), not from the Margin itself.
            guard let row = firstStart(whose), let own = ownRow(row) else { return }
            MarginMomentTap.start(own, model: model, fromLeadIn: true)
        case .heardFriends:
            guard let row = firstStart(whose) else { return }
            jump(to: row, model: model)
        }
    }

    /// The row a second listen of your own or heard Margins starts from. Your own counts as "Skip to your Margins" counts
    /// them (`ownVoicedRows`): on the item, spoken or written, never one whose passage is missing (`canJump`, #5523).
    private func firstStart(
        _ whose: ItemListeningChoices.SecondListen.Whose, among: [MarginsControlCenter.Row]? = nil
    ) -> MarginsControlCenter.Row? {
        ItemListeningChoices.SecondListen.firstStart(whose, rows: among ?? countedRows) { row in
            guard canJump(row) else { return false }
            return ownRow(row).map { $0.interjection.status == "active" && $0.interjection.targetType == .item } ?? true
        }
    }

    /// The Next Margin pill's state for this item (`NextMarginPillState`): off, the countdown, the end's share callout, the
    /// second listen, or at a friend's item's end "A good part next" when `offersTaster` (#6490).
    func pillState(model: Gate1AppModel, offersTaster: Bool = false) -> NextMarginPillState {
        if model.isQuietListen(itemId: itemId) { return .off }
        // "Send the paper back" when the listener stops on someone else's paper (#5603): paused, before any countdown.
        let isPaused = model.snapshot.itemId == itemId && model.snapshot.status == .paused
        let offersPaperBack = model.offersPaperBack(itemId: itemId)
        if isPaused, offersPaperBack { return .share(.paperBack) }
        let clock = marginClock(model: model)
        if let skip = nextSkip(playheadMs: clockPlayheadMs(model: model), autoplay: model.marginsAutoplay, clock: clock) {
            return .next(skip)
        }
        // Worked out only once nothing is ahead.
        let listen = secondListen
        let atEnd = model.snapshot.itemId == itemId
            && QuietListen.reachedEnd(progressPercent: model.snapshot.currentPlaybackProgressPercent)
        // At the end the pill becomes the share callout when there is something new to share (#6157).
        let endShare = atEnd ? NextMarginPillState.EndShare.decide(
            replyBack: model.replyBackOffer(itemID: itemId), sessionId: model.snapshot.sessionId,
            madeMarginsThisListen: model.snapshot.sessionId.map { session in
                model.marginRows.contains {
                    $0.interjection.itemId == itemId && $0.interjection.sessionId == session
                        && $0.interjection.status == "active" && $0.interjection.targetType == .item
                }
            } ?? false, offersPaperBack: offersPaperBack) : nil
        return NextMarginPillState.resolve(
            isQuiet: false, nextSkip: nil, hasTimedMargins: MarginsControlCenter.hasClockPlaces(countedRows, on: clock), reachedEnd: atEnd,
            secondListen: listen, canStartSecondListen: listen.map { canStart($0) } ?? false, endShare: endShare,
            isPaused: isPaused, offersTaster: atEnd && offersTaster)
    }
}
