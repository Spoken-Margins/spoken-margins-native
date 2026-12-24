#if !SPOKEN_MARGINS_LEGACY
import AppIntents
import Foundation
import SessionKit
import UniformTypeIdentifiers

enum AddMarginShortcutError: Error, Equatable, LocalizedError {
    case emptyText
    case nothingRunning
    case writingInProgress
    case libraryUnavailable
    case itemNotFound
    case itemNotStarted
    case notSaved(String?)
    /// Add Voice Margin refused the recording (#4924); the line says why and that nothing was saved.
    case voiceRefused(VoiceMarginImport.Refusal)

    init(_ failure: StoredSessionMargin.Failure) {
        switch failure {
        case .emptyText: self = .emptyText
        case .itemNotFound: self = .itemNotFound
        case .noSession: self = .itemNotStarted
        }
    }

    var errorDescription: String? {
        switch self {
        case .emptyText:
            return SiriMarginRoute.emptyText
        case .nothingRunning:
            return SiriMarginRoute.nothingRunningMessage
        case .writingInProgress:
            return SiriMarginRoute.writingInProgress
        case .libraryUnavailable:
            return "Spoken Margins could not open its Library. Try the shortcut again."
        case .itemNotFound:
            return "That episode, article or PDF isn't in your Spoken Margins Library any more. Pick another and run the shortcut again."
        case .itemNotStarted:
            return "Start this once before adding a Margin to it."
        case .notSaved(let reason):
            return reason ?? SiriMarginRoute.notSaved
        case .voiceRefused(let refusal):
            return refusal.line
        }
    }
}

/// Saves a written Margin on the playing item through the same begin/save path the in-app
/// "Write a Margin" button uses, so the anchor, the listening-signals bookkeeping and the
/// resume-after-saving behaviour are the ones listeners already get. Given another Library item it
/// writes on that item's saved session instead (#1073) and leaves the playing item alone.
@MainActor
enum AddMarginShortcutAction {
    /// Saves the Margin on `itemId`'s item, or on the playing item when `itemId` is nil or is the item playing.
    /// An item that isn't playing takes it at its saved place, on its most recent session; nothing is started and
    /// whatever is playing carries on. Returns the title of the item that received the Margin.
    static func addWrittenMargin(text: String, toItemId itemId: String?, in model: Gate1AppModel) throws -> String {
        guard let itemId, !(model.hasActiveSession && model.snapshot.itemId == itemId) else {
            return try addWrittenMargin(text: text, to: model)
        }
        guard model.store != nil else { throw AddMarginShortcutError.libraryUnavailable }
        do {
            return try model.addWrittenMarginToStoredItem(id: itemId, text: text)
        } catch let failure as StoredSessionMargin.Failure {
            throw AddMarginShortcutError(failure)
        } catch {
            throw AddMarginShortcutError.notSaved(ListenerErrorText.message(for: error))
        }
    }

    /// Where Siri's Margin goes (#3880): a Library item chosen in a Shortcut, else the running live session (a written
    /// Margin at this moment, whatever is in the player), else the item in the player, else a quick session in the
    /// Library. Returns what Siri says it went to: the item's title or the session's name.
    static func perform(
        text: String, toItemId itemId: String?, in model: Gate1AppModel,
        files: LiveSessionFileWorker = .shared, now: Date = Date()
    ) async throws -> String {
        try await perform(text: text, toItemId: itemId, picture: nil, in: model, files: files, now: now).name
    }

