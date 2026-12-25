import SwiftUI
import SessionKit
import UIKit
import UniformTypeIdentifiers

/// #5602: the pick screen a fresh install opens on, "What do you want to hear first?". It is an overlay at the top of the
/// root view (`Gate1RootView`), not a cover, so the root's Terms sheet and the podcast drawer present over it. It goes
/// once a tile reaches sound, on Skip, or when a friend's file arrives (which comes first, #3291).
struct FirstRunPickOverlay: View {
    @EnvironmentObject private var guide: FirstRunGuideModel
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The tapped tile's frame, so the move to sound grows from it.
    @State private var tappedFrame: CGRect?
    /// The grow to sound: a `listeningBackground` panel from the tapped tile to the whole screen, then a fade.
    @State private var growth: CGFloat?
    @State private var fades = false

    var body: some View {
        ZStack {
            if guide.showsPick {
                FirstRunPickScreen(connectivity: model.connectivity, tappedFrame: $tappedFrame)
                    .transition(.opacity)
            }
            if let growth, let tappedFrame {
                GeometryReader { proxy in
                    let full = proxy.frame(in: .global)
                    let frame = Self.interpolate(tappedFrame, full, growth)
                    RoundedRectangle(cornerRadius: 18 * (1 - growth), style: .continuous)
                        .fill(AppColors.listeningBackground)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX - full.minX, y: frame.midY - full.minY)
                }
                .ignoresSafeArea()
                .opacity(fades ? 0 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onChange(of: guide.showsPick) { _, shows in
            guard !shows else { return }
            growToSound()
        }
    }

    /// Runs when the pick goes because sound started from a tile; a Skip or a friend's file only fades it.
    private func growToSound() {
        guard !reduceMotion, tappedFrame != nil, model.screen == .playback else { tappedFrame = nil; return }
        growth = 0
        withMotion(.easeInOut(duration: 0.35)) { growth = 1 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            withMotion(.easeOut(duration: 0.2)) { fades = true }
            try? await Task.sleep(for: .milliseconds(200))
            growth = nil
            fades = false
            tappedFrame = nil
        }
    }

    private static func interpolate(_ from: CGRect, _ to: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(
            x: from.minX + (to.minX - from.minX) * t, y: from.minY + (to.minY - from.minY) * t,
            width: from.width + (to.width - from.width) * t, height: from.height + (to.height - from.height) * t)
    }
}

struct FirstRunPickScreen: View {
    @EnvironmentObject private var guide: FirstRunGuideModel
    @EnvironmentObject private var model: Gate1AppModel
    @EnvironmentObject private var drawer: CatalogDrawerModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Watched here: the model doesn't redraw for a change of network.
    @ObservedObject var connectivity: ConnectivityMonitor
    @Binding var tappedFrame: CGRect?
    @State private var risen = false
    @State private var showsFileImporter = false
    /// An item a tile's sheet added, played once that sheet has closed, so the Terms sheet the play may need has
    /// nothing to collide with.
    @State private var itemToPlay: String?
    /// The taster the article sheet added (#6005): its item starts at its passage once the sheet has closed.
    @State private var tasterToPlay: CatalogTasterListing?
    @State private var tileFrames: [FirstRunGuide.Tile: CGRect] = [:]
    /// A document that didn't import, in the import's own words.
    @State private var documentProblem: String?

    private var isOffline: Bool { connectivity.isOffline }
    private var accessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                topRow
                // Something shared before the first launch is offered first, in place of the question (#5626).
                FirstRunArrivalSlot(feed: guide.arrival, tappedFrame: $tappedFrame, onArrive: { guide.openSheet = nil }) {
                    pickContent
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, accessibilitySize ? 34 : 20)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(AppColors.bone.ignoresSafeArea())
        .onAppear { withMotion(.easeOut(duration: 0.45)) { risen = true } }
        .trackedSheet(item: $guide.openSheet, onDismiss: playAddedItem) { tile in
            switch tile {
            case .article:
                FirstRunArticleSheet(itemToPlay: $itemToPlay, tasterToPlay: $tasterToPlay, connectivity: model.connectivity)
                    .environmentObject(model)
                    .environmentObject(guide)
                    .environmentObject(drawer)
            default:
                FirstRunDocumentSheet(itemToPlay: $itemToPlay)
                    .environmentObject(model)
                    .environmentObject(guide)
            }
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: ExperienceAddSourceFlow.documentContentTypes,
                      allowsMultipleSelection: true) { result in
            // Several files may be an assignment and its readings (#6007).
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            documentProblem = nil
            FirstRunDocumentImport.start(urls, model: model, failed: { documentProblem = $0 }) { itemId in
                _ = model.startItem(id: itemId)
            }
        }
        .accessibilityElement(children: .contain)
        // The Library under the pick is out of VoiceOver's reach while it shows (the audit on PR #5678).
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("firstRun.pick")
    }

    @ViewBuilder
    private var pickContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What do you want to hear first?")
                .font(.system(.largeTitle, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 18)
            if isOffline { offlineStrip.padding(.top, 16) }
            tiles.padding(.top, isOffline ? 16 : 28)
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
        }
    }

