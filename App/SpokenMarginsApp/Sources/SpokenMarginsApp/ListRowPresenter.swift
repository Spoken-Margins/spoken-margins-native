import SwiftUI
import UniformTypeIdentifiers

/// What a `List` or `Form` row opens, presented by its screen from outside the list (#5615).
///
/// A presentation attached to a view inside a row goes when the list re-hosts that row and comes back as a new screen:
/// the listener sees it flash or bounce and loses what was open on it, and a file picker or a question closes under
/// their finger. It reached the owner's phone as #4091 (twice, the Live row's cover) and #5610 (Settings' "Where your
/// Margins go" sheet). A row that disappears while its presentation is open (Following's change card once the last
/// change is reviewed) takes the presentation with it the same way.
///
/// So a row only asks: it reads this presenter from the environment and calls `pickFolder`, `pickFiles`, `confirm`,
/// `alert` or `present`. The screen applies `.listRowPresenterHost()` to the `List`/`Form` itself, never inside it,
/// and the host presents from there. `scripts/tests/test_list_row_presentations.py` fails on a
/// sheet, cover, file picker, confirmation or alert attached inside a row.
///
/// What the row hands over is a closure, so it calls objects (the model, a coordinator) or `@Binding`s, never a row's
/// own `@State` it needs afterwards: a row that went away has no state to write to.
@MainActor
final class ListRowPresenter: ObservableObject {
    struct FilePick {
        let types: [UTType]
        let allowsMultiple: Bool
        let finish: @MainActor (Result<[URL], Error>) -> Void
    }

    struct Choice: Identifiable {
        let id: Int
        let title: String
        let role: ButtonRole?
        let perform: @MainActor () -> Void
    }

    struct Question: Identifiable {
        enum Style { case confirmation, alert }
        let id = UUID()
        let style: Style
        let title: String
        let message: String?
        let choices: [Choice]
    }

    struct Sheet: Identifiable {
        let id: String
        let fileID: String
        let line: Int
        let onDismiss: (@MainActor () -> Void)?
        let content: @MainActor () -> AnyView
    }

    @Published var isPickingFiles = false
    /// The open file picker's request. Kept until the picker reports, which may come after `isPickingFiles` is false.
    private(set) var filePick: FilePick?
    @Published var question: Question?
    @Published var sheet: Sheet?
    /// The last sheet asked for, kept for its `onDismiss` after `sheet` is nil again.
    private var presentedSheet: Sheet?

    func pickFiles(
        _ types: [UTType], allowsMultiple: Bool = false, finish: @escaping @MainActor (Result<[URL], Error>) -> Void
    ) {
        filePick = FilePick(types: types, allowsMultiple: allowsMultiple, finish: finish)
        isPickingFiles = true
    }

    /// One folder, as `.fileImporter(allowedContentTypes: [.folder])` gives it.
    func pickFolder(finish: @escaping @MainActor (Result<URL, Error>) -> Void) {
        pickFiles([.folder]) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                finish(.success(url))
            case .failure(let error):
                finish(.failure(error))
            }
        }
    }

    /// A confirmation dialog with its title shown, and a Cancel the system adds.
    func confirm(_ title: String, message: String? = nil, choices: [(String, ButtonRole?, @MainActor () -> Void)]) {
        question = Question(style: .confirmation, title: title, message: message, choices: Self.choices(choices))
    }

    /// An alert. With no choices it has one OK.
    func alert(_ title: String, message: String? = nil, choices: [(String, ButtonRole?, @MainActor () -> Void)] = []) {
        let ok: [(String, ButtonRole?, @MainActor () -> Void)] = [("OK", .cancel, {})]
        question = Question(style: .alert, title: title, message: message, choices: Self.choices(choices.isEmpty ? ok : choices))
    }

    /// A sheet named by the asking line, as `trackedSheet` names its own (`PresentationLedger.place`).
    func present<Content: View>(
        id: String, onDismiss: (@MainActor () -> Void)? = nil, fileID: String = #fileID, line: Int = #line,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        let asked = Sheet(id: id, fileID: fileID, line: line, onDismiss: onDismiss, content: { AnyView(content()) })
        presentedSheet = asked
        sheet = asked
    }

    /// The sheet closed: run the asking row's `onDismiss` once. It may ask for the next sheet (Following's Review).
    func sheetDismissed() {
        let closed = presentedSheet
        presentedSheet = nil
        closed?.onDismiss?()
    }

    /// The picker reported: hand the result to the row's closure once.
    func finishFilePick(_ result: Result<[URL], Error>) {
        let pick = filePick
        filePick = nil
        pick?.finish(result)
    }

    private static func choices(_ list: [(String, ButtonRole?, @MainActor () -> Void)]) -> [Choice] {
        list.enumerated().map { Choice(id: $0.offset, title: $0.element.0, role: $0.element.1, perform: $0.element.2) }
    }
}

