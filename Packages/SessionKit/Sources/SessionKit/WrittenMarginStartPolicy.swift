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
/// The other voices keep today's start for both entries: your own Margin and a moment's voice are left sounding and
/// the Margin is written at the source's place; a scene summary (Skim) and a stop's Margin refuse, touching nothing.
public enum WrittenMarginStartPolicy {
    public enum Entry: Equatable, Sendable {
        /// The listener tapped the pencil (or Write instead) on a screen of the app.
        case onScreen
        /// Siri or a Shortcut, with the app not opened (Add Margin, Add Voice Margin).
        case handsFree
    }

    /// What is sounding over the source when the start is asked for.
    public enum Sounding: Equatable, Sendable {
        case source
        /// A friend's shared Margin; `isStop` for a stop's Margin, which answers no one (#5475).
        case friendsMargin(isStop: Bool)
        case ownMargin
        case marginMoment
        case skimSummary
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
        case refuse
    }

    /// `replyAlreadyChosen`: the caller passed the Margin to answer (the Reply path calling back with her voice stopped).
    public static func plan(entry: Entry, sounding: Sounding, replyAlreadyChosen: Bool) -> Plan {
        switch sounding {
        case .skimSummary:
            return .refuse
        case .friendsMargin(isStop: true):
            return .refuse
        case .friendsMargin(isStop: false):
            guard !replyAlreadyChosen else { return .refuse } // the Reply path stopped her voice before calling back; one still playing is a failed stop
            return entry == .onScreen ? .replyOnScreen : .holdVoiceAndReply
        case .source, .ownMargin, .marginMoment:
            return .writeAtSource
        }
    }
}