    private var topRow: some View {
        HStack(alignment: .center) {
            if let eyebrow = guide.guide.eyebrow(accessibilitySize: accessibilitySize) {
                Text(eyebrow.uppercased())
                    .font(.caption.weight(.bold))
                    .tracking(1.15)
                    .foregroundStyle(AppColors.evergreen)
                    .accessibilityLabel(guide.guide.accessibilityLabel ?? eyebrow)
            }
            Spacer(minLength: 12)
            Button(action: guide.skip) {
                Text("Skip").frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .accessibilityLabel("Skip the guide")
            .accessibilityIdentifier("firstRun.skip")
        }
    }

    private var offlineStrip: some View {
        HStack(spacing: 10) {
            Image(systemName: "icloud.slash")
                .foregroundStyle(AppColors.warningText)
                .accessibilityHidden(true)
            Text("Offline. A PDF and How it works still work.")
                .font(.subheadline)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("firstRun.offline")
    }

    @ViewBuilder
    private var tiles: some View {
        let all = FirstRunGuide.Tile.allCases
        if accessibilitySize {
            VStack(spacing: 14) {
                ForEach(Array(all.enumerated()), id: \.element) { index, tile in tileButton(tile, index: index) }
            }
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                ForEach(Array(all.enumerated()), id: \.element) { index, tile in tileButton(tile, index: index) }
            }
        }
    }

    private func tileButton(_ tile: FirstRunGuide.Tile, index: Int) -> some View {
        let needsInternet = isOffline && (tile == .podcast || tile == .article)
        return Button { open(tile) } label: {
            FirstRunTile(tile: tile, compact: accessibilitySize, needsInternet: needsInternet)
        }
        .buttonStyle(FirstRunTilePressStyle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tileFrames[tile] = $0 }
        .opacity(risen ? 1 : 0)
        .offset(y: risen || reduceMotion ? 0 : 12)
        .motionAnimation(.easeOut(duration: 0.45).delay(Double(index) * 0.06), value: risen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FirstRunTileWords.accessibilityLabel(tile, needsInternet: needsInternet))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("firstRun.tile.\(tile.rawValue)")
    }

    private func open(_ tile: FirstRunGuide.Tile) {
        tappedFrame = tileFrames[tile]
        model.recordFirstRunPickedTile(tile) // the Library's matching Getting started row comes second (#5873)
        switch tile {
        case .podcast:
            drawer.presentGuided()
        case .article:
            guide.openSheet = .article
        case .document:
            if FirstRunSamplePaper.bundledURL != nil {
                guide.openSheet = .document
            } else {
                showsFileImporter = true
            }
        case .howItWorks:
            // The text Welcome until #4712's recorded piece replaces it; the Terms come first on text.
            _ = model.startItem(id: Gate1AppModel.welcomeSampleItemId)
        }
    }

    private func playAddedItem() {
        let taster = tasterToPlay
        tasterToPlay = nil
        guard let itemId = itemToPlay else { return }
        itemToPlay = nil
        if let taster {
            model.startTaster(itemId: itemId, listing: taster) // opens at its passage once it plays (#6005)
        } else {
            _ = model.startItem(id: itemId)
        }
    }
}

/// The words on the four tiles (#5602 Design).
enum FirstRunTileWords {
    static func title(_ tile: FirstRunGuide.Tile) -> String {
        switch tile {
        case .podcast: "A podcast"
        case .article: "An article"
        case .document: "A PDF or doc"
        case .howItWorks: "How it works"
        }
    }