private struct ListRowPresenterKey: EnvironmentKey {
    static let defaultValue: ListRowPresenter? = nil
}

extension EnvironmentValues {
    /// The presenter of the screen around this row; nil outside a screen with `.listRowPresenterHost()`, where a row's ask
    /// does nothing (a test that mounts a bare row). The scan holds every screen whose rows ask to a host.
    var listRowPresenter: ListRowPresenter? {
        get { self[ListRowPresenterKey.self] }
        set { self[ListRowPresenterKey.self] = newValue }
    }
}

extension View {
    /// Presents what this screen's rows ask for. Apply it outside the `List`/`Form`, on the list itself.
    ///
    /// Its file picker is the only `.fileImporter` the screen may have: SwiftUI runs only one of several chained
    /// importers (Apple forums 781186), so a screen that picks files itself asks its own presenter, through the form
    /// below that takes one. The scan holds a hosting screen to that.
    func listRowPresenterHost() -> some View {
        modifier(OwnedListRowPresenterHost())
    }

    /// The same, with a presenter the screen holds, for a screen that also asks it directly.
    func listRowPresenterHost(_ presenter: ListRowPresenter) -> some View {
        modifier(ListRowPresenterHost(presenter: presenter))
    }
}

private struct OwnedListRowPresenterHost: ViewModifier {
    @StateObject private var presenter = ListRowPresenter()

    func body(content: Content) -> some View {
        content.modifier(ListRowPresenterHost(presenter: presenter))
    }
}

private struct ListRowPresenterHost: ViewModifier {
    @ObservedObject var presenter: ListRowPresenter

    func body(content: Content) -> some View {
        let question = presenter.question
        let sheet = presenter.sheet
        return content
            .environment(\.listRowPresenter, presenter)
            .fileImporter(
                isPresented: $presenter.isPickingFiles,
                allowedContentTypes: presenter.filePick?.types ?? [.item],
                allowsMultipleSelection: presenter.filePick?.allowsMultiple ?? false
            ) { result in
                presenter.finishFilePick(result)
            }
            .confirmationDialog(
                question?.title ?? "",
                isPresented: isAsking(.confirmation),
                titleVisibility: .visible,
                presenting: question
            ) { asked in
                choiceButtons(asked)
            } message: { asked in
                if let message = asked.message { Text(message) }
            }
            .alert(
                question?.title ?? "",
                isPresented: isAsking(.alert),
                presenting: question
            ) { asked in
                choiceButtons(asked)
            } message: { asked in
                if let message = asked.message { Text(message) }
            }
            .trackedSheet(
                item: $presenter.sheet,
                onDismiss: { presenter.sheetDismissed() },
                fileID: sheet?.fileID ?? #fileID,
                line: sheet?.line ?? #line
            ) { shown in
                shown.content()
            }
    }

    private func isAsking(_ style: ListRowPresenter.Question.Style) -> Binding<Bool> {
        Binding(
            get: { presenter.question?.style == style },
            set: { if !$0, presenter.question?.style == style { presenter.question = nil } }
        )
    }

    @ViewBuilder
    private func choiceButtons(_ asked: ListRowPresenter.Question) -> some View {
        ForEach(asked.choices) { choice in
            Button(choice.title, role: choice.role) { choice.perform() }
        }
    }
}
