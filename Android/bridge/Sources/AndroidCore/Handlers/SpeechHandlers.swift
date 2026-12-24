import Foundation
import SessionKit
import SessionKitSpeechFrontEnd

/// Text into speakable chunks and phonemes. The models run in Kotlin (`core/voices`); what is read, where it is cut and
/// how each word is said are the iPhone app's own rules.
enum SpeechHandlers {
    /// A page of the plan that starts at `charStart`: `limit` chunks after the first `skip` of them.
    struct PlanInput: Decodable {
        let text: String
        let charStart: Int
        let skip: Int
        let limit: Int
        /// The item the text is, so a PDF is read without its tables and running heads.
        let itemId: String?
        /// The stored `FootnoteMode`.
        let footnotes: String?
        /// Notes already heard where they were cited, whose definitions are passed over.
        let heard: [String]?
        /// Only the notes cited where this one is, for "Hear note".
        let note: String?
    }
    struct Chunk: Encodable {
        /// UTF-16 offsets into the text. A footnote read where it is cited covers none of it.
        let charStart: Int
        let charEnd: Int
        let text: String
        /// Silence after this chunk, by the kind of place it was cut.
        let pauseMs: Int
        /// Set on a footnote read where it is cited, and on the tone that stands in for it.
        var note: String? = nil
        /// The tone of "Chime where cited": no words.
        var cue = false
        /// The note has been read to its end once this chunk has played.
        var noteEnds = false
    }
    struct Plan: Encodable {
        let chunks: [Chunk]
        /// The `skip` for the next page, or nil when this one reaches the end.
        let next: Int?
    }

    struct KittenInput: Decodable { let assets: String; let text: String }
    struct KittenOutput: Encodable { let ids: [Int64]; let styleRow: Int }

    struct SupertonicInput: Decodable { let indexer: String; let text: String }
    struct SupertonicOutput: Encodable { let ids: [Int64] }

    struct KokoroInput: Decodable { let voice: String; let kitten: String; let text: String }
    struct KokoroPiece: Encodable {
        /// Boundary token, the phoneme tokens, boundary token.
        let ids: [Int32]
        let pauseMs: Int
    }
    struct KokoroOutput: Encodable { let pieces: [KokoroPiece] }

    struct Chime: Encodable { let samples: [Int16]; let sampleRate: Int; let leadInMs: Int }
    struct Folder: Decodable { let folder: String }
    struct CatalogInput: Decodable { let json: String }
    struct CatalogFile: Encodable { let path: String; let byteCount: Int; let sha256: String; let sources: [String]; let content: String? }
    struct CatalogVoice: Encodable {
        let id: String
        let version: String
        let downloadBytes: Int
        let files: [CatalogFile]
    }
    struct Catalog: Encodable { let voices: [CatalogVoice] }

    struct Samples: Decodable { let samples: [Float]; let sampleRate: Int }
    struct Range16: Encodable { let start: Int; let end: Int }
    struct Loudness: Encodable { let lufs: Double? }