    static func footnote(_ tile: FirstRunGuide.Tile) -> String {
        switch tile {
        case .podcast: "Pick a show"
        case .article: "Paste a link"
        case .document: FirstRunSamplePaper.bundledURL == nil ? "From Files" : "Yours, or a sample"
        case .howItWorks: "A short tour"
        }
    }

    static func accessibilityLabel(_ tile: FirstRunGuide.Tile, needsInternet: Bool) -> String {
        var parts = [title(tile), footnote(tile)]
        if tile == .howItWorks { parts.append("Plays now") }
        if needsInternet { parts.append("Needs internet") }
        return parts.joined(separator: ", ")
    }
}

/// One tile: a picture band over a label band, as an `ExperienceSurface` (radius 18, `panel`, 0.75 pt `border`). At
/// accessibility sizes it is a compact row, picture on the left and the title wrapping beside it.
struct FirstRunTile: View {
    let tile: FirstRunGuide.Tile
    let compact: Bool
    let needsInternet: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var isTour: Bool { tile == .howItWorks }
    private var pictureGround: Color {
        colorScheme == .dark ? Color(red: 0x2E / 255, green: 0x40 / 255, blue: 0x33 / 255) : AppColors.softGreen
    }
    private var labelGround: Color {
        colorScheme == .dark ? Color(red: 0x21 / 255, green: 0x29 / 255, blue: 0x24 / 255) : AppColors.panel
    }

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 14) {
                    picture.frame(width: 96).frame(minHeight: 72)
                    Text(FirstRunTileWords.title(tile))
                        .font(.system(.title3, design: .serif).weight(.bold))
                        .foregroundStyle(needsInternet ? AppColors.secondaryText : AppColors.text)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                        .padding(.trailing, 14)
                }
                .background(labelGround)
            } else {
                VStack(spacing: 0) {
                    picture.frame(height: 168)
                    Rectangle().fill(AppColors.border).frame(height: 0.5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(FirstRunTileWords.title(tile))
                            .font(.system(.title3, design: .serif).weight(.bold))
                            .foregroundStyle(needsInternet ? AppColors.secondaryText : AppColors.text)
                        Text(FirstRunTileWords.footnote(tile))
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(EdgeInsets(top: 12, leading: 14, bottom: 14, trailing: 14))
                    .background(labelGround)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(AppColors.border, lineWidth: 0.75)
            if isTour {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(AppColors.evergreen.opacity(0.45), lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var picture: some View {
        ZStack(alignment: .topTrailing) {
            pictureGround
            FirstRunTileArt(tile: tile, dimmed: needsInternet)
                .frame(width: compact ? 88 : 172, height: compact ? 57 : 112)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if needsInternet {
                badge(systemName: "icloud.slash", tint: AppColors.warningText)
            } else if isTour && !compact {
                badge(systemName: "play.fill", tint: AppColors.evergreen)
            }
        }
    }

    private func badge(systemName: String, tint: Color) -> some View {
        Image(systemName: systemName)
            .slotGlyphFont(12, weight: .semibold)
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(AppColors.panel, in: Circle())
            .padding(8)
            .accessibilityHidden(true)
    }
}

/// A tile's press: to 97% in 0.12 s with a 3 pt `evergreen` ring.
struct FirstRunTilePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .overlay {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppColors.evergreen, lineWidth: 3)
                }
            }
            .motionAnimation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The article tile's sheet (#5602): one way in, the system Paste button. A link is added and plays once the sheet
/// has closed; anything that isn't a link says so and leaves Paste under it. Under Save pages from Safari, "Or hear a
/// good part" lists the eight pack tasters in pack order (#6005); offline the section hides, as Paste already says.
struct FirstRunArticleSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @EnvironmentObject private var guide: FirstRunGuideModel
    @EnvironmentObject private var drawer: CatalogDrawerModel
    @Environment(\.dismiss) private var dismiss
    @Binding var itemToPlay: String?
    @Binding var tasterToPlay: CatalogTasterListing?
    /// Watched here: the model doesn't redraw for a change of network.
    @ObservedObject var connectivity: ConnectivityMonitor
    /// The taster being added, by pack id, and the ones that failed with their words.
    @State private var startingTaster: String?
    @State private var tasterFailures: [String: String] = [:]
    @State private var isAdding = false
    @State private var host: String?
    @State private var problem: (title: String, detail: String)?
    @State private var showsSaveFromSafari = false
    /// Play it on the coach: the article sheet closes once the coach has gone, and the pick plays it (#5837).
    @State private var playAfterCoach: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The sheet's heights. At the accessibility sizes its content is taller than 376 pt, and the fixed height squeezed
    /// it: the title was cut at the top and "Save pages from Safari" read "Save pa…" (#6145). There it opens full
    /// height, as the music-mix and destination sheets do, and its content scrolls if it is taller still.
    /// With the tasters showing (#6005) it opens at half height, full height at the accessibility sizes.
    static func detents(for size: DynamicTypeSize, showsTasters: Bool = false) -> Set<PresentationDetent> {
        if size.isAccessibilitySize { return [.large] }
        return showsTasters ? [.medium, .large] : [.height(376), .large]
    }

    /// The tasters to offer: none offline, none from a catalog without them (an older cached copy).
    private var tasters: [CatalogTasterListing] {
        connectivity.isOffline ? [] : drawer.tasterListings
    }

    var body: some View {
        // A scroll view offers the content all the height it asks for, so nothing in it is squeezed (#6145).
        ScrollView {
            content
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(AppColors.bone.ignoresSafeArea())
        .presentationDetents(Self.detents(for: dynamicTypeSize, showsTasters: !tasters.isEmpty))
        .task { await drawer.loadSnapshot() } // the bundled catalog, read without a refresh, if the drawer hasn't yet
        .presentationDragIndicator(.visible)
        // A link shared from Safari while the sheet is up arrives the usual way; the sheet makes room for it. The share
        // drain doesn't set `sourceLinkImportState`, so the coach's practice share leaves this sheet up under it (#5837).
        .onChange(of: model.sourceLinkImportState) { _, state in if state == "success" { dismiss() } }
        .trackedSheet(isPresented: $showsSaveFromSafari, onDismiss: {
            guard let itemId = playAfterCoach else { return }
            playAfterCoach = nil
            itemToPlay = itemId
            dismiss()
        }) {
            SaveFromSafariSheet { playAfterCoach = $0 }
                .environmentObject(model)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("firstRun.article.sheet")
    }

    private var content: some View {
        VStack(spacing: 16) {
            HStack {
                Color.clear.frame(width: TapTarget.minimum, height: TapTarget.minimum)
                Spacer(minLength: 0)
                Text("An article")
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { dismiss() } label: { TapTargetIcon(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("firstRun.article.close")
            }
            FirstRunArticlePicture()
                .frame(height: 120)
            if let problem {
                FirstRunProblemBox(title: problem.title, detail: problem.detail)
                    .accessibilityIdentifier("firstRun.article.problem")
            }
            if isAdding {
                HStack(spacing: 10) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Getting the article…").font(.subheadline)
                        if let host { Text(host).font(.caption).foregroundStyle(AppColors.secondaryText) }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 50)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("firstRun.article.loading")
            } else {
                PasteButton(supportedContentTypes: PastedClipboardContent.supportedTypes) { providers in
                    Task { @MainActor in
                        let text = await PastedClipboardContent.text(from: providers)
                        model.hangTelemetry.labels.scoped("firstRun.articlePaste") { paste(text) }
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(AppColors.evergreen)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("firstRun.article.paste")
                .feedbackBannerKeepClear() // a banner never sits on Paste (#6208)
            }
            // The grey line became a button to the coach (#5837); once a share from Safari has arrived it is not needed.
            if !model.isOnboardingStepComplete(.savedFromShareSheet) {
                FirstRunSaveFromSafariButton { showsSaveFromSafari = true }
                    .padding(.top, -6) // 10 pt under Paste
            }
            if !tasters.isEmpty { tasterSection }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private var tasterSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CatalogTasterWords.sectionTitle.uppercased())
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(CatalogTasterWords.sectionTitle)
            VStack(spacing: 0) {
                ForEach(Array(tasters.enumerated()), id: \.element.id) { index, listing in
                    if index > 0 { Divider().padding(.leading, 80) }
                    CatalogTasterRow(
                        listing: listing,
                        state: tasterState(for: listing),
                        isOffline: false,
                        isWaiting: startingTaster != nil || isAdding,
                        identifier: "firstRun.article.taster.\(listing.id)"
                    ) { playTaster(listing) }
                    .padding(.horizontal, 12)
                }
            }
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
        }
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("firstRun.article.tasters")
    }

    private func tasterState(for listing: CatalogTasterListing) -> CatalogGuidedListenState? {
        if startingTaster == listing.id { return .starting }
        if let message = tasterFailures[listing.id] { return .failed(message) }
        return nil
    }

    /// A taster: its article is added with its one stop, the sheet closes, and the pick starts it at its passage, as a
    /// pasted article plays once the sheet has closed.
    private func playTaster(_ listing: CatalogTasterListing) {
        guard startingTaster == nil, !isAdding else { return }
        problem = nil
        tasterFailures[listing.id] = nil
        startingTaster = listing.id
        Task { @MainActor in
            do {
                let itemId = try await model.addTaster(listing)
                model.hangTelemetry.labels.scoped("firstRun.taster") {
                    startingTaster = nil
                    tasterToPlay = listing
                    itemToPlay = itemId
                    dismiss()
                }
            } catch {
                model.hangTelemetry.labels.scoped("firstRun.taster") {
                    startingTaster = nil
                    tasterFailures[listing.id] = (error as? SourceLinkNotPlayableError)?.message ?? ListenerErrorText.message(for: error)
                }
            }
        }
    }

    private func paste(_ content: String?) {
        problem = nil
        switch PasteIntake.classify(content) {
        case .shareLink(let url):
            // A friend's link opens its own import review, as a tapped link does (#3291 orders the rest).
            dismiss()
            model.openShareLink(url)
        case .quoteLink(let url):
            dismiss()
            model.openQuoteLink(url)
        case .intake(.link(let url)):
            guard !model.connectivity.isOffline else {
                problem = ("You're offline", "Connect, then paste again.")
                return
            }
            isAdding = true
            host = url.host()
            Task { @MainActor in
                do {
                    let itemId = try await model.importSourceLinkInBackground(SourceLinkHandoff(
                        id: "first-run-article-\(UUID().uuidString)",
                        inputURL: url.absoluteString,
                        sourceSurface: "first_run_article",
                        startSession: false
                    ))
                    isAdding = false
                    guard let itemId else {
                        problem = ("Couldn't get that page", "Try another link.")
                        return
                    }
                    itemToPlay = itemId
                    dismiss()
                } catch {
                    isAdding = false
                    problem = ("Couldn't get that page", (error as? SourceLinkNotPlayableError)?.message ?? ListenerErrorText.message(for: error))
                }
            }
        case .intake:
            problem = ("That wasn't a link", "Copy the page's address, then paste again.")
        }
    }
}

/// The article sheet's door to the Save from Safari coach (#5837). Its title wraps rather than shortening: at the
/// largest text sizes "Save pages from Safari" is wider than the sheet, and a one-line label read "Save pa…" (#6145).
struct FirstRunSaveFromSafariButton: View {
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            Label {
                Text(SaveFromSafariCoach.title)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "safari")
            }
        }
        .font(.body.weight(.semibold))
        .buttonStyle(.bordered)
        // A capsule round two or three lines of text bulges at the ends; a rounded rectangle holds them (#6145).
        .buttonBorderShape(dynamicTypeSize.isAccessibilitySize ? .roundedRectangle(radius: 14) : .capsule)
        .controlSize(.large)
        .tint(AppColors.evergreen)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("firstRun.article.safari")
    }
}

/// A page, a dashed arrow whose dashes move, and a playing item: what pasting a link does.
private struct FirstRunArticlePicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(AnimationTimelineSchedule(paused: reduceMotion)) { context in
            let phase = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppColors.panel)
                    .overlay {
                        VStack(alignment: .leading, spacing: 6) {
                            Capsule().fill(AppColors.text).frame(width: 40, height: 6)
                            Capsule().fill(AppColors.secondaryText.opacity(0.4)).frame(width: 48, height: 4)
                            Capsule().fill(AppColors.secondaryText.opacity(0.4)).frame(width: 36, height: 4)
                        }
                    }
                    .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppColors.border, lineWidth: 1.5) }
                    .frame(width: 70, height: 88)
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 6)); path.addLine(to: CGPoint(x: 52, y: 6))
                    path.move(to: CGPoint(x: 44, y: 0)); path.addLine(to: CGPoint(x: 52, y: 6)); path.addLine(to: CGPoint(x: 44, y: 12))
                }
                .stroke(AppColors.evergreen, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 5], dashPhase: -11 * phase))
                .frame(width: 52, height: 12)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AppColors.listeningBackground)
                    .overlay {
                        Image(systemName: "play.fill").font(.title2).foregroundStyle(AppColors.listeningAccent)
                    }
                    .frame(width: 70, height: 88)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The document tile's sheet (#5603): "Your reading" and "Their paper" open Files; "Their paper" marks the item as
