import SessionKit
import SessionKitFeeds
import SwiftUI

/// Settings › Connected Apps › Zotero (#4341, rewritten by #4342): one page for papers coming in from the listener's
/// own library and their Margins going out to it as notes. Connect takes the key alone; Zotero's key check says whose
/// it is and what it may do. The key goes to the Keychain and only to api.zotero.org, never to our server, a log,
/// a caption or Diagnostics.
///
/// The page draws `ZoteroNoteSync.snapshot` and `PaperSourcesState`; every word it shows comes from SessionKit
/// (`ZoteroPageState`, `ZoteroCaption`, `ZoteroSyncReport`) or the Design. From "Where are your notes?"
/// (`destinationDone` set) it shows only its not-connected parts or its "Margins go out" section.
struct ZoteroSettingsScreen: View {
    @ObservedObject private var papers: PaperSourcesState
    @ObservedObject private var sync: ZoteroNoteSync
    private let destinationDone: (() -> Void)?

    @State private var apiKey = ""
    @State private var problem: String?
    @State private var isConnecting = false
    @State private var replacing = false
    @State private var newKey = ""
    @State private var replaceProblem: String?
    @State private var isReplacing = false
    @State private var showsCollections = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(papers: PaperSourcesState = .shared, sync: ZoteroNoteSync = .shared, destinationDone: (() -> Void)? = nil) {
        _papers = ObservedObject(wrappedValue: papers)
        _sync = ObservedObject(wrappedValue: sync)
        self.destinationDone = destinationDone
    }

