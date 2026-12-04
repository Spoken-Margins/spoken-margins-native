import Foundation

/// The prompt a listener copies into their own AI (Claude, ChatGPT or another) so it writes a daily brief and
/// suggests shows in the link list format the app reads (#4683, Design section 2c). Since #5472 it asks the AI to talk
/// with the listener first and to end its list with the line that says how to bring it back (Design 2b).
///
/// The text is built here, with the date, locale, time zone, the listener's notes and the Quick Folder's name passed
/// in, so a host test can feed the example block in it to `LinkListText.find` and prove the prompt never teaches a
/// format the app refuses. The Your AI screen in Settings copies and shares it (PR 4 of #4683).
public enum AssistantSetupPrompt {
    /// Where the Your AI screen keeps what the listener's brief is for. It stays on the phone and goes into the prompt only
    /// when they copy or share it.
    public static let notesDefaultsKey = "aiBriefNotesV1"
    /// The most characters of the listener's notes that go into the prompt.
    public static let maxNotesCharacters = 500
    /// How many things a daily brief holds unless the listener asks for another number (up to `LinkListFile.maxEntries`).
    /// A prompt constant, not a `LinkListFile` limit (#5472, Design Default taken 3).
    public static let briefItemCount = 5
    /// The line the AI is told to end its list with, so the listener knows how the list gets back (#5472).
    public static let handBackLine = "Copy the block above (most chat apps put a Copy button on it), then open Spoken Margins and tap Paste."

    /// The prompt's opening sentence. Paste & go recognises the prompt by it, so the prompt's own example list (two
    /// example.com links) is never added as a brief when a listener taps Paste after copying the prompt.
    static let firstSentence = "I use Spoken Margins, an iPhone app that reads articles aloud and plays podcasts."

    /// Whether `text` is this prompt (or holds it, as a chat app's copy can with a line around it).
    public static func isPrompt(_ text: String) -> Bool {
        text.contains(firstSentence)
    }

    /// What the listener wants from their AI: today's daily brief, or a named collection of shows to follow, built through
    /// the three questions of Your AI's "New shows" (#5474, Design 2026-12-03).
    public enum Job: Equatable, Sendable {
        case dailyBrief(notes: String?, quickFolderName: String?)
        case newShows(topic: String, kinds: [AIBriefJob.Kind], count: Int)
    }

    /// The prompt for `job`. The daily brief is `make(date:locale:timeZone:notes:quickFolderName:)`, unchanged.
    public static func make(job: Job, date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        switch job {
        case .dailyBrief(let notes, let quickFolderName):
            return make(date: date, locale: locale, timeZone: timeZone, notes: notes, quickFolderName: quickFolderName)
        case .newShows(let topic, let kinds, let count):
            return newShows(topic: topic, kinds: kinds, count: count)
        }
    }