/// someone else's paper (kept out of notes, Readwise and Zotero, with "Send the paper back" when the listener stops).
/// "Try a sample paper" opens the bundled paper as the listener's own reading.
struct FirstRunDocumentSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var itemToPlay: String?
    @State private var showsFileImporter = false
    @State private var problem: String?
    /// Which tile opened Files: the import marks the item only for "Their paper".
    @State private var picksTheirPaper = false
    /// One import at a time: a second tap while one opens does nothing.
    @State private var opening = false
    @State private var samplePicture: UIImage?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let problem {
                        FirstRunProblemBox(title: "Couldn't open that file", detail: problem)
                            .accessibilityIdentifier("firstRun.document.problem")
                    }
                    tiles
                    if FirstRunSamplePaper.bundledURL != nil { sampleRow }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .background(AppColors.bone)
            .disabled(opening)
            .navigationTitle("A PDF or doc")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                }
            }
            .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: ExperienceAddSourceFlow.documentContentTypes,
                          allowsMultipleSelection: !picksTheirPaper) { result in
                // Several files may be an assignment and its readings (#6007). "Their paper" is one paper: it picks one
                // file, so its feedback mark (`importAndClose`) is never skipped by the several-file path.
                guard case .success(let urls) = result, !urls.isEmpty else { return }
                if urls.count == 1 || picksTheirPaper { importAndClose(urls[0]) } else { importManyAndClose(urls) }
            }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(400), .large])
        .accessibilityIdentifier("firstRun.document.sheet")
        .task {
            guard samplePicture == nil,
                  let data = await FirstRunSamplePaper.firstPagePicture(size: CGSize(width: 68, height: 88)) else { return }
            samplePicture = UIImage(data: data)
        }
    }

    @ViewBuilder private var tiles: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        layout {
            FirstRunDocumentTile(title: "Your reading", detail: "PDF or Word") {
                Image(systemName: "folder.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(AppColors.evergreen)
            } action: { chooseFile(theirPaper: false) }
                .accessibilityIdentifier("firstRun.document.choose")
                .accessibilityHint("Opens Files. A PDF or Word document you're reading for yourself.")
            FirstRunDocumentTile(title: PaperBack.markTitle, detail: "To give feedback") {
                FirstRunTheirPaperArt()
            } action: { chooseFile(theirPaper: true) }
                .accessibilityIdentifier("firstRun.document.theirPaper")
                .accessibilityHint("Opens Files. Someone else's paper: your Margins go back to them as comments, and stay out of your notes.")
        }
    }

    private var sampleRow: some View {
        Button {
            guard let sample = FirstRunSamplePaper.bundledURL else { return }
            picksTheirPaper = false
            importAndClose(sample)
        } label: {
            HStack(spacing: 12) {
                Group {
                    if let samplePicture {
                        Image(uiImage: samplePicture).resizable().scaledToFit()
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
    }

    private func chooseFile(theirPaper: Bool) {
        picksTheirPaper = theirPaper
        showsFileImporter = true
    }

    /// Several files: the sheet closes as the import starts, so "Keep these together?" can show over the app (#6007).
    private func importManyAndClose(_ urls: [URL]) {
        problem = nil
        let play: @MainActor (String) -> Void = { [weak model] itemId in _ = model?.startItem(id: itemId) }
        FirstRunDocumentImport.start(urls, model: model, failed: { [weak model] line in model?.reportFailure(line) }, play: play)
        dismiss()
    }

    private func importAndClose(_ url: URL) {
        guard !opening else { return }
        problem = nil
        opening = true
        let marks = picksTheirPaper
        FirstRunDocumentImport.start(url, model: model, failed: {
            problem = $0
            opening = false
        }) { itemId in
            if marks { model.setFeedbackPaper(itemId: itemId, true) }
            opening = false
            itemToPlay = itemId
            dismiss()
        }
    }
}

/// One of the document sheet's two doors: a picture band over a serif title and a short line.
private struct FirstRunDocumentTile<Art: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let art: () -> Art
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                art()
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .background(AppColors.softGreen)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(.title3, design: .serif).bold()).foregroundStyle(AppColors.text)
                    Text(detail).font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .background(AppColors.panel)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppColors.border, lineWidth: 0.75))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// "Their paper"'s picture: a small white page with a Margin mark on it.
