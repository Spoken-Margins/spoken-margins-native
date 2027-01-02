import AudioToolbox
import SessionKit
import SessionKitPersistence
import UIKit

extension Gate1AppModel {
    private var lastMadeMark: Interjection? {
        get { markCenter.lastMade }
        set { markCenter.lastMade = newValue }
    }

    /// The bookmark beside Add a Margin, and every other way to mark: saves the place and leaves the sound alone.
    /// `showsStrip` is true only with the player on screen.
    @discardableResult
    func markThisPlace(stance: MarkStance? = nil, showsStrip: Bool = true) -> Bool {
        guard let engine, !snapshot.isRecording, writtenMarginDraft == nil else { return false }
        let mark: Interjection
        do {
            engine.markDelayMs = markCenter.delayMs
            mark = try engine.markPlace(stance: stance, atMediaTimeMs: playingMarginPlaceMs(engine))
        } catch MarkRefusal.unavailable {
            return false
        } catch {
            reportFailure(error, context: "Mark could not be saved")
            return false
        }
        AppHaptics.play(.started)
        markCenter.strip = showsStrip && stance == nil ? mark : nil
        // A newer mark takes the card's words, from whichever door it was made.
        if MarkLockScreenCard.mark != nil { MarkLockScreenCard.mark = mark }
        lastMadeMark = mark
        UIAccessibility.post(notification: .announcement, argument: "Marked, \(MarkText.spokenPlace(mark))")
        scheduleSourceWindowContextIfNeeded(for: mark)
        refreshMarks()
        return true
    }

    /// Where the Margin now playing sits, so a mark made while it plays is about that place.
    private func playingMarginPlaceMs(_ engine: SessionEngine) -> Int? {
        if let friend = playingImportedCommentary { return friend.mediaTimeMs }
        guard let id = playingInterjectionAudioId, let sessionId = playingInterjectionAudioSessionID else { return nil }
        return engine.placeOfMargin(id: id, sessionId: sessionId)
    }

    /// Reads the unanswered marks and their items' titles off the main thread.
    func refreshMarks() {
        guard let store else { return }
        Task { [weak self] in
            let read = try? await StoreReader(store).read { store -> ([Interjection], [Interjection], [String: String]) in
                let marks = try store.loadUnansweredMarks()
                let points = MarkRound.pointsAwaitingWords(try store.loadStopAnswers())
                var titles: [String: String] = [:]
                for itemId in Set((marks + points).map(\.itemId)) {
                    titles[itemId] = try store.loadItemSummary(id: itemId)?.title
                }
                return (marks, points, titles)
            }
            guard let self, let read else { return }
            markCenter.publish(read.0, points: read.1, titles: read.2)
        }
    }

    private func changeMark(_ change: (SessionEngine) throws -> Void) {
        run { engine in try change(engine) }
        refreshMarks()
    }

    func setStance(_ stance: MarkStance?, for mark: Interjection) {
        changeMark { try $0.setMarkStance(stance, id: mark.id, sessionId: mark.sessionId) }
    }

    func chooseStanceOnStrip(_ stance: MarkStance) {
        guard let mark = markCenter.strip else { return }
        markCenter.strip = nil
        setStance(stance, for: mark)
        AppHaptics.play(.saved)
        UIAccessibility.post(notification: .announcement, argument: "Marked \(stance.title)")
    }

    /// Plays from a mark's place, as a Margin's row does, starting its item first when another one is open.
    func playFromMark(_ mark: Interjection) {
        if mark.itemId != snapshot.itemId { _ = startItem(id: mark.itemId) }
        guard mark.itemId == snapshot.itemId else { return } // the start was refused, and said why
        if let ms = mark.anchor.mediaTimeMs { _ = seekMedia(toMediaTimeMs: ms) }
        else { _ = seekText(toCharOffset: mark.anchor.startChar) }
        if !snapshot.status.isPlaybackActive { resumePlayback() } // a seek alone leaves a paused item paused
    }

    func deleteMark(_ mark: Interjection) {
        if markCenter.strip?.id == mark.id { markCenter.strip = nil }
        markCenter.deleted.insert(MarginIdentity.make(sessionId: mark.sessionId, interjectionId: mark.id))
        changeMark { snapshot = try $0.deleteInterjection(interjectionId: mark.id, sessionId: mark.sessionId) }
    }

    func chooseLine(_ index: Int, of mark: Interjection) {
        changeMark {
            if let delay = try $0.chooseMarkLine(index, id: mark.id, sessionId: mark.sessionId) {
                markCenter.noteCorrection(delay)
            }
        }
    }

    func leaveMark(_ mark: Interjection) {
        changeMark { try $0.leaveMark(id: mark.id, sessionId: mark.sessionId) }
    }

    func answerMark(_ mark: Interjection, text: String) -> Bool {
        let saved = run { try $0.answerMark(id: mark.id, sessionId: mark.sessionId, text: text) }
        refreshAfterAnswer(mark)
        return saved
    }

    /// Starts recording what the listener meant. The questions screen has paused whatever played.
    func beginSpokenAnswer(to mark: Interjection) async -> Bool {
        guard await requestMicrophonePermission() else {
            reportWarning("Allow the microphone for Spoken Margins in Settings to say it. You can write it instead.")
            return false
        }
        return run { try $0.beginMarkAnswer(id: mark.id, sessionId: mark.sessionId) }
    }