    /// The `.newShows` prompt (Design 2026-12-03): at most two questions, plain sentences while they talk, then one block
    /// whose `followList` and `title` are the topic exactly. `quickFolderName` has no place here: a named collection is
    /// reviewed as soon as it is pasted.
    static func newShows(topic rawTopic: String, kinds: [AIBriefJob.Kind], count rawCount: Int) -> String {
        let topic = cleanedTopic(rawTopic)
        let count = min(max(rawCount, 1), LinkListFile.maxFollows)
        let kindsLine = kinds.isEmpty ? "any mix" : AIBriefJob.Kind.allCases.filter(kinds.contains).map(\.title).joined(separator: ", ")
        var lines: [String] = []
        lines.append("\(firstSentence) Please help me put together a named collection of shows and feeds to follow.")
        lines.append("")
        lines.append("What I want: a collection called \"\(topic)\". Kinds: \(kindsLine). How many: up to \(count) feeds.")
        lines.append("")
        lines.append("How we'll work:")
        lines.append("1. Ask me at most two short questions, only if you need to (for example, shows or sites I already like). Then wait for my answers.")
        lines.append("2. While we talk, don't write a list or any code block. Describe the shows you have in mind in plain sentences, one line each, and let me add or drop some.")
        lines.append("3. When I say \"make the collection\", give me up to \(count) feeds, each with \"follow\": true and the show's name as its \"title\". Use each show's RSS feed itself (for many newsletters and sites, the address ending in /feed), never a podcasts.apple.com link. Open each feed if you can browse, and leave out any that don't load. Put \"\(topic)\" exactly in \"followList\" and in \"title\".")
        lines.append("")
        lines.append("The collection is one JSON code block in exactly this format:")
        lines.append("")
        lines.append("```json")
        lines.append("{")
        lines.append("  \"schemaVersion\": \"\(LinkListFile.schemaVersion)\",")
        lines.append("  \"title\": \"\(topic)\",")
        lines.append("  \"followList\": \"\(topic)\",")
        lines.append("  \"entries\": [")
        lines.append("    { \"url\": \"https://example.com/feed\", \"title\": \"Example Show\", \"follow\": true },")
        lines.append("    { \"url\": \"https://example.org/podcast.xml\", \"title\": \"Another Show\", \"follow\": true }")
        lines.append("  ]")
        lines.append("}")
        lines.append("```")
        lines.append("")
        lines.append("Rules: every link starts with https://. At most \(count) feeds.")
        lines.append("")
        lines.append("How it gets to my phone: right after the block, add this line: \"\(handBackLine)\" Spoken Margins shows me the collection and asks before following anything.")
        lines.append("")
        lines.append("If I share \"Spoken Margins listening signals.jsonl\", it lists what I finished, shared and left Margins on, for shows I follow, as counts and titles. Use it to learn what I like and to ask better questions.")
        return lines.joined(separator: "\n")
    }

    /// The topic as it goes between double quotes in the prompt and its JSON example: the name rules of a collection
    /// (`FollowListName.importedName`, so what the AI copies back is a name the app keeps as it is), and a `"` or a
    /// backslash becomes `'` so the example block stays valid JSON. "Collection" when nothing is left.
    static func cleanedTopic(_ raw: String) -> String {
        let quoted = String(flatten(raw, backticks: true).map { $0 == "\"" || $0 == "\\" ? "'" : $0 })
        return FollowListName.importedName(quoted) ?? "Collection"
    }

