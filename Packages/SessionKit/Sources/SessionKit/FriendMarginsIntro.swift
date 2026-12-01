import Foundation

/// The top of an item's screen while a friend's Margins wait to be heard (#3219, slice 1 of #3247): who sent them,
/// how many and how long, and the one line that says what a Margin is.
///
/// A friend arriving from Cole's file has never seen the app. The #3247 screens the owner reviewed open with
/// "From Cole", then the title, then "3 Margins · about 2 min" and the explanation. The explanation has two versions
/// (owner, 2026-11-02, "Two versions"): "voice note" when every Margin is spoken, and a plain "note" when any is
/// written, because the on-device voice reads written ones and "voice note" would suggest Cole's own voice.
///
/// A packet of replies to the listener's own Margins is the sender's screen, not a first-time friend's (#3889): it
/// says "Replies from Sam" and "2 replies to your Margins", and it does not explain what a Margin is. A packet with
/// some of each says "From Sam" and "1 reply and 1 new Margin", also without the explanation.
public struct FriendMarginsIntro: Equatable, Sendable {
    /// "From Cole", or "From a friend" when the packet carries no single name. "Replies from Cole" when every Margin
    /// answers the listener's own; "Replies from a friend" for an unnamed sender, "Replies from friends" for several.
    public let senderLine: String
    /// "3 Margins · about 2 min": the Margins alone, without the lead-ins "Skip to …" adds. "2 replies to your
    /// Margins · about 1 min" for replies, "1 reply and 1 new Margin · about 1 min" for a mix. It counts only the Margins
    /// that play; when none can, it counts the rest with no length: "2 Margins" (#5400).
    public let countLine: String
    /// What a Margin is, once, in the version that fits these Margins. Nil for replies and for a mix with replies in it:
    /// the listener made the Margins being answered.
    public let explanation: String?
    /// Under the count line when some waiting reply answers a Margin that isn't on this phone (#4174): a reply packet
    /// never carries the Margin it answers, so a fresh install or a deleted Margin can't show it. Nil when every parent
    /// resolves.
    public let missingParentLine: String?
    /// "1 more can't play at its place. It's listed below." when some of the friend's Margins can't play here (#5400):
    /// not placed in this copy, or nothing to play yet. They aren't in the count, which promises only what plays; the
    /// friend's cards further down list them. Nil when every Margin can play.
    public let notPlayableLine: String?
    /// How many of the waiting Margins can play: only an intro with something to play keeps Mark complete and the
    /// Margins count pill out of the way and holds an early tap (#5400).
    public let playableCount: Int

    /// Nil when no friend Margins wait, so the screen shows nothing new. `playable` are the review's entries, the ones
    /// that play; `notPlayable` the rest of the friend's unheard Margins (`FriendUnheardMargins.notPlayable`). `noun` is
    /// what the listener calls the open item ("in this article").
    public init?(
        playable: [ItemListeningChoices.WaitingMargin], notPlayable: [ItemListeningChoices.WaitingMargin], noun: SourceNoun
    ) {
        let margins = playable + notPlayable
        guard !margins.isEmpty else { return nil }
        playableCount = playable.count
        let name = Self.singleName(margins)
        let mix = FriendReplyMix(margins)
        if mix.hasReplies {
            // Several senders, named or not: "friends". One sender with no name: "a friend".
            let several = Set(margins.map { $0.senderName.trimmingCharacters(in: .whitespacesAndNewlines) }).count > 1
            let who = several ? "friends" : (name ?? "a friend")
            senderLine = mix.isAllReplies ? "Replies from \(who)" : "From \(who)"
        } else {
            senderLine = "From \(name ?? "a friend")"
        }

        // The count promises only what plays. With nothing playable it counts the rest, with no length: no number of
        // minutes for audio that won't start.
        let counted = playable.isEmpty ? notPlayable : playable
        let countedMix = FriendReplyMix(counted)
        let countWords = countedMix.hasReplies ? countedMix.spokenCount : "\(counted.count) Margin\(counted.count == 1 ? "" : "s")"
        if playable.isEmpty {
            countLine = countWords
        } else {
            let totalMs = playable.reduce(0) { sum, margin in
                sum + max(0, margin.audioDurationMs ?? ItemListeningChoices.spokenLengthMs(of: margin.transcript))
            }
            let minutes = max(1, Int((Double(totalMs) / 60_000).rounded()))
            countLine = "\(countWords) · about \(minutes) min"
        }

        let orphans = margins.filter(\.parentMissing).count
        missingParentLine = orphans == 0 ? nil : orphans == 1
            ? "1 answers a Margin that isn't on this phone. Replies don't carry the Margin they answer."
            : "\(orphans) answer Margins that aren't on this phone. Replies don't carry the Margins they answer."

        switch (playable.isEmpty, notPlayable.count) {
        case (_, 0): notPlayableLine = nil
        case (false, 1): notPlayableLine = "1 more can't play at its place. It's listed below."
        case (false, let more): notPlayableLine = "\(more) more can't play at their places. They're listed below."
        case (true, 1): notPlayableLine = "It can't play at its place. It's listed below."
        case (true, _): notPlayableLine = "They can't play at their places. They're listed below."
        }

        // "You'll hear each one there" is a promise, so it goes when any Margin can't play.
        let who = name ?? "your friend"
        let anyWritten = margins.contains { $0.audioDurationMs == nil }
        explanation = mix.hasReplies ? nil : anyWritten
            ? "A Margin is a note \(who) left at a moment in this \(noun.inSentence)." + (notPlayable.isEmpty ? " You'll hear each one there." : "")
            : "A Margin is a voice note \(who) left at a moment in this \(noun.inSentence)."
    }

    /// The item screen's intro (#5400): `entries` are the review's Margins that can play (`newSharedMargins`), `unheard`
    /// every unheard Margin the friend sent on the item (`FriendUnheardMargins.waiting`), playable or not.
    public init?(entries: [SharedMarginReview.Entry], unheard: [FriendUnheardMargins.Margin], noun: SourceNoun) {
        self.init(
            playable: entries.map(\.waitingMargin),
            notPlayable: FriendUnheardMargins.notPlayable(unheard, besides: entries).map(\.waitingMargin), noun: noun)
    }

    /// The one sender's name, or nil for several senders or none named.
    static func singleName(_ margins: [ItemListeningChoices.WaitingMargin]) -> String? {
        let names = Set(margins.map { FriendName.usable($0.senderName) ?? "" })
        guard names.count == 1, let name = names.first, !name.isEmpty else { return nil }
        return name
    }
}
