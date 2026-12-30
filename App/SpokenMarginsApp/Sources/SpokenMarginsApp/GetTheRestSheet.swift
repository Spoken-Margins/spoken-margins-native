import SessionKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Which opening "Get the whole article" is about (#7148), and what a share of its page did while the sheet was open.
/// A shared object, like `ShareSetupWatch`, so every door opens the one sheet and `Gate1AppModel` doesn't grow.
@MainActor
final class GetTheRestWatch: ObservableObject {
    static let shared = GetTheRestWatch()

    /// The opening's id: the sheet is bound to it, so a queue moving on can't close or retarget it.
    @Published var openingId: String?
    /// The item the last share of this page added or reopened.
    @Published private(set) var arrivedItemId: String?
    /// The opening's page address while the sheet is up.
    private var address: String?

    func ask(about itemId: String) {
        arrivedItemId = nil
        openingId = itemId
    }

    func sheetAppeared(address: String?) { self.address = address }

    func sheetClosed() {
        address = nil
        arrivedItemId = nil
    }

    /// Whether a share of `shared` is the page the open sheet waits for: then no banner and no page opening.
    func claims(_ shared: String) -> Bool {
        guard openingId != nil, let address else { return false }
        return FriendEndTasters.ItemAddresses(reference: address, sourceURL: nil).isPage(shared)
    }

    func arrived(_ itemId: String) { arrivedItemId = itemId }
}

struct GetTheRestItem: Identifiable {
    let id: String
}

/// The one sheet from every "Get the rest" (#7148 Design, screen 6).
struct GetTheRestRootSheet: ViewModifier {
    @ObservedObject var model: Gate1AppModel
    @ObservedObject private var watch = GetTheRestWatch.shared
    @State private var itemToPlay: String?

    func body(content: Content) -> some View {
        content.trackedSheet(
            item: Binding(get: { watch.openingId.map(GetTheRestItem.init) }, set: { watch.openingId = $0?.id }),
            onDismiss: {
                watch.sheetClosed()
                guard let itemId = itemToPlay else { return }
                itemToPlay = nil
                _ = model.startItem(id: itemId)
            }
        ) { opening in
            GetTheRestSheet(openingId: opening.id) { itemToPlay = $0 }
                .environmentObject(model)
        }
    }
}

struct GetTheRestSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var watch = GetTheRestWatch.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let openingId: String
    let onPlay: (String) -> Void

    @State private var showsSafariCoach = false
    @State private var loopStart = Date()
    @State private var contentHeight: CGFloat = 420

    private var opening: LibraryItemRow? { model.libraryItems.first { $0.id == openingId } }

    /// A recording's opening keeps its source address in the reference; a pasted link's too.
    private var address: String? {
        guard let opening else { return nil }
        return FriendEndTasters.ItemAddresses(reference: opening.sourceReference, sourceURL: opening.sourceURL).web.first
    }

    private var isPad: Bool {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    private var whole: LibraryItemRow? {
        guard let opening, let found = FreeOpening.wholeArticle(for: .init(opening), in: model.libraryItems.map(FreeOpening.Copy.init)) else { return nil }
        return model.libraryItems.first { $0.id == found.id }
    }

    /// A share arrived and there is still no whole article: it was shared signed out, or only the link was.
    private var stillCut: Bool { watch.arrivedItemId != nil && whole == nil }

    private var isLarge: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        Group {
            if let whole { got(whole) } else { steps }
        }
        .background(AppColors.bone.ignoresSafeArea())
        .presentationDetents(isLarge ? [.large] : [.height(contentHeight), .large])
        .presentationDragIndicator(.visible)
        .onAppear { watch.sheetAppeared(address: address) }
        .trackedSheet(isPresented: $showsSafariCoach) {
            SaveFromSafariSheet { onPlay($0); dismiss() }
                .environmentObject(model)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("getTheRest.sheet")
    }

    private var header: some View {
        HStack(alignment: .top) {
            Text(FreeOpening.sheetTitle)
                .font(.title2)
                .fontDesign(.serif)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button { dismiss() } label: {
                Image(systemName: "xmark").frame(width: TapTarget.minimum, height: TapTarget.minimum)
            }
            .foregroundStyle(AppColors.text)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("getTheRest.close")
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isLarge {
                // The picture goes, the steps scroll, and the button stays pinned.
                ScrollView { stepList(lit: 0).padding(.top, 12) }
                openButton.padding(.vertical, 12)
            } else {
                TimelineView(AnimationTimelineSchedule(minimumInterval: 0.25, paused: reduceMotion)) { context in
                    let phase = reduceMotion ? 2 : Int(max(0, context.date.timeIntervalSince(loopStart)) / 2) % 3
                    HStack(alignment: .top, spacing: 16) {
                        picture(phase: phase).frame(width: 124, height: 216)
                        stepList(lit: phase)
                    }
                }
                .padding(.top, 14)
                openButton.padding(.top, 22)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !isLarge { contentHeight = $0 } }
    }

    /// A page that stops at a zigzag, the page grown whole, then the share row with the app in it.
    private func picture(phase: Int) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(AppColors.panel)
            if phase < 2 {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(0..<(phase == 0 ? 6 : 14), id: \.self) { index in
                        Capsule().fill(AppColors.secondaryText.opacity(index == 0 ? 0.9 : 0.4))
                            .frame(width: index == 0 ? 74 : 96, height: 5)
                    }
                    if phase == 0 {
                        CutEdge().stroke(AppColors.secondaryText, lineWidth: 1.5).frame(height: 8)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
            } else {
                SaveFromSafariPicture(scene: 3, isPad: isPad)
            }
            RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppColors.text, lineWidth: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .motionAnimation(.easeInOut(duration: 0.3), value: phase)
        .accessibilityHidden(true)
    }

    private func stepList(lit: Int) -> some View {
        let words = FreeOpening.steps(site: FreeOpening.siteName(of: address ?? ""), isPad: isPad)
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(words.indices, id: \.self) { index in
                let warns = index == 0 && stillCut
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if warns {
                        Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                    } else {
                        Text("\(index + 1)").font(.footnote.weight(.semibold))
                            .frame(minWidth: 24, minHeight: 24)
                            .background(index == lit ? AppColors.softGreen : Color.clear, in: Circle())
                    }
                    Text(warns ? FreeOpening.stillOnlyStep : words[index])
                        .font(.body.weight(warns || index == lit ? .semibold : .regular))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(warns ? AppColors.ochreText : AppColors.text)
                .accessibilityElement(children: .combine)
            }
            // Only for someone whose share sheet has never sent a page here.
            if !model.isOnboardingStepComplete(.savedFromShareSheet) {
                Button(FreeOpening.notThere) { showsSafariCoach = true }
                    .font(.body.weight(.medium))
                    .foregroundStyle(AppColors.evergreen)
                    .frame(minHeight: TapTarget.minimum)
                    .accessibilityIdentifier("getTheRest.notThere")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var openButton: some View {
        Button {
            if let url = address.flatMap(FreeOpening.safariAddress) { openURL(url) }
        } label: {
            Text(FreeOpening.openInSafari).frame(maxWidth: .infinity)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(address == nil)
        .accessibilityIdentifier("getTheRest.openInSafari")
    }

    private func got(_ item: LibraryItemRow) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").frame(width: TapTarget.minimum, height: TapTarget.minimum)
                    }
                    .foregroundStyle(AppColors.text)
                    .accessibilityLabel("Close")
                }
                Image(systemName: "checkmark").accessibilityHidden(true)
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(AppColors.onEvergreen)
                    .frame(width: 84, height: 84)
                    .background(AppColors.evergreen, in: Circle())
                Text(FreeOpening.gotWhole)
                    .font(.title2).fontDesign(.serif)
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(item.title).font(.headline).foregroundStyle(AppColors.text).multilineTextAlignment(.center)
                Button {
                    onPlay(item.id)
                    dismiss()
                } label: {
                    Label(FreeOpening.play, systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("getTheRest.play")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
        }
        .accessibilityIdentifier("getTheRest.got")
    }
}

/// The app's one picture for "the text stops here": a zigzag edge.
struct CutEdge: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let step: CGFloat = 8
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        var x = rect.minX
        var up = true
        while x < rect.maxX {
            x = min(rect.maxX, x + step)
            path.addLine(to: CGPoint(x: x, y: up ? rect.minY : rect.maxY))
            up.toggle()
        }
        return path
    }
}

/// Now, where the opening ends (screen 4). It sits where the end line sat, inside the scroll, so no control moves.
struct NowFreeOpeningEnd: View {
    static let scrollID = "playback.now.passage.freeOpeningEnd"

    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let heading: String

    private var whole: FreeOpening.Copy? {
        guard let id = model.snapshot.itemId, let row = model.libraryItems.first(where: { $0.id == id }) else { return nil }
        return FreeOpening.wholeArticle(for: .init(row), in: model.libraryItems.map(FreeOpening.Copy.init))
    }

    var body: some View {
        let found = whole
        VStack(alignment: .leading, spacing: 12) {
            CutEdge().stroke(AppColors.watchSecondary, lineWidth: 1.5).frame(height: 12).accessibilityHidden(true)
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Text(found == nil ? heading : FreeOpening.wholeIsHere)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    if let found { _ = model.startItem(id: found.id) } else if let id = model.snapshot.itemId { GetTheRestWatch.shared.ask(about: id) }
                } label: {
                    Text(found == nil ? FreeOpening.getTheRest : FreeOpening.listen)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .frame(minHeight: TapTarget.minimum)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("playback.now.passage.getTheRest")
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 10)
        .id(Self.scrollID)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.now.passage.end")
    }
}

/// The item page's strip for an opening (screen 3), and what it becomes once the whole article is here (screen 7).
struct GetTheRestStrip: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let itemId: String
    let wholeId: String?
    /// Whether the pinned button already starts the whole article; then this one plays the opening.
    let offersListen: Bool

    private var title: String { wholeId == nil ? FreeOpening.restIsForSubscribers : FreeOpening.wholeIsHere }

    private var action: String {
        guard wholeId != nil else { return FreeOpening.getTheRest }
        return offersListen ? FreeOpening.listenToWhole : FreeOpening.playOpening
    }

    var body: some View {
        HStack(spacing: 14) {
            if !dynamicTypeSize.isAccessibilitySize {
                page.frame(width: 54, height: 66).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(AppColors.text).fixedSize(horizontal: false, vertical: true)
                Button(action) {
                    if let wholeId {
                        _ = model.startItem(id: offersListen ? wholeId : itemId)
                    } else {
                        GetTheRestWatch.shared.ask(about: itemId)
                    }
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(AppColors.evergreen)
                .frame(minHeight: TapTarget.minimum)
                .accessibilityIdentifier("item.getTheRest.button")
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("item.getTheRest.strip")
    }

    /// A torn page, or a whole one.
    private var page: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(0..<(wholeId == nil ? 4 : 6), id: \.self) { index in
                Capsule().frame(width: index == 0 ? 30 : 38, height: 3)
            }
            Spacer(minLength: 0)
            if wholeId == nil { CutEdge().stroke(AppColors.secondaryText, lineWidth: 1.5).frame(height: 7) }
        }
        .padding(8)
        .foregroundStyle(AppColors.secondaryText)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppColors.secondaryText, lineWidth: 1.5))
    }
}
