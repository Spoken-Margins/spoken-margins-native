import SwiftUI
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

/// One of Your AI's four jobs (#5474 New shows; #5604 Crash course, For a friend, Tidy my shows; Design 2026-12-03): two
/// or three tap questions, then the brief the listener copies into their own AI, and on the same screen the Paste that
/// brings the AI's reply back. Which arrival shows depends on what the reply made, not on the job: a reply that names a
/// collection opens its follow preview, pushed in this sheet; one that filled a Library collection shows "In your
/// Library" with Play All; loose items show the neutral result box.
///
/// The words, choices and rules are `AIBriefJob` and `AIBriefAnswers` in SessionKit; the prompt is
/// `AssistantSetupPrompt.make(job:)`; a paste goes through the same `pasteAIReply(_:surface: .yourAI)` path as Your AI's
/// Paste row. The answers and the step are kept as one string in scene storage, so the sheet comes back on the Paste
/// step after the listener's AI app and a suspend. Spoken Margins runs no AI here and sends nothing to one.
struct AIBriefFlow: View {
    let model: Gate1AppModel
    /// The tile the listener tapped. A stored flow for another job starts this one fresh.
    let tile: AIBriefJob.Tile
    /// Play All hands its collection here and closes the sheet; the screen that presented the sheet plays it once the
    /// sheet has gone (#6361). Playing starts the player, which takes the tabs and this sheet's presenter away: a play
    /// started from inside the sheet left it orphaned over Now Playing, blank and deaf to Cancel, for about 40 seconds.
    let playAfterClose: (AIBriefCollectionPlay) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @SceneStorage("aiBriefFlowV1") private var stored = ""
    @State private var answers = AIBriefAnswers()
    @State private var didRestore = false
    @State private var paste = PasteState.idle
    @State private var preview: OPMLImportModel?
    @State private var copiedAgain = false
    @State private var isPreparingShare = false
    @State private var sharedWithoutSignals = false
    /// What the what-I've-heard file holds, for the Crash course brief's heard row (#5872); nil until read.
    @State private var heard: ListeningReviewSummary?
    /// The Rules sheet's switch: the listener's Margins' words go in the file only when on (off by default).
    @AppStorage(AIRulesState.includeMarginWordsKey) private var includeMarginWords = false
    /// Tidy's brief draws four of the listener's own show covers, from the artwork Following already keeps.
    @State private var artwork = FollowingArtworkCache()
    /// The notes a listener wrote on the Your AI screen before #5604 prefill the Crash course topic once (Default taken 10).
    @AppStorage(AssistantSetupPrompt.notesDefaultsKey) private var oldNotes = ""
    @AppStorage("aiBriefOldNotesUsedV1") private var oldNotesUsed = false
    @FocusState private var topicFocused: Bool

    /// What the brief's Paste shows.
    private enum PasteState: Equatable {
        case idle
        case reading
        /// Nothing was added; the message says why, in the ochre box.
        case refused(String)
        /// A reply with no collection arrived as it would through Your AI's Paste row; the box says how it went.
        case arrived(String)
        /// The reply filled the Library collection with this ID: "In your Library" with Play All (#5604).
        case inLibrary(String)
    }

