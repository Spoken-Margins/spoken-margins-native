import Foundation

public struct Gate2QueuedCompactCommand: Codable, Equatable, Sendable {
    public let id: String
    public let command: String
    public let chapterId: String?
    public let createdAt: Double

    public init(id: String, command: String, chapterId: String? = nil, createdAt: Double) {
        self.id = id
        self.command = command
        self.chapterId = chapterId
        self.createdAt = createdAt
    }
}

public enum Gate2CompactCommandQueue {
    #if SPOKEN_MARGINS_LEGACY
    public static let appGroupIdentifier = "group.com.spokenmargins.native.legacy"
    #else
    public static let appGroupIdentifier = "group.com.spokenmargins.native"
    #endif

    /// The previous build's one-array queue (#6535). Read once by `drain`, never written.
    private static let legacyStorageKey = "Gate2CompactCommandQueue.v1"
    /// One key per command, so a tap written while the app drains is never lost (#6535).
    static let keyPrefix = "Gate2CompactCommand.v2."
    private static let maximumBufferedCommands = 20

    @discardableResult
    public static func enqueue(
        command: String,
        chapterId: String? = nil,
        id: String = UUID().uuidString,
        now: Date = Date(),
        defaults: UserDefaults? = nil
    ) -> Bool {
        guard let store = defaults ?? sharedDefaults() else {
            return false
        }
        return inbox(store).enqueue(
            Gate2QueuedCompactCommand(
                id: id,
                command: command,
                chapterId: chapterId,
                createdAt: now.timeIntervalSince1970
            ),
            id: id
        )
    }

    /// The waiting commands in the order they were tapped; removes exactly those.
    public static func drain(defaults: UserDefaults? = nil) -> [Gate2QueuedCompactCommand] {
        guard let store = defaults ?? sharedDefaults() else {
            return []
        }
        return inbox(store).drain()
    }

    private static func inbox(_ store: UserDefaults) -> CompactCommandInbox<Gate2QueuedCompactCommand> {
        CompactCommandInbox(
            store: store,
            keyPrefix: keyPrefix,
            maximumBufferedCommands: maximumBufferedCommands,
            legacyArrayKey: legacyStorageKey
        )
    }

    private static func sharedDefaults() -> UserDefaults? {
        UserDefaults(suiteName: appGroupIdentifier)
    }
}

public enum Gate2CompactApplicationCommand {
    public static let summarizeInterjections = "summarizeInterjections"
    public static let discussInterjections = "discussInterjections"
    public static let listenToSharedMargin = "listenToSharedMargin"
    public static let dismissSharedMargin = "dismissSharedMargin"
    public static let jumpToSharedMargin = "jumpToSharedMargin"
    /// A tap on a playing Live Activity: show the playback screen of the item that is sounding (#1337).
    public static let openPlayback = "openPlayback"
    /// Silent marks (#6854). The card's forms put what was asked on the card; the Shortcut's do not.
    public static let markPlace = "markPlace"
    public static let markFromShortcut = "markPlaceFromShortcut"
    public static let markStancePrefix = "markStance."
    public static let closeMarkChoices = "markChoicesClose"
}
