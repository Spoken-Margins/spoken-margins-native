#if !SPOKEN_MARGINS_LEGACY
import AppIntents
import Foundation
import SessionKit
import UniformTypeIdentifiers

/// "Make a note in Spoken Margins that says ..." adds a Margin (#4814).
///
/// An App Shortcut phrase works only when Siri matches a registered sentence, and on the owner's phone it has not. Apple's
/// other route has no registered sentence: an intent that adopts one of the system's schemas, which Siri is meant to
/// match to a request in the listener's own wording. A Margin is a short note, so this adopts the notes domain's
/// create-note schema, available from iOS 27.0 outside the Siri AI developer preview ("App schema domains" and
/// "createNote", Apple). Apple says only a tool intent takes the App Shortcut phrases away (`SiriToolTest.swift`), so they
/// stay.
///
/// It writes through the same action as Add Margin, so the Margin lands in the running live session, else on what is
/// playing, else in a quick session. It asks for no unlock (the default policy) and never opens the app.
/// Untried on a phone: Help does not teach it until a phone check shows it works.
@available(iOS 27.0, *)
@AppIntent(schema: .notes.createNote)
struct CreateMarginNoteIntent {
    static let openAppWhenRun = false

    /// The schema requires a title, and Siri may make one up: `SiriMarginRoute.noteWords` prefers the body. A title that
    /// was really said is then left out, so the diagnostic says when the two differed.
    var name: AttributedString
    var content: AttributedString?
    var attachments: [IntentFile]
    /// Margins have no pin and no folder; the schema requires both, and neither changes what is saved.
    var isPinned: Bool
    var folder: MarginNoteFolderEntity?

    @MainActor
    func perform() async throws -> some ReturnsValue<MarginNoteEntity> & ProvidesDialog {
        guard let words = SiriMarginRoute.noteWords(
            title: String(name.characters), body: content.map { String($0.characters) }
        ) else { throw AddMarginShortcutError.emptyText }
        guard let model = await ListeningEditionShortcutBridge.settledModel() else {
            throw AddMarginShortcutError.libraryUnavailable
        }
        model.recordDeveloperDiagnostic("margin.note_intent", [
            "hasTitle": String(!name.characters.isEmpty), "hasBody": String(content?.characters.isEmpty == false),
            "titleInWords": String(words.localizedCaseInsensitiveContains(String(name.characters))),
        ])
        // A Margin keeps one picture, so the first one that is a picture is offered.
        let picture = attachments.first { $0.type?.conforms(to: .image) == true }
        let filed = try await AddMarginShortcutAction.perform(
            text: words, toItemId: nil, picture: picture.map(ShortcutPicture.init(file:)), in: model
        )
        let note = MarginNoteEntity(words: words)
        MarginNoteEntity.recent.append(note)
        return .result(value: note, dialog: IntentDialog(stringLiteral: filed.dialogLine))
    }
}

/// The Margin just added, as the note the schema has to return. It is a receipt, not a way into the Library: the query
/// finds only notes this run of the app made, so no other Margin is offered to the system.
@available(iOS 27.0, *)
@AppEntity(schema: .notes.note)
struct MarginNoteEntity {
    @MainActor static var recent: [MarginNoteEntity] = []

    static let defaultQuery = MarginNoteQuery()

    let id: String
    var name: AttributedString
    var content: AttributedString?
    var attachments: [IntentFile]
    var isPinned: Bool
    var creationDate: Date?
    var modificationDate: Date?
    var folder: MarginNoteFolderEntity?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(String(name.characters))") }

    init(words: String, now: Date = Date()) {
        id = UUID().uuidString
        name = AttributedString(words)
        content = AttributedString(words)
        attachments = []
        isPinned = false
        creationDate = now
        modificationDate = now
        folder = nil
    }

    struct MarginNoteQuery: EntityQuery {
        @MainActor
        func entities(for identifiers: [MarginNoteEntity.ID]) async throws -> [MarginNoteEntity] {
            MarginNoteEntity.recent.filter { identifiers.contains($0.id) }
        }
    }
}

/// The schema's folder parameter needs a type, and a folder needs an account. Spoken Margins has neither, so there are
/// none to find.
@available(iOS 27.0, *)
@AppEntity(schema: .notes.folder)
struct MarginNoteFolderEntity {
    static let defaultQuery = MarginNoteFolderQuery()

    let id: String
    var name: String
    var parentFolder: MarginNoteFolderEntity?
    var account: MarginNoteAccountEntity?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    /// The build refuses the create-note schema unless its folder can be looked up by name.
    struct MarginNoteFolderQuery: EntityStringQuery {
        func entities(for identifiers: [MarginNoteFolderEntity.ID]) async throws -> [MarginNoteFolderEntity] { [] }
        func entities(matching string: String) async throws -> [MarginNoteFolderEntity] { [] }
    }
}

@available(iOS 27.0, *)
@AppEntity(schema: .notes.account)
struct MarginNoteAccountEntity {
    static let defaultQuery = MarginNoteAccountQuery()

    let id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    struct MarginNoteAccountQuery: EntityQuery {
        func entities(for identifiers: [MarginNoteAccountEntity.ID]) async throws -> [MarginNoteAccountEntity] { [] }
    }
}
#endif