    var body: some View {
        NavigationStack {
            content
                .background(AppColors.bone.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .navigationDestination(isPresented: Binding(
                    get: { preview != nil },
                    set: { if !$0 { preview = nil } }
                )) {
                    if let preview {
                        OPMLImportScreen(importer: preview, onDone: { finish() })
                            .id(ObjectIdentifier(preview))
                    }
                }
        }
        .onAppear {
            guard !didRestore else { return }
            didRestore = true
            let restored = AIBriefAnswers(stored: stored)
            answers = restored.tile == tile && !stored.isEmpty ? restored : AIBriefAnswers(tile: tile)
            if answers.tile == .crashCourse,
               let topic = AIBriefAnswers.courseTopicFromOldNotes(oldNotes, alreadyUsed: oldNotesUsed, currentTopic: answers.courseTopic) {
                answers.courseTopic = topic
                oldNotesUsed = true
            }
        }
        .onChange(of: answers) { _, newValue in stored = newValue.stored }
        .background {
            // Only this sheet's own read moves it: Your AI's Paste row shares the surface, and it is under this sheet.
            LinkListPhaseWatcher(arrival: model.linkListArrival, surface: .yourAI) { phase in
                guard paste == .reading else { return }
                switch phase {
                case .added:
                    if let key = model.linkListArrival.read?.aiListKey, let importer = model.makeAIFollowListImport(key: key) {
                        paste = .idle
                        importer.onShowCollection = { listID in
                            finish()
                            model.showFollowingCollection(listID)
                        }
                        preview = importer
                    } else if let collectionID = model.linkListArrival.read?.collectionID,
                              model.libraryCollectionRows.contains(where: { $0.collectionID == collectionID }) {
                        paste = .inLibrary(collectionID)
                        AccessibilityNotification.Announcement(AIBriefJob.arrivedTitle).post()
                    } else {
                        paste = .arrived(LinkListArrivalRecord.resultLine(LinkListArrivalRecord.load()) ?? "Added.")
                    }
                case .refused(let message):
                    paste = .refused(Self.refusal(message))
                case .idle:
                    paste = .idle
                case .reading:
                    break
                }
            }
        }
    }

    /// Chat text with no block reads as the chat, not the collection yet; every other refusal keeps today's words.
    static func refusal(_ message: String) -> String {
        message == YourAIWords.notAList ? AIBriefJob.chatNotCollection : message
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if answers.hasBack, !isInLibrary {
                Button {
                    paste = .idle
                    answers.goBack()
                } label: {
                    if dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "chevron.backward")
                    } else {
                        Label(AIBriefJob.back, systemImage: "chevron.backward").labelStyle(.titleAndIcon)
                    }
                }
                .accessibilityLabel(AIBriefJob.back)
                .accessibilityIdentifier("aiBrief.back")
            }
        }
        ToolbarItem(placement: .principal) {
            if let number = answers.questionNumber {
                ProgressDots(current: number, total: answers.questions.count)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if answers.tile == .crashCourse, answers.step == .brief, !isInLibrary {
                Menu {
                    Button(AIBriefJob.copyBriefOnly, systemImage: "doc.on.doc") { copyBriefOnly() }
                        .accessibilityIdentifier("aiBrief.copy")
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(AIBriefJob.moreActions)
                .accessibilityIdentifier("aiBrief.more")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if isInLibrary {
                Button(AIBriefJob.done) { finish() }
                    .accessibilityIdentifier("aiBrief.libraryDone")
            } else {
                Button(AIBriefJob.cancel) { finish() }
                    // While a reply is read the sheet stays, so its arrival is never left unsaid (no banner shows for it).
                    .disabled(paste == .reading)
                    .accessibilityIdentifier("aiBrief.cancel")
            }
        }
    }

    /// The Crash course's ⋯ › Copy Brief Only: the brief without the listening file (#5872).
    private func copyBriefOnly() {
        copyBrief()
        answers.shared = false
        answers.step = .paste
        AccessibilityNotification.Announcement(AIBriefJob.copiedAnnouncement).post()
    }

    /// Cancel, Done and the collection row: the answers are dropped and the sheet closes.
    private func finish() {
        stored = ""
        dismiss()
    }

    // MARK: Steps

    private var isInLibrary: Bool {
        if case .inLibrary = paste { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        if case .inLibrary(let collectionID) = paste {
            libraryPage(collectionID)
        } else if answers.step == .brief || answers.step == .paste {
            briefPage
        } else {
            questionPage
        }
    }

    private var questionPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(questionTitle)
                    .font(.system(.title, design: .serif).weight(.bold))
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                questionBody
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 24)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            primaryButton(AIBriefJob.next, symbol: nil, id: "aiBrief.next", isEnabled: answers.canAdvance) {
                answers.advance()
            }
        }
    }

    private var questionTitle: String {
        switch answers.step {
        case .topic: AIBriefJob.topicQuestion
        case .kinds: AIBriefJob.kindsQuestion
        case .count: AIBriefJob.countQuestion
        case .courseTopic: AIBriefJob.courseTopicQuestion
        case .level: AIBriefJob.levelQuestion
        case .pace: AIBriefJob.paceQuestion
        case .friendName: AIBriefJob.friendNameQuestion
        case .interests: AIBriefJob.interestsQuestion
        case .friendTime: AIBriefJob.friendTimeQuestion
        case .theme: AIBriefJob.themeQuestion
        case .tidyCount: AIBriefJob.tidyCountQuestion
        case .brief, .paste: ""
        }
    }

    @ViewBuilder
    private var questionBody: some View {
        switch answers.step {
        case .topic:
            textQuestion(AIBriefJob.topicPlaceholder, text: $answers.topic, limit: AIBriefAnswers.limitedTopic,
                         examples: AIBriefJob.topicExamples, id: "aiBrief.topic")
        case .kinds: kindsQuestion
        case .count:
            sizeQuestion($answers.size)
        case .courseTopic:
            VStack(alignment: .leading, spacing: 12) {
                textQuestion(AIBriefJob.courseTopicPlaceholder, text: $answers.courseTopic, limit: AIBriefAnswers.limitedQuestion,
                             examples: AIBriefJob.courseTopicExamples, id: "aiBrief.courseTopic")
                // A syllabus goes to the AI, not here (#5872): the prompt asks it to build the course from one.
                Text(AIBriefJob.courseTopicSyllabusHint)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityIdentifier("aiBrief.syllabusHint")
            }
        case .level:
            choices(AIBriefJob.Level.allCases, selection: answers.level, id: "aiBrief.level") { answers.level = $0 }
        case .pace:
            choices(AIBriefJob.Pace.allCases, selection: answers.pace, id: "aiBrief.pace") { answers.pace = $0 }
        case .friendName:
            textQuestion(AIBriefJob.friendNamePlaceholder, text: $answers.friendName, limit: AIBriefAnswers.limitedFriendName,
                         examples: [], id: "aiBrief.friendName")
        case .interests:
            textQuestion(AIBriefJob.interestsPlaceholder, text: $answers.interests, limit: AIBriefAnswers.limitedQuestion,
                         examples: AIBriefJob.interestsExamples, id: "aiBrief.interests")
        case .friendTime:
            choices(AIBriefJob.FriendTime.allCases, selection: answers.friendTime, id: "aiBrief.friendTime") { answers.friendTime = $0 }
        case .theme:
            textQuestion(AIBriefJob.themePlaceholder, text: $answers.theme, limit: AIBriefAnswers.limitedTopic,
                         examples: AIBriefJob.themeExamples, id: "aiBrief.theme")
        case .tidyCount:
            sizeQuestion($answers.tidySize)
        case .brief, .paste:
            EmptyView()
        }
    }

    /// A typed answer with example chips under it. A chip fills the field; the field keeps its limit.
    private func textQuestion(
        _ placeholder: String, text: Binding<String>, limit: @escaping (String) -> String, examples: [String], id: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            AppTextField(placeholder, text: Binding(
                get: { text.wrappedValue },
                set: { text.wrappedValue = limit($0) }
            ))
            .focused($topicFocused)
            .submitLabel(.next)
            .onSubmit { answers.advance() }
            .padding(12)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppColors.border, lineWidth: 1))
            .accessibilityLabel(questionTitle)
            .accessibilityIdentifier(id)
            ChipFlow(spacing: 8) {
                ForEach(examples, id: \.self) { example in
                    let isPicked = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) == example
                    Button {
                        text.wrappedValue = example
                    } label: {
                        Text(example)
                            .font(.subheadline)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .foregroundStyle(isPicked ? AppColors.onEvergreen : AppColors.text)
                            .background(isPicked ? AppColors.evergreen : AppColors.panel, in: Capsule())
                            .overlay(Capsule().stroke(isPicked ? AppColors.evergreen : AppColors.border, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isPicked ? .isSelected : [])
                    .accessibilityIdentifier("aiBrief.example.\(example)")
                }
            }
        }
    }

    private var kindsQuestion: some View {
        VStack(spacing: 10) {
            ForEach(AIBriefJob.Kind.allCases, id: \.self) { kind in
                choiceRow(kind.title, detail: kind.detail, isOn: answers.kinds.contains(kind), round: false,
                          id: "aiBrief.kind.\(kind.rawValue)") {
                    answers.toggle(kind)
                }
            }
        }
    }

    private func sizeQuestion(_ size: Binding<AIBriefJob.Size>) -> some View {
        VStack(spacing: 10) {
            ForEach(AIBriefJob.Size.allCases, id: \.self) { option in
                choiceRow(option.title, detail: option.detail, isOn: size.wrappedValue == option, round: true,
                          id: "aiBrief.size.\(option.rawValue)") {
                    size.wrappedValue = option
                }
            }
        }
    }

    /// One answer from a list (round checks).
    private func choices<Choice: AIBriefChoice>(_ all: [Choice], selection: Choice?, id: String, pick: @escaping (Choice) -> Void) -> some View {
        VStack(spacing: 10) {
            ForEach(all, id: \.self) { choice in
                choiceRow(choice.title, detail: choice.detail, isOn: selection == choice, round: true,
                          id: "\(id).\(choice.rawValue)") {
                    pick(choice)
                }
            }
        }
    }

    /// A choice row: radius 14, a 1 pt border; picked, a 2 pt evergreen border on soft green and a filled check (square
    /// for the kinds, round for the count). VoiceOver reads "News, What happened this week, checkbox, checked".
    private func choiceRow(_ title: String, detail: String, isOn: Bool, round: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(AppColors.text)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: checkSymbol(isOn: isOn, round: round))
                    .font(.title3)
                    .foregroundStyle(isOn ? AppColors.evergreen : AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(isOn ? AppColors.softGreen : AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isOn ? AppColors.evergreen : AppColors.border, lineWidth: isOn ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityValue(isOn ? "checked" : "unchecked")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(id)
    }

    private func checkSymbol(isOn: Bool, round: Bool) -> String {
        switch (isOn, round) {
        case (true, false): "checkmark.square.fill"
        case (false, false): "square"
        case (true, true): "checkmark.circle.fill"
        case (false, true): "circle"
        }
    }

    // MARK: Brief

    private var briefPage: some View {
        ScrollView {
            VStack(spacing: answers.tile == .crashCourse ? 18 : 44) {
                if answers.tile == .crashCourse {
                    // #5872 Design mockup 4: a title, then what goes (topic, what you've heard, Margins' words).
                    Text(AIBriefJob.crashCourseBriefTitle)
                        .font(.system(.title2, design: .serif).weight(.bold))
                        .foregroundStyle(AppColors.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("aiBrief.crashTitle")
                    heardRows
                } else {
                    VStack(spacing: 8) {
                        Text(AIBriefJob.briefEyebrow)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppColors.secondaryText)
                        briefPicture
                        Text(AIBriefJob.briefTitle(answers, date: Date()))
                            .font(.system(.largeTitle, design: .serif).weight(.bold))
                            .foregroundStyle(AppColors.text)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text(AIBriefJob.briefFootnote(answers))
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                            .multilineTextAlignment(.center)
                        if answers.tile == .tidy {
                            // The only brief that carries the listener's own data says so.
                            tidyPrivacy(TidyShows(subscriptions: model.feedSubscriptions))
                        }
                    }
                    RoundTripStrip(stage: answers.step == .paste ? (answers.shared ? .shared : .copied) : .ready,
                                   animates: answers.step == .brief && !reduceMotion)
                        .accessibilityHidden(true) // the buttons carry the meaning
                }
                pasteBox
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 32)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) { briefButtons }
    }

    /// What the Tidy brief carries, and which followed shows stay on the phone. One element for VoiceOver.
    private func tidyPrivacy(_ shows: TidyShows) -> some View {
        VStack(spacing: 4) {
            WholeTitleLabel(shows.privacyLine, systemImage: "lock")
            if let leftOut = shows.leftOutLine {
                Text(leftOut)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.footnote)
        .foregroundStyle(AppColors.secondaryText)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("aiBrief.tidyPrivacy")
    }

    /// The Crash course's what goes with the brief (#5872): what you've heard over 6 months, and one switch for your
    /// Margins' words (the Rules sheet's own, off by default).
    private var heardRows: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Label(answers.trimmedCourseTopic, systemImage: "sparkles")
                    .foregroundStyle(AppColors.text)
                Text(AIBriefJob.crashCourseTopicDetail(answers))
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("aiBrief.topic")
            Divider().padding(.leading, 14)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Label(AIBriefJob.heardTitle, systemImage: "headphones")
                    .foregroundStyle(AppColors.text)
                Spacer(minLength: 8)
                if let heard {
                    Text(AIBriefJob.heardLine(items: heard.items))
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                        .multilineTextAlignment(.trailing)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("aiBrief.heard")
            Divider().padding(.leading, 14)
            Toggle(AIBriefJob.marginWordsTitle, isOn: $includeMarginWords)
                .tint(AppColors.evergreen)
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .disabled(heard?.items == 0)
                .accessibilityIdentifier("aiBrief.includeWords")
        }
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: answers.tile) {
            guard answers.tile == .crashCourse else { return }
            heard = await model.buildListeningReview(includeMarginWords: false, purpose: .research)?.summary
        }
    }

    /// The refusal (ochre, never red) or how a reply with no collection went (neutral).
    @ViewBuilder
    private var pasteBox: some View {
        switch paste {
        case .refused(let message):
            noteBox(message, symbol: "exclamationmark.triangle", color: AppColors.ochreText, border: AppColors.ochreText, id: "aiBrief.refused")
        case .arrived(let line):
            noteBox(line, symbol: "checkmark.circle", color: AppColors.text, border: AppColors.border, id: "aiBrief.arrived")
        case .idle, .reading, .inLibrary:
            if sharedWithoutSignals {
                Text(YourAIWords.noSignalsYet)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityIdentifier("aiBrief.noSignalsYet")
            }
        }
    }

    private func noteBox(_ text: String, symbol: String, color: Color, border: Color, id: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.subheadline)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(border, lineWidth: 1.5))
            .accessibilityIdentifier(id)
    }

    /// What comes back, drawn before it exists: three numbered lines for a Library job, four of the listener's own show
    /// covers for Tidy, nothing for New shows (#5474 drew none).
    @ViewBuilder
    private var briefPicture: some View {
        switch answers.tile {
        case .crashCourse, .friend:
            VStack(alignment: .leading, spacing: 12) {
                ForEach(1...3, id: \.self) { number in
                    HStack(spacing: 8) {
                        Text("\(number)")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(AppColors.evergreen)
                        Capsule()
                            .fill(AppColors.softGreen)
                            .frame(height: 8)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
            .frame(width: 112, height: 112)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(AppColors.border, lineWidth: 0.75))
            .padding(.vertical, 6)
            .accessibilityHidden(true)
        case .tidy:
            let recent = Array(TidyShows(subscriptions: model.feedSubscriptions).listed.prefix(4))
            LazyVGrid(columns: [GridItem(.fixed(55), spacing: 2), GridItem(.fixed(55), spacing: 2)], spacing: 2) {
                ForEach(recent) { subscription in
                    ShowArtworkView(url: artwork.artworkURL(for: subscription.id), title: FollowingShowRows.displayTitle(of: subscription),
                                    size: 55, cornerRadius: 0)
                }
            }
            .frame(width: 112, height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.vertical, 6)
            .accessibilityHidden(true)
        case .newShows:
            EmptyView()
        }
    }

    private var briefButtons: some View {
        VStack(spacing: 8) {
            if case .arrived = paste {
                primaryButton(AIBriefJob.done, symbol: nil, id: "aiBrief.done", isEnabled: true) { finish() }
            } else if answers.step == .paste, answers.expectsQuickFolder(hasQuickFolder: hasQuickFolder) {
                // Every morning with a Quick Folder: the AI saves each day's file there, so no paste is expected.
                Label(AIBriefJob.quickFolderSaves, systemImage: "folder")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("aiBrief.quickFolderSaves")
                primaryButton(AIBriefJob.done, symbol: nil, id: "aiBrief.done", isEnabled: true) { finish() }
                // An AI that can't save files still ends with the Paste line, so Paste stays on hand.
                secondaryButton(paste == .reading ? AIBriefJob.readingReply : AIBriefJob.pasteReply, id: "aiBrief.paste") {
                    pasteFromClipboard()
                }
                .disabled(paste == .reading)
            } else if answers.step == .paste {
                primaryButton(paste == .reading ? AIBriefJob.readingReply : AIBriefJob.pasteReply, symbol: "doc.on.clipboard",
                              id: "aiBrief.paste", isEnabled: paste != .reading) {
                    pasteFromClipboard()
                }
                secondaryButton(copiedAgain ? AIBriefJob.copiedAgain : AIBriefJob.copyAgain, id: "aiBrief.copyAgain") {
                    copyBrief()
                    copiedAgain = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedAgain = false
                    }
                }
            } else if answers.tile == .crashCourse {
                // The Crash course sends the brief and what you've heard in one share sheet (#5872); copying is the fallback.
                primaryButton(AIBriefJob.sendToMyAI, symbol: "paperplane", id: "aiBrief.send", isEnabled: !isPreparingShare) {
                    shareBrief()
                }
                // A reply can be pasted from the start (Design mockup 4); Copy Brief Only is in the toolbar's ⋯.
                secondaryButton(paste == .reading ? AIBriefJob.readingReply : AIBriefJob.pasteReply, id: "aiBrief.paste") {
                    pasteFromClipboard()
                }
                .disabled(paste == .reading)
            } else {
                primaryButton(AIBriefJob.copyBrief, symbol: "doc.on.doc", id: "aiBrief.copy", isEnabled: true) {
                    copyBrief()
                    answers.shared = false
                    answers.step = .paste
                    AccessibilityNotification.Announcement(AIBriefJob.copiedAnnouncement).post()
                }
                // The listening history is about shows the listener follows, so only the Following jobs offer it.
                if !answers.tile.landsInLibrary {
                    secondaryButton(AIBriefJob.shareBrief, id: "aiBrief.share") { shareBrief() }
                        .disabled(isPreparingShare)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var hasQuickFolder: Bool {
        let status = model.quickAccess.status()
        return status.hasFolder && !status.cantOpen
    }

    /// The brief as of now: today's date, the Quick Folder's name (Every morning), the followed shows (Tidy), and the
    /// Labs stops paragraph for the Library jobs when that switch is on (#5475).
    private func promptText() -> String {
        let status = model.quickAccess.status()
        let shows = answers.tile == .tidy ? TidyShows(subscriptions: model.feedSubscriptions).shows : []
        let job = answers.job(quickFolderName: hasQuickFolder ? status.name : nil, shows: shows)
        #if SM_QUOTE_LINKS
        let teachesQuoteLinks = true // the build opens quote links (#6376)
        #else
        let teachesQuoteLinks = false
        #endif
        return AssistantSetupPrompt.make(job: job, date: Date(), offersStops: answers.tile.landsInLibrary && GoodPartsLabs.isOn(),
                                         teachesQuoteLinks: teachesQuoteLinks)
    }

    /// Copies the brief and starts expecting the AI's reply, so the brief itself never reads as the reply.
    private func copyBrief() {
        #if canImport(UIKit)
        UIPasteboard.general.string = promptText()
        AIReplyExpectation.start(changeCount: UIPasteboard.general.changeCount)
        #endif
    }

    /// Send to My AI (Crash course) and Share, with my listening history (New shows, Tidy): the brief and the
    /// what-I've-heard file in one share sheet, the brief alone when nothing is heard yet. Since #5872 the file is the
    /// readable listening file (6 months, instructions that follow the job), not the raw signals log, which is a research
    /// file in Help & Diagnostics now. The brief is copied first, so a target that takes only the file still leaves it
    /// ready to paste. A cancelled sheet changes nothing on this screen.
    private func shareBrief() {
        guard !isPreparingShare else { return }
        let prompt = promptText()
        copyBrief()
        isPreparingShare = true
        Task { @MainActor in
            // Only the Crash course shows the Margin-words switch, so only it may send their words (#5872 Default 14).
            let built = await model.buildListeningReview(
                includeMarginWords: answers.tile == .crashCourse && includeMarginWords, purpose: .research)
            var url: URL?
            if let built, built.summary.items > 0 { url = await model.writeListeningReviewFile(built) }
            isPreparingShare = false
            sharedWithoutSignals = url == nil
            #if canImport(UIKit)
            ShareFilePresenter.present(items: ShareFilePresenter.yourAIItems(prompt: prompt, signalsFileURL: url)) { (completed: Bool) in
                AIReplyExpectation.recordChangeCount(UIPasteboard.general.changeCount)
                guard completed else { return }
                answers.shared = true
                answers.step = .paste
                AccessibilityNotification.Announcement(AIBriefJob.copiedAnnouncement).post()
            }
            #endif
        }
    }

    /// Reads the clipboard on the tap (iOS may ask "Allow Paste" first) and hands it to Your AI's paste path.
    private func pasteFromClipboard() {
        guard paste != .reading else { return }
        #if canImport(UIKit)
        let pasteboard = UIPasteboard.general
        let content = pasteboard.string ?? pasteboard.url?.absoluteString
        #else
        let content: String? = nil
        #endif
        let outcome = model.hangTelemetry.labels.scoped("aiBriefPaste") {
            model.pasteAIReply(content, surface: .yourAI, showsOwnArrival: true)
        }
        switch outcome {
        case .readingLinkList:
            paste = .reading
            AccessibilityNotification.Announcement(YourAIWords.readingListSpoken).post()
        case .notAdded(let message):
            paste = .refused(Self.refusal(message))
            AccessibilityNotification.Announcement(Self.refusal(message)).post()
        case .resolvingLink, .addedText, .openingShareLink, .openingQuoteLink, .openingClubInvite:
            // Not reachable: the Your AI surface takes lists only.
            paste = .idle
        }
    }

    // MARK: In your Library (#5604)

    /// After a paste that filled a Library collection: a check that rises in, "In your Library", the collection row (it
    /// opens the collection in the Library), its first three entries, and a pinned Play All that closes the sheet
    /// and has the screen under it play the collection as the row's own Play All does (#6361).
    private func libraryPage(_ collectionID: String) -> some View {
        let row = model.libraryCollectionRows.first { $0.collectionID == collectionID }
        let titles = (row?.progress.itemIDs ?? []).prefix(3).compactMap { id in model.libraryItems.first { $0.id == id }?.title }
        return ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 14) {
                    Circle()
                        .fill(AppColors.evergreen)
                        .frame(width: 64, height: 64)
                        .overlay {
                            Image(systemName: "checkmark")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(AppColors.onEvergreen)
                                .accessibilityHidden(true)
                        }
                        .riseIn()
                        .accessibilityHidden(true)
                    Text(AIBriefJob.arrivedTitle)
                        .font(.system(.title2, design: .serif).weight(.bold))
                        .foregroundStyle(AppColors.text)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.top, 30)
                if let row {
                    Button {
                        finish()
                        CollectionLinkRouter.shared.open(.library(collectionID), model: model)
                    } label: {
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AppColors.softGreen)
                                .frame(width: 56, height: 56)
                                .overlay {
                                    Image(systemName: "square.stack")
                                        .slotGlyphFont(20)
                                        .foregroundStyle(AppColors.evergreen)
                                }
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name)
                                    .font(.headline)
                                    .foregroundStyle(AppColors.text)
                                Text(row.progress.detailLine)
                                    .font(.footnote)
                                    .foregroundStyle(AppColors.secondaryText)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppColors.secondaryText)
                                .accessibilityHidden(true)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.progress.accessibilityLabel)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("aiBrief.libraryCollection")
                }
                if !titles.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text("\(index + 1)")
                                    .font(.footnote)
                                    .foregroundStyle(AppColors.secondaryText)
                                    .frame(minWidth: 14)
                                Text(title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppColors.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 10)
                            .padding(.horizontal, 14)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("aiBrief.libraryEntries")
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            VStack {
                primaryButton(AIBriefJob.playAll, symbol: "play.fill", id: "aiBrief.playAll", isEnabled: row?.playPlan != nil) {
                    guard let row, let plan = row.playPlan else { return }
                    // Closes first; a friend's new Margins are asked about on the screen under it (#6361).
                    playAfterClose(AIBriefCollectionPlay(plan: plan, name: row.name))
                    finish()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    // MARK: Buttons

    private func primaryButton(_ title: String, symbol: String?, id: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let symbol {
                    Label(title, systemImage: symbol)
                } else {
                    Text(title)
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .filledActionButton()
        .disabled(!isEnabled)
        .accessibilityIdentifier(id)
    }

    private func secondaryButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .tint(AppColors.evergreen)
        .accessibilityIdentifier(id)
    }
}

/// The question's progress: one 8 pt dot per question, the current one 22 pt wide, evergreen. VoiceOver reads
/// "Question 1 of 3".
private struct ProgressDots: View {
    let current: Int
    let total: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...max(total, 1), id: \.self) { step in
                Capsule()
                    .fill(step == current ? AppColors.evergreen : AppColors.border)
                    .frame(width: step == current ? 22 : 8, height: 8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AIBriefJob.progressLabel(current, of: total))
    }
}

/// Copy the brief → Ask your AI → Paste the reply: three 40 pt circles on a dashed line. Before Copy, a 9 pt evergreen
/// dot travels the dashes (none under Reduce Motion); after it, the first circle is filled with a check and the others
/// get evergreen rings. Hidden from VoiceOver: the buttons carry the meaning.
struct RoundTripStrip: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    enum Stage { case ready, copied, shared }

    let stage: Stage
    let animates: Bool

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // Three columns are narrower than "Copied" at these sizes: one step a line, each beside its circle (#6899).
            VStack(alignment: .leading, spacing: 12) {
                ForEach(0..<3, id: \.self) { index in
                    HStack(spacing: 12) {
                        circle(index: index)
                        label(words(index: index))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            columns
        }
    }

    private func words(index: Int) -> String {
        switch index {
        case 0: stage == .ready ? AIBriefJob.stepCopy : (stage == .shared ? AIBriefJob.stepShared : AIBriefJob.stepCopied)
        case 1: AIBriefJob.stepAsk
        default: AIBriefJob.stepPaste
        }
    }

    private var columns: some View {
        VStack(spacing: 8) {
            ZStack {
                GeometryReader { proxy in
                    let y = proxy.size.height / 2
                    let start = proxy.size.width / 6, end = proxy.size.width * 5 / 6
                    Path { path in
                        path.move(to: CGPoint(x: start, y: y))
                        path.addLine(to: CGPoint(x: end, y: y))
                    }
                    .stroke(AppColors.border, style: StrokeStyle(lineWidth: 2, dash: [5, 5]))
                    if animates {
                        TimelineView(.animation) { context in
                            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.2) / 3.2
                            Circle()
                                .fill(AppColors.evergreen)
                                .frame(width: 9, height: 9)
                                .position(x: start + (end - start) * phase, y: y)
                        }
                    }
                }
                HStack {
                    circle(index: 0)
                    Spacer()
                    circle(index: 1)
                    Spacer()
                    circle(index: 2)
                }
                .padding(.horizontal, 8)
            }
            .frame(height: 40)
            HStack(alignment: .top) {
                label(words(index: 0))
                label(words(index: 1))
                label(words(index: 2))
            }
        }
    }

    private func circle(index: Int) -> some View {
        let done = index == 0 && stage != .ready
        let ringed = index > 0 && stage != .ready
        return ZStack {
            Circle().fill(done ? AppColors.evergreen : AppColors.panel)
            Circle().stroke(done || ringed ? AppColors.evergreen : AppColors.border, lineWidth: 2)
            Image(systemName: done ? "checkmark" : ["doc.on.doc", "text.bubble", "doc.on.clipboard"][index])
                .font(.system(size: 15, weight: .semibold)) // fixed, to stay inside the circle at large sizes (#6886)
                .foregroundStyle(done ? AppColors.onEvergreen : AppColors.evergreen)
        }
        .frame(width: 40, height: 40)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(AppColors.secondaryText)
            .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .center)
    }
}

/// Example chips that wrap onto the next line, with `spacing` between them in both directions.
private struct ChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row(y: current.y + current.height + spacing)
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

/// A one-answer question's choice: its title and the example line under it.
private protocol AIBriefChoice: Hashable, RawRepresentable where RawValue == String {
    var title: String { get }
    var detail: String { get }
}

extension AIBriefJob.Level: AIBriefChoice {}
extension AIBriefJob.Pace: AIBriefChoice {}
extension AIBriefJob.FriendTime: AIBriefChoice {}

/// The collection Your AI's "In your Library" Play All chose, played by the screen under the sheet once it has closed
/// (#6361).
struct AIBriefCollectionPlay: Equatable {
    let plan: LibraryCollectionPlayPlan
    let name: String
}
