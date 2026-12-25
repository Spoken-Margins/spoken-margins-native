import SessionKit
import SwiftUI

/// The Rules screen (#4046 PR 10b), pushed from the Lists screen's Rules row, or from a list's Rules for this list (then it
/// shows only that list's rules, and a new rule starts scoped to the list). Rules are in On and Off sections, each with its
/// sentence, an origin line and a switch. Turning on a skip rule that would skip almost everything is refused with an alert,
/// and the rule stays off. The Suggested section (PR 12) lists every live suggestion as a card, on the full screen only.
///
/// The model is passed in, not observed, so the screen redraws for the rules and lists it watches, not for every publish of
/// `Gate1AppModel` (#4028).
struct RulesScreen: View {
    let model: Gate1AppModel
    let subscriptions: [FeedSubscription]
    /// Rules for this list: only rules scoped to it, and New rule starts with it chosen.
    var onlyListID: String? = nil
    /// Following's show artwork, for the Send my listening sheet's show rows.
    var artwork = FollowingArtworkCache()

    @ObservedObject private var rulesState = ListeningRulesState.shared
    @ObservedObject private var listsState = FollowListsState.shared
    @ObservedObject private var suggestionsState = RuleSuggestionsState.shared
    @ObservedObject private var aiState = AIRulesState.shared
    @State private var isAdding = false
    @State private var isSendingListening = false
    @State private var aiPaste = AIPaste.idle
    @State private var aiBusyID: String?
    /// The waiting rules from the listener's AI sorted into cards and left-out rules, with each card's preview. Worked
    /// out off the main thread whenever the group, the rules, the lists or Following's entries change (#4050).
    @State private var aiCheck: AICheck?
    @State private var isTurningOn = false
    @State private var refusal: ListeningRuleScreens.Refusal?
    /// Per rule id, the shows a rule that is on is paused for. Worked out off the main thread from Following's entries.
    @State private var pausedShowTitles: [String: [String]] = [:]

