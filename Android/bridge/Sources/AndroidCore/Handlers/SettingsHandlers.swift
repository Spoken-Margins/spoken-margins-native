import Foundation
import SessionKit
import SessionKitPersistence

/// Settings, first run, help and the diagnostics export. The rules and wording are SessionKit's.
enum SettingsHandlers {
    /// Android's Terms are their own text, so they carry their own version, above every version the iPhone app (1.0)
    /// and the website (1.1) have used and above the draft's 1.0. Someone who agreed to the draft is asked again.
    /// The same version and date open `SPOKEN_MARGINS_TERMS_ANDROID.txt`; SettingsTest compares them.
    static let androidTermsVersion = "1.2"
    static let androidTermsDate = "December 24, 2026"

    struct Choice: Encodable { let id: String; let title: String }
    struct Topic: Encodable { let question: String; let answer: String }
    struct Rules: Encodable {
        let termsVersion: String
        let termsDate: String
        let skipSeconds: [Int]
        let storageBudgetsGB: [Int]
        let footnoteModes: [Choice]
        let footnoteCaption: String
        let askBeforeMeteredDownloadBytes: Int64
        let friendHelp: [Topic]
    }

    struct GuideInput: Decodable { let step: String?; let event: String }
    struct Guide: Encodable {
        let step: String?
        let eyebrow: String?
        let spoken: String?
    }

    struct DiagnosticsInput: Decodable {
        let live: [String: String]
        let build: String
        let playbackStatus: String
    }
    struct DiagnosticsFileOut: Encodable { let path: String }

    static let table: [String: CoreHandler] = [
        "settings.rules": method { (_: Nothing) in
            Rules(
                termsVersion: androidTermsVersion,
                termsDate: androidTermsDate,
                skipSeconds: MediaSkipRule.supportedSeconds,
                storageBudgetsGB: OfflineStorageBudget.allowedGigabytes,
                footnoteModes: FootnoteMode.pickerChoices.map { Choice(id: $0.rawValue, title: $0.pickerTitle) },
                footnoteCaption: FootnoteMode.pickerCaption,
                askBeforeMeteredDownloadBytes: VoiceDownloadNetworkRule.threshold,
                friendHelp: FriendHelpTopic.allCases.map { Topic(question: $0.question, answer: $0.appAnswer) })
        },
        "settings.guide": method { (input: GuideInput) in
            var guide = FirstRunGuide(stored: input.step)
            switch input.event {
            case "started": if guide.step == nil { guide = .started }
            case "soundStarted": guide.soundStarted()
            case "promptShown": guide.promptShown()
            case "finish": guide.finish()
            case "read": break
            default: throw CoreFailure("unknown_event", "No guide event named \(input.event).")
            }
            return Guide(step: guide.storedValue, eyebrow: guide.eyebrow(accessibilitySize: false), spoken: guide.accessibilityLabel)
        },
        // The one place data leaves the phone, so what may go is DiagnosticsExport's decision, not Kotlin's.
        "settings.diagnostics": method { (input: DiagnosticsInput) in
            let context = try CoreContext.current()
            let store = context.store
            let stored = PodcastAnchorCaptureDiagnostics.exportEntries(
                sessions: (try? store.loadSessions()) ?? [],
                interjections: { try store.loadInterjections(sessionId: $0) })
            let now = Date()
            let entries = DiagnosticsExport.entries(
                live: input.live, stored: stored,
                fixed: DiagnosticsExport.Fixed(
                    developerBuild: input.build, developerRecording: nil, playbackEvents: nil, exportedAt: now,
                    playbackStatus: input.playbackStatus, sessionPhase: "none", targetType: nil, pendingAIJobs: 0))
            let file = try DiagnosticsExportFile.write(
                try DiagnosticsExport.jsonText(entries), build: input.build, exportedAt: now,
                to: context.cache.appendingPathComponent("diagnostics", isDirectory: true))
            return DiagnosticsFileOut(path: file.path)
        },
    ]
}
