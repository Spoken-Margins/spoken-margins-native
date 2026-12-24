import Foundation
import SessionKit
import SessionKitSharing

/// "Find the good parts" (#5475): the one sheet that asks the listener's AI for a few stops on a long article, takes the
/// reply back, previews the stops on a drawing of the article and adds them as a silent stop layer. The rules (which item,
/// where each stop lands, what Add stores) are `StopLayerPlan` in SessionKitSharing; this holds only what the sheet shows.
/// It is its own object, not more `@Published` on `Gate1AppModel`, so the sheet redraws without the whole model.
@MainActor
final class GoodPartsModel: ObservableObject {
    /// One open sheet, for one item.
    struct Sheet: Identifiable, Equatable, Sendable {
        /// Kept across phases, so a change of phase redraws the sheet and never rebuilds it.
        let id: UUID
        let itemId: String
        let title: String
        /// "Article · 1 h 32 min".
        let kindLine: String
        /// "Your AI gets this article's link".
        let sourceLine: String
        /// How the prompt gives the AI the item.
        let source: GoodPartsPrompt.Source
        let strip: GoodPartsStripModel
        var phase: Phase
        /// Opened by a pasted list's reply for one item (#6373): Add writes Your AI's Last list ("3 stops added to …").
        var fromListArrival = false

        init(
            itemId: String, title: String, kindLine: String, sourceLine: String, source: GoodPartsPrompt.Source,
            strip: GoodPartsStripModel, phase: Phase, fromListArrival: Bool = false
        ) {
            id = UUID()
            self.itemId = itemId
            self.title = title
            self.kindLine = kindLine
            self.sourceLine = sourceLine
            self.source = source
            self.strip = strip
            self.phase = phase
            self.fromListArrival = fromListArrival
        }

        /// The same sheet in another phase.
        init(_ sheet: Sheet, phase: Phase) {
            self = sheet
            self.phase = phase
        }
    }

    enum Phase: Equatable, Sendable {
        /// Nothing asked yet: Ask your AI.
        case ask
        /// Asked at this time: Paste your AI's reply.
        case paste(askedAt: Date?)
        /// A Paste that couldn't be used: the words go in the ochre box under the strip.
        case refused(String, askedAt: Date?)
        /// Reading and placing a reply.
        case reading(askedAt: Date?)
        case preview(StopLayerPlan.Preview)
        /// The item already has a set: the same list, read-only.
        case manage(StopLayerPlan.Managed)

        /// When the listener asked, for the Paste states.
        var askedAt: Date? {
            switch self {
            case .paste(let at), .refused(_, let at), .reading(let at): return at
            case .ask, .preview, .manage: return nil
            }
        }
    }

    @Published var sheet: Sheet? {
        didSet { if let left = oldValue, left.id != sheet?.id { arrivalPreviewLeft(left) } }
    }

    /// The sheet whose stops Add stored, so its closing doesn't write "Not added" over the Last list (#6373).
    var storedArrivalSheetID: UUID?

    /// A pasted list's Preview left without Add, by Not now, ✕, a swipe down or a newer sheet, or dropped while it waited
    /// and never shown: Your AI's Last list stops saying "ready to add" for stops that were never stored (#6373).
    private func arrivalPreviewLeft(_ left: Sheet) {
        guard left.fromListArrival, case .preview(let preview) = left.phase, preview.hasStopsToAdd else { return }
        guard storedArrivalSheetID != left.id else { storedArrivalSheetID = nil; return }
        LinkListArrivalRecord(title: nil, date: Date(), summary: preview.declinedSummary(itemTitle: left.title)).save()
    }
    /// A tap on Add is under way, so a second tap stores nothing more.
    @Published var isAdding = false
    /// The open set's decisions and what was answered (#6345), read after the sheet opens on Manage. Nil with none.
    @Published var answers: Answers?

    /// An assistant's decisions on the Manage sheet: one row each, and Send answers goes to `by`.
    struct Answers: Equatable, Sendable {
        let layerId: String
        let by: String
        let rows: [DecisionAnswers.Row]
    }

    var isPresented: Bool { sheet != nil }

    func setPhase(_ phase: Phase, itemId: String) {
        guard sheet?.itemId == itemId else { return }
        sheet?.phase = phase
    }

    func close() {
        sheet = nil
        answers = nil
        isAdding = false
        waitingSheet = nil
    }

    /// The sheet `present(_:whenClear:)` holds until nothing covers the root.
    var waitingSheetID: UUID? { waitingSheet?.id }

    /// Every way a waiting sheet goes without being shown (a newer one, one opened meanwhile, `close()`, ten minutes) passes
    /// here, so a pasted list's Preview dropped unseen is recorded as not added (#6373 audit). Set `sheet` before clearing
    /// this when the waiting sheet is the one shown.
    private var waitingSheet: Sheet? {
        didSet {
            if let dropped = oldValue, dropped.id != waitingSheet?.id, dropped.id != sheet?.id { arrivalPreviewLeft(dropped) }
        }
    }

    /// Presents `sheet` now, or once `isCovered` says nothing covers the root that presents it: a sheet still up there (the
    /// Conversation paste's closing, the Add sheet the Files route runs in until it returns, Settings around Your AI's
    /// Paste row) would swallow it, and the route would report nothing. The caller returns first, so a route that closes
    /// its own sheet when it's done lets this one up. A newer sheet, or one the listener opened meanwhile, wins; one still
    /// waiting after ten minutes is dropped.
    func present(_ sheet: Sheet, whenClear isCovered: @escaping @MainActor () -> Bool) {
        guard isCovered() else {
            waitingSheet = nil
            self.sheet = sheet
            return
        }
        waitingSheet = sheet
        Task { @MainActor [weak self] in
            for _ in 0..<6_000 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.waitingSheetID == sheet.id else { return }
                guard self.sheet == nil else { self.waitingSheet = nil; return }
                if !isCovered() {
                    self.sheet = sheet
                    self.waitingSheet = nil
                    return
                }
            }
            if self?.waitingSheetID == sheet.id { self?.waitingSheet = nil }
        }
    }
}

/// The article drawn to scale for the sheet's strip: its chapters as segments in proportion to their length, hatched from
/// the first appendix.
struct GoodPartsStripModel: Equatable, Sendable {
    struct Segment: Equatable, Sendable {
        /// Share of the whole width, 0...1.
        let width: Double
        let hatched: Bool
    }

    let segments: [Segment]
    /// Where "Appendices" goes, 0...1, nil with no appendix.
    let appendixStart: Double?

    static func make(chapters: [Chapter], textLength: Int) -> GoodPartsStripModel {
        let total = max(1, textLength)
        let sorted = chapters.filter { $0.endChar > $0.startChar }.sorted { $0.startChar < $1.startChar }
        guard !sorted.isEmpty else { return GoodPartsStripModel(segments: [Segment(width: 1, hatched: false)], appendixStart: nil) }
        let appendixIndex = sorted.firstIndex { chapter in
            let title = chapter.title.trimmingCharacters(in: .whitespaces).lowercased()
            return title.hasPrefix("appendix") || title.hasPrefix("appendices") || title.hasPrefix("annex")
        }
        let segments = sorted.enumerated().map { index, chapter in
            Segment(width: Double(chapter.endChar - chapter.startChar) / Double(total), hatched: appendixIndex.map { index >= $0 } ?? false)
        }
        return GoodPartsStripModel(segments: segments, appendixStart: appendixIndex.map { Double(sorted[$0].startChar) / Double(total) })
    }
}