private struct FirstRunTheirPaperArt: View {
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach([0.9, 0.7, 0.85, 0.6], id: \.self) { width in
                    Capsule().fill(AppColors.secondaryText.opacity(0.4)).frame(width: 44 * width, height: 3)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 60, height: 78, alignment: .topLeading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .shadow(color: AppColors.listeningBackground.opacity(0.09), radius: 2, y: 1)
            HStack(spacing: 0) {
                AppColors.ochre.frame(width: 3)
                AppColors.captureBackground.frame(width: 30)
            }
            .frame(height: 22)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .offset(x: 16, y: -8)
        }
    }
}

/// Picked PDF or Word files go through the Files import (`importFilesWithTranscriptRule`, which `AddFromFilesPlan`
/// sends documents to); the first item it saved is handed back to play.
enum FirstRunDocumentImport {
    @MainActor
    /// `failed` gets the import's own words (`model.lastError`): the pick covers the screens that would show them.
    static func start(
        _ url: URL,
        model: Gate1AppModel,
        failed: @escaping @MainActor (String) -> Void,
        play: @escaping @MainActor (String) -> Void
    ) {
        model.importFilesWithTranscriptRule(urls: [url], route: .init(
            securityScopedURLs: [url],
            navigatesWhenFinished: false,
            onFinished: { [weak model] outcome in
                guard let itemId = outcome.itemIds.first else {
                    failed(model?.lastError ?? "Spoken Margins couldn't open that file. Try another one.")
                    return
                }
                play(itemId)
            }
        ))
    }

