/// Which one of the AI round trip's sections sits at the top of the Rules screen (#4050): the From your AI group, the
/// waiting card, the full Talk card, Talk it over again, or none. Decided here, not in the view, so every way the
/// group can empty lands on a section the host tests can name.
public enum AIRulesTopSection: Equatable, Sendable {
    case group
    case waiting
    case talk
    case again
    /// Nothing was played or added in the last 30 days: the screen is as it was before the round trip.
    case none
    /// The review summary hasn't been built since launch, so whether there is anything to talk about isn't known yet.
    case summaryNeeded

    /// - Parameters:
    ///   - hasGroup: a group from the listener's AI is waiting.
    ///   - groupDrawsSomething: whether that group resolves to anything to draw; nil while its check runs.
    ///   - summaryIsEmpty: whether the last review summary had nothing in it; nil when none was built.
    ///   - hasReadReply: a rules reply was read once, so the Talk card shrinks to Talk it over again.
    public static func choose(
        hasGroup: Bool, groupDrawsSomething: Bool?, isWaiting: Bool, summaryIsEmpty: Bool?, hasReadReply: Bool
    ) -> AIRulesTopSection {
        if hasGroup, groupDrawsSomething ?? true { return .group }
        if isWaiting { return .waiting }
        switch summaryIsEmpty {
        case nil: return .summaryNeeded
        case true?: return .none
        case false?: return hasReadReply ? .again : .talk
        }
    }
}
