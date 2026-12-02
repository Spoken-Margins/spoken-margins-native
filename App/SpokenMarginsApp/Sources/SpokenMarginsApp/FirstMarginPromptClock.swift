import SessionKit

/// #5602: whether the playing item has reached the first-Margin prompt's moment (`FirstMarginPromptMoment`). It is read
/// on playback ticks, but only while the prompt is otherwise due (a listener with no Margin who hasn't seen it), and
/// it keeps each item's first paragraph break, so the text is scanned once per item. Once an item reaches its moment it
/// stays reached, so seeking back doesn't take the prompt away.
@MainActor
enum FirstMarginPromptClock {
    private static var cachedBreak: (itemId: String, characterCount: Int, offset: Int?)?
    private static var reachedItemId: String?

    static func reached(_ model: Gate1AppModel) -> Bool {
        guard let itemId = model.snapshot.itemId, model.selectedItem.id == itemId else { return false }
        if reachedItemId == itemId { return true }
        let item = model.selectedItem
        let position: FirstMarginPromptMoment.Position
        if model.isMediaPlaybackSnapshot {
            let chapters = item.mediaChapters.isEmpty ? item.listeningMapScenes : item.mediaChapters
            position = .media(positionMs: model.snapshot.currentMediaTimeMs, chapterStartsMs: chapters.map(\.startMs))
        } else {
            position = .text(start: model.snapshot.currentTextStart, firstBreak: firstBreak(itemId: itemId, text: item.text))
        }
        guard FirstMarginPromptMoment.isDue(position, isFinished: model.snapshot.phase == .finished) else { return false }
        reachedItemId = itemId
        return true
    }

    private static func firstBreak(itemId: String, text: String) -> Int? {
        let count = text.utf16.count
        if let cachedBreak, cachedBreak.itemId == itemId, cachedBreak.characterCount == count { return cachedBreak.offset }
        let offset = FirstMarginPromptMoment.firstParagraphBreak(in: text)
        cachedBreak = (itemId, count, offset)
        return offset
    }
}
