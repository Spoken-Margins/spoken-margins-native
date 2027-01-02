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

    /// A followed show as a Tidy brief lists it: its name and its feed link, exactly as the app follows it.
    public struct Show: Equatable, Sendable {
        public var title: String
        public var url: String

        public init(title: String, url: String) {
            self.title = title
            self.url = url
        }
    }

    /// What the listener wants from their AI, one case per Your AI job (#5474 New shows; #5604 Crash course, For a
    /// friend and Tidy my shows; Design 2026-12-03). The general daily brief stays for the arrival tests and the Labs
    /// paragraph; Crash course › Every morning is the daily brief Your AI copies now.
    public enum Job: Equatable, Sendable {
        case dailyBrief(notes: String?, quickFolderName: String?)
        case newShows(topic: String, kinds: [AIBriefJob.Kind], count: Int)
        case crashCourse(topic: String, level: AIBriefJob.Level, pace: AIBriefJob.Pace, quickFolderName: String?)
        case friend(name: String, interests: String, time: AIBriefJob.FriendTime)
        case tidy(theme: String, count: Int, shows: [Show])
    }

    /// The prompt for `job`. The daily brief is `make(date:locale:timeZone:notes:quickFolderName:)`, unchanged.
    /// - Parameter offersStops: the Labs switch "Find the good parts with your AI" is on (#5475): the Library jobs (Crash
    ///   course, For a friend) may carry stops, as the daily brief does. Off, nothing changes.
    /// - Parameter teachesQuoteLinks: the build opens quote links (`SM_QUOTE_LINKS`, #6376): the daily brief teaches them.
    public static func make(job: Job, date: Date, locale: Locale = .current, timeZone: TimeZone = .current, offersStops: Bool = false,
                            teachesQuoteLinks: Bool = false) -> String {
        switch job {
        case .dailyBrief(let notes, let quickFolderName):
            return make(date: date, locale: locale, timeZone: timeZone, notes: notes, quickFolderName: quickFolderName, offersStops: offersStops,
                        teachesQuoteLinks: teachesQuoteLinks)
        case .newShows(let topic, let kinds, let count):
            return newShows(topic: topic, kinds: kinds, count: count)
        case .crashCourse(let topic, let level, let pace, let quickFolderName):
            return crashCourse(topic: topic, level: level, pace: pace, quickFolderName: quickFolderName, date: date, locale: locale,
                               timeZone: timeZone, offersStops: offersStops)
        case .friend(let name, let interests, let time):
            return friend(name: name, interests: interests, time: time, offersStops: offersStops)
        case .tidy(let theme, let count, let shows):
            return tidy(theme: theme, count: count, shows: shows)
        }
    }

    /// Crash course (#5604): talk first, at most two questions, then one block of items in learning order, titled
    /// "Crash course: <topic>". Every morning keeps the daily brief's rules: a dated title, later days skip the questions,
    /// and the Quick Folder line when a folder is chosen.
    static func crashCourse(
        topic rawTopic: String, level: AIBriefJob.Level, pace: AIBriefJob.Pace, quickFolderName: String?, date: Date,
        locale: Locale, timeZone: TimeZone, offersStops: Bool
    ) -> String {
        // The prompt asks about the whole question; only the names that come back are shortened (#7207).
        let topic = wholeQuestion(rawTopic)
        let name = courseName(rawTopic)
        let daily = pace == .everyMorning
        let title = daily ? "\(name), \(dayName(date, locale: locale, timeZone: timeZone))" : "Crash course: \(name)"
        var lines: [String] = []
        if daily {
            lines.append("\(firstSentence) Please help me learn about \"\(topic)\" with a daily crash course: a fresh 20 minutes of listening each day.")
        } else {
            lines.append("\(firstSentence) Please help me put together a crash course on \"\(topic)\": a short set of things to hear, in the order I should hear them.")
        }
        lines.append("")
        lines.append("Where I'm starting: \(level.title.lowercased()) (\(level.detail.lowercased())). How much time I have: \(pace.budget).")
        lines.append("If I attach a syllabus or reading list, build the course from it. If I attach a file of what I've heard, use it to know what I've heard already.")
        lines.append("")
        lines.append("How we'll work:")
        lines.append("1. Ask me at most two short questions, only if you need to (for example, what I already know or why I'm learning it). Then wait for my answers.")
        lines.append("2. While we talk, don't write a list or any code block. Describe what you have in mind in plain sentences.")
        if daily {
            lines.append("3. When I say \"make the list\", give me today's list: about 20 minutes of articles, newsletter posts, podcast episodes or PDFs, in learning order, picking up where the last day left off.")
        } else {
            lines.append("3. When I say \"make the list\", give me the course: articles, newsletter posts, podcast episodes or PDFs, from the basics up, in the order I should hear them.")
        }
        lines.append("Use each one's own page; for a podcast episode, an Apple Podcasts episode link if you can. \(browseLine) Primary sources and people who know the subject first; skip things that repeat each other.")
        if daily {
            lines.append("4. On later days, or on a schedule I set up with you, skip the questions and make that day's list, unless I tell you something changed.")
        }
        // A crash course always carries stops (#5872, Design Default 7): the course is skimmed at them.
        _ = offersStops
        lines.append(researchStopsParagraph)
        lines.append(researchWhyLine)
        lines.append(quoteMatchingLine)
        lines.append("")
        appendItemBlock(to: &lines, title: title, offersStops: true, research: true)
        lines.append("")
        let titleRule = daily ? "Start \"title\" with \"\(name)\" and end it with today's date, as in the example." : "Put \"\(title)\" exactly in \"title\"."
        lines.append("Rules: every link starts with https://. At most \(LinkListFile.maxEntries) entries. \(titleRule) Entries play in the order you list them.")
        lines.append("")
        lines.append("How it gets to my phone: right after the block, add this line: \"\(handBackLine)\"")
        if daily, let folder = cleanedFolderName(quickFolderName) {
            lines.append("If you can save files, save the block as a .json file with today's date in its name, in my folder named \"\(folder)\", instead.")
        }
        return lines.joined(separator: "\n")
    }

    /// For a friend (#5604): talk first, at most two questions, then one block titled "For <name>" that lands in the
    /// listener's own Library. Sending it to the friend isn't part of this.
    static func friend(name rawName: String, interests rawInterests: String, time: AIBriefJob.FriendTime, offersStops: Bool) -> String {
        let name = FollowListName.importedName(quoteSafe(rawName)).map { String($0.prefix(AIBriefJob.maxFriendNameCharacters)) }
        let interests = wholeQuestion(rawInterests)
        let who = name ?? "a friend"
        let title = "For \(who)"
        var lines: [String] = []
        lines.append("\(firstSentence) Please help me pick something for \(name ?? "a friend of mine") to listen to.")
        lines.append("")
        lines.append("What they're into: \(interests). How much time they have: \(time.title.lowercased()) (\(time.detail.lowercased())).")
        lines.append("")
        lines.append("How we'll work:")
        lines.append("1. Ask me at most two short questions, only if you need to (for example, what they already like, or what to steer clear of). Then wait for my answers.")
        lines.append("2. While we talk, don't write a list or any code block. Describe what you have in mind in plain sentences.")
        lines.append("3. When I say \"make the list\", give me things that fill about that much time: articles, newsletter posts, podcast episodes or PDFs, best first. Use each one's own page; for a podcast episode, an Apple Podcasts episode link if you can. \(browseLine)")
        if offersStops { lines.append(GoodPartsPrompt.briefParagraph) }
        lines.append("")
        appendItemBlock(to: &lines, title: title, offersStops: offersStops)
        lines.append("")
        lines.append("Rules: every link starts with https://. At most \(LinkListFile.maxEntries) entries. Put \"\(title)\" exactly in \"title\". Entries play in the order you list them.")
        lines.append("")
        lines.append("How it gets to my phone: right after the block, add this line: \"\(handBackLine)\"")
        return lines.joined(separator: "\n")
    }

    /// Tidy my shows (#5604): the listener's own followed shows go into the brief as `name — link` lines, and the AI
    /// picks at most `count` that fit the theme, each with `"follow": true`, `followList` set to the theme and the link
    /// exactly as given. One collection per round (Default taken 3). At most `AIBriefJob.maxTidyShows` shows are listed.
    static func tidy(theme rawTheme: String, count rawCount: Int, shows: [Show]) -> String {
        let theme = cleanedTopic(rawTheme)
        let count = min(max(rawCount, 1), LinkListFile.maxFollows)
        var lines: [String] = []
        lines.append("\(firstSentence) Please help me sort shows I already follow into one named collection.")
        lines.append("")
        lines.append("What I want: a collection called \"\(theme)\", with up to \(count) of the shows below that fit it.")
        lines.append("")
        lines.append("How we'll work:")
        lines.append("1. Ask me at most two short questions, only if you need to. Then wait for my answers.")
        lines.append("2. While we talk, don't write a list or any code block. Name the shows you'd pick in plain sentences, and let me add or drop some.")
        lines.append("3. When I say \"make the collection\", give me up to \(count) of the shows below, each with \"follow\": true and its name as \"title\". Use each show's link exactly as it is written below; don't look up or change any link, and don't add shows that aren't listed. Put \"\(theme)\" exactly in \"followList\" and in \"title\".")
        lines.append("")
        lines.append("The shows I follow (name — link):")
        // Refused here too, so no caller can put a private feed's address in the brief.
        for show in shows.filter({ ShareableLinkPolicy.shareableLink($0.url.trimmingCharacters(in: .whitespacesAndNewlines)) != nil })
            .prefix(AIBriefJob.maxTidyShows) {
            let title = flatten(AIBriefLink.name(show.title), backticks: true).trimmingCharacters(in: .whitespacesAndNewlines)
            let url = show.url.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("- \(title.isEmpty ? url : title) — \(url)")
        }
        lines.append("")
        lines.append("The collection is one JSON code block in exactly this format:")
        lines.append("")
        lines.append("```json")
        lines.append("{")
        lines.append("  \"schemaVersion\": \"\(LinkListFile.schemaVersion)\",")
        lines.append("  \"title\": \"\(theme)\",")
        lines.append("  \"followList\": \"\(theme)\",")
        lines.append("  \"entries\": [")
        lines.append("    { \"url\": \"https://example.com/feed\", \"title\": \"Example Show\", \"follow\": true },")
        lines.append("    { \"url\": \"https://example.org/podcast.xml\", \"title\": \"Another Show\", \"follow\": true }")
        lines.append("  ]")
        lines.append("}")
        lines.append("```")
        lines.append("")
        lines.append("Rules: every link starts with https://. At most \(count) shows, all from the list above.")
        lines.append("")
        lines.append("How it gets to my phone: right after the block, add this line: \"\(handBackLine)\" Spoken Margins shows me the collection and asks before changing anything.")
        return lines.joined(separator: "\n")
    }

    /// How a research list's stops are written (#5872, Design "Flow" 3): on every source, from its text or transcript,
    /// marked `heard` when the listener has heard it explained, with a time for podcasts. Never an AI summary. An `end`
    /// stop marks where the rest of a source repeats, asked for only where one really does (#6468).
    /// What the AI does about links it can open, and when it can't open any (#5872, an AI's feedback 2026-12-18: its
    /// sites were all blocked and the prompt gave no fallback).
    public static let browseLine = "Open each link if you can browse, and leave out any that don't load. If you can't open links in this chat, tell me so before you make the list, use only links you are sure are real, and leave stops out."

    /// How the app finds a stop's quote (`PortableArticleAnchorResolver`), so the AI knows what "copied exactly" needs.
    public static let quoteMatchingLine = "How Spoken Margins finds a quote: case, accents, punctuation and spacing don't matter, but the words must be in the same order and appear only once in the piece; if the opening words appear twice, quote more of the passage. A quote it can't find is shown to me as not found, never guessed."

    public static let researchStopsParagraph = "Give every entry 2 to 6 \"stops\": the passages most worth my time, in the order they come. For each, copy its opening words exactly as written (at least 8 words) in \"quote\", and write one line, under 20 words, on why in \"note\". If what I've heard already explains that passage, add \"heard\": true, so I can choose to skip it. Only when the rest of a source from some point on repeats what I've heard or another entry, add one more stop where that part begins, with \"end\": true and a note on what it repeats, so I can choose to move on; leave it out when the whole source is worth my time. For a podcast episode, quote its published transcript if it has one, and add \"at\": your best guess at when the passage starts, as \"h:mm:ss\" (or the chapter's name as \"chapter\"). Quote only words you have read; never summarise a source instead of pointing me to it. Put your own name in \"by\"."

    /// Asks for each entry's `why` (#6467, format rule 11): the AI's judgment, on the collection where the listener can
    /// read and question it.
    public static let researchWhyLine = "Give every entry a \"why\": one line, under 15 words, on why you chose this piece and what it argues against or adds to the one before it. I see it under the piece, so I can question your choice."

    /// The example block of a Library job: two plain links under `title`, or, for research, two entries with stops.
    private static func appendItemBlock(to lines: inout [String], title: String, offersStops: Bool, research: Bool = false) {
        lines.append("The list is one JSON code block in exactly this format:")
        lines.append("")
        lines.append("```json")
        lines.append("{")
        lines.append("  \"schemaVersion\": \"\(LinkListFile.schemaVersion)\",")
        if offersStops { lines.append("  \"by\": \"Claude\",") }
        lines.append("  \"title\": \"\(title)\",")
        lines.append("  \"entries\": [")
        if research {
            lines.append("    { \"url\": \"https://example.com/article\", \"title\": \"The piece's own title\", \"why\": \"Starts from zero: the basics before anyone argues\", \"stops\": [")
            lines.append("      { \"quote\": \"The opening words of the passage, copied exactly as written\", \"note\": \"One line on why it's worth hearing\" },")
            lines.append("      { \"quote\": \"The opening words of a passage that explains what I already know\", \"note\": \"The background again\", \"heard\": true }")
            lines.append("    ] },")
            lines.append("    { \"url\": \"https://example.com/episode\", \"title\": \"The episode's own title\", \"why\": \"Pushes back on the article before it, with field data\", \"stops\": [")
            lines.append("      { \"quote\": \"The opening words of the passage from the episode's transcript\", \"note\": \"One line on why\", \"at\": \"0:12:34\" }")
            lines.append("    ] }")
        } else {
            lines.append("    { \"url\": \"https://example.com/article\" },")
            lines.append("    { \"url\": \"https://example.com/episode\" }")
        }
        lines.append("  ]")
        lines.append("}")
        lines.append("```")
        if offersStops { appendQuoteCheck(to: &lines) }
    }

    /// The quote checker's line under an example block that carries stops (#6472). Only an AI that can run code acts
    /// on it; any other keeps the rule in words.
    private static func appendQuoteCheck(to lines: inout [String]) {
        lines.append("")
        lines.append(GoodPartsPrompt.quoteCheckLine)
    }

    /// Text as it goes between double quotes in a prompt and its JSON: one line, and a `"`, a backslash or a backtick
    /// becomes `'`.
    private static func quoteSafe(_ raw: String) -> String {
        String(flatten(raw, backticks: true).map { $0 == "\"" || $0 == "\\" ? "'" : $0 })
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
        lines.append("If I attach a Spoken Margins listening file, it says what I have heard over the last six months: titles and how far. Use it to learn what I like and to ask better questions.")
        return lines.joined(separator: "\n")
    }

    /// The topic as it goes between double quotes in the prompt and its JSON example: the name rules of a collection
    /// (`FollowListName.importedName`, so what the AI copies back is a name the app keeps as it is), and a `"` or a
    /// backslash becomes `'` so the example block stays valid JSON. "Collection" when nothing is left.
    static func cleanedTopic(_ raw: String) -> String {
        FollowListName.importedName(quoteSafe(raw)) ?? "Collection"
    }

    /// A typed question or interest as it goes into the prompt's sentences (#7207): all of it, up to
    /// `AIBriefJob.maxQuestionCharacters`, on one line and safe between double quotes. Commas stay. Not a name: what the
    /// AI copies back is `courseName`. "Collection" when nothing is left.
    static func wholeQuestion(_ raw: String) -> String {
        let text = FollowListName.cleaned(FollowListName.visible(quoteSafe(raw)))
        let cut = FollowListName.cleaned(String(text.prefix(AIBriefJob.maxQuestionCharacters)))
        return cut.isEmpty ? "Collection" : cut
    }

    /// The Crash course's question as a collection's name: `cleanedTopic`, but a long one ends on a whole word, not
    /// wherever the 40th character falls. Where that would keep under half the room (a long link or word), it is cut as
    /// `cleanedTopic` cuts it.
    static func courseName(_ raw: String) -> String {
        let whole = FollowListName.cleaned(FollowListName.visible(quoteSafe(raw)).replacingOccurrences(of: ",", with: " "))
        guard whole.count > FollowListName.maxLength else { return cleanedTopic(raw) }
        // One character further, so a word that ends exactly at the limit is kept.
        let head = whole.prefix(FollowListName.maxLength + 1)
        guard let space = head.lastIndex(of: " ") else { return cleanedTopic(raw) }
        var name = head[..<space]
        while let last = name.last, " :;-–—(".contains(last) { name.removeLast() }
        guard name.count >= FollowListName.maxLength / 2 else { return cleanedTopic(raw) }
        return cleanedTopic(String(name))
    }

    /// - Parameters:
    ///   - date: the day the prompt is copied; it names the example title ("Morning brief, November 23").
    ///   - locale: the phone's locale, which writes the month and day.
    ///   - timeZone: the phone's time zone, which decides what day it is.
    ///   - notes: what the listener's brief is for, or nil. Left out when it is empty after cleaning.
    ///   - quickFolderName: the chosen Quick Folder's name, or nil when none is chosen.
    ///   - offersStops: the Labs switch "Find the good parts with your AI" is on (#5475): the AI may add stops to long
    ///     items, and the example names the AI in `by`. Off, the prompt is exactly as before.
    ///   - teachesQuoteLinks: the build opens quote links (#6376): one paragraph teaches the AI to write one when it
    ///     wants to show the listener a moment in a podcast. Off, the prompt is exactly as before.
    public static func make(
        date: Date,
        locale: Locale = .current,
        timeZone: TimeZone = .current,
        notes: String? = nil,
        quickFolderName: String? = nil,
        offersStops: Bool = false,
        teachesQuoteLinks: Bool = false
    ) -> String {
        var lines: [String] = []
        lines.append("\(firstSentence) Please help me build a daily brief: a short list of things worth my time.")
        lines.append("")
        // Talk first, list last (#5472): the owner's AI answered at once with a long list and asked him nothing.
        lines.append("How we'll work:")
        lines.append("1. Talk with me first. Ask me a few short questions, no more than three at a time, about what I need: what the brief is for, what I want to learn or keep up with, how much time I have, how challenging it should be, articles or podcasts, and how many things I want. Skip anything I've already told you. Then wait for my answers.")
        lines.append("2. While we talk, don't write a list or any code block. Describe ideas in plain sentences.")
        lines.append("3. When you have what you need, or I say \"make the list\", give me the list: \(briefItemCount) things unless I ask for a different number. Articles, newsletter posts, podcast episodes or PDFs. Use each one's own page; for a podcast episode, an Apple Podcasts episode link if you can. \(browseLine)")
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
        if offersStops { appendQuoteCheck(to: &lines) }
        lines.append("")
        lines.append("Rules: every link starts with https://. At most \(LinkListFile.maxEntries) entries. Put today's date in the title. Entries play in the order you list them.")
        lines.append("")
        lines.append("How it gets to my phone: right after the block, add this line: \"\(handBackLine)\"")
        if let folder = cleanedFolderName(quickFolderName) {
            lines.append("If you can save files, save the block as a .json file with today's date in its name, in my folder named \"\(folder)\", instead.")
        }
        lines.append("")
        if teachesQuoteLinks {
            lines.append(quoteLinkParagraph)
            lines.append("")
        }
        lines.append("If I share \"Spoken Margins listening signals.jsonl\", it lists what I finished, shared and left Margins on, for shows I follow, as counts and titles. Use it to learn what I like and to ask better questions. If I share an AI Handoff Markdown file, it holds my Margins' words; use them only to help me.")
        lines.append("")
        lines.append("You can't change my settings, but you can tell me where they are: voices and speaking rate are in Settings > Voice; your Quick Folder is in Settings > Connected Apps > Your AI; Quiet and Unfollow this show are on a show's screen in Following.")
        return lines.joined(separator: "\n")
    }

    /// How the AI shows the listener a moment in a podcast (#6376, `docs/quote-links.md`): one link, in a chat, any day.
    /// Notes describe the episode, never the listener.
    public static let quoteLinkParagraph = "When we talk about a podcast episode and you want me to hear a moment in it, you can give me one link instead of a time: https://spokenmargins.com/q#episode=<the episode's Apple Podcasts link or page, URL-encoded>&at=<your guess at the time, like 23:10>&quote=<the first \(QuoteLink.minQuoteWords) to \(QuoteLink.maxQuoteWords) words said there, exactly as said, with + for spaces>&note=<one line on why, under \(QuoteLink.maxNoteCharacters) characters>&by=<your name>. Spoken Margins finds those words in my copy and cues the episode there. You may add up to \(QuoteLink.maxStops - 1) more moments as at2, quote2, note2 through at\(QuoteLink.maxStops), quote\(QuoteLink.maxStops), note\(QuoteLink.maxStops). Notes describe the episode, never me. Keep the link under 2,000 characters. The format: https://spokenmargins.com/ai/quote-links/"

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
