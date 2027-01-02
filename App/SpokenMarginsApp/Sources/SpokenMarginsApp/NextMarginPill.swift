import SessionKit
import SwiftUI

/// The small floating pill in the bottom right of whichever playback tab is showing (owner's prototype v3). It holds the
/// Margins' state for this listen (#5689, #5637), in one of three shapes (`NextMarginPillState`):
/// 1. "Margins off": the item is in a quiet listen; one tap turns Margins on.
/// 2. Today's "Next Margin in 1:18", led by a 44 pt segment with the Margin bubble that turns Margins off for this
///    listen. Where the press goes is `NextMarginSkip`; it only moves the player when pressed, never by itself.
/// 3. Nothing ahead and a second listen is possible: "Skip to Sam's Margins · 2 min", filled, the item screen's own
///    words and action.
/// 4. At the item's end with something new to share: "Share replies with Shanti" or "Share your Margins", filled, which
///    opens the player's own Share (#6157). It comes before shape 3.
/// 5. At a friend's item's end with nothing left to share back and none of their Margins unheard: "A good part next",
///    which opens one or two of the catalog's tasters (#6490). Only where `offersEndTaster` (the pill over the panes).
/// The tab's content scrolls under it.
struct NextMarginPill: View {
    @EnvironmentObject private var model: Gate1AppModel
    /// Optional: tests host the player without the catalog drawer (as `\.firstRunGuide`), and then no taster shows.
    @Environment(\.catalogDrawerIfPresent) private var catalogDrawer
    @State private var playbackTick = 0 // the countdown follows the playhead (#2074)
    /// Whether this pill may take its last shape, "A good part next" (#6490). Only the pill over the panes; the compact
    /// dock's lane sizes itself from `isShowing`, which doesn't know the catalog.
    let offersEndTaster: Bool
    @State private var tasterSheet: [CatalogTasterListing]?
    @State private var tasterAdded: (itemId: String, listing: CatalogTasterListing)?
    /// In the compact dock's lane (#5803) the pill keeps its last shape while the lane fades out. The pill follows the
    /// playback clock itself, so it turned empty a frame before the lane's fade began and the pill vanished in one frame
    /// (Test Desk on f6c8651, 4 of 4). The held pill takes no taps and VoiceOver skips it.
    let holdsLastShapeWhileHidden: Bool
    /// The gap on its right: 16 pt from the screen's edge, and none in the split's column, whose right edge it shares
    /// with the pencil and the progress line (#5623).
    let trailingMargin: CGFloat
    /// Upright on Now, the bottom left corner the pill leaves to `LinkNoteDueButton` (#7057); nil everywhere else.
    let corner: NextMarginPillCorner?
    @State private var lastShown: NextMarginPillState = .hidden

    /// Spelled out: the private state above would make the memberwise initializer private.
    init(holdsLastShapeWhileHidden: Bool = false, trailingMargin: CGFloat = NextMarginPillFrame.edgeMargin, offersEndTaster: Bool = false, corner: NextMarginPillCorner? = nil) {
        self.corner = corner
        self.holdsLastShapeWhileHidden = holdsLastShapeWhileHidden
        self.trailingMargin = trailingMargin
        self.offersEndTaster = offersEndTaster
    }

    /// The morph between the shapes: 0.25 s, instant under Reduce Motion (`withMotion`, `motionAnimation`).
    private static let morph = Animation.easeInOut(duration: 0.25)

    var body: some View {
        let _ = playbackTick
        let source = MarginsTabSource(model: model)
        let tasters = offersEndTaster ? catalogDrawer.map { FriendEndTasterOffer.listings(model: model, drawer: $0) } ?? [] : []
        let live: NextMarginPillState = model.recordingNavigationIsLocked
            ? .hidden : source.pillState(model: model, offersTaster: !tasters.isEmpty)
        let state: NextMarginPillState = live == .hidden && holdsLastShapeWhileHidden ? lastShown : live
        Group {
            switch state {
            case .off: offPill(source)
            case .next(let skip): onPill(skip, source: source)
            case .secondListen(let listen): secondListenPill(listen, source: source)
            case .share(let share): sharePill(share)
            case .taster: tasterPill(tasters)
            case .hidden: EmptyView()
            }
        }
        .motionAnimation(Self.morph, value: Self.shape(state))
        .allowsHitTesting(state == live)
        .accessibilityHidden(state != live)
        .modifier(NextMarginPillFrame(
            leading: corner == nil ? NextMarginPillFrame.edgeMargin : CGFloat(NextMarginPillCorner.pillLeading),
            trailing: trailingMargin,
            cap: corner?.capsAtXXLarge == true ? .xxLarge : NextMarginPillFrame.textCap))
        .padding(.bottom, 6)
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
        .onChange(of: live, initial: true) { _, shown in
            if holdsLastShapeWhileHidden, shown != .hidden { lastShown = shown }
        }
        // The catalog's bundled copy, read once without the network, so the end of a friend's item knows its tasters.
        .task { if offersEndTaster { await catalogDrawer?.loadSnapshot() } }
        .trackedSheet(isPresented: Binding(get: { tasterSheet != nil }, set: { if !$0 { tasterSheet = nil } }), onDismiss: {
            // The taster starts once its sheet has gone, at its passage (#6005's landing).
            guard let added = tasterAdded else { return }
            tasterAdded = nil
            model.startTaster(itemId: added.itemId, listing: added.listing)
        }) {
            FriendEndTasterSheet(listings: tasterSheet ?? [], added: $tasterAdded)
        }
    }

