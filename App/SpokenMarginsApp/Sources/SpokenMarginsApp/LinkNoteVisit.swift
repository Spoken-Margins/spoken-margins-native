import SessionKit
import SwiftUI

/// The note a "Link note" tap asked Margins for (#7101): scrolls the list to it with no animation, checks that the list
/// came to rest there (`NowSceneLanding`), then washes it for a moment. The row stays open until the listener leaves the
/// tab, changes the filter or the item.
@MainActor
final class LinkNoteVisit: ObservableObject {
    /// The asked note's row; nil when none is asked for by name.
    @Published private(set) var rowID: String?
    /// The list's id the tap scrolled to, whose place is watched.
    @Published private(set) var scrollID: String?
    @Published private(set) var isWashed = false
    /// Bumped when the list is at rest at the note: VoiceOver's focus moves to its row.
    @Published private(set) var focusRequest = 0

    static let washSeconds = 2.5
    static let washFadeSeconds = 0.6

    // Where the list is. Not published: a scroll changes them constantly and nothing drawn depends on them.
    private var place: NowSceneLanding.Row?
    fileprivate var pageHeight: Double = 0
    fileprivate var isAtEnd = false
    fileprivate var isMoving = false
    private var check: Task<Void, Never>?
    private var fade: Task<Void, Never>?

    func show(_ target: QuoteLinkNotes.ScrollTarget, proxy: ScrollViewProxy, voiceOver: Bool) {
        forget()
        scrollID = target.scrollID
        rowID = target.rowID
        isWashed = target.rowID != nil // there from the first frame; its time starts when the check ends
        check = Task { @MainActor [weak self] in
            await Task.yield() // the rows are laid out first
            guard !Task.isCancelled else { return }
            proxy.scrollTo(target.scrollID, anchor: .top)
            var landing = NowSceneLanding(maximumTries: voiceOver ? 1 : NowSceneLanding.usualTries, goal: .atTop)
            // A ceiling for a list that never rests.
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                let step = landing.next(.init(
                    isMoving: self.isMoving, onScreen: [], row: self.place, pageHeight: self.pageHeight,
                    isAtEnd: self.isAtEnd))
                if step == .done { break }
                if step == .scrollAgain { proxy.scrollTo(target.scrollID, anchor: .top) }
            }
            self?.landed()
        }
    }

    /// The listener touched the list: it is theirs, so no further scroll.
    fileprivate func listenerTouched() {
        guard check != nil else { return }
        check?.cancel()
        landed()
    }

    fileprivate func place(_ place: NowSceneLanding.Row?, of id: String) {
        guard id == scrollID else { return }
        self.place = place
    }

    private func landed() {
        check = nil
        guard rowID != nil else { return }
        focusRequest &+= 1
        fade = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.washSeconds))
            guard !Task.isCancelled, let self else { return }
            withMotion(.easeOut(duration: Self.washFadeSeconds)) {
                self.isWashed = false
            }
        }
    }

    func forget() {
        check?.cancel()
        fade?.cancel()
        check = nil
        fade = nil
        place = nil
        if rowID != nil { rowID = nil }
        if scrollID != nil { scrollID = nil }
        if isWashed { isWashed = false }
    }

    static var washColor: Color { AppColors.listeningEvergreen.opacity(0.17) }
}

/// Watches the Margins list for `LinkNoteVisit`: its height, whether it is at its end, and whether it is moving.
struct LinkNoteScrollWatch: ViewModifier {
    let visit: LinkNoteVisit

    private struct Extent: Equatable {
        let height: Double
        let isAtEnd: Bool
    }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Extent.self) { geometry in
                Extent(
                    height: Double(geometry.containerSize.height),
                    isAtEnd: geometry.contentOffset.y + geometry.containerSize.height
                        >= geometry.contentSize.height + geometry.contentInsets.bottom - 1)
            } action: { _, extent in
                visit.pageHeight = extent.height
                visit.isAtEnd = extent.isAtEnd
            }
            .onScrollPhaseChange { _, phase in
                visit.isMoving = phase != .idle
                if phase == .tracking || phase == .interacting { visit.listenerTouched() }
            }
    }
}

/// Reports where the view the tap scrolled to sits on the list (#7101).
struct LinkNotePlace: ViewModifier {
    @ObservedObject var visit: LinkNoteVisit
    let id: String

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: NowSceneLanding.Row?.self) { [isTarget = visit.scrollID == id] proxy in
                guard isTarget else { return nil }
                let frame = proxy.frame(in: .scrollView(axis: .vertical))
                return NowSceneLanding.Row(top: Double(frame.minY.rounded()), bottom: Double(frame.maxY.rounded()))
            } action: { visit.place($0, of: id) }
            // A row scrolled far away is dropped without a last report, so its old place is never trusted.
            .onDisappear { visit.place(nil, of: id) }
    }
}

/// VoiceOver's focus moves to the asked note once the list is at rest.
struct LinkNoteFocus: ViewModifier {
    let request: Int
    let isAsked: Bool
    @AccessibilityFocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityFocused($isFocused)
            .onChange(of: request) { if isAsked { isFocused = true } }
    }
}

/// A note not kept yet, asked for: the wash goes around its row, which also draws on Now (#7101).
struct AskedArrivingLinkNote: ViewModifier {
    @ObservedObject var visit: LinkNoteVisit
    let id: String

    func body(content: Content) -> some View {
        content
            .modifier(LinkNoteFocus(request: visit.focusRequest, isAsked: visit.rowID == id))
            .background {
                if visit.rowID == id, visit.isWashed {
                    RoundedRectangle(cornerRadius: 10).fill(LinkNoteVisit.washColor)
                        .padding(.horizontal, -10)
                        .padding(.vertical, 4)
                        .accessibilityHidden(true)
                }
            }
            .modifier(LinkNotePlace(visit: visit, id: id))
    }
}
