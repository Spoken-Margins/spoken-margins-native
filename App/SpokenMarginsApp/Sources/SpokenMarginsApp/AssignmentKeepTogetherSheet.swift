import SwiftUI
import SessionKit

/// "Keep these together?" (#6007): two or more documents picked at once, from the Library's Files pick or first run's
/// "Your file", become one collection named for the assignment, with the assignment first, or stay apart as before.
/// The guess (`AssignmentPick`) reads only file names; the listener changes the name and the tick here.
@MainActor
final class AssignmentKeepTogetherState: ObservableObject {
    static let shared = AssignmentKeepTogetherState()

    struct File: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        /// "PDF", "Word" or "Text".
        let kind: String
    }

    struct Request: Identifiable {
        let id = UUID()
        var files: [File]
        /// The first file as picked: what "Add them separately" and a swipe down play in first run.
        var firstPicked: String
        var assignmentID: String?
        var name: String
        /// First run plays what the listener keeps; the Library's pick plays nothing, as before (#6007).
        var play: (@MainActor (String) -> Void)?
    }

    @Published var request: Request?
    /// What runs once the sheet is fully gone (#6007): playing may raise the Terms sheet, which can't show while this
    /// one is still closing (`FirstRunPickScreen` defers its play to `onDismiss` the same way). Nil after a swipe down.
    var afterDismiss: (@MainActor () -> Void)?
    /// The request on screen, kept for `sheetDismissed` after the binding has cleared it.
    private var shown: Request?

    /// The sheet is gone: run what was chosen, or, after a swipe down, what "Add them separately" does.
    func sheetDismissed() {
        let run = afterDismiss
        let was = shown
        afterDismiss = nil
        shown = nil
        if run == nil { FirstRunPathStore().essayFilesSeparated() } // a swipe down is "Add them separately"
        if let run { run() } else if let play = was?.play, let first = was?.firstPicked { play(first) }
    }

    private func present(_ next: Request) async {
        // The pick's own sheet (Add, or first run's document sheet) closed as the import started; wait until it is gone,
        // or the root can't present. A ceiling, not a clock: most picks find nothing on screen at once.
        for _ in 0..<40 where ShareFilePresenter.rootHasPresentation() {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        shown = next
        request = next
    }

    /// Offers the sheet when a pick saved two or more documents. `urls` are the picked files in order, used for their
    /// kind and name when they line up with `itemIds`. Otherwise `separately` runs, as if the listener said so.
    func offer(itemIds: [String], urls: [URL], model: Gate1AppModel, play: (@MainActor (String) -> Void)? = nil) {
        guard itemIds.count >= 2, let store = model.store else {
            FirstRunPathStore().essayFilesSeparated() // only one saved: no page, so today's question comes instead
            if let first = itemIds.first { play?(first) }
            return
        }
        let names = itemIds.count == urls.count ? urls.map(\.lastPathComponent) : nil
        Task { @MainActor in
            // The items are read off the main thread; the sheet is built back here.
            let files: [File] = await Task.detached(priority: .userInitiated) {
                itemIds.enumerated().compactMap { index, id -> File? in
                    guard let item = try? store.loadItem(id: id) else { return nil }
                    let ext = names.map { ($0[index] as NSString).pathExtension.lowercased() } ?? ""
                    let kind = item.mediaType == "pdf" || ext == "pdf" ? "PDF" : ["docx", "doc"].contains(ext) ? "Word" : "Text"
                    return File(id: id, title: EssayPageTitles.title(item), kind: kind)
                }
            }.value
            guard files.count >= 2 else {
                FirstRunPathStore().essayFilesSeparated()
                if let first = files.first?.id ?? itemIds.first { play?(first) }
                return
            }
            let guessTitles = files.count == names?.count ? names ?? files.map(\.title) : files.map(\.title)
            let index = AssignmentPick.assignmentIndex(titles: guessTitles)
            await present(Request(
                files: AssignmentPick.ordered(files, assignmentIndex: index),
                firstPicked: files[0].id,
                assignmentID: index.map { files[$0].id },
                name: AssignmentPick.suggestedName(titles: guessTitles, assignmentIndex: index),
                play: play))
        }
    }
}

