/// One read of a pasted or chosen reply from the listener's AI, and the paste surface that started it (#5472). Paste & go's
/// bar, the Library's copied-link card and Your AI's paste row share one arrival, so each surface takes only its own
/// read's outcome: the card's list once closed an Add sheet opened over it, or put the card's refusal under Paste & go.
/// Each read has its own number, so two reads that end the same way are still two changes a view sees.
public struct LinkListPasteRead: Equatable, Sendable {
    public enum Surface: Equatable, Sendable {
        case pasteAndGo
        case card
        case yourAI
        /// The Rules screen's Paste reply (#4050).
        case rules

        public init(_ surface: ClipboardLinkOffer.Surface) {
            switch surface {
            case .card: self = .card
            case .yourAI: self = .yourAI
            case .rules: self = .rules
            case .bar: self = .pasteAndGo // the Add sheet's paste-or-type bar is Paste & go's place (#5876)
            }
        }
    }

    public enum Phase: Equatable, Sendable {
        /// The text turned out to hold no list and went the old way (a link import shows its own progress).
        case idle
        /// The reply is being read, or its list is being added.
        case reading
        /// The list arrived (the banner says how it went); Paste & go's sheet can close.
        case added
        /// Nothing was added. The message shows on the surface that was tapped.
        case refused(String)
    }

    public let id: Int
    public let surface: Surface
    public private(set) var phase: Phase = .reading
    /// The named collection an added list left waiting (#5474), so the surface that pasted it can open its preview.
    public private(set) var aiListKey: String?
    /// The Library collection an added list made or added to (#5604), so Your AI's brief can show "In your Library".
    public private(set) var collectionID: String?

    public init(id: Int, surface: Surface) {
        self.id = id
        self.surface = surface
    }

    /// Ends the read. Only the first outcome counts.
    public mutating func finish(_ outcome: Phase, aiListKey: String? = nil, collectionID: String? = nil) {
        guard phase == .reading, outcome != .reading else { return }
        phase = outcome
        self.aiListKey = outcome == .added ? aiListKey : nil
        self.collectionID = outcome == .added ? collectionID : nil
    }

    /// The read's outcome for `surface`: nil while it is still reading, and nil for every other surface.
    public func outcome(for surface: Surface) -> Phase? {
        guard self.surface == surface, phase != .reading else { return nil }
        return phase
    }
}
