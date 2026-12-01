import Foundation

/// The app expects a reply from the listener's own AI (#5472, Design 2c, "Expecting a reply"). Share with Your AI or
/// Copy Prompt starts it; while it lasts, the Library's copied-link card reads "Your AI's reply" instead of "Link
/// detected" for a new copy and has no auto-dismiss timer.
///
/// It never widens when the card shows: the card still needs iOS's content-free link check (`ClipboardLinkOffer.Signals
/// .looksLikeLink`, the owner's links-only rule, #1379). It only changes the card's label and timer. It records the
/// pasteboard's change count right after the app's own copy (and again when the share sheet closes, so the sheet's own
/// Copy action isn't taken for the reply), so the prompt itself never gets the reply label.
///
/// It ends when any list arrives, when the listener taps the card's X while it reads "Your AI's reply", or `window`
/// after it started. Stored in `UserDefaults` as JSON so it survives a relaunch; a build without it ignores the key.
public struct AIReplyExpectation: Codable, Equatable, Sendable {
    public static let defaultsKey = "aiReplyExpectedV1"
    /// How long after the listener's copy or share the card keeps the reply label.
    public static let window: TimeInterval = 24 * 60 * 60

    public var startedAt: Date
    /// The pasteboard change count of the app's own copy. A copy with this count is the prompt, not a reply.
    public var changeCount: Int

    public init(startedAt: Date, changeCount: Int) {
        self.startedAt = startedAt
        self.changeCount = changeCount
    }

    /// Whether the window is still open at `now`. A clock set back before the start counts as open.
    public func isActive(at now: Date) -> Bool {
        now.timeIntervalSince(startedAt) < Self.window
    }

    /// Whether the card, as `offer` describes it, reads "Your AI's reply": it is offered (a new, unhandled copy that
    /// iOS's link check matched) and that copy is not the app's own prompt.
    public func labelsCard(_ offer: ClipboardLinkOffer, at now: Date) -> Bool {
        guard isActive(at: now), offer.isOffered, let current = offer.changeCount else { return false }
        return current != changeCount
    }

    // MARK: Storage

    /// The stored expectation, or nil when there is none, it can't be read, or its window has ended (then it is removed).
    public static func load(from defaults: UserDefaults = .standard, now: Date = Date()) -> AIReplyExpectation? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        guard let expectation = try? decoder.decode(AIReplyExpectation.self, from: data), expectation.isActive(at: now) else {
            defaults.removeObject(forKey: defaultsKey)
            return nil
        }
        return expectation
    }

    /// Starts (or restarts: a later start wins) the window after the app copied the prompt.
    @discardableResult
    public static func start(changeCount: Int, now: Date = Date(), defaults: UserDefaults = .standard) -> AIReplyExpectation {
        let expectation = AIReplyExpectation(startedAt: now, changeCount: changeCount)
        expectation.save(to: defaults)
        return expectation
    }

    /// Records the change count again, when the share sheet closes: a Copy in the sheet is still the prompt. Does nothing
    /// without a running window.
    public static func recordChangeCount(_ changeCount: Int, now: Date = Date(), defaults: UserDefaults = .standard) {
        guard var expectation = load(from: defaults, now: now) else { return }
        expectation.changeCount = changeCount
        expectation.save(to: defaults)
    }

    public static func end(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }

    func save(to defaults: UserDefaults) {
        if let data = try? Self.encoder.encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
