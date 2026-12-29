import SwiftUI
import SessionKit
import UniformTypeIdentifiers

/// #6008: the parts of the first screen. Screen 1 is the four ink pictures; screen 2 is something to hear; screen 3 is
/// a path's files. `FirstRunPickScreen` picks the step and owns the sheets.

/// The top row: the guide's eyebrow or Back on the left, Skip or Close on the right.
struct FirstRunTopRow: View {
    @ObservedObject var guide: FirstRunGuideModel
    /// Set on the second and third screens, which go back to the pictures.
    var back: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center) {
            if let back {
                Button(action: back) { TapTargetIcon(systemName: "chevron.left") }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("firstRun.back")
            } else if guide.pickEyebrowShows,
                      let eyebrow = guide.guide.eyebrow(accessibilitySize: dynamicTypeSize.isAccessibilitySize) {
                Text(eyebrow.uppercased())
                    .font(.caption.weight(.bold))
                    .tracking(1.15)
                    .foregroundStyle(AppColors.evergreen)
                    .accessibilityLabel(guide.guide.accessibilityLabel ?? eyebrow)
            }
            Spacer(minLength: 12)
            Button(action: guide.skip) {
                Text(guide.pickMode == .first ? "Skip" : "Close").frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .accessibilityLabel(guide.pickMode == .first ? "Skip the guide" : "Close")
            .accessibilityIdentifier("firstRun.skip")
        }
        .frame(minHeight: 52)
    }
}

