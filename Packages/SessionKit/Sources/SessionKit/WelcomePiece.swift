import Foundation

/// The welcome piece the app bundles (#4712): about two minutes of recorded audio in four short chapters, rendered on
/// the Mac with Phonon by `scripts/render-welcome-piece.sh`, with its text for the reader view. Recorded audio never
/// meets the Terms (`PlaybackTermsGate.playsRecordedAudio`), so a cold install can hear it with no network and no
/// on-device voice. Nothing seeds or plays it yet; that is #4714.
///
/// Cole's welcome Margin names the audio by its SHA-256 (`ExactLocalAudioImport`), so the bytes never change once he
/// has recorded it: an item seeded from this file, unmodified, is what his packet lands on.
public struct WelcomePiece: Codable, Equatable, Sendable {
    public struct WelcomeChapter: Codable, Equatable, Sendable {
        public let title: String
        /// Where the chapter starts in the audio file, as Apple's decoder plays it.
        public let startMs: Int
    }

    /// One paragraph of `welcome-piece.md` and where it is heard, for the reader view.
    public struct WelcomeParagraph: Codable, Equatable, Sendable {
        /// Index into `chapters`.
        public let chapter: Int
        public let startMs: Int
        public let endMs: Int
        public let text: String
    }

    public struct WelcomeVoice: Codable, Equatable, Sendable {
        public let catalogId: String
        public let runtime: String
        public let name: String
    }

    /// The app bundle's folder: `App/SpokenMarginsApp/Resources/Welcome`.
    public static let folderName = "Welcome"
    public static let manifestFileName = "welcome-piece.json"
    /// The chapter Cole's welcome Margin opens: he records it in the pause before "Talking back" begins.
    public static let welcomeMarginChapterTitle = "Talking back"
    /// Everything the welcome bundles stays under 1 MB (Cole, 2026-10-05).
    public static let bundledByteBudget = 1_000_000

    public let schemaVersion: Int
    public let title: String
    public let audioFile: String
    public let textFile: String
    public let audioSHA256: String
    public let audioByteCount: Int
    public let durationMs: Int
    public let voice: WelcomeVoice
    public let chapters: [WelcomeChapter]
    public let paragraphs: [WelcomeParagraph]

    /// Reads `welcome-piece.json` from `folder`, the bundle's `Welcome` folder.
    public static func load(from folder: URL) throws -> WelcomePiece {
        try JSONDecoder().decode(WelcomePiece.self, from: Data(contentsOf: folder.appending(path: manifestFileName)))
    }

    /// Where "Talking back" starts. Cole's Margin sits wherever he paused, in the gap just before this; his packet's
    /// anchor, not this, is its moment.
    public var talkingBackStartMs: Int? {
        chapters.first { $0.title == Self.welcomeMarginChapterTitle }?.startMs
    }
}
