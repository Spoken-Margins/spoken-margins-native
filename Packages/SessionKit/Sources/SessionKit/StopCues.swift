import Foundation

/// What a stop does when the listener reaches it, and how its row says where it is (owner, 2026-12-18).
///
/// A stop is stored as a silent written Margin (#5475): going to one (Skim, a row, the stop trail) lands there with no
/// voice. Before this, reaching one while the item played did nothing at all: stops were never prompts, so no tone and no
/// reading, and the Autoplay menu read only the layers that can play, so a stop set's Autoplay snapped back to Off after
/// every tap. Now a stop reached in play is offered like a friend's written Margin: Autoplay on reads it aloud there, off
/// sounds the tone with its card. The stored stop is not changed (it stays silent for go-to), so nothing is written to the
/// database and the last shipped build reads it as before.
public enum StopCues {
    /// Whether `layer` follows the Autoplay menu: a friend's layer that can play, or a live stop layer with a placed stop.
    /// The menu's value and what choosing it writes both go by this, so a choice made on a stop set reads back as made.
    /// A quote link's kept notes never follow it: they are never read aloud (#6376, #6505).
    public static func followsAutoplay(_ layer: ImportedCommentaryLayer, records: [ImportedCommentaryInterjection]) -> Bool {
        if QuoteLinkNotes.isLinkNoteLayer(layer) { return false }
        if layer.isStopLayer { return SharedMarginPrompts.isLayerPlaceEligible(layer, records: records) }
        return SharedMarginPrompts.isLayerPlaybackEligible(layer, records: records)
    }

    /// Whether the menu reads on: every layer that follows it auto-plays (`.guided`). False with no such layer.
    public static func autoplayIsOn(
        layers: [ImportedCommentaryLayer], recordsByLayerID: [String: [ImportedCommentaryInterjection]]
    ) -> Bool {
        let following = layers.filter { followsAutoplay($0, records: recordsByLayerID[$0.id] ?? []) }
        // A stop set nobody has chosen for yet (`revealMode` nil) takes the item's choice instead of voting Off: a set
        // added next to a friend's layer set to auto-play must not turn the menu Off (audit on e379294).
        let chosen = following.filter { !($0.isStopLayer && $0.revealMode == nil) }
        guard !chosen.isEmpty else { return false }
        return chosen.allSatisfy { $0.revealMode == .guided }
    }

    /// The open item's stops as prompts the playhead can cross: each placed stop of a live stop layer, in a copy the
    /// phone's voice reads (the listener's read-aloud choice set to on, in memory only). `excluding` is a stop the listener
    /// has just gone to: its own card is up, so reaching it again in the same move offers nothing.
    ///
    /// A stop set with no choice of its own acts on the item's (`autoplayIsOn`), in the prompt's copy of the layer only.
    /// A quote link's kept notes are no prompts: they are never read aloud and sound no tone; reaching one shows the
    /// silent-stop card instead (`QuoteLinkNotes.crossed`, #6505).
    public static func crossingPrompts(
        layers: [ImportedCommentaryLayer], recordsByLayerID: [String: [ImportedCommentaryInterjection]],
        durationMs: Int?, excluding: String? = nil
    ) -> [ImportedCommentaryPrompt] {
        let itemAutoplays = autoplayIsOn(layers: layers, recordsByLayerID: recordsByLayerID)
        return layers.filter { $0.isStopLayer && !QuoteLinkNotes.isLinkNoteLayer($0) }.flatMap { stored -> [ImportedCommentaryPrompt] in
            var layer = stored
            if layer.revealMode == nil, itemAutoplays { layer.revealMode = .guided }
            let records = recordsByLayerID[layer.id] ?? []
            guard SharedMarginPrompts.isLayerPlaceEligible(layer, records: records) else { return [] }
            let placed = records
                // A stop with no place in this copy (`.afterOthers`) is never reached, so it is never offered.
                .filter { record in
                    let plan = SharedMarginPrompts.plan(record, in: layer, durationMs: durationMs)
                    return plan != .notPlayable && plan != .afterOthers && record.id != excluding
                }
                .map(audible)
                .sorted {
                    SharedMarginPrompts.position($0, in: layer, durationMs: durationMs)
                        < SharedMarginPrompts.position($1, in: layer, durationMs: durationMs)
                }
            return placed.enumerated().map { offset, record in
                ImportedCommentaryPrompt(layer: layer, interjection: record, index: offset + 1, count: placed.count, durationMs: durationMs)
            }
        }
    }

    /// A stop as the voice reads it. Only the listener's read-aloud choice changes, and only in this copy.
    public static func audible(_ stop: ImportedCommentaryInterjection) -> ImportedCommentaryInterjection {
        var copy = stop
        copy.listenerReadAloud = true
        return copy
    }

    /// The reveal mode a crossed prompt acts on. A stop follows its layer whatever the Autoplay menu says about heard
    /// Margins: a stop is stored as heard from the moment it is made (so it is never "new" anywhere), which would turn
    /// "Unheard Margins" into a tone for every stop. A friend's Margin keeps `MarginsAutoplaySetting.revealMode`.
    public static func revealMode(for prompt: ImportedCommentaryPrompt, includesHeard: Bool) -> ImportedCommentaryRevealMode? {
        if prompt.layer.isStopLayer { return prompt.layer.revealMode }
        return MarginsAutoplaySetting.revealMode(
            prompt.layer.revealMode, heard: !prompt.interjection.isNewToListener, includesHeard: includesHeard)
    }

    /// Where a Margin placed in text sits, for its row: "12%", led by its chapter when the item has chapters
    /// ("Pricing · 12%"). Nil without a place or a length, so the row keeps its other words.
    public static func textPlace(startChar: Int?, textLength: Int?, chapters: [Chapter] = []) -> String? {
        guard let startChar, startChar >= 0, let textLength, textLength > 0 else { return nil }
        let percent = min(100, max(0, Int((Double(startChar) * 100 / Double(textLength)).rounded(.down))))
        let chapter = TimelineRailSortKey.placedInText(chapters).sorted { $0.startChar < $1.startChar }.last { $0.startChar <= startChar }
        let title = chapter?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? "\(percent)%" : "\(title) · \(percent)%"
    }
}