    static let table: [String: CoreHandler] = [
        "speech.plan": method { (input: PlanInput) in try plan(input) },
        "speech.chime": method { (_: Nothing) in
            // The iPhone app's tone; its WAV header is 44 bytes.
            let bytes = [UInt8](FootnoteCue.wavData().dropFirst(44))
            let samples = stride(from: 0, to: bytes.count - 1, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
            return Chime(samples: samples, sampleRate: FootnoteCue.sampleRate, leadInMs: Int(FootnoteCue.leadIn * 1000))
        },
        "speech.kitten": method { (input: KittenInput) in
            let frontEnd = try FrontEnds.shared.kitten(input.assets)
            return KittenOutput(ids: frontEnd.chunkInputIDs(for: input.text),
                                // The row Kitten's own wrapper picks: the text's length in characters, capped.
                                styleRow: min(input.text.unicodeScalars.count, 399))
        },
        "speech.supertonic": method { (input: SupertonicInput) in
            SupertonicOutput(ids: SupertonicText.ids(for: input.text, language: "en", indexer: try FrontEnds.shared.indexer(input.indexer)))
        },
        "speech.kokoro": method { (input: KokoroInput) in
            try kokoro(input)
        },
        // Once, after Kokoro's download: misaki's two dictionaries as the sorted table the front end searches.
        "speech.prepareKokoro": method { (input: Folder) in
            let folder = URL(fileURLWithPath: input.folder)
            let table = try MisakiLexicon.tsv(
                goldJSON: Data(contentsOf: folder.appendingPathComponent(KokoroVoice.lexiconGoldPath)),
                silverJSON: Data(contentsOf: folder.appendingPathComponent(KokoroVoice.lexiconSilverPath)))
            try table.write(to: folder.appendingPathComponent(KokoroVoice.preparedLexiconPath), options: .atomic)
            return Nothing()
        },
        // After a Remove or a fresh download, the dictionaries read from that folder are read again.
        "speech.forget": method { (input: Folder) in
            FrontEnds.shared.forget(input.folder)
            return Nothing()
        },
        "speech.catalog": method { (input: CatalogInput) in
            let catalog = try VoiceModelCatalog.decode(Data(input.json.utf8))
            return Catalog(voices: try catalog.voices.filter { !$0.bundled }.map { entry in
                let files = try entry.files.map { file in
                    // A path from a catalog never leaves the voice's own folder.
                    let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
                    guard !parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) else {
                        throw CoreFailure("speech.badPath", "The voice list names a file outside its folder.")
                    }
                    return CatalogFile(path: file.path, byteCount: file.byteCount, sha256: file.sha256,
                                       sources: file.sources, content: file.content)
                }
                return CatalogVoice(id: entry.id, version: entry.version, downloadBytes: entry.downloadByteCount, files: files)
            })
        },
        // The two below let the Kotlin tests hold its audio handling to SessionKit's.
        "speech.speechRange": method { (input: Samples) in
            let range = SpeechSilenceTrim.speechRange(in: input.samples, sampleRate: input.sampleRate) ?? 0..<input.samples.count
            return Range16(start: range.lowerBound, end: range.upperBound)
        },
        "speech.loudness": method { (input: Samples) in
            Loudness(lufs: LoudnessMeter.integratedLoudness(channels: [input.samples], sampleRate: Double(input.sampleRate)))
        },
    ]

    // MARK: Plan

    /// A text's chunk plan, kept so the pages of one narration don't plan it again.
    private final class Planned: @unchecked Sendable {
        let text: String
        let asides: Bool
        let spoken: NormalizedSpeechText
        let chunks: [NarrationChunkPlanner.SpokenChunk]
        /// UTF-16 offset of each character of `text`, and of its end.
        let utf16: [Int]

        let itemId: String?

        /// `prepared` is set when what is read is less than the whole text.
        init(_ text: String, asides: Bool, itemId: String?, prepared: PreparedSpeechText?) {
            self.text = text
            self.asides = asides
            self.itemId = itemId
            if let prepared {
                // Its offsets come back as offsets into `text`.
                spoken = prepared.assemblyProjection()
            } else {
                let silenced = asides ? NarrationChunkPlanner.silencedCitationRanges(inArticle: text) : []
                spoken = silenced.isEmpty
                    ? SpeechTextNormalizer.normalizeWithSourceOffsets(text)
                    : SpeechTextNormalizer.normalizeWithSourceOffsets(text, silencingSourceRanges: silenced)
            }
            // A PDF's footnotes are not read where cited, on the iPhone either.
            chunks = NarrationChunkPlanner.articlePlan(prepared?.text ?? text, asides: asides && prepared == nil).chunks.map {
                NarrationChunkPlanner.SpokenChunk(startOffset: $0.startOffset, sourceLength: $0.sourceLength, text: $0.text,
                                                  boundary: $0.boundary, articleIndex: $0.index, footnote: $0.footnote)
            }
            var offsets = [0]
            offsets.reserveCapacity(text.utf8.count + 1)
            for character in text { offsets.append(offsets[offsets.count - 1] + character.utf16.count) }
            utf16 = offsets
        }

