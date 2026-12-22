import Foundation

public struct SourceAnchorContext: Equatable, Sendable {
    public var anchorBefore: String
    public var anchorAfter: String
    public var transcriptSegmentId: String?
    public var startChar: Int
    public var endChar: Int

    public init(
        anchorBefore: String,
        anchorAfter: String,
        transcriptSegmentId: String?,
        startChar: Int,
        endChar: Int
    ) {
        self.anchorBefore = anchorBefore
        self.anchorAfter = anchorAfter
        self.transcriptSegmentId = transcriptSegmentId
        self.startChar = startChar
        self.endChar = endChar
    }
}

/// Resolves the human-readable source passage surrounding a native-audio interjection.
///
/// The media timestamp and transcript segment remain the durable machine anchor. These
/// strings reconstruct the listening moment for a person, so they intentionally retain
/// a substantial time-based shoulder instead of being reduced to locator snippets.
public enum SourceAnchorContextResolver {
    public static let windowBeforeMs = 90_000
    public static let windowAfterMs = 120_000

    /// Short timed transcript segments are the smallest honest alignment unit. Longer
    /// segments are split proportionally so that the passage still corresponds to the
    /// requested media time. A whole episode attached as one untimed block is left out
    /// entirely: a guess by length can be minutes off, and no words beat wrong ones (#6800).
    private static let indivisibleSegmentDurationMs = 30_000

    public static func sourceContextWindow(
        from timeline: TranscriptTimeline,
        anchorMediaTimeMs: Int,
        windowBeforeMs: Int = 90_000,
        windowAfterMs: Int = 120_000
    ) -> TranscriptTimeline? {
        let startMs = max(0, anchorMediaTimeMs - windowBeforeMs)
        let endMs = min(timeline.durationMs ?? Int.max, anchorMediaTimeMs + windowAfterMs)
        let segments = timeline.segments.filter { segment in
            segment.endMs >= startMs && segment.startMs <= endMs
                && !SourceTranscriptParsing.isUntimedBlock(segmentId: segment.id)
        }
        guard !segments.isEmpty else { return nil }
        return TranscriptTimeline(
            segments: segments,
            chapters: timeline.chapters.filter { $0.startMs >= startMs && $0.startMs <= endMs },
            durationMs: timeline.durationMs
        )
    }

    public static func resolve(
        mediaTimeMs: Int,
        timeline: TranscriptTimeline,
        windowBeforeMs: Int = windowBeforeMs,
        windowAfterMs: Int = windowAfterMs
    ) -> SourceAnchorContext? {
        let mediaTimeMs = max(0, mediaTimeMs)
        let windowStartMs = max(0, mediaTimeMs - max(0, windowBeforeMs))
        let durationBoundary = timeline.durationMs ?? Int.max
        let windowEndMs = min(durationBoundary, mediaTimeMs + max(0, windowAfterMs))
        let segments = timeline.segments
            .filter { $0.endMs >= windowStartMs && $0.startMs <= windowEndMs }
            .filter { !SourceTranscriptParsing.isUntimedBlock(segmentId: $0.id) }
            .sorted { lhs, rhs in
                lhs.startMs == rhs.startMs ? lhs.endMs < rhs.endMs : lhs.startMs < rhs.startMs
            }
        guard !segments.isEmpty else { return nil }

        let resolved = MediaTimelineAnchorResolver.resolve(mediaTimeMs: mediaTimeMs, timeline: timeline)
        var beforeParts: [String] = []
        var afterParts: [String] = []

        for segment in segments {
            let segmentStart = max(0, segment.startMs)
            let segmentEnd = max(segmentStart + 1, segment.endMs)
            let selectedStart = max(segmentStart, windowStartMs)
            let selectedEnd = min(segmentEnd, windowEndMs)
            guard selectedEnd > selectedStart else { continue }

            let containsInterjection = segmentStart <= mediaTimeMs && mediaTimeMs < segmentEnd
            if containsInterjection, segmentEnd - segmentStart <= indivisibleSegmentDurationMs {
                if let text = slice(
                    segment.text,
                    segmentStartMs: segmentStart,
                    segmentEndMs: segmentEnd,
                    selectionStartMs: selectedStart,
                    selectionEndMs: selectedEnd
                ) {
                    // A short timed segment is the closest supported human-readable unit.
                    // Keep it intact before the marker instead of pretending to know the
                    // exact word boundary within a coarse transcript segment.
                    beforeParts.append(text)
                }
                continue
            }

            let beforeEnd = min(selectedEnd, mediaTimeMs)
            if beforeEnd > selectedStart,
               let text = slice(
                   segment.text,
                   segmentStartMs: segmentStart,
                   segmentEndMs: segmentEnd,
                   selectionStartMs: selectedStart,
                   selectionEndMs: beforeEnd
               ) {
                beforeParts.append(text)
            }

            let afterStart = max(selectedStart, mediaTimeMs)
            if selectedEnd > afterStart,
               let text = slice(
                   segment.text,
                   segmentStartMs: segmentStart,
                   segmentEndMs: segmentEnd,
                   selectionStartMs: afterStart,
                   selectionEndMs: selectedEnd
               ) {
                afterParts.append(text)
            }
        }

        let before = joined(beforeParts)
        let after = joined(afterParts)
        guard !before.isEmpty || !after.isEmpty else { return nil }
        return SourceAnchorContext(
            anchorBefore: before,
            anchorAfter: after,
            transcriptSegmentId: resolved.transcriptSegmentId,
            startChar: resolved.startChar,
            endChar: resolved.endChar
        )
    }

