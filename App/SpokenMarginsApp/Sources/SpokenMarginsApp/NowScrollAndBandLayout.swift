import SwiftUI

/// The Now scroll view with the Back to playing band under it (#5457): the band takes its own height, and the scroll view
/// takes exactly the rest, never less than `minimumScrollHeight`.
///
/// A `VStack` did this first, and the PR build hung: the main thread spun in the lazy list's estimates and placements
/// over the scene's rows on a slow drag with the band showing (Test Desk, #5457). A stack sizes its children by asking
/// each how small and how large it can be, and a vertical `ScrollView` asked for its size with unbounded height answers
/// with its content's height, so the scene's lazy list had to measure every row, again on each scroll. This layout only
/// ever offers the scroll view a bounded height, the one it gets, as when it stood alone in the pane.
///
/// Exactly two subviews: the scroll view, then the band. The band may be empty (zero height) while it doesn't show.
struct NowScrollAndBandLayout: Layout {
    var minimumScrollHeight: CGFloat

    /// The proposals this layout made to its scroll view, for the layout test. Nil in the app.
    var recordScrollProposal: (@MainActor (ProposedViewSize) -> Void)? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // Fills what it is offered, as the scroll view alone did; it never asks the scroll view what it would like.
        #if DEBUG
        NowLayoutDiagnostics.note("fit \(proposal)")
        #endif
        return proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let scroll = subviews.first else { return }
        #if DEBUG
        NowLayoutDiagnostics.note("place \(bounds)")
        #endif
        let bandHeight = subviews.count > 1
            ? subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            : 0
        let scrollHeight = max(minimumScrollHeight, bounds.height - bandHeight)
        let scrollProposal = ProposedViewSize(width: bounds.width, height: scrollHeight)
        if let recordScrollProposal { MainActor.assumeIsolated { recordScrollProposal(scrollProposal) } }
        scroll.place(at: bounds.origin, anchor: .topLeading, proposal: scrollProposal)
        if subviews.count > 1 {
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + scrollHeight), anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bandHeight))
        }
    }
}

#if DEBUG
/// Temporary, for #5457's hang: the first calls of the layout, printed to the test log. Removed before arming.
enum NowLayoutDiagnostics {
    nonisolated(unsafe) static var count = 0
    static func note(_ line: String) {
        count += 1
        if count <= 60 || count % 5000 == 0 { print("NowLayoutDiag \(count): \(line)") }
    }
}
#endif