enum EssayPageTitles {
    static func title(_ item: Item) -> String {
        let trimmed = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }
}

struct AssignmentKeepTogetherSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let request: AssignmentKeepTogetherState.Request

    @State private var name = ""
    @State private var assignmentID: String?
    @State private var problem: String?
    @State private var isSaving = false
    @State private var shown = false
    /// Following's collection names, which a new collection may not take either (#4343).
    @State private var followingNames: [String] = []
    @FocusState private var nameFocused: Bool

    /// Checked as the name is typed, so the line shows and the button waits until the name changes (Design).
    private var nameTaken: Bool {
        ItemCollectionEditing.isNameTaken(name, in: model.libraryCollections.collections, otherNames: followingNames)
    }

    private var files: [AssignmentKeepTogetherState.File] {
        // The ticked file leads, as it will in the collection.
        guard let assignmentID, let index = request.files.firstIndex(where: { $0.id == assignmentID }) else { return request.files }
        return AssignmentPick.ordered(request.files, assignmentIndex: index)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                FannedPages(kinds: Array(request.files.prefix(2).map(\.kind)))
                    .frame(height: 132)
                    .opacity(shown || reduceMotion ? 1 : 0)
                    .offset(y: shown || reduceMotion ? 0 : 8)
                    .accessibilityHidden(true)
                Text("Keep these together?")
                    .font(.system(.title3, design: .serif).weight(.bold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                nameField
                VStack(alignment: .leading, spacing: 6) {
                    Text("Which one is the assignment?")
                        .font(.footnote)
                        .textCase(.uppercase)
                        .foregroundStyle(AppColors.secondaryText)
                        .padding(.horizontal, 4)
                    VStack(spacing: 0) {
                        ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                            if index > 0 { Divider().padding(.leading, 52) }
                            fileRow(file)
                        }
                    }
                    .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                Button(action: keep) {
                    Label(request.play == nil ? "Keep together" : "Keep together and play",
                          systemImage: request.play == nil ? "square.stack" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isSaving || nameTaken || ItemCollectionEditing.normalizedName(name) == nil)
                .accessibilityIdentifier("keepTogether.keep")
                Button(action: separately) {
                    Text("Add them separately")
                        .font(.headline.weight(.regular))
                        .foregroundStyle(AppColors.evergreen)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("keepTogether.separately")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
        }
        .background(AppColors.bone)
        .presentationDetents([.large])
        .interactiveDismissDisabled(isSaving)
        .onAppear {
            name = request.name
            assignmentID = request.assignmentID
            withMotion(.easeOut(duration: 0.45)) { shown = true }
        }
        .accessibilityIdentifier("keepTogether.sheet")
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                // At the accessibility sizes the name wraps: one line showed "Essay 2 pr…" (#6899).
                AppTextField("Name", text: $name, axis: dynamicTypeSize.isAccessibilitySize ? .vertical : nil)
                    .font(.body)
                    .focused($nameFocused)
                    .submitLabel(dynamicTypeSize.isAccessibilitySize ? .done : .return)
                    .onChange(of: name) { _, typed in
                        problem = nil
                        // A wrapping field takes Return as a new line. A name has none: Return still closes the keyboard.
                        if typed.contains(where: \.isNewline) {
                            name = typed.split(whereSeparator: \.isNewline).joined(separator: " ")
                            nameFocused = false
                        }
                    }
                    .onChange(of: nameTaken) { _, taken in if taken { announceToVoiceOver("That name is taken") } }
                    .task { followingNames = await model.followingCollectionNames() }
                    .accessibilityLabel("Name of the collection")
                    .accessibilityIdentifier("keepTogether.name")
                Image(systemName: "pencil")
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .background(AppColors.inputBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppColors.border, lineWidth: 0.75))
            if let problem = nameTaken ? "That name is taken" : problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .padding(.horizontal, 4)
                    .accessibilityIdentifier("keepTogether.problem")
            }
        }
    }

    private func fileRow(_ file: AssignmentKeepTogetherState.File) -> some View {
        let isAssignment = file.id == assignmentID
        return Button {
            assignmentID = isAssignment ? nil : file.id
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .strokeBorder(isAssignment ? AppColors.evergreen : AppColors.border, lineWidth: 1.5)
                        .background(Circle().fill(isAssignment ? AppColors.evergreen : Color.clear))
                    if isAssignment {
                        // Fixed, to fit the 24 pt circle: a text style grew the check past it at large sizes, and the
                        // circle with it, onto the file's name (#6886).
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(AppColors.onEvergreen)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.title)
                        .font(.headline)
                        .foregroundStyle(AppColors.text)
                        .multilineTextAlignment(.leading)
                    Text(file.kind)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(file.title), \(file.kind)\(isAssignment ? ", assignment" : "")")
        .accessibilityAddTraits(isAssignment ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(isAssignment ? "Double tap to mark no assignment" : "Double tap to make this the assignment")
    }

    private func keep() {
        guard let store = model.store else { return }
        isSaving = true
        let ordered = files
        let chosen = assignmentID
        Task {
            let made = await model.createLibraryCollection(named: name, itemIDs: ordered.map(\.id), store: store)
            isSaving = false
            switch made.outcome {
            case .saved:
                if let collection = made.collection, let chosen {
                    _ = await model.libraryCollections.setAssignment(chosen, inCollection: collection.id, store: store)
                }
                if let collection = made.collection, FirstRunPathStore().owedPath == .essay {
                    FirstRunPathStore().essayCollectionId = collection.id
                    FirstRunPathStore().essayItemIds = ordered.map(\.id)
                }
                model.collectionsChanged()
                model.reportConfirmation("Kept together as “\(ItemCollectionEditing.normalizedName(name) ?? name)”.")
                let play = request.play
                let state = AssignmentKeepTogetherState.shared
                state.afterDismiss = {
                    guard let play, let first = ordered.first else { return }
                    PlayQueueController.update(model) { $0.playNext(contentsOf: Array(ordered.dropFirst().map(\.id))) }
                    play(first.id)
                }
                state.request = nil
            case .nameTaken:
                problem = "That name is taken"
                announceToVoiceOver("That name is taken")
            case .needsName:
                problem = "Give it a name"
            case .failed(let error):
                problem = "Couldn't keep them together. They're each in your Library."
                model.reportFailure(error, context: "Collection change failed")
            }
        }
    }

    private func separately() {
        let play = request.play
        let first = request.firstPicked
        let state = AssignmentKeepTogetherState.shared
        FirstRunPathStore().essayFilesSeparated()
        state.afterDismiss = { play?(first) }
        state.request = nil
    }
}

/// Three pages fanned out, the middle one topped in evergreen: the picture of several files becoming one thing.
private struct FannedPages: View {
    let kinds: [String]

    var body: some View {
        ZStack {
            page(tag: kinds.first).rotationEffect(.degrees(-7)).offset(x: -66, y: 10)
            page(tag: nil, top: true).offset(y: 0)
            page(tag: kinds.count > 1 ? kinds[1] : nil).rotationEffect(.degrees(7)).offset(x: 66, y: 10)
                .zIndex(-1)
        }
    }

    private func page(tag: String?, top: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(0..<5, id: \.self) { line in
                Capsule().fill(AppColors.border).frame(height: 3)
                    .frame(maxWidth: line == 4 ? 50 : .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
            if let tag {
                Text(tag == "Word" ? "DOCX" : tag.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(AppColors.evergreen)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 3))
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 12)
        .frame(width: 86, height: 110)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 4))
        .overlay(alignment: .top) {
            if top { UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4).fill(AppColors.evergreen).frame(height: 3) }
        }
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(AppColors.border, lineWidth: 0.5))
        .shadow(radius: 5, y: 3)
    }
}

extension View {
    /// Hosts "Keep these together?" over the whole app (#6007).
    func assignmentKeepTogether(_ model: Gate1AppModel) -> some View {
        modifier(AssignmentKeepTogetherHost(model: model))
    }
}

private struct AssignmentKeepTogetherHost: ViewModifier {
    let model: Gate1AppModel
    @ObservedObject private var state = AssignmentKeepTogetherState.shared

    func body(content: Content) -> some View {
        content.trackedSheet(item: $state.request, onDismiss: { state.sheetDismissed() }) { request in
            AssignmentKeepTogetherSheet(request: request)
                .environmentObject(model)
        }
    }
}
