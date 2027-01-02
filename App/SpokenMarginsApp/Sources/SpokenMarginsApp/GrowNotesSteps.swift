import SwiftUI
import QuickLook
import SessionKit
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// "Grow your notes" (#6004, Design comment of 2026-12-08): one Margin, seen as a finished note, then it is in the vault.
// Screen 1 "Your note" (the paper, then "Where are your notes?"), "Which vault?", and Screen 2 "It's in My Vault" with the
// pictured choice. The rules (where files go, links, the same folder again) are `NotesPlace` and `GrownNotesWriter` in
// SessionKit; the coordinator runs them. This file is the screens, the "connected first" and "landed" variants, and a grown
// folder's page in Settings.

/// The screens after "My notes", or opened straight from #6008's Grow your notes and from Settings.
struct GrowNotesFlow: View {
    let model: Gate1AppModel
    @ObservedObject var marginOutput: MarginOutputCoordinator
    /// From Settings: no paper, and the folder is connected first (nothing is written until a Margin arrives).
    let fromSettings: Bool
    /// Opened on this screen (startAt `.note`): there is no question behind it to go back to.
    let hidesBack: Bool
    let done: () -> Void

    struct Written: Equatable {
        var pick: MarginOutputCoordinator.GrownPick
        var fileName: String?
        /// Still writing after 10 s: "On its way to My Vault", and the normal pass finishes it.
        var onItsWay = false
        /// Connected before the first Margin, or from Settings: nothing written yet.
        var connectedFirst = false
    }

    private enum Phase: Equatable {
        case question
        case whichVault([String])
        case written(Written)
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @State private var phase = Phase.question
    @State private var margin: Interjection?
    @State private var paper: GrownNotePreview?
    @State private var paperItemID: String?
    @State private var route = NotesPlace.Route.obsidian
    @State private var choosingFolder = false
    @State private var pickedURL: URL?
    /// The tapped row shows a spinner once the write has taken over 1 s.
    @State private var busyRoute: NotesPlace.Route?
    @State private var working = false
    @State private var failure: String?
    /// Set once delivery has been switched on by a write, so the landed variant (connected first, then the first Margin
    /// heard) is decided once, at appear.
    @State private var landed: GrownNotesDestination?
    @State private var started = false

    /// Connected before the first Margin: from Settings, or with no Margin to show.
    private var connectsFirst: Bool { fromSettings || margin == nil }