        /// The character that holds the UTF-16 offset.
        func character(atUTF16 offset: Int) -> Int {
            var low = 0, high = utf16.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if utf16[middle] <= offset { low = middle } else { high = middle - 1 }
            }
            return low
        }
    }

    private final class PlanCache: @unchecked Sendable {
        private let lock = NSLock()
        private var last: Planned?

        /// `fresh` reads the item's document again, as its roles can change under the same text.
        func planned(_ text: String, asides: Bool, itemId: String?, fresh: Bool) -> Planned {
            lock.lock()
            defer { lock.unlock() }
            // Character-by-character equality would call two spellings of an accent the same text.
            if !fresh, let last, last.asides == asides, last.itemId == itemId, last.text.utf8.elementsEqual(text.utf8) { return last }
            let next = Planned(text, asides: asides, itemId: itemId, prepared: itemId.flatMap { listenable($0, text: text) })
            last = next
            return next
        }
    }

    private static let plans = PlanCache()

    /// What to read of a PDF's text, or nil to read all of it: any other item, a Library that isn't open, or a
    /// text that isn't the item's.
    private static func listenable(_ itemId: String, text: String) -> PreparedSpeechText? {
        guard let store = try? CoreContext.current().store,
              let item = try? store.loadItem(id: itemId), item.text?.utf8.elementsEqual(text.utf8) == true,
              let prepared = PreparedSpeechText(item: item, document: try? store.loadStructuredDocument(itemId: itemId)),
              prepared.listenable != nil else { return nil }
        return prepared
    }

    static func plan(_ input: PlanInput) throws -> Plan {
        guard !input.text.isEmpty else { return Plan(chunks: [], next: nil) }
        let mode = FootnoteMode(storedValue: input.footnotes)
        // "Hear note" reads the note in either of the modes that can offer it.
        let planned = plans.planned(input.text, asides: input.note != nil || mode.plansAsides,
                                    itemId: input.itemId, fresh: input.skip == 0)
        let spoken = planned.spoken
        let characters = Array(spoken.text)
        let requested = max(0, min(input.charStart, planned.utf16[planned.utf16.count - 1]))
        let source = planned.character(atUTF16: requested)
        var playhead = spoken.spokenCharacterOffset(atOrAfterSourceOffset: source)
        // Never start inside a word.
        while playhead > 0, playhead < characters.count, !characters[playhead - 1].isWhitespace, !characters[playhead].isWhitespace {
            playhead -= 1
        }

        var chunks = Array(planned.chunks.drop { chunk in
            chunk.sourceLength == 0 ? chunk.startOffset < playhead : chunk.startOffset + chunk.sourceLength <= playhead
        })
        if let first = chunks.first, first.footnote == nil || first.sourceLength > 0, first.startOffset < playhead {
            let end = min(characters.count, first.startOffset + first.sourceLength)
            var rest = first
            rest.startOffset = playhead
            rest.sourceLength = end - playhead
            rest.text = String(characters[playhead..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            chunks[0] = rest
        }
        // A short first piece, so audio starts soon after Play.
        chunks = NarrationChunkPlanner.splittingFirstChunk(of: chunks, spokenText: spoken.text, playheadOffset: playhead)

        let limit = max(1, input.limit)
        let skip = max(0, input.skip)
        func utf16(_ offset: Int) -> Int {
            planned.utf16[min(planned.utf16.count - 1, spoken.sourceOffset(atSpokenCharacterOffset: offset))]
        }
        func shown(_ chunk: NarrationChunkPlanner.SpokenChunk) -> Chunk {
            let start = max(requested, utf16(chunk.startOffset))
            let end = chunk.sourceLength == 0 ? start : max(start, utf16(chunk.startOffset + chunk.sourceLength))
            return Chunk(charStart: start, charEnd: end, text: chunk.text,
                         pauseMs: Int((chunk.boundary.transitionDelay * 1000).rounded()))
        }
        let all: [Chunk]
        if let note = input.note {
            all = asideRuns(planned.chunks).first { run in run.contains { $0.footnote == .aside(note) } }
                .map { asides($0, shown: { chunk in
                    let offset = utf16(chunk.startOffset)
                    return Chunk(charStart: offset, charEnd: offset, text: chunk.text,
                                 pauseMs: Int((chunk.boundary.transitionDelay * 1000).rounded()))
                }) } ?? []
        } else {
            all = arranged(chunks.filter { !$0.text.isEmpty }, mode: mode, heard: Set(input.heard ?? []), shown: shown)
        }
        let page = all.dropFirst(skip).prefix(limit)
        let done = skip + page.count
        return Plan(chunks: Array(page), next: done < all.count ? done : nil)
    }

    private typealias Spoken = NarrationChunkPlanner.SpokenChunk

    private static func label(of chunk: Spoken) -> String? {
        if case .aside(let label)? = chunk.footnote { label } else { nil }
    }

    /// The aside chunks that stand together, which are the notes cited at one place.
    private static func asideRuns(_ chunks: [Spoken]) -> [[Spoken]] {
        chunks.split { label(of: $0) == nil }.map(Array.init)
    }

    private static func asides(_ run: [Spoken], shown: (Spoken) -> Chunk) -> [Chunk] {
        run.indices.map { index in
            var chunk = shown(run[index])
            chunk.note = label(of: run[index])
            chunk.noteEnds = index == run.count - 1 || label(of: run[index + 1]) != chunk.note
            return chunk
        }
    }

    /// What plays, by footnote mode: a heard note's definition is passed over, and in chime mode the notes cited at
    /// one place become one tone.
    private static func arranged(_ chunks: [Spoken], mode: FootnoteMode, heard: Set<String>, shown: (Spoken) -> Chunk) -> [Chunk] {
        var out: [Chunk] = []
        var run: [Spoken] = []
        func flush() {
            defer { run = [] }
            guard !run.isEmpty else { return }
            guard mode == .chime else {
                out += asides(run, shown: shown)
                return
            }
            guard let unheard = run.compactMap(label).first(where: { !heard.contains($0) }) else { return }
            var cue = shown(run[0])
            cue = Chunk(charStart: cue.charStart, charEnd: cue.charStart, text: "", pauseMs: 0)
            cue.note = unheard
            cue.cue = true
            out.append(cue)
        }
        for chunk in chunks {
            if label(of: chunk) != nil {
                run.append(chunk)
                continue
            }
            flush()
            if case .definition(let note)? = chunk.footnote, mode != .atEnd, heard.contains(note) { continue }
            out.append(shown(chunk))
        }
        flush()
        return out
    }

    // MARK: Kokoro

    /// The most tokens Kokoro-82M's context holds, boundaries included.
    static let kokoroContext = 512

    static func kokoro(_ input: KokoroInput) throws -> KokoroOutput {
        let frontEnd = try FrontEnds.shared.kokoro(voice: input.voice, kitten: input.kitten)
        let planner = KokoroBucketPlanner()
        var queue = planner.pieces(for: input.text)
        var pieces: [KokoroPiece] = []
        while !queue.isEmpty {
            let piece = queue.removeFirst()
            guard let built = frontEnd.input(for: piece.text, paddedLength: kokoroContext) else {
                // Nothing to say, or too long for the model: cut it, and never drop speech without saying so.
                guard frontEnd.phonemes(for: piece.text).contains(where: { !$0.isWhitespace && !$0.isPunctuation }) else { continue }
                guard let halves = planner.split(piece) else {
                    throw CoreFailure("speech.unsplittable", "Kokoro can't read this passage.")
                }
                queue.insert(contentsOf: halves, at: 0)
                continue
            }
            let pause: Int = switch piece.seamAfter {
            case .sentence: 120
            case .clause: 50
            case .word: 0
            }
            pieces.append(KokoroPiece(ids: Array(built.inputIds.prefix(built.tokenCount)), pauseMs: pause))
        }
        return KokoroOutput(pieces: pieces)
    }
}

/// The front ends read several megabytes of dictionaries, so each is opened once.
private final class FrontEnds: @unchecked Sendable {
    static let shared = FrontEnds()
    private let lock = NSLock()
    private var kittens: [String: KittenFrontEnd] = [:]
    private var kokoros: [String: KokoroFrontEnd] = [:]
    private var indexers: [String: [Int64]] = [:]

    func kitten(_ assets: String) throws -> KittenFrontEnd {
        lock.lock()
        defer { lock.unlock() }
        return try openKitten(assets)
    }

    private func openKitten(_ assets: String) throws -> KittenFrontEnd {
        if let open = kittens[assets] { return open }
        let folder = URL(fileURLWithPath: assets)
        let open = try KittenFrontEnd(lexiconURL: folder.appendingPathComponent("lexicon.tsv"),
                                      g2pWeightsURL: folder.appendingPathComponent("g2p_weights.bin"),
                                      g2pManifestURL: folder.appendingPathComponent("g2p_weights.json"))
        kittens[assets] = open
        return open
    }

    func indexer(_ path: String) throws -> [Int64] {
        lock.lock()
        defer { lock.unlock() }
        if let open = indexers[path] { return open }
        let open = try JSONDecoder().decode([Int64].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        indexers[path] = open
        return open
    }

    /// `voice` is the downloaded Kokoro folder: its `tokenizer.json` and the prepared lexicon.
    func kokoro(voice: String, kitten assets: String) throws -> KokoroFrontEnd {
        lock.lock()
        defer { lock.unlock() }
        if let open = kokoros[voice] { return open }
        struct Tokenizer: Codable {
            struct Model: Codable { let vocab: [String: Int32] }
            let model: Model
        }
        let folder = URL(fileURLWithPath: voice)
        let tokenizer = try JSONDecoder().decode(Tokenizer.self, from: Data(contentsOf: folder.appendingPathComponent("tokenizer.json")))
        let open = try KokoroFrontEnd(
            vocabJSON: JSONEncoder().encode(tokenizer.model),
            lexicon: MisakiLexicon(contentsOf: folder.appendingPathComponent(KokoroVoice.preparedLexiconPath)),
            fallback: openKitten(assets))
        kokoros[voice] = open
        return open
    }

    /// Lets a removed voice's dictionaries go.
    func forget(_ voice: String) {
        lock.lock()
        kokoros[voice] = nil
        lock.unlock()
    }
}
