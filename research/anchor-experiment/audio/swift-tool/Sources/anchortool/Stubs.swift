import Foundation

// The two value types the symlinked files read, cut from SessionKit's Models.swift (the rest of that file isn't needed).
public struct MediaTimelineSegment: Codable, Equatable, Sendable {
    public var id: String
    public var startMs: Int
    public var endMs: Int
    public var startChar: Int?
    public var endChar: Int?
    public var text: String

    public init(id: String, startMs: Int, endMs: Int, startChar: Int? = nil, endChar: Int? = nil, text: String) {
        self.id = id
        self.startMs = startMs
        self.endMs = endMs
        self.startChar = startChar
        self.endChar = endChar
        self.text = text
    }
}

public struct MediaTimelineChapter: Codable, Equatable, Sendable {}

public struct TranscriptTimeline: Codable, Equatable, Sendable {
    public var segments: [MediaTimelineSegment]
    public var chapters: [MediaTimelineChapter]
    public var durationMs: Int?

    public init(segments: [MediaTimelineSegment], chapters: [MediaTimelineChapter], durationMs: Int?) {
        self.segments = segments
        self.chapters = chapters
        self.durationMs = durationMs
    }
}
