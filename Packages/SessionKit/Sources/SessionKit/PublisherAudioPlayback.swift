import Foundation

/// How an article plays its publisher's own recording (#547, slice 3 of #239).
///
/// An article with a `publisher_audio` record that holds a text-to-time map plays the recording as
/// `transcriptBackedMedia` through that map, so a Margin recorded at time t lands on the article's
/// words and the recording and the text stay in step. The article itself never changes in the
/// Library: `SessionEngine` plays a copy of the item whose `media` is the recording, and what it
/// saves is the article, with the session in article form (`itemTextTTS` at the text offset the map
/// gives for the playing time). Build 29 therefore opens the database, sees a plain article, and
/// resumes it with on-device speech from the same place.
///
/// If the recording can't play, `PreparedNarrationFallback` reads the text from the mapped place.
public struct PublisherAudioPlayback: Equatable, Sendable {
    public let recording: PublisherAudio
    /// The recording's map: article sentences with their times in the recording.
    public let timeline: TranscriptTimeline
    /// What the item plays while the recording does.
    public let playingMedia: ItemMedia
    /// What the item itself stores, restored when the playing copy is saved.
    public let storedMedia: ItemMedia?

    /// The recording `item` plays instead of on-device speech, or nil when it plays as it always did:
    /// the record needs a usable map and a web address, and the item must be an article with text
    /// whose own audio (if any) is generated narration, never a recording the listener owns.
    /// A listener who chose the app's voice for this article (`choice.prefersAppVoice`, #4640) gets nil: the article
    /// plays exactly as it would with no record.
    public static func plan(for item: Item, record: PublisherAudio?, choice: PublisherAudioChoice? = nil) -> PublisherAudioPlayback? {
        guard !prefersAppVoice(choice, itemId: item.id),
              let (record, timeline) = usableRecording(for: item, record: record) else { return nil }
        return PublisherAudioPlayback(
            recording: record,
            timeline: timeline,
            playingMedia: ItemMedia(
                sourceType: .remoteStream, url: record.audioURL,
                durationMs: record.durationMs ?? timeline.durationMs
            ),
            storedMedia: item.media
        )
    }

    /// Whether `item` plays a recording, from the fields a Library summary carries, so a caller that only needs the
    /// answer need not decode the article's text (#2506). Always the same answer as `plan(for:record:) != nil`.
    public static func playsRecording(summary item: LibraryItemSummary, record: PublisherAudio?, choice: PublisherAudioChoice? = nil) -> Bool {
        !prefersAppVoice(choice, itemId: item.id) && usableRecording(for: item, record: record) != nil
    }

    private static func prefersAppVoice(_ choice: PublisherAudioChoice?, itemId: String) -> Bool {
        guard let choice, choice.itemId == itemId else { return false }
        return choice.prefersAppVoice
    }

    /// The conditions `plan(for:record:)` checks, read from `LibraryItemFields` so an `Item` and a summary share them.
    private static func usableRecording<Fields: LibraryItemFields>(
        for item: Fields, record: PublisherAudio?
    ) -> (PublisherAudio, TranscriptTimeline)? {
        guard let record, record.itemId == item.id,
              let timeline = record.textMap,
              timeline.segments.contains(where: { $0.startChar != nil && $0.endChar != nil }),
              let url = URL(string: record.audioURL),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              item.deletedAt == nil,
              !PreparedNarrationFallback.isAudioFirst(mediaType: item.mediaType),
              item.hasListenableText else { return nil }
        switch item.media?.sourceType {
        case .none, .some(.generatedTTSRealtime), .some(.generatedTTSPrerendered):
            return (record, timeline)
        case .some(.nativeMediaFile), .some(.remoteStream), .some(.browserOwnedMedia):
            return nil
        }
    }

    /// The same plan with `timeline` as the map the engine plays through. The engine adds the article's
    /// Listening Map chapters, as it does for generated narration, so chapter jumps find their time.
    public func with(timeline: TranscriptTimeline) -> PublisherAudioPlayback {
        PublisherAudioPlayback(recording: recording, timeline: timeline, playingMedia: playingMedia, storedMedia: storedMedia)
    }

    /// `item` as the engine plays it: its audio is the recording.
    public func playing(_ item: Item) -> Item {
        guard item.media != playingMedia else { return item }
        var playing = item
        playing.media = playingMedia
        return playing
    }

    /// `item` as the Library stores it: the recording is not part of the article.
    public func stored(_ item: Item) -> Item {
        guard item.media == playingMedia else { return item }
        var stored = item
        stored.media = storedMedia
        return stored
    }

    /// True when `targetId` is this recording.
    public func plays(targetId: String) -> Bool { targetId == recording.audioURL }

    /// The session as the Library stores it: reading the article at the text offset the recording
    /// has reached. Anything else (a Margin being recorded, an answer playing) is stored as it is.
    public func stored(_ session: Session, item: Item) -> Session {
        guard session.currentTargetType == .transcriptBackedMedia, plays(targetId: session.currentTargetId) else {
            return session
        }
        var stored = session
        let textLength = item.text?.count ?? 0
        var offset = session.position.charOffset
        if let mediaTimeMs = session.position.mediaTimeMs {
            offset = textOffset(mediaTimeMs: mediaTimeMs)
        }
        stored.currentTargetType = .itemTextTTS
        stored.currentTargetId = session.itemId
        stored.position = Position(charOffset: max(0, min(offset, textLength)), chapterId: nil)
        return stored
    }

