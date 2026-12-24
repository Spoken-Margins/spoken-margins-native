import Foundation
import SessionKit
import SessionKitPersistence

/// Listening Maps and what the Timeline draws from the item itself: chapters, scenes, pictures and links, the words of
/// a recording, and Skim's plan. Text places cross the bridge as UTF-16 offsets; the store counts Characters.
enum MapHandlers {
    struct ChapterRow: Encodable, Equatable {
        let id: String
        let title: String
        var summary: String? = nil
        var startMs: Int? = nil
        var charStart: Int? = nil
        /// A scene of a model's or the app's map, not a chapter the publisher or author wrote.
        var scene = false
    }

    struct ElementRow: Encodable {
        let id: String, kind: String, charStart: Int, label: String
        let altText: String?, url: String?, host: String?, rows: [[String]]?
    }

    struct Outline: Encodable {
        let overview: String?
        let chapters: [ChapterRow]
        let elements: [ElementRow]
        /// Whether "Build a map" has text to work from and nothing to overwrite.
        let canBuild: Bool
        /// Whether a map can be pasted: the parser places chapters by the item's own text.
        let canPaste: Bool
    }

    struct SkimPlanRow: Encodable { let summary: String; let title: String?; let destinationMs: Int?; let destinationChar: Int? }

    struct ItemID: Codable { let itemId: String }
    struct Paste: Decodable { let itemId: String; let response: String }
    struct PromptReply: Encodable { let prompt: String }
    struct Repair: Decodable { let itemId: String; let response: String; let error: String }
    struct Skim: Decodable { let itemId: String; let backward: Bool; let positionMs: Int?; let charStart: Int? }
    struct SkimReply: Encodable { let plan: SkimPlanRow? }

    static let table: [String: CoreHandler] = [
        "map.outline": method { (input: ItemID) in try outline(itemId: input.itemId, store: CoreContext.current().store) },
        "map.chapters": method { (input: ItemID) in try chapters(itemId: input.itemId, store: CoreContext.current().store) },
        "map.build": method { (input: ItemID) in
            let store = try CoreContext.current().store
            try build(itemId: input.itemId, store: store)
            return try outline(itemId: input.itemId, store: store)
        },
        "map.paste": method { (input: Paste) in
            let store = try CoreContext.current().store
            try paste(itemId: input.itemId, response: input.response, store: store)
            return try outline(itemId: input.itemId, store: store)
        },
        "map.prompt": method { (input: ItemID) in
            PromptReply(prompt: ProviderPrompts.listeningMap(sourceText: try sourceText(input.itemId, CoreContext.current().store)))
        },
        "map.repairPrompt": method { (input: Repair) in
            let text = try sourceText(input.itemId, CoreContext.current().store)
            return PromptReply(prompt: ProviderPrompts.listeningMapRepair(sourceText: text, invalidResponse: input.response, error: input.error))
        },
        "map.skim": method { (input: Skim) in
            SkimReply(plan: try skim(
                itemId: input.itemId, backward: input.backward, positionMs: input.positionMs, charStart: input.charStart,
                store: CoreContext.current().store))
        },
    ]

    // MARK: Reading

    static func outline(itemId: String, store: SQLiteSessionStore) throws -> Outline {
        let item = try store.loadItem(id: itemId)
        let text = item.text ?? ""
        let recording = isRecording(item)
        let map = try legacyMap(itemId: itemId, store: store)
        let hasWords = recording ? try store.loadTranscriptTimeline(itemId: itemId)?.timeline.segments.isEmpty == false : false
        return Outline(
            overview: map?.overview.isEmpty == false ? map?.overview : nil,
            chapters: try chapters(itemId: itemId, store: store),
            elements: recording ? [] : try elements(itemId: itemId, text: text, store: store),
            canBuild: map == nil && (!text.isEmpty || hasWords),
            canPaste: !text.isEmpty)
    }

    /// Every chapter and scene of an item in listening order. `LibraryRepository.chapters` reads this too.
    static func chapters(itemId: String, store: SQLiteSessionStore) throws -> [ChapterRow] {
        let item = try store.loadItem(id: itemId)
        return isRecording(item) ? try recordingChapters(item: item, store: store) : try textChapters(item: item, store: store)
    }

    /// The split Kotlin's `LibraryItem.kind` makes: text and PDFs are read, everything else is a recording.
    static func isRecording(_ item: Item) -> Bool { item.mediaType != "text" && item.mediaType != "pdf" }