    private static func slice(
        _ source: String,
        segmentStartMs: Int,
        segmentEndMs: Int,
        selectionStartMs: Int,
        selectionEndMs: Int
    ) -> String? {
        let normalized = normalizedWhitespace(source)
        guard !normalized.isEmpty else { return nil }
        let characters = Array(normalized)
        let duration = max(1, segmentEndMs - segmentStartMs)
        let lowerFraction = Double(max(segmentStartMs, selectionStartMs) - segmentStartMs) / Double(duration)
        let upperFraction = Double(min(segmentEndMs, selectionEndMs) - segmentStartMs) / Double(duration)
        var lower = max(0, min(characters.count, Int(floor(lowerFraction * Double(characters.count)))))
        var upper = max(lower, min(characters.count, Int(ceil(upperFraction * Double(characters.count)))))

        if lower > 0, lower < characters.count,
           !characters[lower - 1].isWhitespace, !characters[lower].isWhitespace {
            while lower < upper, !characters[lower].isWhitespace { lower += 1 }
            while lower < upper, characters[lower].isWhitespace { lower += 1 }
        }
        if upper > lower, upper < characters.count,
           !characters[upper - 1].isWhitespace, !characters[upper].isWhitespace {
            while upper > lower, !characters[upper - 1].isWhitespace { upper -= 1 }
        }
        guard upper > lower else { return nil }
        let result = String(characters[lower..<upper])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func normalizedWhitespace(_ source: String) -> String {
        source
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func joined(_ parts: [String]) -> String {
        normalizedWhitespace(parts.joined(separator: " "))
    }
}

extension Interjection {
    /// This Margin as it reads, without words saved from an untimed published transcript (#6800). Builds before the
    /// line-up saved the whole transcript as the context of a Margin on such an episode. The saved row is left as it is;
    /// readers get no words, and a Margin placed by time gets its words again from the lined-up timeline.
    public func withoutUntimedBlockContext() -> Interjection {
        guard SourceTranscriptParsing.isUntimedBlock(segmentId: anchor.transcriptSegmentId),
              !anchor.anchorBefore.isEmpty || !anchor.anchorAfter.isEmpty else { return self }
        var readable = self
        readable.anchor.anchorBefore = ""
        readable.anchor.anchorAfter = ""
        readable.anchorContextStatus = .unavailable
        return readable
    }
}