    /// Whether the pill draws anything. On Timeline and Margins it sits in a lane of its own above the compact dock,
    /// which is there only while this is true, so the list ends above the pill instead of under it (#5803, #5775).
    @MainActor
    static func isShowing(model: Gate1AppModel) -> Bool {
        guard !model.recordingNavigationIsLocked else { return false }
        if case .hidden = MarginsTabSource(model: model).pillState(model: model) { return false }
        return true
    }

    /// Which shape, for the morph: the countdown ticking is not a change of shape.
    private static func shape(_ state: NextMarginPillState) -> Int {
        switch state {
        case .off: 1
        case .next: 2
        case .secondListen: 3
        case .share: 4
        case .taster: 5
        case .hidden: 0
        }
    }

    // MARK: 1. Off for this listen

    private func offPill(_ source: MarginsTabSource) -> some View {
        Button {
            withMotion(Self.morph) { model.endQuietListen(itemId: source.itemId, reason: .pill) }
        } label: {
            HStack(spacing: 8) {
                StruckMarginBubble()
                    .frame(width: 28)
                Text("Margins off")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .frame(minHeight: 36)
            .background(AppColors.watchControl.opacity(0.8), in: Capsule())
            .overlay(Capsule().strokeBorder(AppColors.watchSecondary.opacity(0.24)))
            .shadow(radius: 7, y: 4)
            .frame(minHeight: 44) // a 44 pt target around the 36 pt pill
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityShowsLargeContentViewer { Label("Margins off", systemImage: "bubble.left") }
        .accessibilityLabel("Margins off for this listen")
        .accessibilityHint("Double-tap to turn them on.")
        .accessibilityIdentifier("playback.marginsOff.pill")
        .motionTransition(.opacity)
    }

    // MARK: 2. On, a Margin ahead

    private func onPill(_ skip: NextMarginSkip, source: MarginsTabSource) -> some View {
        HStack(spacing: 0) {
            Button {
                withMotion(Self.morph) { model.startQuietListen(itemId: source.itemId) }
            } label: {
                Image(systemName: "bubble.left")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 36)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityShowsLargeContentViewer { Label("Turn Margins off", systemImage: "bubble.left") }
            .accessibilityLabel("Turn Margins off for this listen")
            .accessibilityIdentifier("playback.marginsOff.segment")
            Rectangle()
                .fill(AppColors.watchSecondary.opacity(0.24))
                .frame(width: 1, height: 24)
                .accessibilityHidden(true)
            Button { source.pressNext(skip, model: model) } label: {
                NextMarginCountdownLabel(countdown: skip.countdown, shrinks: corner != nil,
                                         short: corner?.shortensNextWords == true)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityShowsLargeContentViewer { Label("Next Margin in \(skip.countdown)", systemImage: "forward.fill") }
            .accessibilityLabel("Skip to next Margin, in \(skip.countdown)")
            .accessibilityIdentifier("playback.nextMargin.pill")
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white)
        .background(
            Capsule()
                .fill(AppColors.watchControl.opacity(0.8))
                .overlay(Capsule().strokeBorder(AppColors.watchSecondary.opacity(0.24)))
                .frame(minHeight: 36)
                .padding(.vertical, 4)
                .shadow(radius: 7, y: 4)
        )
        .accessibilityElement(children: .contain)
        .motionTransition(.opacity)
    }

    // MARK: 4. At the end: the share callout (#6157)

    /// The same sheet as the player's Share (#5601: no second Share door, only a callout for it): with replies to a
    /// friend it opens on "Share replies with <friend>", otherwise on the review of this item's Margins.
    /// "Send the paper back" (#5603) opens the comment export sheet in its paper-back mode instead.
    private func sharePill(_ share: NextMarginPillState.EndShare) -> some View {
        Button {
            if share == .paperBack { model.openPaperBack() } else { model.openPlaybackShare() }
        } label: {
            SecondListenPillLabel(title: share.title, systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.plain)
        .accessibilityShowsLargeContentViewer { Label(share.title, systemImage: "square.and.arrow.up") }
        .accessibilityLabel(share.title)
        .accessibilityHint(share == .paperBack
            ? "Opens your comments to check, then sends a copy of the paper with them"
            : "Opens the review of your Margins here, with Share ready")
        .accessibilityIdentifier("playback.endShare.pill")
        .motionTransition(.move(edge: .bottom).combined(with: .opacity)) // rises in
    }

    // MARK: 5. At a friend's item's end: a good part next (#6490)

    /// Opens the sheet with the tasters as they are now, so a row never changes under the listener's finger.
    private func tasterPill(_ tasters: [CatalogTasterListing]) -> some View {
        Button { tasterSheet = tasters } label: {
            SecondListenPillLabel(title: FriendEndTasters.title, systemImage: "headphones")
        }
        .buttonStyle(.plain)
        .accessibilityShowsLargeContentViewer { Label(FriendEndTasters.title, systemImage: "headphones") }
        .accessibilityLabel(FriendEndTasters.title)
        .accessibilityHint("Opens free articles that start at their best passage")
        .accessibilityIdentifier("playback.friendEndTaster.pill")
        .motionTransition(.move(edge: .bottom).combined(with: .opacity)) // rises in
    }

    // MARK: 3. Nothing ahead: the second listen

    private func secondListenPill(_ listen: ItemListeningChoices.SecondListen, source: MarginsTabSource) -> some View {
        Button { source.start(listen, model: model) } label: {
            SecondListenPillLabel(title: listen.title)
        }
        .buttonStyle(.plain)
        .accessibilityShowsLargeContentViewer { Label(listen.title, systemImage: "bubble.left") }
        .accessibilityLabel(listen.accessibilityLabel)
        .accessibilityIdentifier("playback.secondListen.pill")
        .motionTransition(.move(edge: .bottom).combined(with: .opacity)) // rises in
    }
}

/// A hidden copy of one of the pill's shapes, laid out exactly where the drawn pill is, so the player on its side can read
/// where each shape's top would be without reading the drawn pill (#5490 Design ruling, eighth amendment, rule 2). It
/// changes only with the text size, the pane or the rotation. Opacity 0, no hits, hidden from VoiceOver, as `KeepsRoom`.
struct NextMarginPillMeasure: View {
    struct Words: Hashable {
        let title: String
        let systemImage: String
    }

    enum Shape {
        /// "Next Margin in 1:18" beside its 44 pt segment, or "Margins off": one line, 44 pt.
        case oneLine
        /// The second-listen or share pill: as tall as the tallest of these words.
        case tall([Words])
    }

    let shape: Shape
    /// The corner the drawn pill leaves upright on Now (#7057), so the copy wraps as the pill does.
    var corner: NextMarginPillCorner?

    var body: some View {
        Group {
            switch shape {
            case .oneLine:
                HStack(spacing: 0) {
                    Color.clear.frame(width: 44, height: 36).frame(minHeight: 44)
                    Color.clear.frame(width: 1, height: 24)
                    NextMarginCountdownLabel(countdown: "0:00").frame(minHeight: 44)
                }
                .font(.subheadline.weight(.semibold))
            case .tall(let words):
                ZStack(alignment: .bottomTrailing) {
                    ForEach(words, id: \.self) { SecondListenPillLabel(title: $0.title, systemImage: $0.systemImage) }
                }
            }
        }
        .modifier(NextMarginPillFrame(
            leading: corner == nil ? NextMarginPillFrame.edgeMargin : CGFloat(NextMarginPillCorner.pillLeading),
            cap: corner?.capsAtXXLarge == true ? .xxLarge : NextMarginPillFrame.textCap))
        .padding(.bottom, 6)
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Where the pill sits and how large its words grow (#5896). It floats over the tab's content like a bar, so its words stop
/// growing at `textCap` and a long press shows them full size in the Large Content Viewer, as the pinned main button does
/// (`ItemStartControls.pinnedMainButtonTextCap`). Uncapped, at accessibility5 on an iPhone SE "Skip to Sam's Margins"
/// took the screen's width and three lines and covered the item's title. It keeps 16 pt from both screen edges, or from
/// its left only in the split's column (`trailing`). Upright on Now it starts further in (`NextMarginPillCorner`, #7057).
struct NextMarginPillFrame: ViewModifier {
    static let textCap = DynamicTypeSize.xxxLarge
    static let edgeMargin: CGFloat = 16
    var leading: CGFloat
    var trailing: CGFloat
    var cap: DynamicTypeSize

    init(leading: CGFloat = Self.edgeMargin, trailing: CGFloat = Self.edgeMargin, cap: DynamicTypeSize = Self.textCap) {
        self.leading = leading
        self.trailing = trailing
        self.cap = cap
    }

    func body(content: Content) -> some View {
        content
            .dynamicTypeSize(...cap)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
    }
}

/// The pill's shape: a capsule at one line (up to 44 pt tall, at every size up to the cap), and a rounded rectangle when
/// its words wrap, so the ends never cut into a second line the way a `Capsule` did (#5896).
struct NextMarginPillShape: Shape {
    static let cornerRadius: CGFloat = 22

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: min(Self.cornerRadius, rect.height / 2)).path(in: rect)
    }
}

/// "Next Margin in 1:18": one line, the countdown in the accent colour.
struct NextMarginCountdownLabel: View {
    let countdown: String
    /// Upright on Now (#7057): the words and the countdown are one text, so they shrink together rather than be cut. That
    /// is for a countdown of 100 minutes or more.
    var shrinks = false
    /// "Next in 12:46", for a window too narrow for the full words.
    var short = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "forward.fill")
            if shrinks {
                Text("\(Text(short ? "Next" : "Next Margin")) \(Text("in \(countdown)").foregroundStyle(AppColors.listeningAccent))")
                    .monospacedDigit()
                    .minimumScaleFactor(0.9)
                    .numericTextTransition()
            } else {
                Text("Next Margin")
                Text("in \(countdown)")
                    .monospacedDigit()
                    .foregroundStyle(AppColors.listeningAccent)
                    .numericTextTransition()
            }
        }
        .lineLimit(1)
        .padding(.leading, 10)
        .padding(.trailing, 12)
    }
}

/// "Skip to Sam's Margins · 2 min", filled. It wraps rather than run past its own edge.
struct SecondListenPillLabel: View {
    let title: String
    /// The share callout's arrow at the end (#6157); the Margin bubble otherwise.
    var systemImage = "bubble.left"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
            Text(title)
                .multilineTextAlignment(.leading)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(AppColors.interjectText)
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 36)
        .background(AppColors.listeningAccent, in: NextMarginPillShape())
        .shadow(radius: 7, y: 4)
        .frame(minHeight: 44)
        .fixedSize(horizontal: false, vertical: true) // outside the min frames, so a squeeze never cuts a line
        .contentShape(Rectangle())
    }
}

