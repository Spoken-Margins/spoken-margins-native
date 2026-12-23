import Foundation

/// How a written Margin starts, given where it was asked for and what is sounding (#6157, #6414).
///
/// The pencil in the app, while a friend's Margin plays, answers her: her voice stops, the source moves to her place
/// and the reply draft opens on the player (#6157). Siri's Add Margin and the Add Voice Margin Shortcut reach the same
/// start without opening the app, so that route cut her voice off, left nothing playing and moved the app's screen.
/// "Leaving a Margin never loses the listener's place" (docs/areas.md, Answer it): a Margin from outside the app leaves
/// what was playing untouched, or pauses it and plays it on after the save. So a hands-free start holds her voice the
/// way a spoken Margin recorded over her does (#1672), answers her at her place, and her voice plays on after the save.
///
/// Both entries answer her by one rule: a reply goes at her place in your copy, or not at all. A Margin with no place
/// in your copy, or none in your Library, is refused by both, as the Reply path always refused it. One on another item
/// than the player's is answered by the pencil (which opens that item), and refused hands-free, which never changes
/// what the player holds.
///
/// The other voices keep today's start for both entries: your own Margin and a moment's voice are left sounding and
/// the Margin is written at the source's place; a scene summary (Skim) and a stop's Margin refuse, touching nothing.
public enum WrittenMarginStartPolicy {
    public enum Entry: Equatable, Sendable {
        /// The listener tapped the pencil (or Write instead) on a screen of the app.
        case onScreen
        /// Siri or a Shortcut, with the app not opened (Add Margin, Add Voice Margin).
        case handsFree
    }

    /// Where a friend's Margin sits in the listener's copy.
    public enum FriendsPlace: Equatable, Sendable {
        /// On the item in the player, at a place a reply can be anchored to.
        case inPlayingItem
        /// On another item of the Library, at a place a reply can be anchored to.
        case inAnotherItem
        /// Its source is in the Library but the Margin has no place in this copy: a reply can't be placed.
        case none
        /// Its source isn't in the Library.
        case notInLibrary
    }

    /// What is sounding over the source when the start is asked for.
    public enum Sounding: Equatable, Sendable {
        case source
        /// A friend's shared Margin; `isStop` for a stop's Margin, which answers no one (#5475).
        case friendsMargin(isStop: Bool, place: FriendsPlace)
        case ownMargin
        case marginMoment
        case skimSummary
    }

    public enum Refusal: Equatable, Sendable {
        /// "Return to the source before writing a Margin."
        case returnToSource
        /// The friend's Margin has no place in this copy, so a reply can't be placed.
        case noPlaceForReply
        /// The friend's Margin's source isn't in the Library.
        case sourceNotInLibrary
    }

    public enum Plan: Equatable, Sendable {
        /// The ordinary capture, locked to the source's place. A playing source is paused for it and put back on Save.
        case writeAtSource
        /// The in-app Reply path (#6157): stop her voice, move the source to her place, open the reply draft on the player.
        case replyOnScreen
        /// Pause and hold her voice, move the source to her place, write the reply there, then play her voice on.
        /// Nothing on screen changes.
        case holdVoiceAndReply
        /// Start nothing and say why. What was playing is left as it was.
        case refuse(Refusal)
    }

    /// `replyAlreadyChosen`: the caller passed the Margin to answer (the Reply path calling back with her voice stopped).
    /// `voiceKeptForWriting`: the friend's voice is already paused and held over this writing (Write instead, #6777),
    /// so the Margin is written where the source now stands and the voice is left as it is.
    public static func plan(entry: Entry, sounding: Sounding, replyAlreadyChosen: Bool, voiceKeptForWriting: Bool = false) -> Plan {
        if voiceKeptForWriting, case .friendsMargin = sounding { return .writeAtSource }
        switch sounding {
        case .skimSummary:
            return .refuse(.returnToSource)
        case .friendsMargin(isStop: true, _):
            return .refuse(.returnToSource)
        case .friendsMargin(isStop: false, let place):
            // The Reply path stopped her voice before calling back; one still playing is a failed stop.
            guard !replyAlreadyChosen else { return .refuse(.returnToSource) }
            switch (entry, place) {
            case (_, .notInLibrary): return .refuse(.sourceNotInLibrary)
            case (_, .none): return .refuse(.noPlaceForReply)
            case (.onScreen, _): return .replyOnScreen
            case (.handsFree, .inPlayingItem): return .holdVoiceAndReply
            case (.handsFree, .inAnotherItem): return .refuse(.returnToSource)
            }
        case .source, .ownMargin, .marginMoment:
            return .writeAtSource
        }
    }
}