    /// Several files picked at once (#6007): one file goes the single way; two or more saved documents offer "Keep these
    /// together?", whose answer plays the first (the assignment when kept together, the rest queued).
    @MainActor
    static func start(
        _ urls: [URL],
        model: Gate1AppModel,
        failed: @escaping @MainActor (String) -> Void,
        play: @escaping @MainActor (String) -> Void
    ) {
        guard urls.count > 1 else {
            if let url = urls.first { start(url, model: model, failed: failed, play: play) }
            return
        }
        model.importFilesWithTranscriptRule(urls: urls, route: .init(
            securityScopedURLs: urls,
            navigatesWhenFinished: false,
            onFinished: { [weak model] outcome in
                guard let model, !outcome.itemIds.isEmpty else {
                    failed(model?.lastError ?? "Spoken Margins couldn't open those files. Try others.")
                    return
                }
                AssignmentKeepTogetherState.shared.offer(itemIds: outcome.itemIds, urls: urls, model: model, play: play)
            }
        ))
    }
}

/// The problem box the pick screen and its sheets share: a title, a line of what to do, in the danger colours.
struct FirstRunProblemBox: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline)
        }
        .foregroundStyle(AppColors.dangerText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppColors.dangerBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Puts the pick overlay at the top of the root view and tells the guide when a tile reached sound. A modifier, so the
/// hot file `Gate1RootView.swift` takes one call and no lines.
private struct FirstRunPickHost: ViewModifier {
    @ObservedObject var model: Gate1AppModel
    @EnvironmentObject private var guide: FirstRunGuideModel

    func body(content: Content) -> some View {
        content
            // #5695: the Library under the pick leaves the accessibility tree while the pick is up, so VoiceOver (and
            // any tool that reads the tree) starts on "What do you want to hear first?". The pick screen's own
            // `.isModal` sits inside the overlay's stack, where the Library is not its sibling, and the Test Desk's
            // tree still listed the Library with it (#5602's proof). The root's sheets (Terms, the podcast drawer)
            // hang off the view this returns, not off `content`, and a sheet is its own tree either way.
            .accessibilityHidden(guide.showsPick)
            // The flag above stops at the tab view, which UIKit hosts: the Library and the tab bar stayed in the tree
            // (the Test Desk's proof, 2026-12-18). The curtain hides the tab controller itself.
            .background { TabsAccessibilityCurtain(hidesTabs: guide.showsPick).frame(width: 0, height: 0) }
            .overlay { FirstRunPickOverlay() }
            .onChange(of: model.screen == .playback && model.hasActiveSession) { _, playing in
                if playing { guide.soundStarted() }
            }
            // Steps 3 and done live here, not on Now Playing, so a prompt that came up while the listener was on the
            // Library, or a Margin saved hands-free or from the mini player, still moves the guide.
            .onChange(of: guide.guide.step == .listen && model.isFirstMarginPromptShowing, initial: true) { _, shown in
                if shown { guide.promptShown() }
            }
            // #5873: the guide ends when the first Margin is heard back, not at the save; the done line shows then.
            .onChange(of: guide.guide.showsOnNowPlaying && model.isOnboardingStepComplete(.heardFirstMargin), initial: true) { _, heard in
                if heard { guide.marginHeard() }
            }
            // Saved but never heard: a stop, a cut or a playback that never started ends the guide quietly at once
            // (`firstMarginLeftUnheard`). This wait is only the ceiling for a save with no playback at all (the app
            // in the background); it is well past hear it land's 5 s lead-in and a long Margin's voice.
            .task(id: savedButNotHeard) {
                guard savedButNotHeard else { return }
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
                if savedButNotHeard { guide.promptDismissed() }
            }
            // The prompt was tapped (it doesn't come back) and the Margin was cancelled: the guide ends rather than sit
            // at step 3. The wait leaves room for a save that is still landing, which ends it with the done line.
            .task(id: promptLeftWithoutMargin) {
                guard promptLeftWithoutMargin else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                if promptLeftWithoutMargin { guide.promptDismissed() }
            }
    }

    private var savedButNotHeard: Bool {
        guide.guide.showsOnNowPlaying
            && model.isOnboardingStepComplete(.firstInterjection)
            && !model.isOnboardingStepComplete(.heardFirstMargin)
    }

    private var promptLeftWithoutMargin: Bool {
        guide.guide.step == .margin
            && !model.isOnboardingStepComplete(.firstInterjection) // a saved Margin waits to be heard (#5873)
            && model.isOnboardingStepComplete(.sawFirstMarginPrompt)
            && !model.snapshot.isRecording
            && !model.isRequestingRecordingPermission
            && model.writtenMarginDraft == nil
            && !model.isOnboardingStepComplete(.firstInterjection)
    }
}

extension View {
    func firstRunPick(model: Gate1AppModel) -> some View {
        modifier(FirstRunPickHost(model: model))
    }
}