    var body: some View {
        Group {
            switch phase {
            case .question:
                GrowNotesQuestionScreen(
                    paper: fromSettings ? nil : paper,
                    // The Margin as it is now, not as it was when the screen opened: the wave, "Turn it into text" and the
                    // paper follow its words and its transcription as they change (the onReceive below).
                    margin: fromSettings ? nil : margin,
                    landed: landed,
                    busyRoute: busyRoute,
                    failure: failure,
                    model: model,
                    choose: { picked in
                        guard !working else { return }
                        failure = nil
                        route = picked
                        choosingFolder = true
                    },
                    openLanded: openLanded,
                    done: done
                )
                .navigationBarBackButtonHidden(hidesBack)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(landed != nil ? "Done" : (fromSettings ? "Cancel" : "Not now"), action: done)
                            .accessibilityIdentifier("growNotes.notNow")
                    }
                }
            case .whichVault(let vaults):
                GrowNotesWhichVaultScreen(vaults: vaults) { vault in
                    guard let pickedURL else { return }
                    Task { await picked(pickedURL, chosenVault: vault) }
                }
                .navigationBarBackButtonHidden(true)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back", systemImage: "chevron.backward") { phase = .question }
                            .accessibilityIdentifier("growNotes.whichVault.back")
                    }
                }
            case .written(let written):
                GrowNotesWrittenScreen(
                    written: written,
                    marginOutput: marginOutput,
                    itemID: paperItemID ?? margin?.itemId,
                    marginID: margin?.sessionScopedId,
                    done: done
                )
                .navigationBarBackButtonHidden(true)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .background(AppColors.bone.ignoresSafeArea())
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                pickedURL = url
                Task { await picked(url, chosenVault: nil) }
            case .failure(let error):
                failure = ListenerErrorText.line(prefix: "Folder selection failed:", error: error)
            }
        }
        .task {
            guard !started else { return }
            started = true
            if !fromSettings { margin = model.marginDestinationMargin.map(currentMargin) }
            if !fromSettings, margin != nil {
                landed = marginOutput.everyMarginFolders.first { $0.isEnabled }  // never a project (#6061)
            }
            await followPaper()
        }
        // The model is not observed here, so its Margins are watched: a change to this Margin's words or transcription
        // (words arriving after "Turn it into text", or a failed transcription) redraws the screen and restarts the
        // paper below, so the paper never shows a different note from the one written.
        .onReceive(model.$marginRows) { rows in
            guard !fromSettings, let margin,
                  let now = rows.first(where: { $0.interjection.sessionScopedId == margin.sessionScopedId })?.interjection,
                  GrownNote.paperChanged(from: margin, to: now) else { return }
            self.margin = now
        }
        .task(id: paperKey) {
            guard started else { return }
            await followPaper()
        }
    }

    private var paperKey: String {
        guard let margin else { return "" }
        return margin.transcriptionStatus + "|" + (margin.cleanedTranscript ?? margin.transcript ?? margin.displayText ?? "")
    }

    /// Screen 1's paper, read from the same values the note is written from, and read again while the words are still
    /// being made, so they replace the wave when they arrive.
    private func followPaper() async {
        guard !fromSettings, let margin else { return }
        for _ in 0..<90 {
            if let found = await marginOutput.grownPreview(itemID: margin.itemId, marginKey: margin.sessionScopedId) {
                paper = GrownNote.preview(item: found.item, margin: found.margin)
                paperItemID = found.item.id
                if found.margin.usableWords != nil { return }
            }
            guard GrowNotesQuestionScreen.wordsBeingMade(margin: self.margin) else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    private func currentMargin(_ margin: Interjection) -> Interjection {
        model.marginRows.first { $0.interjection.sessionScopedId == margin.sessionScopedId }?.interjection ?? margin
    }

    private func picked(_ url: URL, chosenVault: String?) async {
        guard !working else { return }
        working = true
        defer { working = false }
        failure = nil
        // From Settings only Margins from now on, unless "Send my earlier Margins too" is ticked on the next screen.
        let outcome = await marginOutput.pickGrownFolder(url, route: route, chosenVault: chosenVault,
                                                         marginsSince: connectsFirst ? Date() : nil)
        switch outcome {
        case .chooseVault(let vaults):
            phase = .whichVault(vaults)
        case .failed(let message):
            phase = .question
            failure = message
        case .picked(let pick):
            guard !connectsFirst, let margin else {
                phase = .written(Written(pick: pick, connectedFirst: true))
                return
            }
            await writeFirst(pick, margin: margin)
        }
    }

    /// The first note, before delivery is on. Over 1 s, the tapped row shows a spinner; over 10 s, Screen 2 appears anyway
    /// with "On its way" and the normal pass finishes the write.
    private func writeFirst(_ pick: MarginOutputCoordinator.GrownPick, margin: Interjection) async {
        let tapped = route
        let spinner = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            busyRoute = tapped
        }
        let watchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            // Only a folder this pick made: a folder picked again stays as the listener left it (#5641).
            if pick.created { marginOutput.startGrownDelivery(pick.destinationID) }
            withMotion(.easeOut(duration: 0.3)) { phase = .written(Written(pick: pick, onItsWay: true)) }
        }
        let result = await marginOutput.writeFirstGrownNote(pick, itemID: margin.itemId, marginKey: margin.sessionScopedId)
        spinner.cancel()
        watchdog.cancel()
        busyRoute = nil
        if case .written = phase { return }
        switch result {
        case .success(let fileName):
            withMotion(.easeOut(duration: 0.3)) { phase = .written(Written(pick: pick, fileName: fileName)) }
        case .failure(let failed):
            // The destination is removed again, but only if this pick created it.
            if pick.created { marginOutput.removeGrown(pick.destinationID) }
            phase = .question
            failure = failed.message
        }
    }

    /// The landed variant's Open: writes this item's note now if the pass hasn't yet, then opens it.
    private func openLanded() {
        guard let landed, let margin else { return }
        Task {
            let pick = MarginOutputCoordinator.GrownPick(
                destinationID: landed.id, created: false, name: landed.name, notesFolderName: NotesPlace.folderName, alreadyWriting: true
            )
            _ = await marginOutput.writeFirstGrownNote(pick, itemID: margin.itemId, marginKey: margin.sessionScopedId)
            let target = await marginOutput.finishGrown(landed.id, shape: nil, firstWrite: false, itemID: margin.itemId, marginKey: margin.sessionScopedId)
            GrowNotesOpener.open(target, with: openURL, fallback: { _ in })
            done()
        }
    }
}

// MARK: - Screen 1: Your note