    /// - Parameters:
    ///   - date: the day the prompt is copied; it names the example title ("Morning brief, November 23").
    ///   - locale: the phone's locale, which writes the month and day.
    ///   - timeZone: the phone's time zone, which decides what day it is.
    ///   - notes: what the listener's brief is for, or nil. Left out when it is empty after cleaning.
    ///   - quickFolderName: the chosen Quick Folder's name, or nil when none is chosen.
    ///   - offersStops: the Labs switch "Find the good parts with your AI" is on (#5475): the AI may add stops to long
    ///     items, and the example names the AI in `by`. Off, the prompt is exactly as before.
    public static func make(
        date: Date,
        locale: Locale = .current,
        timeZone: TimeZone = .current,
        notes: String? = nil,
        quickFolderName: String? = nil,
        offersStops: Bool = false
    ) -> String {
        var lines: [String] = []
        lines.append("\(firstSentence) Please help me build a daily brief: a short list of things worth my time.")
        lines.append("")
        // Talk first, list last (#5472): the owner's AI answered at once with a long list and asked him nothing.
        lines.append("How we'll work:")
        lines.append("1. Talk with me first. Ask me a few short questions, no more than three at a time, about what I need: what the brief is for, what I want to learn or keep up with, how much time I have, how challenging it should be, articles or podcasts, and how many things I want. Skip anything I've already told you. Then wait for my answers.")
        lines.append("2. While we talk, don't write a list or any code block. Describe ideas in plain sentences.")
        lines.append("3. When you have what you need, or I say \"make the list\", give me the list: \(briefItemCount) things unless I ask for a different number. Articles, newsletter posts, podcast episodes or PDFs. Use each one's own page; for a podcast episode, an Apple Podcasts episode link if you can. Open each link if you can browse, and leave out any that don't load.")
        lines.append("4. If you find a show or newsletter I'd like to follow, you may add its RSS feed link with \"follow\": true, at most \(LinkListFile.maxFollows). Use the feed itself (for many newsletters, the address ending in /feed), never a podcasts.apple.com link. Spoken Margins asks me before following anything.")
        lines.append("5. On later days, or on a schedule I set up with you, skip the questions and make that day's list, unless I tell you something changed.")
        if offersStops { lines.append(GoodPartsPrompt.briefParagraph) }
        if let notes = cleanedNotes(notes) {
            lines.append("What my brief is for: \(notes)")
        }
        lines.append("")
        lines.append("The list is one JSON code block in exactly this format:")
        lines.append("")
        lines.append("```json")
        lines.append("{")
        lines.append("  \"schemaVersion\": \"\(LinkListFile.schemaVersion)\",")
        if offersStops { lines.append("  \"by\": \"Claude\",") }
        lines.append("  \"title\": \"Morning brief, \(dayName(date, locale: locale, timeZone: timeZone))\",")
        lines.append("  \"entries\": [")
        lines.append("    { \"url\": \"https://example.com/article\" },")
        lines.append("    { \"url\": \"https://example.com/episode\" },")
        lines.append("    { \"url\": \"https://example.com/feed\", \"follow\": true }")
        lines.append("  ]")
        lines.append("}")
        lines.append("```")
        lines.append("")
        lines.append("Rules: every link starts with https://. At most \(LinkListFile.maxEntries) entries. Put today's date in the title. Entries play in the order you list them.")
        lines.append("")
        lines.append("How it gets to my phone: right after the block, add this line: \"\(handBackLine)\"")
        if let folder = cleanedFolderName(quickFolderName) {
            lines.append("If you can save files, save the block as a .json file with today's date in its name, in my folder named \"\(folder)\", instead.")
        }
        lines.append("")
        lines.append("If I share \"Spoken Margins listening signals.jsonl\", it lists what I finished, shared and left Margins on, for shows I follow, as counts and titles. Use it to learn what I like and to ask better questions. If I share an AI Handoff Markdown file, it holds my Margins' words; use them only to help me.")
        lines.append("")
        lines.append("You can't change my settings, but you can tell me where they are: voices and speaking rate are in Settings > Voice; your Quick Folder is in Settings > Connected Apps > Your AI; Quiet and Unfollow this show are on a show's screen in Following.")
        return lines.joined(separator: "\n")
    }

    /// The notes as they go into the prompt: each newline becomes a space, each backtick becomes `'` (so the notes
    /// can't open a code fence in the listener's AI), the ends are trimmed, and the text is cut to
    /// `maxNotesCharacters`. Nil when nothing is left.
    static func cleanedNotes(_ notes: String?) -> String? {
        guard let notes else { return nil }
        // Trimmed before the cut, so leading spaces don't use up the limit, and after it, so the cut can't end on one.
        let trimmed = flatten(notes, backticks: true).trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = String(trimmed.prefix(maxNotesCharacters)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cut.isEmpty ? nil : cut
    }

    /// The folder's name as it goes between double quotes: a `"` becomes `'`, newlines become spaces, and the name is
    /// otherwise left as it is, so the AI is told the name the listener chose. Nil when empty.
    static func cleanedFolderName(_ name: String?) -> String? {
        guard let name else { return nil }
        let cleaned = flatten(name, backticks: false).replacingOccurrences(of: "\"", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func flatten(_ text: String, backticks: Bool) -> String {
        var result = ""
        for character in text {
            switch character {
            case "`" where backticks: result.append("'")
            // `Character` treats "\r\n" as one character, so a Windows line ending becomes one space.
            case _ where character.isNewline: result.append(" ")
            default: result.append(character)
            }
        }
        return result
    }

    private static func dayName(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
        var calendar = locale.calendar
        calendar.timeZone = timeZone
        let style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone)
            .month(.wide)
            .day()
        return date.formatted(style)
    }
}
