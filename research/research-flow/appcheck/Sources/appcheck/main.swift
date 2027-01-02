// appcheck: what Spoken Margins itself does with a research reply, run on a host (#5872).
//
//   appcheck prompt "<topic>" <newToIt|basics|deepEnd> <allAtOnce|longWeekend|longDay>   the Crash course prompt
//   appcheck import <pages dir>      every <name>.page.json (read_page.mjs) through the app's import: writes <name>.app.txt
//   appcheck arrive <reply.txt> <pages dir>   the pasted reply, its stops and the trail, as JSON
//   appcheck packet <file.spokenmargins>...   the app's packet reader on each file
//   appcheck open <folder> <library dir>   a prototype: the app opens and takes in what the AI left in the folder (FolderLanding.swift)
//   appcheck play <library dir> <link> <pages dir>   the listener presses Play on one waiting page; its text comes from the saved pages
//   appcheck delete <library dir> <link>   the listener deletes one item
//   appcheck library <library dir>   the collections, items and Margins the library holds
//
// Everything that decides something is SessionKit's own code; this file only hands it its inputs and prints.
import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing

struct Page: Decodable {
    struct Source: Decodable { var url: String; var title: String; var author: String?; var publishedAt: String? }
    var requestedURL: String
    var text: String
    var source: Source
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("appcheck: \(message)\n".utf8))
    exit(2)
}

func printJSON(_ value: Any) {
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    print(String(data: data, encoding: .utf8)!)
}

/// The app's import of one captured page (`AppOwnedReadablePageExtractor.handoff`, then `SessionEngine`).
func importPage(_ page: Page, engine: SessionEngine) throws -> Item {
    let handoff = BrowserTextHandoff(
        captureMode: .readablePage,
        source: BrowserTextSource(url: page.source.url, title: page.source.title, author: page.source.author, publishedAt: page.source.publishedAt),
        text: page.text, contentFormat: .markdown,
        requestedContinuation: BrowserTextContinuation(startSession: false, preferredPlaybackOwner: "app"))
    return try engine.importBrowserTextInBackground(BrowserTextHandoffSanitizer.sanitized(handoff))
}

func makeEngine() throws -> (SessionEngine, InMemorySessionRepository) {
    let store = InMemorySessionRepository()
    // The app's own full profile, as the host tests read it.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../Contracts/fixtures/capabilities").standardized
    let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent == "phone-tablet-online.json" }
    guard let file = files.sorted(by: { $0.path < $1.path }).first else { fail("no capability profile in \(root.path)") }
    let profile = try JSONDecoder().decode(RuntimeCapabilityProfile.self, from: Data(contentsOf: file))
    return (SessionEngine(profile: profile, repository: store), store)
}

func pages(in directory: String) throws -> [(name: String, page: Page)] {
    try FileManager.default.contentsOfDirectory(atPath: directory).filter { $0.hasSuffix(".page.json") }.sorted().map {
        (String($0.dropLast(".page.json".count)), try JSONDecoder().decode(Page.self, from: Data(contentsOf: URL(fileURLWithPath: directory).appending(path: $0))))
    }
}