struct GrowNotesQuestionScreen: View {
    let paper: GrownNotePreview?
    let margin: Interjection?
    /// Connected first, then the first Margin heard: no question, "It's in My Vault" and Open.
    let landed: GrownNotesDestination?
    let busyRoute: NotesPlace.Route?
    let failure: String?
    let model: Gate1AppModel
    let choose: (NotesPlace.Route) -> Void
    let openLanded: () -> Void
    let done: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL

    static let obsidianCaption = "Choose your vault, then tap Open"

    /// Spoken, still being transcribed, and iOS allows it: the words line shows the wave until they arrive.
    static func wordsBeingMade(margin: Interjection?) -> Bool {
        guard let margin, margin.transcriptionStatus == "pending" else { return false }
        return SpeechRecognitionAccess.isAuthorized
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let paper {
                    GrowNotesPaper(preview: paper, wordsBeingMade: Self.wordsBeingMade(margin: margin))
                        .riseIn()
                    if !paper.hasWords, !Self.wordsBeingMade(margin: margin), let margin {
                        Button { turnIntoText(margin) } label: {
                            Text("Turn it into text")
                                .font(.body.weight(.medium))
                                .foregroundStyle(AppColors.evergreen)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 8)
                            .accessibilityIdentifier("growNotes.turnIntoText")
                            .riseIn(delay: 0.3)
                    }
                }
                if let landed {
                    landedPart(landed)
                        .riseIn(delay: paper == nil ? 0 : 0.3)
                } else {
                    questionPart
                        .riseIn(delay: paper == nil ? 0 : 0.3)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 34)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var questionPart: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Where are your notes?")
                .font(.system(.title2, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .screenTitle()
                .padding(.top, paper == nil ? 8 : 30)
            VStack(spacing: 0) {
                GrowNotesPlaceRow(symbol: "point.3.connected.trianglepath.dotted", title: "Obsidian", caption: Self.obsidianCaption,
                                  busy: busyRoute == .obsidian, identifier: "growNotes.place.obsidian") { choose(.obsidian) }
                GrowNotesPlaceDivider()
                GrowNotesPlaceRow(symbol: "folder", title: "Another folder", caption: nil,
                                  busy: busyRoute == .anotherFolder, identifier: "growNotes.place.folder") { choose(.anotherFolder) }
                GrowNotesPlaceDivider()
                NavigationLink {
                    // Today's Readwise step, unchanged; the flow ends there.
                    ReadwiseConnectStep(sync: model.readwiseHighlightSync, done: done)
                        .miniPlayerKeepOut()
                } label: {
                    GrowNotesPlaceRowLabel(symbol: "books.vertical", title: "Readwise", caption: nil, busy: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("growNotes.place.readwise")
                GrowNotesPlaceDivider()
                NavigationLink {
                    // Zotero's page in destination mode (#4342 Design, Flow step 8): connect, or its sending section,
                    // then Done; a key that can write turns sending on.
                    ZoteroSettingsScreen(destinationDone: done)
                        .miniPlayerKeepOut()
                } label: {
                    GrowNotesPlaceRowLabel(symbol: "text.book.closed", title: "Zotero", caption: nil, busy: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("growNotes.place.zotero")
            }
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14))
            if let failure {
                Label {
                    Text(failure).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .font(.subheadline)
                .foregroundStyle(AppColors.warningText)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("growNotes.failure")
            }
        }
    }

    private func landedPart(_ destination: GrownNotesDestination) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("It’s in \(destination.name)")
                .font(.system(.title2, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .screenTitle()
                .padding(.top, 30)
            Button(action: openLanded) {
                Text(destination.linksNotes && MarginOutputCoordinator.obsidianInstalled
                     ? "Open in Obsidian" : "Show in Files")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .filledActionButton()
            .controlSize(.large)
            .accessibilityIdentifier("growNotes.landed.open")
        }
    }

    /// Not asked yet, or declined on our card: Yes through `SpeechAskController`, and iOS's prompt. Denied in iOS: the app's
    /// page in iOS Settings. Allowed but failed: transcribe again.
    private func turnIntoText(_ margin: Interjection) {
        switch SpeechRecognitionAccess.state {
        case .notDetermined:
            SpeechAskController.shared.yes(model: model)
        case .denied, .restricted:
            #if canImport(UIKit)
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            #endif
        case .authorized:
            _ = model.retryWaitingTranscriptions(identities: [Gate1AppModel.marginIdentity(margin)])
        }
    }
}

/// The finished note, drawn from `GrownNote.preview`: a picture, no taps.
struct GrowNotesPaper: View {
    let preview: GrownNotePreview
    let wordsBeingMade: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let corners = UnevenRoundedRectangle(
        topLeadingRadius: 6, bottomLeadingRadius: 6, bottomTrailingRadius: 6, topTrailingRadius: 26, style: .continuous
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(preview.title)
                .font(.system(.title2, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .padding(.bottom, 16)
            if wordsBeingMade && !preview.hasWords {
                GrowNotesWave()
                    .frame(height: 26)
            } else {
                Text(preview.words)
                    .font(.system(size: 19))
                    .foregroundStyle(preview.hasWords ? AppColors.text : AppColors.evergreen)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 6)
                    .mask(fade)
            }
            if preview.hasWords {
                Text(preview.place)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppColors.evergreen)
                    .padding(.top, 8)
            }
            Spacer(minLength: 18)
            if let from = preview.from {
                Text(from)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
            }
        }
        .padding(EdgeInsets(top: 24, leading: 22, bottom: 20, trailing: 22))
        .frame(maxWidth: .infinity, minHeight: 232, alignment: .topLeading)
        .background(AppColors.panel, in: Self.corners)
        .overlay { Self.corners.strokeBorder(AppColors.border, lineWidth: 0.75) }
        // The mockup's soft shadow is the dark ink at 9%; the fixed evergreen token is that ink, in both appearances.
        .shadow(color: AppColors.listeningBackground.opacity(0.09), radius: 13, y: 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("growNotes.paper")
    }

    /// Long words fade out over the last line rather than stopping hard. A mask: only its alpha counts, so it is opaque
    /// (kept) or clear (faded), never a drawn colour.
    private var fade: some View {
        LinearGradient(stops: [.init(color: .black, location: 0.78), .init(color: preview.words.count > 220 ? .clear : .black, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }

    /// "Your note. The Quiet Engine. <words>. From Harbor Review."
    private var accessibilityText: String {
        var parts = ["Your note", preview.title, wordsBeingMade && !preview.hasWords ? "Words on their way" : preview.words]
        if let from = preview.from { parts.append(from) }
        return parts.joined(separator: ". ") + "."
    }
}

/// The words still being made: a small wave, still under Reduce Motion.
struct GrowNotesWave: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let heights: [CGFloat] = [0.35, 0.7, 1, 0.6, 0.85, 0.45, 0.75, 0.5]

    var body: some View {
        Group {
            if reduceMotion {
                bars(at: nil)
            } else {
                TimelineView(.periodic(from: .now, by: 1.0 / 15)) { timeline in
                    bars(at: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func bars(at time: TimeInterval?) -> some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(Self.heights.indices, id: \.self) { index in
                let swing = time.map { 0.55 + 0.45 * abs(sin($0 * 3 + Double(index) * 0.8)) } ?? 1
                Capsule()
                    .fill(AppColors.ochre)
                    .frame(width: 4, height: max(4, 26 * Self.heights[index] * swing))
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

/// A place row: symbol, title, the one caption, a chevron, or a spinner while its write takes over 1 s.
struct GrowNotesPlaceRow: View {
    let symbol: String
    let title: String
    let caption: String?
    let busy: Bool
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            GrowNotesPlaceRowLabel(symbol: symbol, title: title, caption: caption, busy: busy)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

struct GrowNotesPlaceRowLabel: View {
    let symbol: String
    let title: String
    let caption: String?
    let busy: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // Symbol and chevron sit above the words, which get the whole row: beside them "Obsidian" broke in two
                // on a small iPhone (#6918).
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        glyph
                        Spacer(minLength: 8)
                    }
                    words
                }
                // Laid over, not in the row, so VoiceOver still says the words before "Writing your note".
                .overlay(alignment: .topTrailing) { trailing }
                .padding(.vertical, 12)
            } else {
                HStack(spacing: 14) {
                    glyph
                    words
                    Spacer(minLength: 8)
                    trailing
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var glyph: some View {
        Image(systemName: symbol)
            .slotGlyphFont(20)
            .foregroundStyle(AppColors.evergreen)
            .frame(width: 26)
            .accessibilityHidden(true)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).foregroundStyle(AppColors.text)
            if let caption { Text(caption).font(.footnote).foregroundStyle(AppColors.secondaryText) }
        }
    }

    @ViewBuilder private var trailing: some View {
        if busy {
            ProgressView().accessibilityLabel("Writing your note")
        } else {
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityHidden(true)
        }
    }
}

/// The line between two place rows: from the words' edge, which at accessibility sizes is the symbol's.
struct GrowNotesPlaceDivider: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Divider().padding(.leading, dynamicTypeSize.isAccessibilitySize ? 14 : 54)
    }
}

// MARK: - Which vault?

struct GrowNotesWhichVaultScreen: View {
    let vaults: [String]
    let choose: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Which vault?")
                    .font(.system(.largeTitle, design: .serif).weight(.bold))
                    .foregroundStyle(AppColors.text)
                    .screenTitle()
                VStack(spacing: 0) {
                    ForEach(Array(vaults.enumerated()), id: \.offset) { index, vault in
                        if index > 0 { GrowNotesPlaceDivider() }
                        GrowNotesPlaceRow(symbol: "point.3.connected.trianglepath.dotted", title: vault, caption: nil, busy: false,
                                          identifier: "growNotes.vault.\(index)") { choose(vault) }
                    }
                }
                .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14))
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
        }
    }
}

// MARK: - Screen 2: It's in My Vault

struct GrowNotesWrittenScreen: View {
    let written: GrowNotesFlow.Written
    @ObservedObject var marginOutput: MarginOutputCoordinator
    let itemID: String?
    /// `Interjection.sessionScopedId`: the notes name a Margin by nothing less (#7232).
    let marginID: String?
    let done: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var shape: GrownNotesShape?
    @State private var sendEarlier = false
    @State private var earlierCount = 0
    @State private var finished = false
    @State private var quickLook: URL?
    @State private var loaded = false

    private var destination: GrownNotesDestination? { marginOutput.grownDestination(written.pick.destinationID) }

    private var opensInObsidian: Bool {
        guard let destination else { return false }
        return destination.linksNotes && MarginOutputCoordinator.obsidianInstalled
    }

    /// A folder already set up, picked again from Settings or with no Margin to place (#5641): "Already set up", its
    /// state, and leaving changes nothing but a tapped picture.
    private var isAlready: Bool { written.pick.isAlreadySetUp(connectedFirst: written.connectedFirst) }

    /// The picked folder delivers now (nil once it is gone). Read live, so Start Delivery's effect shows at once.
    private var delivers: Bool? { marginOutput.pickedFolderDelivers(written.pick.destinationID) }

    /// Frame 5 of #5641's Design: a first Margin's note written into a paused folder picked again.
    private var showsLandedStart: Bool { !written.connectedFirst && !written.pick.created && delivers == false }

    private var title: String {
        if isAlready { return written.pick.name }
        if written.connectedFirst { return "\(written.pick.name) is ready" }
        if written.onItsWay { return "On its way to \(written.pick.name)" }
        return "It’s in \(written.pick.name)"
    }

    /// "Spoken Margins › The Quiet Engine": the note's real place, " 2" included.
    private var placeLine: String {
        guard let fileName = written.fileName, !written.connectedFirst else { return written.pick.notesFolderName }
        let stem = fileName.hasSuffix(".md") ? String(fileName.dropLast(3)) : fileName
        return written.pick.notesFolderName + " › " + stem
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if isAlready {
                    Text("Already set up")
                        .font(.system(size: dynamicTypeSize.isAccessibilitySize ? 20 : 12, weight: .bold))
                        .textCase(.uppercase)
                        .foregroundStyle(AppColors.evergreen)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("growNotes.already.eyebrow")
                }
                Text(title)
                    .font(.system(size: dynamicTypeSize.isAccessibilitySize ? 44 : 32, weight: .bold, design: .serif))
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .screenTitle()
                    .accessibilityLabel(titleForVoiceOver)
                    .accessibilityIdentifier("growNotes.written.title")
                Label {
                    Text(placeLine).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "folder").foregroundStyle(AppColors.evergreen)
                }
                .font(.callout)
                .foregroundStyle(AppColors.secondaryText)
                .padding(.top, 10)
                .accessibilityHidden(isAlready)
                .accessibilityIdentifier("growNotes.written.place")
                if isAlready, let delivers {
                    GrowNotesDeliveryLabel(delivers: delivers)
                        .padding(.top, 12)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("growNotes.already.status")
                } else if showsLandedStart {
                    let row = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(spacing: 10))
                    row {
                        GrowNotesDeliveryLabel(delivers: false)
                        landedStartButton
                    }
                    .padding(.top, 12)
                }
                Text(heading)
                    .font(.system(.title2, design: .serif).weight(.bold))
                    .foregroundStyle(AppColors.text)
                    .screenTitle()
                    .padding(.top, dynamicTypeSize.isAccessibilitySize ? 16 : 44)
                    .padding(.bottom, 12)
                GrowNotesShapeChoice(selected: shape) { picked in shape = picked }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) { bottom }
        .toolbar {
            if !showsDoneAtBottom {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { leave(opening: false) }
                        .accessibilityIdentifier("growNotes.done")
                }
            }
        }
        .quickLookPreview($quickLook)
        .onChange(of: quickLook) { _, now in
            if now == nil, finished { done() }
        }
        .task {
            guard !loaded else { return }
            loaded = true
            // A folder switched over from before shows the two pictures, neither ticked; a new one has "A note per source".
            if let destination { shape = destination.shapeChosen ? destination.shape : nil }
            // A folder picked again keeps the Margins it covers: no "Send earlier" (#5641).
            if written.connectedFirst, !isAlready { earlierCount = await marginOutput.grownEarlierMarginCount() }
        }
        // A swipe down applies the choice too.
        .onDisappear { leaveQuietly() }
    }

    /// The already variant reads as one element: "Already set up: My Vault, Spoken Margins folder, delivering".
    private var titleForVoiceOver: String {
        guard isAlready else { return title }
        let state = delivers.map { $0 ? ", delivering" : ", paused" } ?? ""
        return "Already set up: \(written.pick.name), \(written.pick.notesFolderName) folder\(state)"
    }

    private var heading: String {
        if isAlready { return "How the next Margins arrive" }
        return written.connectedFirst ? "How should Margins arrive?" : "And the next ones?"
    }

    private var showsDoneAtBottom: Bool { (written.connectedFirst && !isAlready) || written.onItsWay }

    /// Frame 5's plain Start Delivery beside the Paused label. The screen stays; the label goes once it delivers.
    private var landedStartButton: some View {
        Button {
            marginOutput.startPickedAgain(written.pick.destinationID, shape: nil)
        } label: {
            Text("Start Delivery")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.evergreen)
                .minimumTapTarget()
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("growNotes.landed.start")
    }

    @ViewBuilder
    private var bottom: some View {
        if isAlready {
            // Delivering: nothing here, Done is top right. Paused: Start Delivery, Settings' own words.
            if delivers == false {
                Button {
                    startDelivery()
                } label: {
                    Text("Start Delivery")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: dynamicTypeSize.isAccessibilitySize ? 84 : 50)
                }
                .filledActionButton()
                .accessibilityIdentifier("growNotes.already.start")
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .background(AppColors.bone)
            }
        } else {
            bottomActions
        }
    }

    private var bottomActions: some View {
        VStack(spacing: 4) {
            if written.connectedFirst, earlierCount > 0 {
                Button {
                    sendEarlier.toggle()
                } label: {
                    Label("Send my \(earlierCount) earlier \(earlierCount == 1 ? "Margin" : "Margins") too",
                          systemImage: sendEarlier ? "checkmark.circle.fill" : "circle")
                        .font(.body.weight(.medium))
                        .foregroundStyle(AppColors.evergreen)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(sendEarlier ? [.isSelected] : [])
                .accessibilityIdentifier("growNotes.sendEarlier")
            }
            Button {
                leave(opening: !showsDoneAtBottom)
            } label: {
                Text(showsDoneAtBottom ? "Done" : (opensInObsidian ? "Open in Obsidian" : "Show in Files"))
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: dynamicTypeSize.isAccessibilitySize ? 84 : 50)
            }
            .filledActionButton()
            .accessibilityIdentifier("growNotes.open")
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(AppColors.bone)
    }

    /// Either button: the choice is applied, then (for Open) the link is built, so it lands on the note that results.
    private func leave(opening: Bool) {
        guard !finished else { return }
        finished = true
        let id = written.pick.destinationID
        let chosen = shape
        let firstWrite = !written.connectedFirst && !written.onItsWay && !written.pick.alreadyWriting
        let send = written.connectedFirst ? sendEarlier : nil
        let item = itemID
        let marginID = marginID
        if marginOutput.leaveOldFolder(id, shape: chosen) {
            done()
            return
        }
        // A folder picked again (#5641 rule 1): a tapped picture applies and nothing else changes. Open lands on the note
        // `writeFirstGrownNote` already wrote.
        if !written.pick.created {
            marginOutput.keepGrown(id, shape: chosen)
            guard opening, let marginID else { done(); return }
            Task {
                let target = await marginOutput.grownOpenTarget(id, marginKey: marginID)
                GrowNotesOpener.open(target, with: openURL) { file in
                    if let file { quickLook = file } else { done() }
                }
            }
            return
        }
        Task {
            let target = await marginOutput.finishGrown(id, shape: chosen, firstWrite: firstWrite, sendEarlier: send,
                                                       itemID: item, marginKey: opening ? marginID : nil)
            guard opening else { return }
            GrowNotesOpener.open(target, with: openURL) { file in
                if let file { quickLook = file } else { done() }
            }
        }
        if !opening { done() }
    }

    /// Start Delivery on a paused folder picked again (rule 3): `finished` first, so leaving does nothing more, then a
    /// tapped picture and delivery, and the flow closes.
    private func startDelivery() {
        guard !finished else { return }
        finished = true
        marginOutput.startPickedAgain(written.pick.destinationID, shape: shape)
        done()
    }

    private func leaveQuietly() {
        guard !finished else { return }
        finished = true
        let id = written.pick.destinationID
        let chosen = shape
        let firstWrite = !written.connectedFirst && !written.onItsWay && !written.pick.alreadyWriting
        let send = written.connectedFirst ? sendEarlier : nil
        if marginOutput.leaveOldFolder(id, shape: chosen) { return }
        if !written.pick.created { marginOutput.keepGrown(id, shape: chosen); return }
        Task { await marginOutput.finishGrown(id, shape: chosen, firstWrite: firstWrite, sendEarlier: send) }
    }
}

/// "Delivering" or "Paused", in Settings' state words (`MarginOutputDestinationState`), glyph and word always both shown (#5641).
/// Paused is drawn in text, not secondaryText: secondaryText on its own 14% fill over bone is 4.1:1 in light mode
/// (`AppColorContrastAudit.tintedFillPairs`, "notes folder paused label").
struct GrowNotesDeliveryLabel: View {
    let delivers: Bool

    var body: some View {
        Label(delivers ? "Delivering" : "Paused", systemImage: delivers ? "arrow.up.right" : "pause.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(delivers ? AppColors.evergreen : AppColors.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(delivers ? AppColors.softGreen : AppColors.secondaryText.opacity(0.14), in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Opening the note: Obsidian's link, or the Files app on the file; if Files won't open it, Quick Look. `fallback` runs once:
/// with the file to show in Quick Look, or nil when something opened (or there was nothing to open).
enum GrowNotesOpener {
    @MainActor
    static func open(_ target: MarginOutputCoordinator.GrownOpenTarget, with openURL: OpenURLAction, fallback: @escaping (URL?) -> Void) {
        if let obsidian = target.obsidian {
            openURL(obsidian) { accepted in
                if accepted { fallback(nil) } else { openInFiles(target.file, with: openURL, fallback: fallback) }
            }
            return
        }
        openInFiles(target.file, with: openURL, fallback: fallback)
    }

    @MainActor
    private static func openInFiles(_ file: URL?, with openURL: OpenURLAction, fallback: @escaping (URL?) -> Void) {
        guard let file, let files = GrownNote.filesURL(for: file) else { fallback(nil); return }
        openURL(files) { accepted in fallback(accepted ? nil : file) }
    }
}

// MARK: - Settings: a grown folder

/// A grown folder's page: the two pictures in place of the Shape rows (neither ticked until one is picked; picking one
/// changes only later Margins), then delivery. Drawn inside `MarginOutputDestinationScreen`'s Form.
struct GrownNotesDestinationSections: View {
    @ObservedObject var coordinator: MarginOutputCoordinator
    let id: String
    /// Its folder picker and Remove question open from the destination screen, outside its Form (#5615): on these
    /// sections they closed whenever the Form re-hosted the rows, the #5610 class.
    @Environment(\.listRowPresenter) private var presenter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Where the notes folder sits ("My Vault", "iCloud Drive"), read once the page appears.
    @State private var place: String?
    /// The folder's older `Margin-<digest>.md` notes, for "Rename N Notes" (#5551).
    @State private var olderNotes: OlderNotesCount?
    /// Counts them; `OlderNotesSection.load` when nil. A test's own count, so it can show the card appears.
    var countOlderNotes: (@MainActor () async -> OlderNotesCount?)? = nil

    var body: some View {
        if let row = coordinator.grownRows.first(where: { $0.id == id }) {
            let notesFolderName = row.destination.notesFolderName(pickedName: row.folderName)
            // #5551: a notes folder renamed or moved in Files leads the page; otherwise the older notes still named by code.
            if !row.needsAccess {
                if row.folderMissing {
                    GrownMissingFolderSection(coordinator: coordinator, id: id, notesFolderName: notesFolderName)
                } else {
                    OlderNotesSection(coordinator: coordinator, id: id, count: olderNotes)
                }
            }
            Section("Destination") {
                VStack(alignment: .leading, spacing: 2) {
                    Label {
                        Text(notesFolderName)
                    } icon: {
                        Image(systemName: "folder").foregroundStyle(row.folderMissing ? AppColors.secondaryText : AppColors.evergreen)
                    }
                    if let place {
                        Text("In \(place)").font(.footnote).foregroundStyle(AppColors.secondaryText)
                    }
                }
                .accessibilityElement(children: .combine)
                .task(id: [notesFolderName, row.folderName].joined(separator: "|")) { place = coordinator.grownNotesPlace(id) }
                // The older notes are counted here, on a row that is always there, never on their own hidden section (#6255).
                // Re-counted when the page flips after a switch, the folder's record changes or the folder can be reached again.
                .task(id: [id, row.destination.notesSubfolder ?? "", row.destination.vaultName ?? "",
                           "\(row.needsAccess)", "\(row.folderMissing)"].joined(separator: "|")) {
                    let reachable = !row.needsAccess && !row.folderMissing // the section shows only then
                    let counted: OlderNotesCount? = if !reachable {
                        nil
                    } else if let countOlderNotes {
                        await countOlderNotes()
                    } else {
                        await OlderNotesSection.load(coordinator: coordinator, id: id)
                    }
                    withMotion { olderNotes = counted }
                }
                Button(row.needsAccess ? "Reselect Folder" : "Change Folder", systemImage: "folder.badge.gearshape") { chooseFolder() }
                if row.needsAccess { FailureMessageLabel("Needs folder access").font(.footnote) }
            }
            Section {
                GrowNotesShapeChoice(selected: row.destination.shapeChosen ? row.destination.shape : nil) { shape in
                    coordinator.setGrownShape(of: id, shape)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                if row.destination.shape == .margin {
                    Toggle("Include the passage before it", isOn: Binding(
                        get: { row.destination.includesContext },
                        set: { coordinator.setGrownIncludesContext(of: id, $0) }
                    ))
                }
            } header: {
                Text("How Margins arrive")
            } footer: {
                Text("A change applies to Margins from now on. Margins already in a note stay there.")
            }
            Section("Delivery") {
                // A missing notes folder says so in its own card above, with Choose It Again and Make a New Folder.
                if !row.folderMissing || row.needsAccess {
                    StatusMessageText(message: row.status.message, isFailure: row.status.isFailure)
                }
                if row.folderMissing && row.needsAccess {
                    Button("Try Again") { coordinator.retryGrown(id) }
                        .accessibilityIdentifier("settings.grownNotes.tryAgain")
                }
                Button(row.destination.isEnabled ? "Pause" : "Start Delivery") {
                    coordinator.setGrownEnabled(id, !row.destination.isEnabled)
                }
                .disabled(row.needsAccess && !row.destination.isEnabled)
                Button("Remove Destination", role: .destructive) { confirmRemove(row.destination.name) }
            }
            obsidianSection(row)
        }
    }

    /// The older folder's Obsidian section (#5553), last on the page so nothing above it moves (#6356). Always there; the
    /// switch is disabled, not hidden, while the folder can't be reached (#6478). No person-notes switch: the grown writer
    /// writes no notes for people.
    private func obsidianSection(_ row: MarginOutputCoordinator.GrownRow) -> some View {
        Section {
            Toggle(isOn: Binding(
                get: { row.destination.linksNotes },
                set: { on in withMotion(.easeOut(duration: 0.45)) { coordinator.setGrownLinks(of: id, linksNotes: on) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Link notes for Obsidian")
                    Text(MarginNoteCoverage.linkNotesLine)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                }
            }
            .disabled(row.needsAccess || row.folderMissing)
            .accessibilityIdentifier("settings.grownNotes.linkNotes")
            if !dynamicTypeSize.isAccessibilitySize {
                ObsidianLinksPreview(linked: row.destination.linksNotes, people: false)
            }
        } header: {
            Text("Obsidian")
        } footer: {
            Text(MarginNoteCoverage.editedNotesFooter)
        }
    }

    private func chooseFolder() {
        let coordinator = coordinator, id = id
        presenter?.pickFolder { result in
            switch result {
            case .success(let url): Task { await coordinator.replaceGrownFolder(of: id, with: url) }
            case .failure(let error): coordinator.reportFolderPickFailure(error)
            }
        }
    }

    private func confirmRemove(_ name: String) {
        let coordinator = coordinator, id = id
        presenter?.confirm(
            "Remove \(name)?",
            message: "Notes already written stay in the folder. Your Margins stay in the Library.",
            choices: [("Remove Destination", .destructive, { coordinator.removeGrown(id) })])
    }
}