    private var isDestinationMode: Bool { destinationDone != nil }
    private var snapshot: ZoteroNoteSync.Snapshot { sync.snapshot }
    private var isLarge: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        let snapshot = snapshot
        Form {
            switch snapshot.pageState {
            case .notConnected:
                notConnectedSections
            case .checking:
                // One row only, until the key's access is known (Design, Checking).
                checkingSection
            case .readOnly, .refused, .sending:
                marginsGoOutSection(snapshot)
                if isDestinationMode {
                    destinationDoneSection(snapshot)
                } else {
                    if snapshot.showsPreview { previewSection(snapshot) }
                    papersComeInSection
                    disconnectSection
                }
            }
        }
        .settingsFormStyle()
        .navigationTitle("Zotero")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(ZoteroConnectedSubtitle(line: snapshot.pageState == .notConnected ? nil : papers.connection?.statusLine))
        .accessibilityIdentifier("zotero.settings.screen")
        .task {
            await papers.checkKeyIfUnknown()
            await sync.reloadLedger()
        }
        .confirmationDialog(
            snapshot.firstSend?.title ?? "",
            isPresented: Binding(
                get: { sync.snapshot.firstSend != nil },
                // A no-op: SwiftUI may set this to false before it runs the tapped button's action, so answering here
                // would turn sending off under a Send tap. The buttons answer; a tap outside the dialog runs the
                // `.cancel` button's action, which turns the switch back off.
                set: { _ in }
            ),
            titleVisibility: .visible,
            presenting: snapshot.firstSend
        ) { question in
            Button(question.sendButton) { sync.answerFirstSend(send: true) }
                .accessibilityIdentifier("zotero.firstSend.send")
            Button("Cancel", role: .cancel) { sync.answerFirstSend(send: false) }
        } message: { _ in
            Text(ZoteroFirstSend.message)
        }
        .trackedSheet(isPresented: $showsCollections) {
            // Its own stack, as the Follow sheet presents it, so its `done` and its Undo banner act in this sheet.
            NavigationStack {
                FollowPapersScreen(done: { showsCollections = false })
                    .miniPlayerKeepOut()
            }
        }
    }

    // MARK: Not connected

    @ViewBuilder
    private var notConnectedSections: some View {
        Section {
            ZoteroFlowPicture()
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        Section {
            ZoteroKeyPanel(title: "API key", key: $apiKey, isRefused: problem != nil, identifier: "zotero.apiKey", submit: connect)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            Group {
                if let line = problem ?? papers.keyCheckLine {
                    ZoteroWarningLine(text: line).accessibilityIdentifier("zotero.error")
                } else {
                    ZoteroCheckboxPicture()
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            connectButton(title: "Connect", busy: isConnecting, key: apiKey, identifier: "zotero.connect", action: connect)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    private func connectButton(title: String, busy: Bool, key: String, identifier: String, action: @escaping () -> Void) -> some View {
        let empty = key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button(action: action) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().tint(AppColors.onEvergreen)
                    Text("Checking…")
                } else {
                    Text(title)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(busy || empty)
        .opacity(empty ? 0.4 : 1)
        .accessibilityIdentifier(identifier)
    }

    private func connect() {
        guard !isConnecting, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isConnecting = true
        problem = nil
        let key = apiKey
        Task {
            problem = await papers.connect(apiKey: key)
            isConnecting = false
            guard problem == nil else { return }
            apiKey = ""
            // From "Where are your notes?", a key that can write turns sending on, through the first-send question;
            // never from Connected Apps (Design, Build decision 6).
            if isDestinationMode, papers.keyAccess?.canSendNotes == true { sync.setEnabled(true) }
        }
    }

    // MARK: Checking

    private var checkingSection: some View {
        Section {
            if let line = papers.keyCheckLine {
                ZoteroWarningLine(text: line).accessibilityIdentifier("zotero.error")
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Checking your key…").foregroundStyle(AppColors.secondaryText)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("zotero.checking")
            }
        }
    }

    // MARK: Margins go out

    private func marginsGoOutSection(_ snapshot: ZoteroNoteSync.Snapshot) -> some View {
        Section {
            switch snapshot.pageState {
            case .readOnly:
                keyRows(title: "This key reads papers but can\u{2019}t add notes", detail: nil, button: "Use a key that can write")
            case .refused:
                keyRows(title: "Zotero stopped taking this key", detail: "Sending is paused.", button: "Use another key")
            default:
                sendToggle(snapshot)
                if let title = snapshot.skipped.title {
                    NavigationLink {
                        ZoteroSkippedScreen(sync: sync).miniPlayerKeepOut()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(AppColors.warningText)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title).foregroundStyle(AppColors.text)
                                let caption = snapshot.skipped.caption
                                if !caption.isEmpty {
                                    Text(caption).font(.footnote).foregroundStyle(AppColors.secondaryText)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .accessibilityIdentifier("zotero.skipped.link")
                }
            }
        } header: {
            Label("Margins go out", systemImage: "tray.and.arrow.up")
        }
    }

    @ViewBuilder
    private func sendToggle(_ snapshot: ZoteroNoteSync.Snapshot) -> some View {
        let isOn = Binding(get: { sync.snapshot.enabled }, set: { sync.setEnabled($0) })
        if isLarge {
            // At the accessibility sizes the switch drops below its label (mockup `after-ax5`).
            VStack(alignment: .leading, spacing: 8) {
                toggleLabel(snapshot)
                Toggle("Send Margins to Zotero", isOn: isOn)
                    .labelsHidden()
                    .accessibilityIdentifier("zotero.sendMargins.toggle")
            }
        } else {
            Toggle(isOn: isOn) { toggleLabel(snapshot) }
                .accessibilityIdentifier("zotero.sendMargins.toggle")
        }
    }

    private func toggleLabel(_ snapshot: ZoteroNoteSync.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Send Margins to Zotero").foregroundStyle(AppColors.text)
            ZoteroCaptionLine(caption: snapshot.caption)
        }
    }

    /// Read-only and Refused: a neutral row with the key glyph, then the button that opens a new key's panel in place.
    @ViewBuilder
    private func keyRows(title: String, detail: String?, button: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "key")
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(AppColors.text)
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
                if !replacing {
                    ZoteroCheckboxPicture().padding(.top, 6)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("zotero.keyState")
        if replacing {
            ZoteroKeyPanel(title: "New API key", key: $newKey, isRefused: replaceProblem != nil, identifier: "zotero.newApiKey", submit: replace)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            Group {
                if let replaceProblem {
                    ZoteroWarningLine(text: replaceProblem).accessibilityIdentifier("zotero.error")
                } else {
                    ZoteroCheckboxPicture()
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            HStack(spacing: 10) {
                Button {
                    replacing = false
                    newKey = ""
                    replaceProblem = nil
                } label: {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryButtonStyle())
                .frame(maxWidth: 120)
                connectButton(title: "Use this key", busy: isReplacing, key: newKey, identifier: "zotero.useKey", action: replace)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else {
            Button(button) { replacing = true }
                .foregroundStyle(AppColors.evergreen)
                .accessibilityIdentifier("zotero.replaceKey")
        }
    }

    private func replace() {
        guard !isReplacing, !newKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isReplacing = true
        replaceProblem = nil
        let key = newKey
        Task {
            replaceProblem = await papers.replaceKey(key)
            isReplacing = false
            guard replaceProblem == nil else { return }
            newKey = ""
            replacing = false
        }
    }

    // MARK: Preview

    private func previewSection(_ snapshot: ZoteroNoteSync.Snapshot) -> some View {
        let preview = snapshot.preview
        return Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Newest in Zotero")
                    .textCase(.uppercase)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(AppColors.evergreen)
                Text(preview?.title ?? ZoteroPreview.emptyTitle)
                    .font(.title3.weight(.bold))
                    .fontDesign(.serif)
                    .foregroundStyle(AppColors.text)
                    .lineLimit(isLarge ? nil : 2)
                    // The preview reads as one element; the trait is kept for the scan's rule on titled text.
                    .accessibilityAddTraits(.isHeader)
                Text(preview?.metaLine ?? ZoteroPreview.emptyMetaLine)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                ZoteroMarginCard(
                    pageLabel: preview == nil ? ZoteroPreview.emptyPageLabel : preview?.pageLabel,
                    words: preview?.words ?? ZoteroPreview.emptyWords,
                    lineLimit: isLarge ? nil : 3
                )
                .padding(.top, 6)
            }
            .opacity(preview == nil ? 0.5 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(preview?.accessibilityLabel ?? ZoteroPreview.emptyAccessibilityLabel)
            .accessibilityIdentifier("zotero.preview")
            // It rises in when it first appears while the page is open, or when its paper changes (a new identity
            // rises again); still under Reduce Motion (`riseIn`).
            .riseIn()
            .id(preview?.itemId ?? "empty")
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    // MARK: Papers come in

    private var papersComeInSection: some View {
        Section {
            ZoteroCollectionsRow(papers: papers) { showsCollections = true }
        } header: {
            Label("Papers come in", systemImage: "tray.and.arrow.down")
        }
    }

    // MARK: Disconnect

    private var disconnectSection: some View {
        Section {
            Button(role: .destructive) {
                replacing = false
                papers.disconnect()
            } label: {
                Text("Disconnect")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityHint("Forgets the key on this iPhone. Notes already in Zotero and lists you follow stay.")
            .accessibilityIdentifier("zotero.disconnect")
        }
    }

    // MARK: Destination mode

    @ViewBuilder
    private func destinationDoneSection(_ snapshot: ZoteroNoteSync.Snapshot) -> some View {
        if let destinationDone, snapshot.pageState == .sending, snapshot.enabled, snapshot.firstSend == nil {
            Section {
                Text("Connected. Your Margins will go to Zotero.")
                    .accessibilityIdentifier("marginDestination.zotero.connected")
                Button("Done", action: destinationDone)
                    .accessibilityIdentifier("marginDestination.zotero.done")
            }
        }
    }
}

/// "Connected as <username>" under the inline title, only once connected.
private struct ZoteroConnectedSubtitle: ViewModifier {
    let line: String?

    func body(content: Content) -> some View {
        if let line {
            content.navigationSubtitle(line)
        } else {
            content
        }
    }
}

/// "Your collections", with how many lists the listener follows from this library. It reads the stored lists through
/// the model only to load them, in its own small view, so a playback tick redraws this row and never the page or its
/// sheet.
private struct ZoteroCollectionsRow: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject var papers: PaperSourcesState
    let open: () -> Void

    private var followed: Int {
        guard let userID = papers.connection?.userID else { return 0 }
        return papers.records.filter { $0.source.zoteroUserID == userID }.count
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Text("Your collections").foregroundStyle(AppColors.text)
                Spacer(minLength: 8)
                Text(followed == 0 ? "None yet" : "\(followed) followed")
                    .foregroundStyle(AppColors.secondaryText)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("zotero.collections")
        .task { await papers.load(model: model) }
    }
}

// MARK: - Pieces

/// The not-connected picture: Margins go out as notes on each paper, papers come in from your collections, with a
/// sample Margin card that rises in, holds and fades on a 3.2 s cycle (still and shown under Reduce Motion).
struct ZoteroFlowPicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum SamplePhase: CaseIterable { case hidden, shown, fading }

    /// The card fades in, holds, fades out, and drops back down unseen.
    private static func sampleAnimation(into phase: SamplePhase) -> Animation {
        switch phase {
        case .shown: Animation.easeOut(duration: 0.5)
        case .fading: Animation.easeIn(duration: 0.4).delay(2.1)
        case .hidden: Animation.linear(duration: 0.2)
        }
    }

    /// Each phase lasts as long as its animation, delay included, as it did under PhaseAnimator.
    private static func sampleDuration(_ phase: SamplePhase) -> Duration {
        switch phase {
        case .shown: .milliseconds(500)
        case .fading: .milliseconds(2500)
        case .hidden: .milliseconds(200)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            step(symbol: "tray.and.arrow.up", title: "Margins go out", detail: "as notes on each paper")
            sample
                .padding(.leading, 54)
                .padding(.top, 8)
            Spacer().frame(height: 14)
            step(symbol: "tray.and.arrow.down", title: "Papers come in", detail: "from your collections")
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Zotero. Margins go out as notes on each paper. Papers come in from your collections.")
        .accessibilityIdentifier("zotero.flowPicture")
    }

    private var card: some View {
        ZoteroMarginCard(pageLabel: "P. 12", words: "The vagus route is the strongest evidence here.")
    }

    @ViewBuilder
    private var sample: some View {
        if reduceMotion {
            card
        } else {
            // Not PhaseAnimator, which animates the screen's own layout changes into the card's position too (#5991).
            LoopingPhases(SamplePhase.allCases, duration: Self.sampleDuration) { phase in
                card
                    .phaseStep(Self.sampleAnimation(into: phase)) { sample in
                        sample
                            .opacity(phase == .shown ? 1 : 0)
                            .offset(y: phase == .hidden ? 8 : 0)
                    }
            }
        }
    }

    private func step(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(AppColors.evergreen)
                .frame(width: 40, height: 40)
                .overlay(Circle().strokeBorder(AppColors.evergreen, lineWidth: 1.5))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline).foregroundStyle(AppColors.text)
                Text(detail).font(.footnote).foregroundStyle(AppColors.secondaryText)
            }
        }
    }
}

/// The key field and "Make a key on zotero.org" as one panel, so a refused key's stroke wraps all of it.
struct ZoteroKeyPanel: View {
    let title: String
    @Binding var key: String
    let isRefused: Bool
    let identifier: String
    let submit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "lock")
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
                AppSecureField(title, text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .accessibilityHint("The key stays on this iPhone and goes only to Zotero.")
                    .accessibilityIdentifier(identifier)
            }
            .frame(minHeight: 50)
            .padding(.horizontal, 16)
            Rectangle()
                .fill(AppColors.border)
                .frame(height: 0.5)
                .padding(.leading, 16)
                .accessibilityHidden(true)
            Link(destination: ZoteroConnectionInput.newKeyPage) {
                HStack(spacing: 4) {
                    Text("Make a key on zotero.org")
                    Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(AppColors.evergreen)
            .padding(.horizontal, 16)
            .accessibilityIdentifier("zotero.makeKey")
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppColors.panel))
        .overlay {
            if isRefused {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(AppColors.warningText, lineWidth: 1.5)
            }
        }
    }
}

/// zotero.org's three boxes to tick, as a picture in place of a footnote. A tap does nothing. One lead, "On zotero.org:",
/// wherever it shows (the Design's words, which its VoiceOver label repeats).
struct ZoteroCheckboxPicture: View {
    static let lead = "On zotero.org:"
    static let boxes = ["Allow library access", "Allow notes access", "Allow write access"]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(Self.lead).font(.caption).foregroundStyle(AppColors.secondaryText)
            ForEach(Self.boxes, id: \.self) { box in
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.square.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(AppColors.evergreen)
                    Text(box).font(.caption).foregroundStyle(AppColors.secondaryText)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("On zotero.org, turn on Allow library access, Allow notes access and Allow write access.")
        .accessibilityIdentifier("zotero.checkboxes")
    }
}

/// A Zotero page failure: an amber triangle and the words in `warningText`, never colour alone.
struct ZoteroWarningLine: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(AppColors.warningText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The switch's caption: a spinner while sending, `wifi.slash` offline, a triangle for a failure.
struct ZoteroCaptionLine: View {
    let caption: ZoteroCaption

    var body: some View {
        if let text = caption.text() {
            HStack(spacing: 6) {
                if caption.showsProgress {
                    ProgressView().controlSize(.mini)
                } else if caption.showsOfflineGlyph {
                    Image(systemName: "wifi.slash").accessibilityHidden(true)
                } else if caption.isFailure {
                    Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                }
                Text(text)
            }
            .font(.footnote)
            .foregroundStyle(caption.isFailure ? AppColors.warningText : AppColors.secondaryText)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("zotero.caption")
        }
    }
}