    /// The same with an optional screenshot or photo (#4925). A picture is kept only with a Margin that goes to a live or
    /// quick session, through the photo store #2708 built; for a Library item the Margin is saved without it and the
    /// result says so. A picture that can't be read or kept never costs the words.
    static func perform(
        text: String, toItemId itemId: String?, picture: ShortcutPicture?, in model: Gate1AppModel,
        files: LiveSessionFileWorker = .shared, now: Date = Date()
    ) async throws -> ShortcutMarginFiled {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { throw AddMarginShortcutError.emptyText }
        let route = SiriMarginRoute.decide(.init(
            choseItem: itemId != nil, runningSession: await files.runningSession(), playerHasSession: model.hasActiveSession
        ))
        func onItem() throws -> ShortcutMarginFiled {
            ShortcutMarginFiled(
                name: try addWrittenMargin(text: words, toItemId: itemId, in: model),
                picture: picture == nil ? .noneGiven : .notKeptOnItem
            )
        }
        // The Margin goes into a session, with the picture if one came: the file is moved into place before the Margin
        // that names it is saved, and the picture's outcome is told either way.
        func inSession(
            plain: () async -> LiveSession?, withPhoto: (LiveSessionPhotoStore.Staged) async -> LiveSessionFileWorker.PhotoFiling
        ) async throws -> (session: LiveSession, picture: SiriMarginRoute.PictureOutcome) {
            let (staged, prepared) = await ShortcutPictureIntake.prepare(picture)
            var outcome = prepared
            let saved: LiveSession?
            if let staged {
                let filing = await withPhoto(staged)
                saved = filing.session
                outcome = ShortcutPictureIntake.outcome(of: filing)
            } else {
                saved = await plain() // no picture, or one that can't be kept: the words are saved all the same
            }
            guard let session = saved else { throw AddMarginShortcutError.notSaved(nil) }
            return (session, outcome)
        }
        /// The Margin just filed with the picture, for "Check the Picture Later" (#5838): the worker names a written
        /// Margin itself, so it is found as the one marked now that kept a picture.
        func keptPicture(in filed: (session: LiveSession, picture: SiriMarginRoute.PictureOutcome)) -> ScreenshotPictureChecks.Check? {
            guard filed.picture == .kept,
                  let margin = filed.session.margins.last(where: { $0.photo != nil && $0.markedAt == now }) else { return nil }
            return .init(sessionId: filed.session.id, marginId: margin.id, addedAt: now)
        }
        // Nothing runs: the Margin is kept in a quick session, where the Library's Live row shows it (#3880).
        func fileAsQuick() async throws -> ShortcutMarginFiled {
            let filed = try await inSession(
                plain: { await files.fileWrittenMarginAsQuick(text: words, markedAt: now, now: now) },
                withPhoto: { await files.fileWrittenMarginAsQuick(text: words, markedAt: now, now: now, staged: $0) }
            )
            NotificationCenter.default.post(name: LiveSessionSpokenMargins.changedOnDisk, object: nil)
            LiveSessionBoard.shared.refresh()
            WatchMarginReceiver.shared.processInbox()
            return ShortcutMarginFiled(
                name: SiriMarginRoute.filedName(filed.session), picture: filed.picture, keptPictureOn: keptPicture(in: filed))
        }
        switch route {
        case .chosenItem:
            return try onItem()
        case .playerItem:
            do {
                return try onItem()
            } catch AddMarginShortcutError.nothingRunning {
                // The player's session ended between the decision and the save: the Margin is kept, not refused.
                return try await fileAsQuick()
            }
        case let .liveSession(name):
            let filed = try await inSession(
                plain: { await files.addWrittenMargin(text: words, markedAt: now) },
                withPhoto: { await files.addWrittenMargin(text: words, markedAt: now, staged: $0) }
            )
            // The open session screen takes it in, the Library's Live row and the Watch's board redraw.
            NotificationCenter.default.post(name: LiveSessionSpokenMargins.changedOnDisk, object: nil)
            LiveSessionBoard.shared.refresh()
            WatchMarginReceiver.shared.processInbox()
            return ShortcutMarginFiled(name: name, picture: filed.picture, keptPictureOn: keptPicture(in: filed))
        case .quickSession:
            return try await fileAsQuick()
        }
    }

    /// Returns the title of the item that received the Margin. Throws before touching playback when
    /// the text is empty, nothing is playing, or a Margin is already being written; a Margin is
    /// created only if it was saved.
    static func addWrittenMargin(text: String, to model: Gate1AppModel) throws -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AddMarginShortcutError.emptyText }
        guard model.hasActiveSession else { throw AddMarginShortcutError.nothingRunning }
        guard !model.recordingNavigationIsLocked else { throw AddMarginShortcutError.writingInProgress }

        // One line in the developer log for what Add Margin found playing and what it left (#4926).
        let before = playbackState(of: model)
        var saved = false
        defer {
            model.recordDeveloperDiagnostic(
                "shortcut.add_margin",
                AddMarginPlaybackTrace(before: before, after: playbackState(of: model)).fields(saved: saved)
            )
        }
        // Hands-free (#6414): a friend's voice is held, not cut off, and plays on after the save; the screen stays put.
        model.beginWrittenMargin(answering: nil, entry: .handsFree)
        guard let draft = model.writtenMarginDraft else {
            throw AddMarginShortcutError.notSaved(model.lastError)
        }
        model.saveWrittenMargin(text: text)
        guard model.writtenMarginDraft == nil else {
            // The save failed and kept the draft open; close it so the next shortcut run (or the
            // listener) starts clean, and say why.
            let reason = model.lastError
            model.cancelWrittenMargin()
            throw AddMarginShortcutError.notSaved(reason)
        }
        saved = true
        return draft.itemTitle
    }

    private static func playbackState(of model: Gate1AppModel) -> AddMarginPlaybackTrace.State {
        AddMarginPlaybackTrace.state(
            status: model.snapshot.status,
            pausedBySystem: model.engine?.isPausedBySystemInterruption ?? false,
            hasSession: model.hasActiveSession
        )
    }
}

struct AddMarginToSpokenMarginsIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Margin"
    static let description = IntentDescription(
        "Adds a Margin, a short note in your own words, also called a spoken margin. Use it to interject, or to add, make, write or leave a Margin or a note on what you are hearing. Writes it as text in Spoken Margins: into your running live session if there is one, else on whatever is playing, at the current place, and playback carries on; with neither, into a quick session in your Library. Choose something else from your Library to write on it instead, at the place where you left it, without starting it."
    )
    static let openAppWhenRun = false

    @Parameter(
        title: "Text",
        description: "What the Margin says, in the listener's own words, exactly as spoken. Ask for it if it was not said.",
        requestValueDialog: "What should the Margin say?"
    )
    var text: String

    @Parameter(
        title: "Source",
        description: "The episode, article or PDF to write on, at the place where you left it. Leave empty to write on what's playing."
    )
    var item: LibraryItemEntity?

    /// Optional, so Siri never asks for it and Add Margin's dictation flow stays one question (#4925). A Shortcut can
    /// pass a screenshot (Take Screenshot) or a photo. It is kept with the Margin on this phone only when the Margin goes
    /// to a live session; the answer says when it was not kept.
    @Parameter(
        title: "Screenshot or photo",
        description: "A picture to keep with the Margin on this phone, such as the page you are reading. Kept only when the Margin goes into a live session or a quick session; for something chosen from your Library it is not kept, and the answer says so.",
        supportedContentTypes: [.image]
    )
    var picture: IntentFile?

    /// As on Add Voice Margin (#5838): the picture is asked about once, the next time the app comes forward. Optional
    /// and off by default, so Siri's flow, which asks only for `text`, is unchanged.
    @Parameter(
        title: "Check the Picture Later",
        description: "Ask about the picture the next time Spoken Margins opens, with Keep and Remove. For a shortcut that runs on every screenshot."
    )
    var checkLater: Bool?

    static var parameterSummary: some ParameterSummary {
        Summary("Add Margin \(\.$text) to what's playing") { \.$item; \.$picture; \.$checkLater }
    }

    /// Siri stays open and listening after this answer until the listener dismisses it, so what was playing does not come
    /// back while Siri is up (measured on the owner's phone, #3894, 2026-11-21). No public App Intents call ends Siri's
    /// turn. The one known way to move Siri aside is to bring the app to the front (`openAppWhenRun`,
    /// `ForegroundContinuableIntent`); that is rejected here because hands-free means the phone stays as it is. The
    /// intent asks nothing after the text and returns only the dialog. A follow-up question or a confirmation step would
    /// most likely keep Siri listening, so don't add one. Help says what to expect (`HelpScreen`, Margins).
    /// Not measured: whether the player resumes by itself after Siri closes (#4831 asks).
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        // The same weak reference the Listening Edition action uses; the app sets it at launch,
        // including when a shortcut launches the app in the background.
        guard let model = await ListeningEditionShortcutBridge.settledModel() else {
            throw AddMarginShortcutError.libraryUnavailable
        }
        let filed = try await AddMarginShortcutAction.perform(
            text: text, toItemId: item?.id, picture: picture.map(ShortcutPicture.init(file:)), in: model
        )
        if checkLater == true, let check = filed.keptPictureOn { await ScreenshotChecksFile.add(check) }
        return .result(dialog: IntentDialog(stringLiteral: filed.dialogLine))
    }
}
#endif