    var body: some View {
        let sections = ListeningRuleScreens.sections(
            rules: rulesState.rules, lists: listsState.lists, subscriptions: subscriptions,
            pausedShowTitles: pausedShowTitles, onlyList: onlyListID
        )
        return List {
            if onlyListID == nil { aiSections }
            if onlyListID == nil, !suggestionsState.suggestions.isEmpty {
                Section(RuleSuggestionWords.suggestedHeader) {
                    ForEach(suggestionsState.suggestions) { suggestion in
                        RuleSuggestionCard(suggestion: suggestion, isBusy: isTurningOn, showsEyebrow: false) {
                            turnOn(suggestion)
                        } notNow: {
                            Task { await model.putOffSuggestion(suggestion) }
                        } never: {
                            Task { await model.refuseSuggestion(suggestion) }
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }
            // Hear less (#5875): what the listener passed on, Quiet and hid, each with its undo. Third, under Talk it over
            // and Suggested, so J18's order holds; not on a collection's own Rules.
            if onlyListID == nil { HearLessRulesSection(model: model, artwork: artwork) }
            if !rulesState.loaded {
                EmptyView()
            } else if sections.isEmpty {
                SMExperienceEmptyState(
                    systemImage: "line.3.horizontal.decrease.circle",
                    title: ListeningRuleScreens.emptyTitle,
                    detail: ListeningRuleScreens.emptyDetail,
                    actionTitle: ListeningRuleScreens.newRuleTitle
                ) { isAdding = true }
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("rules.empty")
            } else {
                if !sections.on.isEmpty {
                    Section("On") { ForEach(sections.on) { ruleRow($0) } }
                }
                if !sections.off.isEmpty {
                    Section("Off") { ForEach(sections.off) { ruleRow($0) } }
                }
                Section {
                    Button { isAdding = true } label: {
                        Label(ListeningRuleScreens.newRuleTitle, systemImage: "plus.circle")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("rules.new")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.bone)
        .navigationTitle(ListeningRuleScreens.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.reloadListeningRules()
            await model.reloadFollowLists()
            if onlyListID == nil {
                await model.reloadHearLessLedger()
                await model.reloadRuleSuggestions()
                await model.reloadAIRuleProposals()
                // A summary from an earlier visit is brought up to date; a missing one is built by the task below.
                if aiState.group == nil, aiState.summary != nil { _ = await model.buildListeningReview(includeMarginWords: false) }
            }
        }
        // Whether there is anything to talk about, whenever no group shows and it isn't known: after a relaunch, a group
        // pasted from another route and then answered, or one that resolves to nothing (#4050 audit).
        .task(id: onlyListID == nil && aiTop == .summaryNeeded) {
            guard onlyListID == nil, aiTop == .summaryNeeded else { return }
            _ = await model.buildListeningReview(includeMarginWords: false)
        }
        .task(id: AIKey(group: aiState.group, rules: rulesState.rules, lists: listsState.lists, revision: rulesState.entriesRevision)) {
            // A check started before an answer was saved must not land after the one that follows it.
            let check = await checkAIRules()
            if !Task.isCancelled { aiCheck = check }
        }
        .background {
            // Paste reply follows its own read, as Your AI's paste row does (#5472).
            LinkListPhaseWatcher(arrival: model.linkListArrival, surface: .rules) { phase in
                guard aiPaste == .reading else { return }
                switch phase {
                case .added, .idle: aiPaste = .idle
                case .refused(let message):
                    aiPaste = .refused(message)
                    AccessibilityNotification.Announcement(message).post()
                case .reading: break
                }
            }
        }
        .trackedSheet(isPresented: $isSendingListening) {
            SendMyListeningSheet(model: model, artwork: artwork)
        }
        .task(id: PausedKey(rules: rulesState.rules, revision: rulesState.entriesRevision)) {
            let titles = await pausedTitles()
            if !Task.isCancelled { pausedShowTitles = titles }
        }
        .alert(
            refusal?.title ?? "",
            isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(refusal?.message ?? "")
        }
        .trackedSheet(isPresented: $isAdding) {
            NewRuleSheet(model: model, subscriptions: subscriptions, initialScope: onlyListID.map { .list($0) } ?? .any)
        }
        .accessibilityIdentifier("rules.screen")
    }

    private func ruleRow(_ row: ListeningRuleScreens.Row) -> some View {
        HStack(spacing: 12) {
            NavigationLink {
                RuleScreen(model: model, subscriptions: subscriptions, ruleID: row.id)
                    .miniPlayerKeepOut()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.sentence).foregroundStyle(AppColors.text)
                    Text(row.originLine)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            Toggle(isOn: Binding(get: { row.isOn }, set: { setOn(row.id, $0) })) { EmptyView() }
                .labelsHidden()
                .tint(AppColors.evergreen)
                .accessibilityLabel(row.accessibilityLabel)
                .accessibilityIdentifier("rules.toggle.\(row.id)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rules.row.\(row.id)")
    }

    // MARK: The AI round trip (#4050)

    private enum AIPaste: Equatable {
        case idle
        case reading
        case refused(String)
    }

    private struct AICheck {
        var result: AIRuleProposalCheck.Result
        var previews: [String: AIRulePreview]
        var worthSending: [WorthSendingPick] = []
        /// False when nothing in the group resolves (only picks of Margins no longer here): the Talk card shows instead.
        var drawsSomething: Bool { !result.usable.isEmpty || !result.leftOut.isEmpty || !worthSending.isEmpty }
    }

    struct WorthSendingPick {
        let row: MarginRow
        let why: String?
        var durationMs: Int? = nil
    }

    private struct AIKey: Equatable {
        let group: AIRuleProposalGroup?
        let rules: [ListeningRule]
        let lists: [FollowList]
        let revision: Int
    }

    /// Exactly one of: the From your AI group, the waiting card, the full Talk card (until a rules reply has been read
    /// once), or Talk it over again. No Talk card when nothing was played or added in the last 30 days.
    private var aiTop: AIRulesTopSection {
        AIRulesTopSection.choose(
            hasGroup: aiState.group != nil, groupDrawsSomething: aiCheck.map(\.drawsSomething), isWaiting: aiState.isWaiting(),
            summaryIsEmpty: aiState.summary?.isEmpty, hasReadReply: aiState.lastReplyAt != nil
        )
    }

    @ViewBuilder private var aiSections: some View {
        switch aiTop {
        case .group: if let group = aiState.group { aiGroupSections(group) }
        case .waiting: talkSection(.waiting)
        case .talk: talkSection(.talk)
        case .again: talkSection(.again)
        case .none, .summaryNeeded: EmptyView()
        }
    }

    @ViewBuilder private func aiGroupSections(_ group: AIRuleProposalGroup) -> some View {
        if let aiCheck, !aiCheck.result.usable.isEmpty || !aiCheck.result.leftOut.isEmpty {
            Section {
                if aiCheck.result.usable.isEmpty {
                    AIRulesNoneUsableCard(leftOut: aiCheck.result.leftOut) { Task { await model.dismissAIRuleProposals() } }
                        .listRowBackground(Color.clear)
                } else {
                    // The cards rise in 0.1 s apart (Design, From your AI).
                    ForEach(Array(aiCheck.result.usable.enumerated()), id: \.element.id) { index, usable in
                        AIRuleProposalCard(usable: usable, preview: aiCheck.previews[usable.id], isBusy: aiBusyID != nil) {
                            turnOnAI(usable)
                        } noThanks: {
                            Task { await model.answerAIRule(usable.id, usableAfter: usableCount) }
                        }
                        .riseIn(delay: 0.1 * Double(index))
                        .listRowBackground(Color.clear)
                    }
                    if !aiCheck.result.leftOut.isEmpty {
                        AIRulesLeftOutRows(leftOut: aiCheck.result.leftOut)
                    }
                }
            } header: {
                Text(AIRulesWords.groupHeader(receivedAt: group.receivedAt))
            }
        }
        if let worthSending = aiCheck?.worthSending, !worthSending.isEmpty {
            Section {
                ForEach(worthSending, id: \.row.id) { pick in
                    WorthSendingRow(row: pick.row, why: pick.why, durationMs: pick.durationMs) {
                        model.openMargin(MarginDeepLink(sessionId: pick.row.interjection.sessionId, marginId: pick.row.interjection.id))
                    }
                    .listRowBackground(Color.clear)
                }
            } header: {
                HStack {
                    Text(AIRulesWords.worthSendingHeader)
                    Spacer()
                    Button(AIRulesWords.done) { Task { await model.finishWorthSending() } }
                        .buttonStyle(.borderless)
                        .foregroundStyle(AppColors.evergreen)
                        .textCase(nil)
                        .accessibilityIdentifier("rules.ai.worthSending.done")
                }
            }
        }
    }

    private func talkSection(_ stage: TalkWithYourAICard.Stage) -> some View {
        Section {
            TalkWithYourAICard(stage: stage, isReading: aiPaste == .reading, refusal: refusalMessage) {
                isSendingListening = true
            } paste: {
                pasteRules()
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        }
    }

    private var refusalMessage: String? {
        if case .refused(let message) = aiPaste { return message }
        return nil
    }

    /// Reads the clipboard on the tap (iOS may ask "Allow Paste" first); the read stays outside the hang label.
    private func pasteRules() {
        guard aiPaste != .reading else { return }
        #if canImport(UIKit)
        let content = UIPasteboard.general.string
        #else
        let content: String? = nil
        #endif
        let outcome = model.hangTelemetry.labels.scoped("rulesPaste") { model.pasteAIReply(content, surface: .rules) }
        switch outcome {
        case .readingLinkList:
            aiPaste = .reading
            AccessibilityNotification.Announcement(AIRulesWords.readingSpoken).post()
        case .notAdded(let message):
            aiPaste = .refused(message)
            AccessibilityNotification.Announcement(message).post()
        case .resolvingLink, .addedText, .openingShareLink, .openingQuoteLink, .openingClubInvite:
            aiPaste = .idle
        }
    }

    private func turnOnAI(_ usable: AIRuleProposalCheck.Usable) {
        guard aiBusyID == nil else { return }
        aiBusyID = usable.id
        Task {
            let change = await model.turnOnAIRule(usable, usableAfter: usableCount)
            if let refused = change?.refusal {
                refusal = refused
            } else if change?.isFull == true {
                refusal = ListeningRuleScreens.fullRefusal
            } else if change != nil {
                AccessibilityNotification.Announcement(AIRulesWords.ruleOnSpoken).post()
            }
            aiBusyID = nil
        }
    }

    /// How many cards a group would still show: the last check's cards still in it. No check runs on the main actor.
    private func usableCount(_ group: AIRuleProposalGroup) -> Int {
        let waiting = Set(group.proposals.map(\.id))
        return aiCheck?.result.usable.filter { waiting.contains($0.id) }.count ?? 0
    }

    private func checkAIRules() async -> AICheck? {
        guard let group = aiState.group else { return nil }
        let subscriptions = subscriptions, entries = model.followingShowEntries, library = model.followingLibraryEpisodes
        let rules = rulesState.rules, lists = listsState.lists
        // Worth sending names the listener's own Margins; read them first when the Margins tab hasn't yet.
        if !group.worthSending.isEmpty, model.marginRows.isEmpty { await model.refreshMarginRowsAsync() }
        let worthSending = await withSpokenLengths(worthSendingRows(group))
        var check = await Task.detached(priority: .userInitiated) {
            let shows = ListeningRuleScreens.shows(subscriptions: subscriptions, entries: entries)
            let result = AIRuleProposalCheck.check(group, subscriptions: subscriptions, lists: lists, rules: rules, shows: shows)
            let protected = FollowingRuleEvaluation.protectedEntryIds(entries: entries, libraryEpisodes: library)
            var previews: [String: AIRulePreview] = [:]
            for usable in result.usable {
                previews[usable.id] = AIRulePreview.make(for: usable.rule, shows: shows, lists: lists, protected: protected)
            }
            return AICheck(result: result, previews: previews)
        }.value
        check.worthSending = worthSending
        return check
    }

    /// Up to three of the AI's picks that are still the listener's own Margins, in the AI's order.
    private func worthSendingRows(_ group: AIRuleProposalGroup) -> [WorthSendingPick] {
        let rows = model.marginRows
        return group.worthSending.compactMap { pick in
            rows.first { $0.interjection.sessionId == pick.sessionId && $0.interjection.id == pick.marginId }
                .map { WorthSendingPick(row: $0, why: pick.why) }
        }
        .prefix(3)
        .map { $0 }
    }

    /// A spoken Margin with no words reads "Spoken Margin · <duration>": its audio header is opened off the main thread.
    private func withSpokenLengths(_ picks: [WorthSendingPick]) async -> [WorthSendingPick] {
        let paths = picks.compactMap { pick -> String? in
            ListeningReviewFile.marginWords(pick.row.interjection) == nil ? pick.row.interjection.audioPath : nil
        }
        guard !paths.isEmpty else { return picks }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let urls = await Task.detached(priority: .userInitiated) {
            Dictionary(paths.compactMap { path in
                Gate1AppModel.resolvedInterjectionAudioURL(for: path, applicationSupportDirectory: support).map { (path, $0) }
            }, uniquingKeysWith: { first, _ in first })
        }.value
        let lengths = await Gate1AppModel.audioDurationsMs(of: Array(urls.values))
        return picks.map { pick in
            var pick = pick
            pick.durationMs = pick.row.interjection.audioPath.flatMap { urls[$0] }.flatMap { lengths[$0] }
            return pick
        }
    }

    private func turnOn(_ suggestion: RuleSuggestion) {
        guard !isTurningOn else { return }
        isTurningOn = true
        Task {
            let change = await model.turnOnSuggestion(suggestion)
            if let refused = change?.refusal { refusal = refused }
            if change?.isFull == true { refusal = ListeningRuleScreens.fullRefusal }
            isTurningOn = false
        }
    }

    private func setOn(_ id: String, _ isOn: Bool) {
        Task {
            if let refused = await model.setListeningRuleOn(id: id, isOn: isOn)?.refusal { refusal = refused }
        }
    }

    private struct PausedKey: Equatable {
        let rules: [ListeningRule]
        let revision: Int
    }

    /// The evaluator over Following's entries, with the rules as this screen shows them, so a rule switched on a moment ago
    /// already shows whether it is paused.
    private func pausedTitles() async -> [String: [String]] {
        let subscriptions = subscriptions, entries = model.followingShowEntries, library = model.followingLibraryEpisodes
        let inputs = FollowingRuleInputs(
            rules: rulesState.rules, lists: listsState.lists, marks: model.followingRuleInputs.marks)
        return await Task.detached(priority: .userInitiated) {
            let evaluation = FollowingRuleEvaluation.evaluate(
                subscriptions: subscriptions, entries: entries, inputs: inputs, libraryEpisodes: library)
            return ListeningRuleScreens.pausedShowTitles(in: evaluation, subscriptions: subscriptions)
        }.value
    }
}

/// One rule (#4046 PR 10b): its sentence, how many of the last 30 episodes in its scope it matches (with those listed),
/// its words to edit, and Delete rule.
struct RuleScreen: View {
    let model: Gate1AppModel
    let subscriptions: [FeedSubscription]
    let ruleID: String

    @ObservedObject private var rulesState = ListeningRulesState.shared
    @ObservedObject private var listsState = FollowListsState.shared
    @Environment(\.dismiss) private var dismiss
    @State private var wordsField = ""
    @State private var wordsProblem: String?
    @State private var matches: ListeningRuleScreens.Matches?
    @State private var isDeleting = false
    /// Set by Delete rule, so leaving the screen doesn't save words to a rule that is gone.
    @State private var isDeleted = false

    private var rule: ListeningRule? { rulesState.rules.first { $0.id == ruleID } }

    var body: some View {
        Group {
            if let rule {
                content(rule)
            } else {
                // Deleted here: nothing left to show. Only this branch dismisses, so one deletion pops one level.
                Color.clear.onAppear { dismiss() }
            }
        }
        .background(AppColors.bone)
        .onAppear { if let rule { wordsField = ListeningRuleScreens.wordsField(for: rule) } }
        .task(id: MatchKey(rule: rule, revision: rulesState.entriesRevision)) {
            guard let rule else { return }
            matches = await matchesFor(rule)
        }
    }

    private func content(_ rule: ListeningRule) -> some View {
        List {
            Section {
                Text(ListeningRuleScreens.sentence(for: rule, subscriptions: subscriptions, lists: listsState.lists))
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("rule.sentence")
            }
            Section {
                AppTextField("crypto, bitcoin*", text: $wordsField)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { saveWords() }
                    .accessibilityLabel("Words")
                    .accessibilityIdentifier("rule.words")
                if let wordsProblem {
                    Text(wordsProblem)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("rule.words.problem")
                }
            } header: {
                Text("Words")
            } footer: {
                Text("Separate words with commas. A word ending in * matches the start of a word.")
            }
            if let matches {
                Section {
                    ForEach(matches.matched, id: \.id) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).foregroundStyle(AppColors.text).lineLimit(2)
                            if let show = showTitle(of: entry) {
                                Text(show).font(.caption).foregroundStyle(AppColors.secondaryText)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text(matches.summary).accessibilityIdentifier("rule.matches")
                }
            }
            Section {
                Button(role: .destructive) { isDeleting = true } label: {
                    Label("Delete rule", systemImage: "trash")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("rule.delete")
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Rule")
        .navigationBarTitleDisplayMode(.inline)
        // Leaving with valid, changed words keeps them, as Settings fields do.
        .onDisappear { if !isDeleted, wordsField != ListeningRuleScreens.wordsField(for: rule) { saveWords() } }
        .confirmationDialog(ListeningRuleScreens.deleteQuestion, isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete rule", role: .destructive) {
                isDeleted = true
                Task { await model.deleteListeningRule(id: rule.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .accessibilityIdentifier("rule.screen")
    }

    private func saveWords() {
        let field = wordsField
        Task {
            let change = await model.setListeningRuleWords(id: ruleID, wordsField: field)
            wordsProblem = change?.problem?.message
            if change?.problem == nil, let saved = change?.rules.first(where: { $0.id == ruleID }) {
                wordsField = ListeningRuleScreens.wordsField(for: saved)
            }
        }
    }

    private func showTitle(of entry: FeedEntry) -> String? {
        subscriptions.first { $0.id == entry.subscriptionId }.map(FollowingShowRows.displayTitle(of:))
    }

    private struct MatchKey: Equatable {
        let rule: ListeningRule?
        let revision: Int
    }

    private func matchesFor(_ rule: ListeningRule) async -> ListeningRuleScreens.Matches {
        let subscriptions = subscriptions, entries = model.followingShowEntries, lists = listsState.lists
        return await Task.detached(priority: .userInitiated) {
            ListeningRuleScreens.matches(
                for: rule, shows: ListeningRuleScreens.shows(subscriptions: subscriptions, entries: entries), lists: lists)
        }.value
    }
}

/// The New rule form (#4046 PR 10b): Skip or Mark as a pick, the words, and where it applies. Save is disabled until there
/// is at least one word. A saved rule is switched on, unless it would skip almost everything for a show: then it is kept
/// off and the alert says why.
struct NewRuleSheet: View {
    let model: Gate1AppModel
    let subscriptions: [FeedSubscription]
    let initialScope: ListeningRuleScope
    /// Pushed inside the Hear less sheet's own navigation (#5875): no stack of its own and no Cancel.
    var embedded = false
    /// Runs instead of this form's dismiss once it is done; the Hear less sheet closes itself with it.
    var onSaved: (@MainActor () -> Void)? = nil

    @ObservedObject private var listsState = FollowListsState.shared
    @Environment(\.dismiss) private var dismiss
    /// One id for this form, so a second tap on Save finds the rule the first made (`burst`).
    @State private var ruleID = UUID().uuidString
    @State private var action: ListeningRuleScreens.ActionChoice = .skip
    @State private var wordsField = ""
    @State private var scope: ListeningRuleScope = .any
    @State private var didSetScope = false
    @State private var isSaving = false
    @State private var alert: ListeningRuleScreens.Refusal?

    var body: some View {
        Group {
            if embedded {
                form
            } else {
                NavigationStack { form }
            }
        }
        .onAppear {
            guard !didSetScope else { return }
            didSetScope = true
            scope = initialScope
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("newRule.sheet")
    }

    /// Done: the Hear less sheet's own close when pushed inside it (#5875), else this sheet's.
    private func finish() {
        if let onSaved { onSaved() } else { dismiss() }
    }

    private var form: some View {
        let choices = ListeningRuleScreens.scopeChoices(lists: listsState.lists, subscriptions: subscriptions)
        let problem = ListeningRuleScreens.wordsProblem(wordsField)
        return Form {
                Section {
                    Picker("Action", selection: $action) {
                        ForEach(ListeningRuleScreens.ActionChoice.allCases) { Text($0.label).tag($0) }
                    }
                    .segmentedUnlessLargeText()
                    .accessibilityIdentifier("newRule.action")
                }
                Section {
                    AppTextField("crypto, bitcoin*", text: $wordsField)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Episodes that mention")
                        .accessibilityIdentifier("newRule.words")
                    if let problem {
                        Text(problem.message)
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("newRule.words.problem")
                    }
                } header: {
                    Text("Episodes that mention")
                } footer: {
                    Text("Separate words with commas. A word ending in * matches the start of a word.")
                }
                Section {
                    Picker("From", selection: $scope) {
                        Text(choices.any.label).tag(choices.any.scope)
                        if !choices.lists.isEmpty {
                            Section("Collections") {
                                ForEach(choices.lists) { Text($0.label).tag($0.scope) }
                            }
                        }
                        if !choices.shows.isEmpty {
                            Section("Shows") {
                                ForEach(choices.shows) { Text($0.label).tag($0.scope) }
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("newRule.scope")
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .navigationTitle(ListeningRuleScreens.newRuleTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Pushed inside Hear less, the back button is the way out.
                if !embedded {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }.accessibilityIdentifier("newRule.cancel")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(isSaving || !ListeningRuleScreens.canSave(wordsField: wordsField))
                        .accessibilityIdentifier("newRule.save")
                }
            }
            .alert(
                alert?.title ?? "",
                isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })
            ) {
                // The rule is saved (off) or nothing was saved; either way the form is done.
                Button("OK", role: .cancel) { finish() }
            } message: {
                Text(alert?.message ?? "")
            }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        let id = ruleID, action = action.action, field = wordsField, scope = scope
        Task {
            let change = await model.createListeningRule(id: id, action: action, wordsField: field, scope: scope)
            isSaving = false
            guard let change else { return }
            if change.isFull {
                alert = ListeningRuleScreens.fullRefusal
            } else if let refusal = change.refusal {
                alert = refusal
            } else if change.problem == nil {
                finish()
            }
        }
    }
}
