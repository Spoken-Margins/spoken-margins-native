import SwiftUI
import SessionKit

/// The start sheet for an outside book (#1989 Design, screens 4 and 5). A new book asks its title and author, then the
/// one question, "Where are you in it?" (a paper book: "Which page are you on?"), in one big field. Pick up shows the
/// book and prefills where the listener stopped. The button names its result: "Start at 41:20", "Start at page 40", or
/// "Start" when the field is blank, which stays unknown (#3241).
struct LiveSessionStartSheet: View {
    enum Mode: Equatable {
        case new(ElsewhereKind)
        case pickUp(OutsideBookIndex.Entry)
    }

    let mode: Mode
    let onStart: (_ title: String, _ author: String?, _ read: LiveSessionWhere) -> Void
    let onClose: () -> Void

    @State private var title = ""
    @State private var author = ""
    @State private var place = ""
    @State private var chapter = ""
    @State private var showsChapter = false
    @State private var prefilled = ""
    @FocusState private var focus: Field?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum Field { case title, place }

    private var kind: ElsewhereKind {
        switch mode {
        case let .new(kind): kind
        case let .pickUp(entry): entry.kind
        }
    }

    private var pickedUp: OutsideBookIndex.Entry? {
        if case let .pickUp(entry) = mode { return entry }
        return nil
    }

    /// The prefilled stop is still an estimate while the listener hasn't changed it.
    private var showsAbout: Bool { pickedUp?.stop?.isEstimate == true && place == prefilled && !place.isEmpty }