/// Screen 1: two by two, one picture playing at a time, then Just listen. No title and no sentence.
struct FirstRunPicturesView: View {
    @ObservedObject var guide: FirstRunGuideModel
    let stage: InkJourneyStage
    let namespace: Namespace.ID
    /// The height the screen has, so both rows and Just listen fit without scrolling where they can.
    let height: CGFloat
    let pick: (FirstRunPath) -> Void
    let justListen: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var accessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }
    private var landscape: Bool { verticalSizeClass == .compact }
    private var wide: Bool { horizontalSizeClass == .regular && !landscape }
    /// Under 180 pt the screen scrolls instead.
    private var pictureHeight: CGFloat {
        if landscape { return max(150, height - 190) }
        // The top padding, top row, the gap under it, the two label bands, the gap between rows, Just listen, the bottom
        // room, and 16 pt so Just listen doesn't sit on the edge of a small phone.
        let room = (height - 8 - 52 - 10 - 2 * 58 - 12 - 56 - 20 - 16) / 2
        return min(300, max(180, room))
    }

    var body: some View {
        VStack(spacing: 0) {
            FirstRunTopRow(guide: guide)
            tiles.padding(.top, 10)
            Button(action: justListen) {
                Label("Just listen", systemImage: "play.fill")
                    .font(.headline)
                    .foregroundStyle(AppColors.evergreen)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 12)
            .accessibilityIdentifier("firstRun.justListen")
        }
        .frame(maxWidth: wide ? 900 : 620)
    }

    @ViewBuilder private var tiles: some View {
        if accessibilitySize {
            VStack(spacing: 12) {
                ForEach(FirstRunPath.allCases) { tile($0) }
            }
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: landscape ? 4 : 2),
                      spacing: 12) {
                ForEach(FirstRunPath.allCases) { tile($0) }
            }
        }
    }

    private func tile(_ path: FirstRunPath) -> some View {
        Button { pick(path) } label: {
            Group {
                if accessibilitySize {
                    HStack(spacing: 14) {
                        InkJourneyPicture(path: path, tall: true, stage: stage)
                            .frame(width: 120, height: 175)
                            .matchedGeometryEffect(id: path, in: namespace)
                        label(path).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(12)
                } else {
                    VStack(spacing: 6) {
                        InkJourneyPicture(path: path, tall: !wide, stage: stage)
                            .frame(height: pictureHeight)
                            .matchedGeometryEffect(id: path, in: namespace)
                        label(path).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .padding(EdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6))
                }
            }
            .frame(maxWidth: .infinity)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(FirstRunTilePressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(path.title)
        .accessibilityHint(path.pictureHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("firstRun.picture.\(path.rawValue)")
    }

    private func label(_ path: FirstRunPath) -> some View {
        Text(path.title)
            .font(.system(.title3, design: .serif).weight(.bold))
            .foregroundStyle(AppColors.text)
            .multilineTextAlignment(accessibilitySize ? .leading : .center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The wide drawing at the head of the second and third screens.
struct FirstRunPictureBand: View {
    let path: FirstRunPath
    let stage: InkJourneyStage
    let namespace: Namespace.ID

    var body: some View {
        InkJourneyPicture(path: path, tall: false, stage: stage)
            .matchedGeometryEffect(id: path, in: namespace)
            .frame(maxWidth: .infinity)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onAppear { stage.playOnce(path, tall: false) }
            .accessibilityHidden(true)
    }
}

/// Screen 3: "Write your essay" and "Give feedback" go straight to files.
struct FirstRunFilesView: View {
    let path: FirstRunPath
    let model: Gate1AppModel
    @ObservedObject var guide: FirstRunGuideModel
    let stage: InkJourneyStage
    let namespace: Namespace.ID
    let back: () -> Void
    @State private var showsFileImporter = false
    @State private var opening = false
    @State private var problem: String?

    private var feedback: Bool { path == .feedback }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FirstRunTopRow(guide: guide, back: back)
            FirstRunPictureBand(path: path, stage: stage, namespace: namespace)
                .aspectRatio(900.0 / 480.0, contentMode: .fit)
                .padding(.top, 8)
            Text(path.title)
                .font(.system(.title, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 18)
            Button {
                showsFileImporter = true
            } label: {
                HStack(spacing: 8) {
                    if opening { ProgressView() }
                    Text(opening ? "Opening…" : (feedback ? "Choose their paper" : "Choose your files"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(opening)
            .padding(.top, 20)
            .accessibilityIdentifier("firstRun.files.choose")
            Text(feedback ? "PDF or Word" : "The assignment and your readings, together")
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            if FirstRunSamplePaper.bundledURL != nil {
                FirstRunSampleRow {
                    if let sample = FirstRunSamplePaper.bundledURL { open([sample]) }
                }
                .disabled(opening)
                .padding(.top, 20)
            }
            if let problem {
                FirstRunProblemBox(title: "Couldn't open that file", detail: problem)
                    .padding(.top, 16)
                    .accessibilityIdentifier("firstRun.files.problem")
            }
        }
        .fileImporter(isPresented: $showsFileImporter,
                      allowedContentTypes: feedback ? Self.paperTypes : ExperienceAddSourceFlow.documentContentTypes,
                      allowsMultipleSelection: !feedback) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            open(feedback ? [urls[0]] : urls)
        }
    }

    /// PDF or Word only: only those can be sent back.
    static let paperTypes: [UTType] = [.pdf, UTType(filenameExtension: "docx") ?? .data]

    private func open(_ urls: [URL]) {
        problem = nil
        opening = true
        let failed: @MainActor (String) -> Void = {
            problem = $0
            opening = false
        }
        let play: @MainActor (String) -> Void = { [weak model] itemId in
            opening = false
            _ = model?.startItem(id: itemId)
        }
        if urls.count > 1 {
            // "Keep these together?" shows over the screen; its answer records the essay's items or forgets the path.
            FirstRunDocumentImport.start(urls, model: model, failed: failed, play: play)
            return
        }
        FirstRunDocumentImport.start(urls[0], model: model, failed: failed) { itemId in
            if feedback {
                model.setFeedbackPaper(itemId: itemId, true)
            } else {
                keepAlone(itemId)
            }
            play(itemId)
        }
    }

    /// One file, or the sample: still a collection of one, so the essay's page exists. No sheet.
    private func keepAlone(_ itemId: String) {
        let paths = FirstRunPathStore()
        guard paths.owedPath == .essay, let store = model.store else { return }
        paths.essayItemIds = [itemId]
        let title = model.libraryItems.first { $0.id == itemId }?.title ?? "Your essay"
        let name = AssignmentPick.suggestedName(titles: [title], assignmentIndex: nil)
        Task { @MainActor [weak model] in
            guard let model else { return }
            var made = await model.createLibraryCollection(named: name, itemIDs: [itemId], store: store)
            // The same file again (a replay, the sample) takes a numbered name, so "Open your page" has a collection.
            var number = 2
            while case .nameTaken = made.outcome, number <= 9 {
                made = await model.createLibraryCollection(named: "\(name) \(number)", itemIDs: [itemId], store: store)
                number += 1
            }
            model.hangTelemetry.labels.scoped("firstRun.essayCollection") {
                if let collection = made.collection {
                    paths.essayCollectionId = collection.id
                    model.collectionsChanged()
                }
            }
        }
    }
}

/// "Try a sample paper", under the file doors.
struct FirstRunSampleRow: View {
    let action: () -> Void
    @State private var picture: UIImage?

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    if let picture {
                        Image(uiImage: picture).resizable().scaledToFit()
                    } else {
                        Color.white
                    }
                }
                .frame(width: 34, height: 44)
                .overlay(Rectangle().stroke(AppColors.border, lineWidth: 0.75))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Try a sample paper").font(.headline).foregroundStyle(AppColors.evergreen)
                    if let detail = FirstRunSamplePaper.detail {
                        Text(detail).font(.footnote).foregroundStyle(AppColors.secondaryText)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("firstRun.document.sample")
        .task {
            guard picture == nil,
                  let data = await FirstRunSamplePaper.firstPagePicture(size: CGSize(width: 68, height: 88)) else { return }
            picture = UIImage(data: data)
        }
    }
}

/// Screen 2: today's question, with two good parts on top and the four doors as rows under them.
struct FirstRunHearView: View {
    let path: FirstRunPath?
    let model: Gate1AppModel
    @ObservedObject var guide: FirstRunGuideModel
    @ObservedObject var drawer: CatalogDrawerModel
    @ObservedObject var connectivity: ConnectivityMonitor
    let stage: InkJourneyStage
    let namespace: Namespace.ID
    let height: CGFloat
    let back: () -> Void
    let open: (FirstRunGuide.Tile) -> Void
    let documentProblem: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsAll = false
    @State private var showsNotes = false
    @State private var starting: String?
    @State private var failures: [String: String] = [:]

    private var accessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }
    private var isOffline: Bool { connectivity.isOffline }
    private var listings: [CatalogTasterListing] {
        let all = drawer.firstRunTasterListings
        return showsAll ? all : Array(all.prefix(2))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FirstRunTopRow(guide: guide, back: back)
            if let path, !accessibilitySize, height >= 740 {
                FirstRunPictureBand(path: path, stage: stage, namespace: namespace)
                    .frame(height: path == .touch ? 112 : 104)
                    .padding(.top, 8)
            }
            Text(path == .touch ? "Pick something to share" : "What do you want to hear first?")
                .font(.system(.title, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 16)
            if !drawer.firstRunTasterListings.isEmpty { goodParts.padding(.top, 20) }
            somethingElse.padding(.top, 20)
            if let documentProblem {
                FirstRunProblemBox(title: "Couldn't open that file", detail: documentProblem)
                    .padding(.top, 16)
                    .accessibilityIdentifier("firstRun.document.problem")
            }
            if let progress = model.sourceImportProgressMessage {
                Label { Text(progress) } icon: { ProgressView() }
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .padding(.top, 16)
                    .accessibilityIdentifier("firstRun.importing")
            }
            if path == .notes {
                Button { showsNotes = true } label: {
                    Text("Connect my notes first").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppColors.evergreen)
                    .padding(.top, 8)
                    .accessibilityIdentifier("firstRun.connectNotes")
            }
        }
        .task { await drawer.loadSnapshot() }
        .trackedSheet(isPresented: $showsNotes) {
            NavigationStack {
                GrowNotesFlow(model: model, marginOutput: model.marginOutput, fromSettings: true,
                              hidesBack: true, done: { showsNotes = false })
                    .miniPlayerKeepOut()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { showsNotes = false } label: { Image(systemName: "xmark") }
                                .accessibilityLabel("Close")
                        }
                    }
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(AppColors.secondaryText)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isHeader)
    }

    private var goodParts: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionLabel(CatalogTasterWords.sectionTitle)
                Spacer(minLength: 8)
                if !showsAll, drawer.firstRunTasterListings.count > 2 {
                    Button { showsAll = true } label: {
                        Text("See all \(drawer.firstRunTasterListings.count)").frame(minHeight: 44).contentShape(Rectangle())
                    }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppColors.evergreen)
                        .disabled(isOffline)
                        .opacity(isOffline ? 0.4 : 1)
                        .accessibilityIdentifier("firstRun.tasters.seeAll")
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(listings.enumerated()), id: \.element.id) { index, listing in
                    if index > 0 { Divider().padding(.leading, 80) }
                    CatalogTasterRow(
                        listing: listing,
                        state: state(for: listing),
                        isOffline: isOffline,
                        isWaiting: starting != nil,
                        identifier: "firstRun.pick.taster.\(listing.id)"
                    ) { play(listing) }
                    .padding(.horizontal, 12)
                }
            }
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
        }
    }

    private var somethingElse: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Something else")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: accessibilitySize ? 1 : 2),
                      spacing: 10) {
                ForEach(FirstRunGuide.Tile.allCases) { tile in row(tile) }
            }
        }
    }

    private func row(_ tile: FirstRunGuide.Tile) -> some View {
        let needsInternet = isOffline && (tile == .podcast || tile == .article)
        return Button { open(tile) } label: {
            HStack(spacing: 10) {
                FirstRunTileArt(tile: tile, dimmed: needsInternet)
                    .frame(width: 46, height: 30)
                    .accessibilityHidden(true)
                Text(FirstRunTileWords.title(tile))
                    .font(.system(size: 16, weight: .bold, design: .serif))
                    .foregroundStyle(needsInternet ? AppColors.secondaryText : AppColors.text)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .frame(minHeight: 64)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(needsInternet)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FirstRunTileWords.accessibilityLabel(tile, needsInternet: needsInternet))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("firstRun.tile.\(tile.rawValue)")
    }

    private func state(for listing: CatalogTasterListing) -> CatalogGuidedListenState? {
        if starting == listing.id { return .starting }
        if let message = failures[listing.id] { return .failed(message) }
        return nil
    }

    /// One tap to sound: added with its stop, then started at its passage.
    private func play(_ listing: CatalogTasterListing) {
        guard starting == nil else { return }
        failures[listing.id] = nil
        starting = listing.id
        Task { @MainActor in
            do {
                let itemId = try await model.addTaster(listing)
                model.hangTelemetry.labels.scoped("firstRun.pickTaster") {
                    starting = nil
                    model.startTaster(itemId: itemId, listing: listing)
                }
            } catch {
                model.hangTelemetry.labels.scoped("firstRun.pickTaster") {
                    starting = nil
                    failures[listing.id] = (error as? SourceLinkNotPlayableError)?.message ?? ListenerErrorText.message(for: error)
                }
            }
        }
    }
}