    /// The recording time for article text at `textOffset`. Generated narration maps text between two
    /// segments to the next segment's start, which is right for whitespace and headings. A publisher map
    /// may leave whole sentences out, and the recording still speaks them between the neighbours, so a
    /// place between two placed segments is found in proportion across that stretch of the recording,
    /// from the earlier one's end to the later one's start: the listener hears the sentence the place is
    /// in, and a second or third missing sentence in a row is heard where it falls, not from the first.
    /// `textOffset(mediaTimeMs:)` maps the stretch back the same way, so a seek to a missing sentence's
    /// start lights that sentence, not the one before (#6744). Nil past the last placed segment, where the
    /// article keeps its on-device voice.
    public func mediaTimeMs(textOffset: Int) -> Int? {
        let placed = placedSegments
        let insideOne = placed.contains { ($0.startChar ?? .max) <= textOffset && textOffset < ($0.endChar ?? .min) }
        if !insideOne,
           let previous = placed.last(where: { ($0.endChar ?? .max) <= textOffset }),
           let next = placed.first(where: { ($0.startChar ?? .min) > textOffset }) {
            guard let gap = Gap(previous: previous, next: next) else { return previous.endMs }
            return gap.mediaTimeMs(textOffset: textOffset)
        }
        return PreparedNarrationFallback.mediaTimeMs(textOffset: textOffset, timeline: timeline)
    }

    /// The article text the recording has reached at `mediaTimeMs`: inside a placed segment, interpolated as for
    /// generated narration; between two placed segments, in proportion across the text the map left out, the
    /// inverse of `mediaTimeMs(textOffset:)`. A time there used to read as the earlier segment's end for the
    /// whole stretch, so the sentence before stayed lit while the recording spoke the missing one (#6744).
    public func textOffset(mediaTimeMs: Int) -> Int {
        let time = max(0, mediaTimeMs)
        let placed = placedSegments
        let insideOne = placed.contains { $0.startMs <= time && time < $0.endMs }
        if !insideOne,
           let previous = placed.last(where: { $0.endMs <= time }),
           let next = placed.first(where: { $0.startMs > time }),
           let gap = Gap(previous: previous, next: next) {
            return gap.textOffset(mediaTimeMs: time)
        }
        return PreparedNarrationFallback.textOffset(mediaTimeMs: time, timeline: timeline)
    }

    /// How far before the asked-for time the player's navigation seek may land (`AVPlayer.seek` tolerance in
    /// `SessionKitAudio`'s media player, 0.25 s).
    static let seekToleranceMs = 250

    /// The segments with a text place, in recording order.
    private var placedSegments: [MediaTimelineSegment] {
        timeline.segments
            .filter { $0.startChar != nil && $0.endChar != nil }
            .sorted { $0.startMs < $1.startMs }
    }

    /// Text the map left out between two placed segments, and the stretch of the recording that speaks it.
    /// The two directions round so that a text place's time maps back to that place or just after it (never
    /// before), so a seek to a sentence's start lands in that sentence.
    private struct Gap {
        let startChar: Int
        let chars: Int
        let startMs: Int
        let ms: Int

        init?(previous: MediaTimelineSegment, next: MediaTimelineSegment) {
            guard let endChar = previous.endChar, let nextStart = next.startChar,
                  nextStart > endChar, next.startMs > previous.endMs else { return nil }
            startChar = endChar
            chars = nextStart - endChar
            startMs = previous.endMs
            ms = next.startMs - previous.endMs
        }

        func mediaTimeMs(textOffset: Int) -> Int {
            let into = max(0, min(textOffset - startChar, chars - 1))
            // Rounded up: the time is at or after the place's share of the stretch. At least `seekToleranceMs` in, so a
            // seek that lands early still lands in the stretch and not in the placed sentence before it; the stretch
            // starts with the pause after that sentence, so little or nothing of the left-out text is skipped.
            let share = (into * ms + chars - 1) / chars
            return startMs + min(max(share, PublisherAudioPlayback.seekToleranceMs), ms - 1)
        }

        func textOffset(mediaTimeMs: Int) -> Int {
            // Read a little ahead: a navigation seek may land up to `seekToleranceMs` before the time asked for, and a
            // jump to a left-out sentence's start must still read back as that sentence, never the one before. Inside
            // the stretch the recording is speaking left-out text or the pause before it, so reading ahead lights a
            // left-out sentence at most a quarter second early; it never reaches the next placed sentence.
            let into = max(0, min(mediaTimeMs - startMs + PublisherAudioPlayback.seekToleranceMs, ms - 1))
            // Rounded down: at or after the inverse of the rounding up above, so a place's own time maps back to it.
            return startChar + min(into * chars / ms, chars - 1)
        }
    }

    /// A stored article session as it plays when the recording does: at the time the map gives for
    /// its text offset. Nil when the recording doesn't reach that place (a partly mapped article
    /// read past the end of what the recording covers), so the article keeps its on-device voice.
    public func playingSession(from stored: Session) -> Session? {
        guard stored.currentTargetType == .itemTextTTS,
              stored.phase == .itemPlayback,
              let mediaTimeMs = mediaTimeMs(textOffset: stored.position.charOffset) else {
            return nil
        }
        var playing = stored
        playing.currentTargetType = .transcriptBackedMedia
        playing.currentTargetId = recording.audioURL
        playing.position = Position(charOffset: stored.position.charOffset, mediaTimeMs: mediaTimeMs, chapterId: nil)
        return playing
    }
}