    func finishSpokenAnswer(to mark: Interjection) -> Bool {
        var saved: Interjection?
        run { saved = try $0.finishMarkAnswer() }
        if let saved {
            AppHaptics.play(.saved)
            // Recorded away from the source, so no fingerprint of the source is taken for it.
            scheduleTranscription(for: saved, capturesAnchorEvidence: false)
        }
        refreshAfterAnswer(mark)
        return saved != nil
    }

    func cancelSpokenAnswer() {
        run { try $0.cancelMarkAnswer() }
    }

    /// Pauses what plays under the questions, once; `resumeAfterQuestions` starts it again when they close.
    func quietForMarkQuestions() {
        guard snapshot.status.isPlaybackActive else { return }
        pause()
        markCenter.resumeAfterQuestions = true
    }

    func resumeAfterMarkQuestions() {
        guard markCenter.resumeAfterQuestions else { return }
        markCenter.resumeAfterQuestions = false
        resumePlayback()
    }

    private func refreshAfterAnswer(_ mark: Interjection) {
        refreshSelectedItemInBackground()
        refreshMarginRowsInBackground(forItem: mark.itemId)
        refreshMarks()
    }

    func openQuestions(_ marks: [Interjection], countsAsRound: Bool, fromPlayer: Bool) {
        guard !marks.isEmpty else { return }
        if countsAsRound { markCenter.startedRound(marks) }
        markCenter.round = MarkCenter.Round(marks: marks, countsAsRound: countsAsRound, fromPlayer: fromPlayer)
    }
}

extension Gate1AppModel {
    /// The audio a mark's passage plays from: the downloaded or owned file, else the stream.
    func markMediaURL(_ mark: Interjection) -> URL? {
        guard mark.anchor.mediaTimeMs != nil, let store,
              let item = try? store.loadItemSummary(id: mark.itemId),
              let address = item.media?.url else { return nil }
        return (item.media?.sourceType == .nativeMediaFile ? resolvedOwnedAudiobookURL(for: item) : nil)
            ?? podcastDownloadCoordinator?.validatedLocalURL(for: item.id)
            ?? URL(string: address)
    }
}

extension Gate1AppModel {
    /// The mark commands from the card and from the Shortcut.
    func handleMarkCommand(_ command: String) -> Bool {
        if command == Gate2CompactApplicationCommand.closeMarkChoices {
            showOnMarkCard(nil)
            return true
        }
        if command.hasPrefix(Gate2CompactApplicationCommand.markStancePrefix) {
            let stance = MarkStance(rawValue: String(command.dropFirst(Gate2CompactApplicationCommand.markStancePrefix.count)))
            let target = MarkLockScreenCard.mark.map { (id: $0.id, sessionId: $0.sessionId) } ?? MarkLockScreenCard.saved
            guard let stance, let target else { return false }
            changeMark { try $0.setMarkStance(stance, id: target.id, sessionId: target.sessionId) }
            showOnMarkCard(nil, word: stance.title.uppercased())
            return true
        }
        if command.hasPrefix(Gate2CompactApplicationCommand.markFromShortcut) {
            // "markPlaceFromShortcut" or "markPlaceFromShortcut.agree"
            let stance = command.split(separator: ".").dropFirst().first.flatMap { MarkStance(rawValue: String($0)) }
            guard markThisPlace(stance: stance, showsStrip: false) else { return false }
            playMarkTick()
            return true
        }
        guard command == Gate2CompactApplicationCommand.markPlace else { return false }
        guard markThisPlace(showsStrip: false) else {
            showOnMarkCard(nil, word: "NOT SAVED")
            return false
        }
        showOnMarkCard(lastMadeMark)
        return true
    }

    /// Puts a mark's choices on the card, or a word for two seconds, or neither.
    func showOnMarkCard(_ mark: Interjection?, word: String? = nil) {
        MarkLockScreenCard.mark = mark
        MarkLockScreenCard.word = word
        gate2CompactControls.republishForMarkCard()
        guard word != nil else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard MarkLockScreenCard.word == word, let self else { return }
            hangTelemetry.labels.scoped("markCardWord") {
                MarkLockScreenCard.word = nil
                self.gate2CompactControls.republishForMarkCard()
            }
        }
    }

    /// One soft system sound, mixed over what plays, never speech.
    func playMarkTick() {
        AudioServicesPlaySystemSound(1104)
    }
}

extension Gate1AppModel {
    /// "Check N points": the points of one stop set, one at a time, without playing anything.
    func openPointCheck(layerId: String) {
        let item = selectedItem
        guard let layer = item.importedCommentaryLayers.first(where: { $0.id == layerId }) else { return }
        let records = DecisionAnswers.pointsToCheck(
            layer: layer, layers: item.importedCommentaryLayers, records: item.importedCommentaryInterjections,
            margins: decisionAnswerMargins)
        guard !records.isEmpty else { return }
        markCenter.pointCheck = MarkCenter.PointCheck(
            layer: layer, records: records, itemId: item.id, durationMs: item.mediaDurationMs)
    }

    func answerPoint(_ record: ImportedCommentaryInterjection, of check: MarkCenter.PointCheck, stance: MarkStance) -> Bool {
        let saved = run {
            try $0.savePointAnswer(
                itemId: check.itemId, replyTo: record.replyLink(in: check.layer), stance: stance,
                quote: record.anchorEvidence.exactText ?? "", startChar: record.resolution.localStartChar,
                mediaTimeMs: record.resolution.localMediaTimeMs, durationMs: check.durationMs)
        }
        guard saved else { return false }
        AppHaptics.play(.saved)
        markDecisionReached(record)
        refreshSelectedItemInBackground()
        refreshMarginRowsInBackground(forItem: check.itemId)
        refreshMarks()
        return true
    }
}