    private static func legacyMap(itemId: String, store: SQLiteSessionStore) throws -> ListeningMap? {
        try store.loadListeningMap(itemId: itemId) ?? (try? store.loadCanonicalSource(itemId: itemId))?.derivedListeningMap()
    }

    private static func textChapters(item: Item, store: SQLiteSessionStore) throws -> [ChapterRow] {
        let units = UTF16Offsets(item.text ?? "")
        let map = try legacyMap(itemId: item.id, store: store)
        var rows = TimelineRailSortKey.placedInText(map?.chapters ?? []).map {
            ChapterRow(id: $0.id, title: $0.title, charStart: units.offset($0.startChar))
        }
        if let proposal = SceneStarts.textProposal(in: try store.loadPortableListeningMapProposals(itemId: item.id)) {
            let starts = SceneStarts(textScenes: proposal.scenes)
            let taken = Set(rows.map(\.id))
            for (scene, start) in zip(starts.scenes, starts.sceneStarts) where !taken.contains(scene.id) {
                guard let start else { continue }
                rows.append(ChapterRow(
                    id: scene.id, title: title(of: scene), summary: summary(of: scene), charStart: units.offset(start), scene: true))
            }
        }
        return rows.sorted { ($0.charStart ?? 0, $0.id) < ($1.charStart ?? 0, $1.id) }
    }

    private static func recordingChapters(item: Item, store: SQLiteSessionStore) throws -> [ChapterRow] {
        let published = try store.loadTranscriptTimelineChapters(itemId: item.id)
        var rows = published.map { ChapterRow(id: $0.id, title: $0.title, summary: $0.description, startMs: $0.startMs) }
        let placed = try placedScenes(itemId: item.id, store: store)
        let follows = placed.proposal.map {
            ChapterFollowingMap.staysOnDevice(proposal: $0, projection: placed.projection, publisherChapters: published)
        } ?? false
        if !follows {
            let taken = Set(rows.map(\.id))
            rows += SceneStarts(scenes: placed.proposal?.scenes ?? [], projection: placed.projection).chapters
                .filter { !taken.contains($0.id) }
                .map { ChapterRow(id: $0.id, title: $0.title, summary: $0.description, startMs: $0.startMs, scene: true) }
        }
        // A publisher's chapters saved only as a percent copy still have a place when the length is known.
        if rows.isEmpty, let duration = item.media?.durationMs, duration > 0 {
            rows = (try legacyMap(itemId: item.id, store: store)?.chapters ?? []).map {
                ChapterRow(id: $0.id, title: $0.title, startMs: duration / 100 * $0.percent)
            }
        }
        return rows.sorted { ($0.startMs ?? 0, $0.id) < ($1.startMs ?? 0, $1.id) }
    }

    private static func placedScenes(
        itemId: String, store: SQLiteSessionStore
    ) throws -> (proposal: PortableListeningMapProposalArtifact?, projection: ResolvedListeningMapProjection?) {
        let projection = try store.loadResolvedListeningMapProjection(itemId: itemId)
        let proposal = SharedListeningMapPlacement.proposal(
            for: projection,
            committed: try store.loadPortableListeningMapProposals(itemId: itemId),
            layers: try store.loadImportedCommentaryLayers(itemId: itemId))
        return (proposal, projection)
    }

    private static func title(of scene: PortableListeningMapScene) -> String {
        let title = scene.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? "Scene \(scene.order + 1)" : title
    }

    private static func summary(of scene: PortableListeningMapScene) -> String? {
        let text = scene.summaryText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return scene.eligibility == .eligible && !text.isEmpty ? text : nil
    }

    private static func elements(itemId: String, text: String, store: SQLiteSessionStore) throws -> [ElementRow] {
        let units = UTF16Offsets(text)
        // Captions, tables, footnotes and references of a document that kept its structure, as iPhone's Timeline lists them.
        let kept: Set<StructuredDocument.Role> = [.caption, .table, .footnote, .reference, .figureText]
        let structure = TimelineSourceContent(text: text, document: try store.loadStructuredDocument(itemId: itemId)).entries
            .filter { kept.contains($0.role) }
            .map {
                ElementRow(id: $0.id, kind: $0.role.rawValue, charStart: units.offset($0.start),
                           label: TimelineTextPresentation.excerpt($0.text, characterLimit: TimelineTextPresentation.supportingCharacterLimit),
                           altText: nil, url: nil, host: nil, rows: nil)
            }
        let imported = (try store.loadSourceElements(itemId: itemId)?.elements(for: text) ?? [])
            .filter { $0.start >= 0 && $0.start <= units.characterCount }
            .map {
                ElementRow(
                    id: $0.id, kind: $0.kind.rawValue, charStart: units.offset($0.start), label: $0.label, altText: $0.altText,
                    url: $0.url.isEmpty ? nil : $0.url, host: $0.timelineLinkHost, rows: $0.rows)
            }
        return (structure + imported).sorted { ($0.charStart, $0.id) < ($1.charStart, $1.id) }
    }

