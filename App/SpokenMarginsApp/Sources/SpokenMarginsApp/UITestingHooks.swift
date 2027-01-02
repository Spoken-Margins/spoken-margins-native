import Foundation
import SessionKit
import SessionKitAudio
import SessionKitSharing

/// Every launch argument and environment value that lets a UI test steer the app.
///
/// Debug builds read them. Release builds (TestFlight, App Store) compile none of
/// them in: the literals below sit inside `#if DEBUG`, every hook answers "no", and
/// nothing a person can pass at launch wipes the Library or fakes the microphone
/// (#517). `scripts/tests/test_ui_test_hooks_debug_only.py` keeps the literals here.
enum UITestingHooks {
    #if DEBUG
    private static func environment(_ key: String) -> String? {
        ProcessInfo.processInfo.environment[key]
    }

    /// The app was launched by a UI test.
    static var isActive: Bool { CommandLine.arguments.contains("--ui-testing") }

    /// A fresh-install launch (#2854): the first-run flow runs as shipped, instead of being kept out of the way.
    static var keepsFirstRun: Bool { isActive && seed == .firstRun }

    /// A UI-test launch that keeps the first-run elements (Welcome sample, guided item, drawer, Terms, prompts, the
    /// voice download notice) away from the screens it drives. False for a fresh-install launch.
    static var suppressesFirstRun: Bool { isActive && !keepsFirstRun }

    /// Wipes the app's defaults before the model reads them, so a fresh-install launch starts as a new install does.
    /// Launch arguments live in another domain and survive.
    static func prepareFirstRunIfRequested() {
        guard keepsFirstRun, let domain = Bundle.main.bundleIdentifier else { return }
        UserDefaults.standard.removePersistentDomain(forName: domain)
    }

    /// Clears the Live sessions an earlier test left (#3967), before the model or the Live session worker reads them. A
    /// launch that replaces the Library starts with none; a kept-Library relaunch keeps them.
    static func clearLiveSessionsIfRequested() {
        guard isActive, seed.clearsLiveSessions,
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        LiveSessionCollection.removeAllLiveSessionFiles(under: support)
    }

    /// What this launch puts in the Library before it loads.
    static let seed = UITestingLaunchSeed(
        arguments: CommandLine.arguments,
        environment: ProcessInfo.processInfo.environment
    )

    /// Seconds the cold launch waits between the early pill's read and the Library read (#6181), so a Test Desk run on a
    /// small Library can see and tap the early pill. `SPOKEN_MARGINS_UI_TEST_LIBRARY_READ_DELAY=4`; at most 30. Read
    /// without `--ui-testing`, so a plain relaunch keeps the listener's own Library.
    static var launchLibraryReadDelaySeconds: Double? {
        guard let value = environment("SPOKEN_MARGINS_UI_TEST_LIBRARY_READ_DELAY").flatMap(Double.init), value > 0 else { return nil }
        return min(value, 30)
    }

    /// The launch swaps the microphone and speech recognition for stand-ins.
    static var usesStandInAudioServices: Bool {
        UITestingLaunchSeed.usesStandInAudioServices(
            arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment
        )
    }

