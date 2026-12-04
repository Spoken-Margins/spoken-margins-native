import Foundation

/// Every word the club screens show (#1799, Design "Screens"), in one place so the host tests can pin them.
public enum ClubWords {
    public static let eyebrow = "Book club"
    public static let endedEyebrow = "Book club · ended"
    public static let justYou = "Just you so far"
    public static let emptyFootnote = "A club nobody posts to in its first 7 days is deleted."
    public static let rowKind = "book club"

    // MARK: Start, Join and Continue sheets

    public static let startTitle = "New book club"
    public static let clubNameLabel = "Club name"
    public static let clubNamePlaceholder = "Thursday Readers"
    public static let yourNameLabel = "Your name"
    public static let keyLine = "Only people with the invite link can open it. We can't."
    public static let removeLine = "To remove someone, start a new club."
    public static let hearAllLine = "You'll hear everything posted so far."
    public static let serverKeepsLink = "What our server keeps"
    public static let startButton = "Start club and invite"
    public static let startingButton = "Starting…"
    public static let joinEyebrow = "You're invited"
    public static let joinTitle = "Join a book club"
    public static let joinButton = "Join"
    public static let joiningButton = "Joining…"
    public static let notNow = "Not now"
    public static let continueTitle = "Clubs"
    public static let continueButton = "Continue"
    public static let pictureAccessibility = "Your Margins go into a locked box that only your friends' phones can open."
    public static let pictureLabels = (phone: "Your phone", box: "Locked box", friends: "Friends")