/// The Margin bubble struck through: Margins off for this listen (Design, Default 6). The same glyph on the pill and the
/// arrival's "Episode first, Margins later".
struct StruckMarginBubble: View {
    var body: some View {
        Image(systemName: "bubble.left")
            .overlay {
                GeometryReader { proxy in
                    Path { path in
                        path.move(to: CGPoint(x: proxy.size.width * 0.1, y: proxy.size.height * 0.1))
                        path.addLine(to: CGPoint(x: proxy.size.width * 0.9, y: proxy.size.height * 0.9))
                    }
                    .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                }
            }
            .accessibilityHidden(true)
    }
}

/// The words and colours of "a link note is due", on the button upright and on the Margins tab on its side (#7057): the
/// link note's own green, with dark words.
enum LinkNoteDueSign {
    static let words = "1 note" // a link note's landing always holds one note (`QuoteLinkNotes.landing`)
    static let fade = Animation.easeInOut(duration: 0.25)

    /// The tag on the split's Margins tab. Fixed sizes: there is no room for larger, and a long press on the tab says it
    /// full size.
    struct Tag: View {
        let words: String
        let large: Bool

        var body: some View {
            Text(words)
                .font(.system(size: large ? 15 : 13, weight: .bold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(AppColors.interjectText)
                .padding(.horizontal, 7)
                .frame(height: large ? 20 : 18)
                .background(AppColors.listeningEvergreen, in: Capsule())
                .offset(y: large ? -13 : -10)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .motionTransition(.opacity)
        }
    }
}

/// Upright, stands in for a due link note's card where the card has no room to draw (#6962): "1 note" at the pane's
/// bottom left, which opens the note in Margins (#7057). Next Margin always leaves it that corner
/// (`NextMarginPillCorner`), and it is no taller than the pill.
struct LinkNoteDueButton: View {
    /// Its words stop growing here: the room beside the pill. A long press shows them full size.
    static let textCap = DynamicTypeSize.xLarge
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Text(LinkNoteDueSign.words)
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(AppColors.interjectText)
                .padding(.horizontal, 6)
                .frame(minWidth: CGFloat(NextMarginPillCorner.signWidth), minHeight: 36)
                .background(AppColors.listeningEvergreen, in: Capsule())
                .shadow(radius: 7, y: 4)
                .frame(minHeight: 44) // a 44 pt target around the 36 pt button
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...Self.textCap)
        .padding(.leading, CGFloat(NextMarginPillCorner.signLeading))
        .padding(.bottom, 6)
        .accessibilityShowsLargeContentViewer { Label("Link note due", systemImage: "diamond") }
        .accessibilityLabel("Link note due")
        .accessibilityHint("Opens it in Margins")
        .accessibilityIdentifier("playback.linkNote.due")
        .motionTransition(.opacity)
    }
}