    private var read: LiveSessionWhere { OutsideBookField.read(kind: kind, text: place, chapterText: showsChapter ? chapter : "") }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if pickedUp == nil {
                        VStack(spacing: 10) {
                            AppTextField("Title", text: $title)
                                .textFieldStyle(.roundedBorder)
                                .focused($focus, equals: .title)
                                .accessibilityIdentifier("liveSession.book.title")
                            AppTextField("Author", text: $author)
                                .textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("liveSession.book.author")
                        }
                    }
                    placeField
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AppColors.bone)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    let typedTitle = pickedUp?.title ?? title
                    onStart(typedTitle, pickedUp == nil ? author : nil, read)
                } label: {
                    Text(OutsideBookWords.startButton(kind: kind, fieldText: place)).frame(maxWidth: .infinity, minHeight: 44)
                }
                .filledActionButton()
                .disabled(pickedUp == nil && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("liveSession.book.start")
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(AppColors.bone)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onClose) { Image(systemName: "xmark").font(.body.weight(.semibold)).minimumTapTarget() }
                        .tint(AppColors.evergreen)
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("liveSession.book.close")
                }
                // As on the other start sheet: a sheet doesn't get the Live screen's keyboard Done (#3547).
                ToolbarItemGroup(placement: .keyboard) {
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .accessibilityIdentifier("liveSession.keyboard.done")
                    Spacer()
                }
            }
        }
        .presentationDetents(pickedUp == nil ? [.large] : [.medium, .large])
        .onAppear {
            if let stop = pickedUp?.stop {
                place = stop.fieldText
            } else if kind == .audiobook && pickedUp == nil {
                place = "0:00" // a new book: a value, not a placeholder, kept as said when started unchanged (#1989 Design)
            }
            // A book picked up whose last stop is unknown starts blank: a guessed 0:00 would claim a place the app
            // doesn't have, and blank stays unknown (#3241).
            prefilled = place
            focus = pickedUp == nil ? .title : .place
        }
    }

    @ViewBuilder
    private var header: some View {
        if let entry = pickedUp {
            HStack(spacing: 14) {
                BookCoverTile(title: entry.title, kind: entry.kind)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title).font(.title3.weight(.semibold)).foregroundStyle(AppColors.text)
                    if let author = entry.author {
                        Text(author).font(.footnote).foregroundStyle(AppColors.secondaryText)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(kind == .paper ? "New paper book" : "New audiobook")
                .font(.system(.title2, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var stacksPlaceRow: Bool { dynamicTypeSize.isAccessibilitySize }

    private var placeField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(kind == .paper ? "Which page are you on?" : "Where are you in it?")
                .font(.headline)
                .foregroundStyle(AppColors.text)
            // At accessibility text sizes the row stacks: the 34 pt field keeps its line, and the tags and "+ Chapter"
            // go below it instead of wrapping or being squeezed out (#5882).
            let layout = stacksPlaceRow
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
            layout {
                AppTextField(kind == .paper ? "Page" : "0:00", text: $place)
                    .font(.system(size: 34, weight: .semibold))
                    .keyboardType(.numbersAndPunctuation)
                    .focused($focus, equals: .place)
                    .accessibilityLabel(kind == .paper ? "Page" : "Time in the book")
                    .accessibilityIdentifier("liveSession.book.place")
                if showsAbout { OutsideBookAboutTag() }
                if pickedUp?.stop != nil, place == prefilled {
                    Text("where you stopped").font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
                if !stacksPlaceRow { Spacer(minLength: 0) }
                if kind == .audiobook && !showsChapter {
                    Button { showsChapter = true } label: {
                        // At least 44 pt to tap, even at the smallest text size, around the unchanged text, so the row keeps its
                        // default-size look (#5882).
                        Text("+ Chapter").expandedHitArea(horizontal: 8, vertical: 14)
                    }
                    .font(.subheadline.weight(.semibold))
                    .tint(AppColors.evergreen)
                    .accessibilityIdentifier("liveSession.book.addChapter")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if showsChapter {
                LiveSessionPlaceField(prompt: "Chapter", defaultUnit: .chapter, text: $chapter)
            }
        }
    }
}

/// The End sheet for an audiobook or paper book (#1989 Design, screen 6): "Where did you stop?" with the estimate
/// prefilled and tagged "about". Unchanged, End stores it as an estimate, never as said; typed, it reads "End at
/// 1:31:40" and is kept as said. A session that has no book yet (started on the Watch or from Siri) chooses one here.
struct LiveSessionBookEndSheet: View {
    enum BookChoice: Equatable {
        /// The session already has its book.
        case keep
        case existing(OutsideBookIndex.Entry)
        case new(title: String)
        /// Today's save as its own item.
        case notABook
    }

    let session: LiveSession
    let pickUp: [OutsideBookIndex.Entry]
    let onEnd: (_ when: LiveSessionEnd.When, _ read: LiveSessionWhere, _ isEstimate: Bool, _ book: BookChoice) -> Void
    let onStillGoing: () -> Void
    let onClose: () -> Void

    @State private var place = ""
    @State private var prefilled = ""
    @State private var whenIndex = 0
    @State private var clockTime = Date()
    @State private var openedAt = Date()
    @State private var book: BookChoice = .keep
    @State private var asksNewBook = false
    @State private var newBookTitle = ""
    @FocusState private var focused: Bool

    private var choices: [LiveSessionEnd.When] { LiveSessionEnd.quickChoices(startedAt: session.startedAt, tappedAt: openedAt) }

    private var when: LiveSessionEnd.When {
        guard whenIndex < choices.count else {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: clockTime)
            return .clockTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        }
        return choices[whenIndex]
    }

    private var isEstimate: Bool { !place.isEmpty && place == prefilled }

    /// What the Book menu shows as chosen; nil until the listener picks.
    private var chosenBook: String? {
        switch book {
        case .keep: nil
        case let .existing(entry): entry.title
        case let .new(title): title
        case .notABook: OutsideBookMenuWords.notABook
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.kind == .paper ? "Which page are you on?" : "Where did you stop?")
                            .font(.system(.title2, design: .serif).weight(.bold))
                            .foregroundStyle(AppColors.text)
                            .accessibilityAddTraits(.isHeader)
                        Text([session.title.isEmpty ? nil : session.title, MarginCountText.count(session.margins.count)].compactMap { $0 }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(AppColors.secondaryText)
                    }
                    ForEach(Array(LiveSessionPlaceMap.conflicts(in: session).enumerated()), id: \.offset) { _, conflict in
                        Text(conflict.description()).font(.footnote).foregroundStyle(AppColors.secondaryText)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        AppTextField(session.kind == .paper ? "Page" : "1:23:10", text: $place)
                            .font(.system(size: 34, weight: .semibold))
                            .keyboardType(.numbersAndPunctuation)
                            .focused($focused)
                            .accessibilityLabel(session.kind == .paper ? "Page" : "Time in the book")
                            .accessibilityIdentifier("liveSession.book.endPlace")
                        if isEstimate { OutsideBookAboutTag() }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    row("Stopped") {
                        Picker("Stopped", selection: $whenIndex) {
                            ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in Text(choice.label).tag(index) }
                            Text("At a time…").tag(choices.count)
                        }
                        .pickerStyle(.menu)
                        .tint(AppColors.evergreen)
                    }
                    if whenIndex >= choices.count {
                        DatePicker("Time", selection: $clockTime, displayedComponents: .hourAndMinute)
                    }
                    if session.bookItemId == nil {
                        row("Book") {
                            Menu {
                                ForEach(pickUp) { entry in Button(entry.title) { book = .existing(entry) } }
                                Button("New Book…") { asksNewBook = true }
                                Button(OutsideBookMenuWords.notABook) { book = .notABook }
                            } label: {
                                Text(OutsideBookMenuWords.visibleLabel(chosen: chosenBook)).foregroundStyle(AppColors.evergreen)
                            }
                            // VoiceOver hears "Book" and the choice, never the "⌄" (#5882).
                            .accessibilityLabel(OutsideBookMenuWords.accessibilityLabel)
                            .accessibilityValue(OutsideBookMenuWords.accessibilityValue(chosen: chosenBook))
                            .accessibilityIdentifier("liveSession.book.choose")
                        }
                    }
                }
                .padding(20)
            }
            .background(AppColors.bone)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 6) {
                    Button {
                        let read = OutsideBookField.read(kind: session.kind, text: place)
                        onEnd(when, read, isEstimate, session.bookItemId == nil && book == .keep ? .notABook : book)
                    } label: {
                        Text(OutsideBookWords.endButton(kind: session.kind, fieldText: place, isEstimate: isEstimate))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .filledActionButton()
                    .accessibilityIdentifier("liveSession.confirmEnd")
                    Button(action: onStillGoing) {
                        Text("Still going · remind me in 15 min").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }
                    .tint(AppColors.evergreen)
                    .accessibilityIdentifier("liveSession.stillGoing")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(AppColors.bone)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onClose) { Image(systemName: "xmark").font(.body.weight(.semibold)).minimumTapTarget() }
                        .tint(AppColors.evergreen)
                        .accessibilityLabel("Close. The session keeps running.")
                        .accessibilityIdentifier("liveSession.cancelEnd")
                }
            }
            .alert("New book", isPresented: $asksNewBook) {
                TextField("Title", text: $newBookTitle)
                Button("Add") {
                    let trimmed = newBookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { book = .new(title: trimmed) }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            openedAt = Date()
            if let estimate = OutsideBookEndEstimate.estimate(for: session, at: openedAt) {
                place = estimate.fieldText
            }
            prefilled = place
            focused = true
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            // The control carries this word as its own accessibility label, so VoiceOver doesn't say it twice (#5882).
            Text(label).font(.body).foregroundStyle(AppColors.text).accessibilityHidden(true)
            Spacer(minLength: 8)
            content()
        }
        .frame(minHeight: 44)
    }
}