    /// A club name needs a letter, and fits the sealed header.
    public static func isUsableClubName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.unicodeScalars.contains { CharacterSet.letters.contains($0) }
            && trimmed.unicodeScalars.count <= ClubHeader.maximumNameScalars
    }

    /// The invite the system share sheet carries.
    public static func inviteMessage(clubName: String) -> String { "Join \(clubName) on Spoken Margins" }

    /// Join's alert for a failure (Design, "Join sheet", Errors).
    public static func joinFailure(_ failure: ClubClient.Failure) -> String {
        switch failure {
        case .notFound, .incompleteOrDamaged, .unexpected, .tooLarge, .clubFull:
            "This club link doesn't open a club. Ask your friend to send it again."
        case .offline: "You're offline. Tap the link again when you're online."
        case .gone: "This club has ended."
        case .disabled: "Clubs are paused right now. Try the link again later."
        case .serverProblem: ClubClient.Failure.serverProblem.message
        }
    }

    /// The alert for a Start or a Join that failed. Start shows the `ClubClient` message (Design, "New book club sheet"):
    /// Join's words talk about a link, which Start has none of (audit on dc9d695, finding 3).
    public static func actionFailure(_ failure: ClubActions.Failure?, joining: Bool) -> String {
        switch failure {
        case .client(let failure): joining ? joinFailure(failure) : failure.message
        case .badName: "Give the club a name with at least one letter."
        case .busy, .store, nil: ClubClient.Failure.unexpected.message
        }
    }

    public static let linkProblemTitle = "Can't open this club"
    public static let damagedLink = "This club link doesn't open a club. Ask your friend to send it again."

    // MARK: The club screen

    public static func postNew(_ count: Int) -> String { "Post \(count) new \(count == 1 ? "Margin" : "Margins")" }
    public static let postYours = "Post your Margins"
    public static let invite = "Invite friends"
    public static let startNew = "Start a new club"
    public static let full = "This club is full"

    public static let menuInvite = "Invite friends"
    public static let menuPost = "Post Margins…"
    public static let menuMute = "Mute this club"
    public static let menuUnmute = "Unmute this club"
    public static let menuReport = "Report this club…"
    public static let menuLeave = "Leave club"

    public static func leaveTitle(_ clubName: String) -> String { "Leave \(clubName)?" }
    public static let leaveMessage = "The Margins you got stay, under each friend on Following. You can come back with the invite link."
    public static let leaveConfirm = "Leave"
    public static let cancel = "Cancel"

    public static let playFromHere = "Play from here"
    public static let hideMargin = "Hide this Margin"
    public static let hideSender = "Hide this sender"
    public static let reportMargin = "Report this Margin…"

    /// "Hide this sender"'s message, for a club.
    public static func hideSenderMessage(clubName: String) -> String {
        "Their Margins from \(clubName) will disappear from every list and from playback on this phone. Nothing is deleted, and you can show them again in Settings."
    }

    /// "You" for the listener's own posts, the name otherwise.
    public static let you = "You"

    /// The 13 pt line under a Margin's bar: "at 12:48 · today".
    public static func momentLine(timeLabel: String?, date: String) -> String {
        guard let timeLabel, !timeLabel.isEmpty else { return date }
        return "at \(timeLabel) · \(date)"
    }

    /// The item header's second line: "38 min · you're at 24:10", or "finished · 4 Margins".
    public static func itemLine(length: String?, position: String?, finished: Bool, marginCount: Int) -> String {
        if finished {
            let margins = "\(marginCount) \(marginCount == 1 ? "Margin" : "Margins")"
            return [length, "finished", margins].compactMap { $0 }.joined(separator: " · ")
        }
        return [length, position.map { "you're at \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Banners

    public static func joining(done: Int, total: Int) -> String { "Getting the club's Margins · \(done) of \(total)" }
    public static let offline = "Offline. What you have still plays."
    public static let unreachable = "Couldn't reach the club right now. Pull down to try again."
    public static let paused = "Clubs are paused right now. What you have still plays."
    public static let tooOld = "Update Spoken Margins to use clubs."
    public static let agreeAgain = "Clubs need your OK again."
    public static let review = "Review"
    public static let removeFromFollowing = "Remove from Following"

    public static func ended(_ reason: ClubRecord.EndedReason) -> String {
        let why = switch reason {
        case .noFirstPost: "Nobody posted in its first week, so it was deleted."
        case .idle: "Nobody posted or opened it for 90 days, so it was deleted."
        case .takenDown: "It was taken down."
        }
        // Nobody posted means no Margins ever came, so there is nothing to say is still in the Library.
        return reason == .noFirstPost ? why : why + " The Margins you got are still in your Library."
    }

    // MARK: Post sheet

    public static let postTitle = "Post Margins"
    public static let postWarning = "Everyone in the club hears these. A post can't be taken back."
    public static func postButton(_ count: Int) -> String { "Post \(count) \(count == 1 ? "Margin" : "Margins")" }
    public static let gettingReady = "Getting your Margins ready…"
    public static func posting(_ index: Int, of total: Int) -> String {
        total <= 1 ? "Posting…" : "Posting \(index) of \(total)…"
    }
    public static func posted(clubName: String) -> String { "Posted to \(clubName)" }
    /// None of the ticked Margins can go in a packet (gone, or with neither words nor a voice).
    public static let nothingToPost = "These Margins can't be posted. Nothing was sent."
    /// A packet this phone couldn't make, with the error's own plain sentence.
    public static func postNotBuilt(_ reason: String) -> String { "Nothing was sent. \(reason)" }
    /// "2 of 2 Margins", or "1 Margin · not in the club yet" for an item no post here is on.
    public static func itemCount(selected: Int, of total: Int, inClub: Bool) -> String {
        let margins = total == 1 ? "Margin" : "Margins"
        return inClub ? "\(selected) of \(total) \(margins)" : "\(total) \(margins) · not in the club yet"
    }

    // MARK: Report sheet

    public static let reportMarginTitle = "Report this Margin"
    public static let reportClubTitle = "Report this club"
    public static let reportMarginFootnote = "This Margin is removed for everyone in the club at once."
    public static let reportClubFootnote = "Reporting ends this club for everyone in it."
    public static func reported(reference: String) -> String { "Reported. Reference \(reference)." }

    // MARK: Follow sheet and destinations

    public static let followRowTitle = "Start a book club"
    public static let followRowFootnote = "Hear friends' Margins on what you're all reading"
    public static let followPasteLabel = "Paste a link to a show, a list or a club"
    public static let followFieldPlaceholder = "Paste a feed or invite link"
    public static let destinationTitle = "A book club"

    // MARK: VoiceOver

    /// "Thursday Readers, book club, Ana and Ben, The Salt Road chapter 4, 3 new".
    public static func rowAccessibility(clubName: String, subtitle: String, newCount: Int) -> String {
        var parts = [clubName, rowKind, subtitle.replacingOccurrences(of: " · ", with: ", ")]
        if newCount > 0 { parts.append("\(newCount) new") }
        return parts.joined(separator: ", ")
    }
}
