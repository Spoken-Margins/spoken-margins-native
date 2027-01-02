import XCTest
@testable import SessionKit

/// Your AI's four jobs (#5604, Design 2026-12-03): each job's prompt teaches a block the app reads, carries every
/// answer, and stays a prompt Paste & go recognises; Tidy lists the listener's own shows exactly; the questions move on
/// by their own rules.
final class AIBriefJobsTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let english = Locale(identifier: "en_US")
    /// 2026-11-23 12:00 UTC.
    private let noon = Date(timeIntervalSince1970: 1_795_435_200)

    private func prompt(_ job: AssistantSetupPrompt.Job, offersStops: Bool = false) -> String {
        AssistantSetupPrompt.make(job: job, date: noon, locale: english, timeZone: utc, offersStops: offersStops)
    }

    private func list(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> LinkListFile? {
        guard case .linkList(let list) = LinkListText.find(in: text) else {
            XCTFail("the example block is not a list the app reads", file: file, line: line)
            return nil
        }
        return list
    }

    private let shows = [
        AssistantSetupPrompt.Show(title: "Science Friday", url: "https://feeds.example.com/scifri.xml"),
        AssistantSetupPrompt.Show(title: "Short Wave", url: "https://feeds.example.org/shortwave"),
    ]

    private var allJobs: [AssistantSetupPrompt.Job] {
        [
            .newShows(topic: "Space news", kinds: [.podcasts], count: 5),
            .crashCourse(topic: "Soil", level: .basics, pace: .allAtOnce, quickFolderName: nil),
            .crashCourse(topic: "Soil", level: .deepEnd, pace: .everyMorning, quickFolderName: "AI Inbox"),
            .friend(name: "Sam", interests: "Cycling", time: .longDrive),
            .tidy(theme: "Science", count: 10, shows: shows),
        ]
    }

    // Host test 1 and 2: each job's example block parses, and every prompt is one Paste & go recognises.
    func testEveryJobsExampleIsAListAndThePromptIsRecognised() {
        for job in allJobs {
            for stops in [false, true] {
                let text = prompt(job, offersStops: stops)
                XCTAssertNotNil(list(text), "\(job)")
                XCTAssertTrue(AssistantSetupPrompt.isPrompt(text), "\(job)")
                XCTAssertTrue(text.contains(AssistantSetupPrompt.handBackLine), "\(job)")
            }
        }
    }

    func testCrashCourseCarriesItsAnswers() {
        let text = prompt(.crashCourse(topic: "Soil", level: .basics, pace: .longWeekend, quickFolderName: "AI Inbox"))
        XCTAssertTrue(text.contains("crash course on \"Soil\""))
        XCTAssertTrue(text.contains("know the basics (skip the intro, keep it plain)"))
        XCTAssertTrue(text.contains("How much time I have: about three hours."))
        XCTAssertEqual(list(text)?.title, "Crash course: Soil")
        XCTAssertTrue(text.contains("in the order I should hear them"))
        XCTAssertFalse(text.contains("AI Inbox"), "only Every morning saves to the Quick Folder")
        XCTAssertFalse(text.contains("later days"), "a one-off course has no daily rules")
        XCTAssertFalse(text.contains("\"follow\""), "a Library job suggests no shows")
    }

    /// #5872 Design mockup 4: the brief's first row reads "Know the basics · a long day".
    func testCrashCourseBriefTopicRow() {
        var answers = AIBriefAnswers(tile: .crashCourse)
        answers.level = .basics
        answers.pace = .longDay
        XCTAssertEqual(AIBriefJob.crashCourseTopicDetail(answers), "Know the basics \u{B7} a long day")
        answers.level = nil
        XCTAssertEqual(AIBriefJob.crashCourseTopicDetail(answers), "a long day")
    }

    // Host test 4: Every morning keeps the daily brief's rules.
    func testEveryMorningIsTheDailyBriefWithTheQuickFolderLine() {
        let text = prompt(.crashCourse(topic: "Soil", level: .newToIt, pace: .everyMorning, quickFolderName: "AI \"Inbox\""))
        XCTAssertEqual(list(text)?.title, "Soil, November 23")
        XCTAssertTrue(text.contains("later days"))
        XCTAssertTrue(text.contains("a fresh 20 minutes"))
        XCTAssertTrue(text.contains("new to it (start from the very beginning)"))
        XCTAssertTrue(text.contains("in my folder named \"AI 'Inbox'\""))
        let noFolder = prompt(.crashCourse(topic: "Soil", level: .newToIt, pace: .everyMorning, quickFolderName: nil))
        XCTAssertFalse(noFolder.contains("save the block as a .json file"))
    }

    func testFriendCarriesItsAnswersAndABlankNameReadsAsAFriend() {
        let text = prompt(.friend(name: "Sam", interests: "True crime", time: .commute))
        XCTAssertTrue(text.contains("for Sam to listen to"))
        XCTAssertTrue(text.contains("What they're into: True crime."))
        XCTAssertTrue(text.contains("a commute (about 20 minutes)"))
        XCTAssertEqual(list(text)?.title, "For Sam")
        let blank = prompt(.friend(name: "  ", interests: "Jazz", time: .weekend))
        XCTAssertEqual(list(blank)?.title, "For a friend")
        XCTAssertTrue(blank.contains("a weekend (a few hours)"))
        let quoted = prompt(.friend(name: "Sam \"the\" `cyclist`", interests: "Jazz\nand more", time: .weekend))
        XCTAssertEqual(list(quoted)?.title, "For Sam 'the' 'cyclist'")
        XCTAssertTrue(quoted.contains("What they're into: Jazz and more."))
    }

    // Host test 3: Tidy's show lines are exactly the given links, and its followList example parses.
    func testTidyListsTheShowsExactlyAndNamesTheCollection() {
        let text = prompt(.tidy(theme: "Science", count: 5, shows: shows))
        XCTAssertTrue(text.contains("- Science Friday — https://feeds.example.com/scifri.xml\n"))
        XCTAssertTrue(text.contains("- Short Wave — https://feeds.example.org/shortwave\n"))
        XCTAssertTrue(text.contains("up to 5 of the shows below"))
        XCTAssertTrue(text.contains("exactly as it is written below"))
        let example = list(text)
        XCTAssertEqual(example?.followList, "Science")
        XCTAssertEqual(example?.title, "Science")
        XCTAssertTrue(example?.entries.allSatisfy(\.follow) ?? false)
    }

    private func follow(_ index: Int, url: String? = nil, title: String? = nil, state: FeedSubscriptionState = .active) -> FeedSubscription {
        FeedSubscription(
            id: "s\(index)",
            source: SourceIdentity(id: "src\(index)", kind: .podcastFeed,
                                   canonicalURL: url ?? "https://feeds.example.com/\(index).xml", host: "feeds.example.com",
                                   title: title ?? "Show \(index)"),
            state: state,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)))
    }

    private let privateURL = "https://feeds.example.org/supporters/rss?token=abc123"

    func testTidyCapsTheListAtTwoHundredMostRecentFirst() {
        let subscriptions = (0..<400).map { follow($0, state: $0 == 399 ? .muted : .active) }
        let picked = TidyShows(subscriptions: subscriptions.shuffled()).shows
        XCTAssertEqual(picked.count, 200)
        XCTAssertEqual(picked.first, AssistantSetupPrompt.Show(title: "Show 399", url: "https://feeds.example.com/399.xml"),
                       "the most recently followed first, a Quiet show too")
        XCTAssertEqual(picked.last?.title, "Show 200")
        let text = prompt(.tidy(theme: "Science", count: 10, shows: picked))
        XCTAssertEqual(text.components(separatedBy: "\n").filter { $0.hasPrefix("- Show ") }.count, 200)
        XCTAssertEqual(TidyShows(subscriptions: subscriptions).privacyLine,
                       "The brief lists the names and links of 200 of the 400 shows you follow.")
    }

    func testTidyLeavesPrivateFeedsOutByLinkAndName() {
        let shows = TidyShows(subscriptions: [follow(1), follow(2, url: privateURL, title: "Supporters Hour"), follow(3)])
        XCTAssertEqual(shows.shows.map(\.title), ["Show 3", "Show 1"])
        let text = prompt(.tidy(theme: "Science", count: 10, shows: shows.shows))
        XCTAssertFalse(text.contains("abc123"))
        XCTAssertFalse(text.contains("Supporters Hour"))
        XCTAssertTrue(text.contains("https://feeds.example.com/1.xml"), "a public link stays exactly as followed")
        XCTAssertEqual(shows.leftOut, ["Supporters Hour"])
    }

    func testTidyPromptRefusesAPrivateAddressFromAnyCaller() {
        let text = prompt(.tidy(theme: "Science", count: 10, shows: [
            .init(title: "Supporters Hour", url: "  \(privateURL) "), .init(title: "", url: privateURL),
            .init(title: privateURL, url: "https://feeds.example.com/1.xml"),
        ]))
        XCTAssertFalse(text.contains("abc123"))
        XCTAssertFalse(text.contains("Supporters Hour"))
        XCTAssertTrue(text.contains("- feeds.example.org — https://feeds.example.com/1.xml"))
    }

    func testTidyDropsPrivateShowsBeforeTheCap() {
        let publicShows = (0..<50).map { follow($0) }
        let newerPrivate = (50..<250).map { follow($0, url: "https://feeds.example.org/\($0)?token=abc") }
        let shows = TidyShows(subscriptions: publicShows + newerPrivate)
        XCTAssertEqual(shows.listed.count, 50)
        XCTAssertEqual(shows.privacyLine, "The brief lists the names and links of 50 of the 250 shows you follow.")
    }

    func testTidyWordsForEveryCount() {
        func shows(_ publicCount: Int, _ privateNames: [String]) -> TidyShows {
            TidyShows(subscriptions: (0..<publicCount).map { follow($0) } + privateNames.enumerated().map { index, name in
                follow(1000 - index, url: "\(privateURL)&n=\(index)", title: name)
            })
        }
        XCTAssertEqual(shows(1, []).privacyLine, "The brief lists the name and link of the 1 show you follow.")
        XCTAssertEqual(shows(12, []).privacyLine, "The brief lists the names and links of the 12 shows you follow.")
        XCTAssertNil(shows(12, []).leftOutLine)
        XCTAssertEqual(shows(12, ["Supporters Hour"]).privacyLine,
                       "The brief lists the names and links of 12 of the 13 shows you follow.")
        XCTAssertEqual(shows(12, ["Supporters Hour"]).leftOutLine,
                       "1 private feed is left out: its link works like a password. You can add Supporters Hour to the collection yourself.")
        XCTAssertEqual(shows(1, ["Back Room"]).privacyLine, "The brief lists the name and link of 1 of the 2 shows you follow.")
        XCTAssertEqual(shows(1, ["Back Room", "Supporters Hour"]).leftOutLine,
                       "2 private feeds are left out: their links work like a password. You can add Back Room and Supporters Hour to the collection yourself.")
        XCTAssertEqual(shows(1, ["A", "B", "C"]).leftOutNames, "A, B and 1 more")
        XCTAssertEqual(shows(1, ["Back Room", "Supporters Hour", "C", "D"]).leftOutNames, "Back Room, Supporters Hour and 2 more")

        XCTAssertEqual(shows(12, []).note.text, "The brief lists the names and links of the 12 shows you follow.")
        XCTAssertEqual(shows(12, ["Supporters Hour"]).note.text,
                       "The brief lists the names and links of 12 of the 13 shows you follow. 1 private feed is left out: its link works like a password. Left out: Supporters Hour.")
        XCTAssertEqual(shows(1, ["Back Room", "Supporters Hour"]).note.text,
                       "The brief lists the name and link of 1 of the 3 shows you follow. 2 private feeds are left out: their links work like a password. Left out: Back Room and Supporters Hour.")
        XCTAssertTrue(shows(1, ["A"]).note.canCopy)
        XCTAssertEqual(shows(0, []).note.text, "Follow a few shows first.")
        XCTAssertFalse(shows(0, []).note.canCopy)
        XCTAssertEqual(shows(0, ["A"]).note.text, "All your shows are private feeds.")
        XCTAssertFalse(shows(0, ["A"]).note.canCopy)
    }

    func testAShowNamedByItsAddressIsSaidAsItsSite() {
        let table: [(String, String)] = [
            ("https://feeds.example.org/rss?token=abc", "feeds.example.org"),
            ("feeds.example.org/rss?token=abc", "feeds.example.org"),
            ("feeds.example.org:443/rss?token=abc", "feeds.example.org"), ("Dr.Who?", "Dr.Who?"), ("AC/DC", "AC/DC"), ("St.Louis/Memphis", "St.Louis/Memphis"), ("Vol.II/III", "Vol.II/III"),
            ("file:///x/notes.txt", "a private link"),
            ("Notes on https://feeds.example.org/rss?token=abc today", "Notes on feeds.example.org today"),
            ("Read https://example.org/a first", "Read https://example.org/a first"),
            ("Feeds.Example.Org/rss?key=abc", "Feeds.Example.Org"),
            ("Notes on feeds.example.org/rss?token=abc", "Notes on feeds.example.org"), ("9.5/10", "9.5/10"), ("Why?", "Why?"), ("Node.js", "Node.js"), ("Back Room", "Back Room"),
        ]
        for (title, name) in table { XCTAssertEqual(AIBriefLink.name(title), name, title) }
    }

    // Host test 6 and the first-run starting state.
    func testTidyNeedsAFollowedShow() {
        let none = TidyShows(subscriptions: [])
        let onlyPrivate = TidyShows(subscriptions: [follow(1, url: privateURL)])
        XCTAssertFalse(AIBriefJob.isAvailable(.tidy, shows: none))
        XCTAssertFalse(AIBriefJob.isAvailable(.tidy, shows: onlyPrivate))
        XCTAssertTrue(AIBriefJob.isAvailable(.tidy, shows: TidyShows(subscriptions: [follow(1)])))
        XCTAssertEqual(AIBriefJob.tileExample(.tidy, shows: onlyPrivate), "All your shows are private feeds")
        XCTAssertEqual(AIBriefJob.tileAccessibilityLabel(.tidy, shows: onlyPrivate),
                       "Tidy my shows, dimmed. All your shows are private feeds.")
        for tile in [AIBriefJob.Tile.newShows, .crashCourse, .friend] {
            XCTAssertTrue(AIBriefJob.isAvailable(tile, shows: none))
        }
        XCTAssertEqual(AIBriefJob.tileExample(.tidy, shows: none), "Follow a few shows first")
        XCTAssertEqual(AIBriefJob.tileAccessibilityLabel(.tidy, shows: none), "Tidy my shows, dimmed. Follow a few shows first.")
        XCTAssertEqual(AIBriefJob.tileAccessibilityLabel(.newShows, shows: none), "New shows. Space news to follow.")
        XCTAssertEqual(AIBriefJob.Tile.allCases.map(\.title), ["New shows", "Crash course", "For a friend", "Tidy my shows"])
    }

    func testEachJobAsksItsOwnQuestions() {
        var course = AIBriefAnswers(tile: .crashCourse)
        XCTAssertEqual(course.step, .courseTopic)
        XCTAssertFalse(course.canAdvance)
        course.courseTopic = "Soil"
        course.advance()
        XCTAssertEqual(course.step, .level)
        XCTAssertFalse(course.canAdvance, "nothing is picked at first; Next waits for a pick")
        course.level = .basics
        course.advance()
        XCTAssertEqual(course.step, .pace)
        XCTAssertEqual(course.pace, .allAtOnce)
        XCTAssertEqual(course.questionNumber, 3)
        course.advance()
        XCTAssertEqual(course.step, .brief)
        course.goBack()
        XCTAssertEqual(course.step, .pace)
        XCTAssertEqual(course.job(quickFolderName: "Inbox", shows: []),
                       .crashCourse(topic: "Soil", level: .basics, pace: .allAtOnce, quickFolderName: "Inbox"))

        var friend = AIBriefAnswers(tile: .friend)
        XCTAssertTrue(friend.canAdvance, "the name is optional")
        XCTAssertFalse(friend.hasBack)
        friend.advance()
        XCTAssertEqual(friend.step, .interests)
        XCTAssertFalse(friend.canAdvance)
        friend.interests = "Cycling"
        friend.advance()
        XCTAssertEqual(friend.friendTime, .longDrive)
        friend.advance()
        XCTAssertEqual(friend.step, .brief)
        XCTAssertEqual(friend.friendDisplayName, "a friend")
        XCTAssertEqual(friend.job(quickFolderName: nil, shows: []), .friend(name: "", interests: "Cycling", time: .longDrive))
        XCTAssertEqual(AIBriefAnswers.limitedFriendName(String(repeating: "x", count: 31)).count, 30)

        var tidy = AIBriefAnswers(tile: .tidy)
        XCTAssertEqual(tidy.questions, [.theme, .tidyCount])
        tidy.theme = "Science"
        tidy.advance()
        XCTAssertEqual(tidy.questionNumber, 2)
        XCTAssertEqual(tidy.tidySize, .fullShelf, "A full shelf is picked at first")
        tidy.advance()
        XCTAssertEqual(tidy.step, .brief)
        XCTAssertEqual(tidy.job(quickFolderName: nil, shows: shows), .tidy(theme: "Science", count: 10, shows: shows))
        XCTAssertEqual(AIBriefJob.progressLabel(2, of: 2), "Question 2 of 2")
    }

    func testBriefTitlesAndFootnotes() {
        let course = AIBriefAnswers(tile: .crashCourse, courseTopic: " Soil ", level: .newToIt)
        XCTAssertEqual(AIBriefJob.briefTitle(course, date: noon, locale: english, timeZone: utc), "Crash course: Soil")
        XCTAssertEqual(AIBriefJob.briefFootnote(course), "About an hour, in order · a collection in your Library")
        var morning = course
        morning.pace = .everyMorning
        XCTAssertEqual(AIBriefJob.briefTitle(morning, date: noon, locale: english, timeZone: utc), "Soil · Nov 23")
        XCTAssertEqual(AIBriefJob.briefFootnote(morning), "About 20 minutes · today's brief in your Library")
        XCTAssertTrue(morning.expectsQuickFolder(hasQuickFolder: true))
        XCTAssertFalse(morning.expectsQuickFolder(hasQuickFolder: false))
        XCTAssertFalse(course.expectsQuickFolder(hasQuickFolder: true))
        let friend = AIBriefAnswers(tile: .friend, friendName: "Sam")
        XCTAssertEqual(AIBriefJob.briefTitle(friend, date: noon), "For Sam")
        XCTAssertEqual(AIBriefJob.briefFootnote(friend), "About an hour · a collection in your Library")
        let tidy = AIBriefAnswers(tile: .tidy, theme: "Science")
        XCTAssertEqual(AIBriefJob.briefTitle(tidy, date: noon), "Science")
        XCTAssertEqual(AIBriefJob.briefFootnote(tidy), "Shows you already follow · a collection on Following")
    }

    // Device conditions, background: each new job's answers come back from the stored string.
    func testEveryJobsAnswersRoundTripThroughTheStoredString() {
        let samples = [
            AIBriefAnswers(tile: .crashCourse, step: .paste, courseTopic: "Soil", level: .deepEnd, pace: .everyMorning, shared: false),
            AIBriefAnswers(tile: .friend, step: .friendTime, friendName: "Sam", interests: "Jazz", friendTime: .weekend),
            AIBriefAnswers(tile: .tidy, step: .brief, theme: "News", tidySize: .handful, shared: true),
        ]
        for answers in samples {
            XCTAssertEqual(AIBriefAnswers(stored: answers.stored), answers)
        }
        // A string written before #5604 (New shows only) still reads, on its step.
        let old = #"{"step":"kinds","topic":"Birds","kinds":["news"],"size":"fullShelf","shared":false}"#
        XCTAssertEqual(AIBriefAnswers(stored: old), AIBriefAnswers(step: .kinds, topic: "Birds", kinds: [.news], size: .fullShelf))
        // A step that isn't this job's starts the job again.
        let mismatched = #"{"tile":"tidy","step":"kinds","topic":"","kinds":[],"size":"handful","shared":false}"#
        XCTAssertEqual(AIBriefAnswers(stored: mismatched).step, .theme)
    }

    // Starting state, returning: notes from the old Your AI box prefill the Crash course topic once.
    func testOldNotesPrefillTheCourseTopicOnce() {
        XCTAssertEqual(AIBriefAnswers.courseTopicFromOldNotes("Soil\nchapter 4 of Dirt", alreadyUsed: false, currentTopic: ""),
                       "Soil chapter 4 of Dirt")
        XCTAssertEqual(AIBriefAnswers.courseTopicFromOldNotes(String(repeating: "a", count: 400), alreadyUsed: false, currentTopic: "")?.count, 300)
        XCTAssertNil(AIBriefAnswers.courseTopicFromOldNotes("Soil", alreadyUsed: true, currentTopic: ""))
        XCTAssertNil(AIBriefAnswers.courseTopicFromOldNotes("Soil", alreadyUsed: false, currentTopic: "Bees"))
        XCTAssertNil(AIBriefAnswers.courseTopicFromOldNotes("   ", alreadyUsed: false, currentTopic: ""))
        XCTAssertNil(AIBriefAnswers.courseTopicFromOldNotes(nil, alreadyUsed: false, currentTopic: ""))
    }

    // #7207: the prompt asks about the whole question; the names that come back end on a word and survive the round trip.
    func testCrashCourseAsksTheWholeQuestionAndShortensOnlyTheName() throws {
        let long = String(repeating: "why ", count: 75) // 300 characters
        // (typed, question in the prompt, collection name)
        let table: [(String, String, String)] = [
            (String(repeating: "a", count: 39), String(repeating: "a", count: 39), String(repeating: "a", count: 39)),
            ("How do trees talk to each other under it", "How do trees talk to each other under it",
             "How do trees talk to each other under it"), // 40
            ("How do trees talk to each other under us?", "How do trees talk to each other under us?",
             "How do trees talk to each other under"), // 41
            ("Do you learn as much by listening as by reading?", "Do you learn as much by listening as by reading?",
             "Do you learn as much by listening as by"),
            (long, String(long.dropLast()), String(repeating: "why ", count: 9) + "why"),
            (long + "and then some", String(long.dropLast()), String(repeating: "why ", count: 9) + "why"),
            ("Is \"slow\" reading, really, better than fast reading?", "Is 'slow' reading, really, better than fast reading?",
             "Is 'slow' reading really better than"),
            ("What made the French Revolution\nturn violent?", "What made the French Revolution turn violent?",
             "What made the French Revolution turn"),
            ("How did the idea of zero travel west \u{1F9EE}\u{1F30D} slowly?",
             "How did the idea of zero travel west \u{1F9EE}\u{1F30D} slowly?",
             "How did the idea of zero travel west \u{1F9EE}\u{1F30D}"),
            (String(repeating: "x", count: 39) + "\u{1F30D}yz", String(repeating: "x", count: 39) + "\u{1F30D}yz",
             String(repeating: "x", count: 39) + "\u{1F30D}"),
            // A word-end cut that would keep almost nothing: cut at 40 instead.
            ("Explain " + String(repeating: "y", count: 50), "Explain " + String(repeating: "y", count: 50),
             "Explain " + String(repeating: "y", count: 32)),
        ]
        for (typed, question, name) in table {
            let once = prompt(.crashCourse(topic: typed, level: .basics, pace: .allAtOnce, quickFolderName: nil))
            XCTAssertTrue(once.contains("crash course on \"\(question)\": "), typed.debugDescription)
            XCTAssertEqual(list(once)?.title, "Crash course: \(name)", typed.debugDescription)
            XCTAssertLessThanOrEqual(name.count, FollowListName.maxLength)
            XCTAssertEqual(FollowListName.importedName(name), name, typed.debugDescription)
            let daily = prompt(.crashCourse(topic: typed, level: .basics, pace: .everyMorning, quickFolderName: nil))
            XCTAssertTrue(daily.contains("learn about \"\(question)\" with"), typed.debugDescription)
            XCTAssertTrue(daily.contains("Start \"title\" with \"\(name)\" and"), typed.debugDescription)
            let answers = AIBriefAnswers(tile: .crashCourse, courseTopic: typed, level: .basics)
            XCTAssertEqual(AIBriefJob.briefTitle(answers, date: noon, locale: english, timeZone: utc), "Crash course: \(name)")
        }
    }

    func testAFriendsInterestsGoIntoThePromptWhole() {
        let interests = "old maps, how bridges are built, and anything about octopuses"
        let text = prompt(.friend(name: "Sam", interests: interests, time: .commute))
        XCTAssertTrue(text.contains("What they're into: \(interests). "))
        XCTAssertEqual(AIBriefAnswers.limitedQuestion(String(repeating: "x", count: 301)).count, 300)
    }
}