func minutes(_ text: String) -> Double {
    (Double(text.count) / ListeningTimeEstimator.defaultCharactersPerSecond / 60 * 10).rounded() / 10
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "prompt":
    guard arguments.count == 4, let level = AIBriefJob.Level(rawValue: arguments[2]), let pace = AIBriefJob.Pace(rawValue: arguments[3])
    else { fail("prompt \"<topic>\" <level> <pace>") }
    print(AssistantSetupPrompt.make(job: .crashCourse(topic: arguments[1], level: level, pace: pace, quickFolderName: nil), date: Date()))

case "import":
    guard arguments.count == 2 else { fail("import <pages dir>") }
    var report: [[String: Any]] = []
    for (name, page) in try pages(in: arguments[1]) {
        let (engine, _) = try makeEngine()
        do {
            let item = try importPage(page, engine: engine)
            let text = item.text ?? ""
            try text.write(toFile: "\(arguments[1])/\(name).app.txt", atomically: true, encoding: .utf8)
            report.append(["name": name, "title": item.title, "minutes": minutes(text), "characters": text.count, "url": page.requestedURL])
        } catch { report.append(["name": name, "url": page.requestedURL, "error": "\(error)"]) }
    }
    printJSON(report)

case "arrive":
    guard arguments.count == 3, let reply = try? String(contentsOfFile: arguments[1], encoding: .utf8) else { fail("arrive <reply> <pages dir>") }
    let list: LinkListFile
    switch LinkListText.readPaste(reply) {
    case .linkList(let found): list = found
    case .rejected(let message): printJSON(["refused": message]); exit(1)
    case .notALinkList: printJSON(["refused": "not a link list"]); exit(1)
    }
    let (engine, store) = try makeEngine()
    var items: [String: Item] = [:] // by requested link
    for (_, page) in try pages(in: arguments[2]) {
        if let item = try? importPage(page, engine: engine) { items[page.requestedURL] = item }
    }
    let library = items.map { StopLayerPlan.Candidate(id: $1.id, title: $1.title, urls: [$0]) }
    if let stops = list.stopReply {
        _ = try StopLayerPlan.attachArrival(
            reply: stops, library: library,
            identity: { id in items.values.first { $0.id == id }.map { SharedItemIdentity(itemType: .text, title: $0.title) } },
            text: { StopLayerPlan.itemText(id: $0, store: store) }, store: store, now: Date())
    }
    let ordered = list.entries.map { entry in (entry, library.first { $0.matches(url: entry.url) }.flatMap { c in items.values.first { $0.id == c.id } }) }
    var rows: [SharedMarginRow] = []
    for (_, item) in ordered {
        guard let item else { continue }
        for layer in try store.loadImportedCommentaryLayers(itemId: item.id) {
            rows += try store.loadImportedCommentaryInterjections(layerId: layer.id).map { SharedMarginRow(interjection: $0, layer: layer, itemTitle: item.title) }
        }
    }
    let trail = CollectionStopTrail.make(
        collectionID: "research", entries: ordered.compactMap { $0.1 }.map { .init(itemID: $0.id, isFinished: false) }, rows: rows)
    let quotes = Dictionary(rows.map { ($0.interjection.id, $0.interjection.anchorEvidence.exactText ?? "") }, uniquingKeysWith: { a, _ in a })
    var sources: [[String: Any]] = []
    for (entry, item) in ordered {
        var source: [String: Any] = ["url": entry.url, "listTitle": entry.title ?? "", "why": entry.why ?? ""]
        let asked = list.stopReply?.entries.first { $0.url == entry.url }
        source["asked"] = asked?.stops.count ?? 0
        source["droppedBeforePlacing"] = asked?.dropped.map(\.reason) ?? []
        guard let item, let text = item.text, let placed = trail.sources.first(where: { $0.itemID == item.id }) else {
            source["error"] = "the app has no text for this link"; sources.append(source); continue
        }
        source["title"] = item.title
        source["minutes"] = minutes(text)
        source["characters"] = text.count
        source["notFound"] = placed.unplacedQuotes
        source["stops"] = (placed.stops + placed.ends).sorted { $0.position < $1.position }.map { stop -> [String: Any] in
            ["position": stop.position, "minutesIn": minutes(String(text.prefix(stop.position))), "note": stop.note, "quote": quotes[stop.id] ?? "",
             "heard": stop.heard, "end": stop.isEnd, "card": trail.cardPosition(for: stop) ?? "", "button": trail.nextTitle(for: stop) ?? "",
             "paragraph": String(text.dropFirst(stop.position).prefix { !$0.isNewline })]
        }
        sources.append(source)
    }
    printJSON(["title": list.title ?? "", "by": list.stopReply?.by ?? "", "skipped": list.skipped.map { "\($0.text ?? ""): \($0.reason)" },
               "stopsPlaced": trail.count, "ends": trail.ends.count, "sources": sources])

case "packet":
    for path in arguments.dropFirst() {
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        do {
            let read = try SpokenMarginsPackageArchive.read(from: URL(fileURLWithPath: path), extractingAssetsTo: scratch)
            print("accepted\t\(read.manifest.item.title)\t\(path)")
        } catch { print("refused\t\(error)\t\(path)") }
    }

case "open", "play", "delete", "library":
    guard arguments.count >= 2 else { fail("open <folder> <library dir> | play <library dir> <link> <pages dir> | delete <library dir> <link> | library <library dir>") }
    let home = URL(fileURLWithPath: arguments[0] == "open" ? arguments[2] : arguments[1])
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let store = try SQLiteSessionStore(path: home.appending(path: "library.sqlite").path)
    let landing = FolderLanding(store: store, keep: home)
    switch arguments[0] {
    case "open":
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(try landing.open(URL(fileURLWithPath: arguments[1]))), as: UTF8.self))
    case "play":
        let (title, placed, missing) = try landing.play(link: arguments[2]) { link in
            guard let page = try pages(in: arguments[3]).first(where: { $0.page.requestedURL == link })?.page else { fail("no saved page for \(link)") }
            return try importPage(page, engine: try makeEngine().0).text ?? ""
        }
        print("\(title): \(placed) Margins in place, \(missing) not found")
    case "delete":
        guard var item = try store.listItems(includeDeleted: false).first(where: { $0.sourceURL == arguments[2] }) else { fail("no such item") }
        item.deletedAt = Date()
        try store.saveItem(item)
    default:
        let items = try store.listItems(includeDeleted: false)
        for collection in try store.loadItemCollections() { print("collection \(collection.name): \(collection.itemIDs.count) items") }
        var margins = 0
        for item in items { for layer in try store.loadImportedCommentaryLayers(itemId: item.id) { margins += try store.loadImportedCommentaryInterjections(layerId: layer.id).count } }
        print("\(items.count) items, \(items.filter { $0.text != nil }.count) with their text, \(margins) Margins")
    }

default: fail("prompt | import | arrive | packet | open | play | delete | library")
}