    // MARK: Making a map

    /// The app's own rule-based chapters, as iPhone's Prepare Listening Map makes them first. A map already there stays.
    static func build(itemId: String, store: SQLiteSessionStore) throws {
        _ = try engine(store).listeningMapGenerationPersister(itemId: itemId).generate(itemId: itemId)
    }

    /// The engine only as the maker of its two map persisters, which hold the store and nothing else of it.
    private static func engine(_ store: SQLiteSessionStore) -> SessionEngine {
        SessionEngine(profile: RuntimeCapabilityProfile(
            id: "android-map", displayName: "Android Listening Map",
            capabilities: ["ai": ["generate_listening_map"], "sync": ["canonical_persistence"]]), repository: store)
    }

    static func paste(itemId: String, response: String, store: SQLiteSessionStore) throws {
        let item = try store.loadItem(id: itemId)
        do {
            let map = try ManualListeningMapParser.parse(response, item: item)
            _ = try engine(store).listeningMapPersister().persist(map)
        } catch let error as ManualListeningMapError {
            // The parser's own description is what the repair prompt shows the model, so it crosses unchanged.
            throw CoreFailure("bad_map", error.description)
        }
    }

    private static func sourceText(_ itemId: String, _ store: SQLiteSessionStore) throws -> String {
        let text = try store.loadItem(id: itemId).text ?? ""
        guard !text.isEmpty else { throw CoreFailure("no_text", "This item has no text to map.") }
        return text
    }

    // MARK: Skim

    static func skim(itemId: String, backward: Bool, positionMs: Int?, charStart: Int?, store: SQLiteSessionStore) throws -> SkimPlanRow? {
        let item = try store.loadItem(id: itemId)
        let direction: SkimDirection = backward ? .backward : .forward
        if isRecording(item) {
            let placed = try placedScenes(itemId: itemId, store: store)
            let starts = SceneStarts(scenes: placed.proposal?.scenes ?? [], projection: placed.projection)
            guard let positionMs,
                  let plan = starts.skimPlan(direction: direction, at: positionMs, durationMs: item.media?.durationMs),
                  let summary = plan.summaryScene.summaryText
            else { return nil }
            return SkimPlanRow(summary: summary, title: title(of: plan.summaryScene),
                               destinationMs: plan.destinationMediaTimeMs, destinationChar: nil)
        }
        let units = UTF16Offsets(item.text ?? "")
        guard let charStart,
              let proposal = SceneStarts.textProposal(in: try store.loadPortableListeningMapProposals(itemId: itemId)),
              let plan = SceneStarts(textScenes: proposal.scenes).textSkimPlan(direction: direction, at: units.characterOffset(charStart)),
              let summary = plan.summaryScene.summaryText
        else { return nil }
        // Past the last scene there is nowhere to go: the summary plays and the reader stays.
        let destination = plan.destinationSceneId == nil ? nil : units.offset(plan.destinationMediaTimeMs)
        return SkimPlanRow(summary: summary, title: title(of: plan.summaryScene), destinationMs: nil, destinationChar: destination)
    }
}

/// Converts between Swift's Character offsets and Kotlin's UTF-16 ones for one text.
struct UTF16Offsets {
    /// `units[i]` is the UTF-16 offset of Character `i`; the last entry is the whole length.
    private let units: [Int]

    init(_ text: String) {
        var units = [0]
        var total = 0
        for character in text {
            total += character.utf16.count
            units.append(total)
        }
        self.units = units
    }

    var characterCount: Int { units.count - 1 }

    func offset(_ character: Int) -> Int { units[min(max(character, 0), units.count - 1)] }

    /// The Character that holds UTF-16 offset `utf16`.
    func characterOffset(_ utf16: Int) -> Int {
        var low = 0
        var high = units.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if units[middle] <= utf16 { low = middle } else { high = middle - 1 }
        }
        return low
    }
}