    /// The startup fetch of the guided tour from the product server runs. False in a UI-test launch unless the script
    /// asks for it (#4071); true for every launch that isn't a UI test.
    static var fetchesGuidedTour: Bool {
        UITestingLaunchSeed.fetchesGuidedTour(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
    }

    /// The launch also follows one show, with the Up next card's three entries (#3863).
    static var seedsFollowedShow: Bool {
        UITestingLaunchSeed.seedsFollowedShow(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
    }

    /// A keep-library relaunch also imports one friend's Margin onto the seeded podcast (#474).
    static var importsCoopLayer: Bool {
        UITestingLaunchSeed.importsCoopLayer(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
    }

    /// Where that relaunch puts the friend's Margin (#5701).
    static var coopMarginPlaceMs: Int {
        UITestingLaunchSeed.coopMarginPlaceMs(environment: ProcessInfo.processInfo.environment)
    }

    /// A fresh podcast launch also writes the Margins tab fixture (`MarginsTabUITestSeed`, #3216), with silent audio.
    static var seedsMarginsTab: Bool {
        guard case .offlinePodcast = seed else { return false }
        return ProcessInfo.processInfo.environment["SPOKEN_MARGINS_UI_TEST_MARGINS_TAB"] == "1"
    }

    /// With the Margins tab fixture, also an article with three written Margins made one and two days ago
    /// (`ListenBackUITestSeed`), so the "Your week" card shows with two sources (#5630).
    static var seedsListenBackWeek: Bool {
        seedsMarginsTab && ProcessInfo.processInfo.environment["SPOKEN_MARGINS_UI_TEST_LISTEN_BACK_WEEK"] == "1"
    }

    /// The Margin that relaunch imports is the written one that is never read aloud (J9, #4934).
    static var importsSilentCoopMargin: Bool {
        UITestingLaunchSeed.importsSilentCoopMargin(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
    }

    /// A fresh podcast launch starts with the listener part way, or at the end, of the episode (J14, #4100).
    static var podcastPlaceSeconds: Int? {
        UITestingLaunchSeed.podcastPlaceSeconds(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
    }

    /// A fresh podcast launch starts with the episode marked complete by hand (J14, #4100).
    static var podcastStartsCompleted: Bool {
        UITestingLaunchSeed.podcastStartsCompleted(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
    }

    /// The first shared-source fetch fails once, to exercise the retry path.
    static var forcesFirstSharedSourceMiss: Bool {
        isActive && environment("SPOKEN_MARGINS_UI_TEST_FORCE_FIRST_SHARED_SOURCE_MISS") == "1"
    }

    /// A link resolver that always asks the listener to choose between two episodes.
    static var ambiguousSourceLinkResolver: LinkResolutionClient? {
        guard isActive, environment("SPOKEN_MARGINS_UI_TEST_AMBIGUOUS_SOURCE_LINK") == "1" else { return nil }
        return UITestingAmbiguousSourceLinkResolver()
    }

    /// A deterministic stand-in for the on-device summary model.
    static var localFoundationModelClient: (any LocalFoundationModelClient)? {
        guard isActive,
              let rawMode = environment("SPOKEN_MARGINS_UI_TEST_LOCAL_SUMMARY"),
              let mode = UITestingLocalFoundationModelClient.Mode(rawValue: rawMode) else { return nil }
        return UITestingLocalFoundationModelClient(mode: mode)
    }

    /// A fixed speech rate, so timing-sensitive scripts don't depend on the simulator's setting.
    static var speechRate: Double? {
        guard isActive else { return nil }
        return environment("SPOKEN_MARGINS_UI_TEST_SPEECH_RATE").flatMap(Double.init)
    }

    /// Filler articles a fixture launch adds below the fixture article, so the Library scrolls (#4314).
    static var libraryFillerCount: Int {
        UITestingLaunchSeed.libraryFillerCount(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
    }

    /// The script exercises Supertonic narration instead of system speech.
    static var usesSupertonic: Bool {
        isActive && environment("SPOKEN_MARGINS_UI_TEST_SUPERTONIC") == "1"
    }

    /// A Margin note to add to the first session of a summary route.
    static var summaryInterjectionNote: String? {
        guard isActive else { return nil }
        return environment("SPOKEN_MARGINS_UI_TEST_INTERJECTION")
    }

    /// Five spoken Margins with fillers and long pauses for the Share Margins list (#4647 PR 0), added to the first
    /// session of a summary route, so the Test Desk can show and time the cleanup and the wait.
    static var seedsShareBatch: Bool {
        isActive && environment("SPOKEN_MARGINS_UI_TEST_SHARE_BATCH") == "1"
    }

    /// What Share Margins remembers about this phone's links, for the look and the Test Desk (#1728):
    /// `SPOKEN_MARGINS_UI_TEST_LINK_STANDING` is `paused` (a week from now), `ended`, or `notice` (one takedown line,
    /// links still allowed). Anything else leaves the memory as it is.
    static func seedLinkStandingIfRequested() {
        guard isActive, let value = environment("SPOKEN_MARGINS_UI_TEST_LINK_STANDING") else { return }
        let memory = ShareLinkStandingMemory.standard
        switch value {
        case "paused":
            memory.record(ShareLinkSenderStanding(
                permit: nil, sharingPausedUntil: Date().addingTimeInterval(7 * 24 * 3600), sharingEnded: false, hasTakedownNotice: false))
        case "ended":
            memory.record(ShareLinkSenderStanding(permit: nil, sharingPausedUntil: nil, sharingEnded: true, hasTakedownNotice: false))
        case "notice":
            memory.clear()
            ShareLinkTakedownNoticeStore().setPending()
        default:
            break
        }
    }

    /// A keep-library relaunch marks the listener's Margin as sent in the packet Sam's reply fixture answers (#3237).
    static var marksListenerMarginShared: Bool {
        UITestingLaunchSeed.marksListenerMarginShared(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
    }

    /// A packet to open at launch as if the listener had tapped it (#3237): its bytes, base64, in
    /// `SPOKEN_MARGINS_UI_TEST_OPEN_PACKET`, written to a temporary `.spokenmargins` file named by
    /// `SPOKEN_MARGINS_UI_TEST_OPEN_PACKET_NAME`. The bytes travel in the launch, not as a path, because the app can't
    /// read the test runner's bundle. Nil when there is none or it can't be written.
    static func packetToOpen() -> URL? {
        guard isActive, let encoded = environment("SPOKEN_MARGINS_UI_TEST_OPEN_PACKET"),
              let bytes = Data(base64Encoded: encoded) else { return nil }
        let name = environment("SPOKEN_MARGINS_UI_TEST_OPEN_PACKET_NAME") ?? "ui-test-packet"
        let url = FileManager.default.temporaryDirectory
            .appending(path: "\(name).\(SpokenMarginsPackageArchive.fileExtension)")
        return (try? bytes.write(to: url, options: .atomic)) == nil ? nil : url
    }

    /// The share link a UI test handed over through the app's own scheme, because hosted simulators don't route
    /// universal links (#1842). Nil for any other URL and for a launch that isn't a UI test.
    static func handedOffShareLink(_ url: URL) -> URL? {
        guard isActive else { return nil }
        return ShareLinkUITestHandoff.shareLink(in: url)
    }

    /// The text size to show the Live Activity's Lock Screen card at, in place of the app (#1940), as a
    /// `DynamicTypeSize` case name such as `large` or `accessibility5`.
    static var liveActivityPreviewTextSize: String? {
        guard isActive else { return nil }
        return environment("SPOKEN_MARGINS_UI_TEST_LIVE_ACTIVITY_PREVIEW")
    }

    /// The appearance a UI test asks the app to draw in, `dark` or `light`, in `SPOKEN_MARGINS_UI_TEST_APPEARANCE`
    /// (#4017). The screen tour also sets the device's appearance, but on iOS 26.5 and 27 the dark tour's tabs
    /// rendered light anyway, so the tour asks the app directly. Nil for any other value and for a launch that
    /// isn't a UI test, which then follows the device as ever.
    static var appearanceRequest: String? {
        guard isActive, let value = environment("SPOKEN_MARGINS_UI_TEST_APPEARANCE"), ["dark", "light"].contains(value) else { return nil }
        return value
    }

    /// `-SMFailPauseAnalysis` makes every Share Margins long-pause check throw, while the word timing and the voice
    /// Without ums run as normal (#5462). No ordinary input fails only that check, so the Test Desk launches with this to
    /// show the card's failure line. It needs no `--ui-testing`, so it works on a Library with a real recorded Margin.
    static func pauseAnalysis(_ handler: @escaping ShareMarginSilenceAnalysisHandler) -> ShareMarginSilenceAnalysisHandler {
        guard CommandLine.arguments.contains("-SMFailPauseAnalysis") else { return handler }
        return { _, _ in throw CocoaError(.featureUnsupported) }
    }
    /// Stand-in word times for a recorded Margin or practice (#7152): a simulator's recogniser fails, so without them the
    /// Test Desk can't see pauses taken out. The recording itself is real; only the words are made up: every five
    /// seconds, three words, a two-second pause, "um", two words.
    static func heardWords(_ handler: @escaping AlignedInterjectionTranscriptionHandler) -> AlignedInterjectionTranscriptionHandler {
        guard environment("SPOKEN_MARGINS_UI_TEST_HEARD_WORDS") == "1" else { return handler }
        return { audioPath in
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            guard let url = Gate1AppModel.resolvedInterjectionAudioURL(for: audioPath, applicationSupportDirectory: support) else {
                throw CocoaError(.fileNoSuchFile)
            }
            let durationMs = SpokenNoteAudioFile.durationMs(of: url)
            let pattern = [("the", 200, 500), ("harbour", 550, 900), ("went", 950, 1_300), ("um", 3_350, 3_600), ("very", 3_800, 4_150), ("quiet", 4_200, 4_600)]
            let segments = stride(from: 0, to: durationMs, by: 5_000).flatMap { start in
                pattern.map { AlignedTranscriptSegment(id: "\(start)-\($0.1)", text: $0.0, startMs: start + $0.1, endMs: start + $0.2) }
            }.filter { $0.endMs <= durationMs }
            return AlignedInterjectionTranscript(text: segments.map(\.text).joined(separator: " "), segments: segments)
        }
    }
    /// `SPOKEN_MARGINS_UI_TEST_TRANSCRIPT_AFTER=<seconds>` answers every Margin transcription with the same known words
    /// after that wait (#7241): long enough for the Test Desk to tap Retry, tidy or "Keep mine" while a job runs.
    static func lateTranscript(_ handler: @escaping AlignedInterjectionTranscriptionHandler) -> AlignedInterjectionTranscriptionHandler {
        guard let seconds = environment("SPOKEN_MARGINS_UI_TEST_TRANSCRIPT_AFTER").flatMap(Double.init) else { return handler }
        return { _ in
            try await Task.sleep(for: .seconds(seconds))
            return AlignedInterjectionTranscript(text: "Um, I think the, uh, author is wrong here.", segments: [])
        }
    }
    /// Recognised words for a podcast's spot checks, from a file (#6800): a simulator's recogniser fails, so the Test
    /// Desk can still see the live transcript line up and follow. The value is the file's path; read once.
    static let spotCheckWordsFixture: SpotCheckWordsFixture? = {
        guard let path = environment("SPOKEN_MARGINS_UI_TEST_SPOT_CHECK_WORDS"),
              let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? SpotCheckWordsFixture(data: data)
    }()
    #else
    static var isActive: Bool { false }
    static let spotCheckWordsFixture: SpotCheckWordsFixture? = nil
    static var keepsFirstRun: Bool { false }
    static var suppressesFirstRun: Bool { false }
    static func prepareFirstRunIfRequested() {}
    static func clearLiveSessionsIfRequested() {}
    static func seedLinkStandingIfRequested() {}
    static let seed = UITestingLaunchSeed.none
    static var usesStandInAudioServices: Bool { false }
    static var launchLibraryReadDelaySeconds: Double? { nil }
    static var importsCoopLayer: Bool { false }
    static var coopMarginPlaceMs: Int { UITestingLaunchSeed.coopMarginMediaTimeMs }
    static var seedsMarginsTab: Bool { false }
    static var seedsListenBackWeek: Bool { false }
    static var importsSilentCoopMargin: Bool { false }
    static var seedsFollowedShow: Bool { false }
    static var podcastPlaceSeconds: Int? { nil }
    static var podcastStartsCompleted: Bool { false }
    static var fetchesGuidedTour: Bool { true }
    static var forcesFirstSharedSourceMiss: Bool { false }
    static var ambiguousSourceLinkResolver: LinkResolutionClient? { nil }
    static var localFoundationModelClient: (any LocalFoundationModelClient)? { nil }
    static var speechRate: Double? { nil }
    static var usesSupertonic: Bool { false }
    static var libraryFillerCount: Int { 0 }
    static var summaryInterjectionNote: String? { nil }
    static var seedsShareBatch: Bool { false }
    static var liveActivityPreviewTextSize: String? { nil }
    static var appearanceRequest: String? { nil }
    static var marksListenerMarginShared: Bool { false }
    static func packetToOpen() -> URL? { nil }
    static func handedOffShareLink(_ url: URL) -> URL? { nil }
    static func pauseAnalysis(_ handler: @escaping ShareMarginSilenceAnalysisHandler) -> ShareMarginSilenceAnalysisHandler { handler }
    static func heardWords(_ handler: @escaping AlignedInterjectionTranscriptionHandler) -> AlignedInterjectionTranscriptionHandler { handler }
    static func lateTranscript(_ handler: @escaping AlignedInterjectionTranscriptionHandler) -> AlignedInterjectionTranscriptionHandler { handler }
    #endif
}
