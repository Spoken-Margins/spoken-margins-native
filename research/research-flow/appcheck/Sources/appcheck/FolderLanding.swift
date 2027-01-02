// A prototype of the delivery the owner prefers (#5872): the listener's AI leaves files in the folder the listener chose, and what
// is in them is in the Library the next time the app opens. Everything that reads or stores is the app's own code (the folder scan,
// the link list and packet readers, stop placing, the real SQLite store); this file is the step the app doesn't have: deciding
// what comes in by itself.
//
// The rules it tries out:
// - Nothing is fetched, queued or played. A listed page arrives as its title, its reason and its Margins, waiting; its text comes
//   when the listener presses Play. So "a publisher's page only on a listener's action" and "nothing queues itself" both still hold.
// - Shows to follow never come in by themselves: a list that has any waits for a tap, whole.
// - A file is taken once, by what it says and not by its name. Something the listener deleted doesn't come back.
// - A file that can't be read yet (still syncing, half written) is left alone and looked at again next time.
// - At most `newItemsPerOpening` new items an opening; the rest wait for the next one or a tap, so a runaway AI can't bury a Library at once.
import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing

struct FolderLanding {
    static let newItemsPerOpening = 60
    static let packetsPerOpening = 40

    struct Report: Encodable {
        var arrived: [String] = [], alreadyHere: [String] = [], waiting: [String] = [], notReadYet: [String] = [], refused: [String] = []
        /// What the app's own scan of the same folder offers today, by file name.
        var todaysScanOffers: [String] = []
    }

    let store: SQLiteSessionStore
    /// Where packets' files are kept, and the digests already taken.
    let keep: URL
    private var ledgerFile: URL { keep.appending(path: "taken.json") }

    func open(_ folder: URL, now: Date = Date()) throws -> Report {
        var report = Report()
        var taken = (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: ledgerFile))) ?? []
        let scan = QuickAccessFolderScanner.scan(folder)
        report.todaysScanOffers = scan.allFiles.map(\.relativePath)
        var room = Self.newItemsPerOpening

        // Lists first, oldest first, so a later round goes on top of an earlier one.
        let lists = scan.allFiles.filter { $0.relativePath.lowercased().hasSuffix(".json") }.reversed()
        for file in lists {
            let name = file.relativePath
            guard let data = try? Data(contentsOf: folder.appending(path: name)) else { report.notReadYet.append(name); continue }
            switch LinkListFile.recognize(data) {
            case .notALinkList: report.notReadYet.append(name)
            case .rejected(let why): report.refused.append("\(name): \(why)")
            case .linkList(let list):
                let plan = LinkListArrivalPlan.make(list: list, isOffline: false, now: now)
                // The plan's key is the title and links; a new round of stops on the same links is new too.
                let key = plan.key + (list.stopReply.map { reply in "#" + reply.entries.map { StopLayerPlan.digest(itemId: $0.url ?? "", reply: reply, entry: $0) }.joined() } ?? "")
                guard !taken.contains(key) else { report.alreadyHere.append(name); continue }
                guard !list.entries.contains(where: \.follow) else { report.waiting.append("\(name): it has shows to follow"); continue }
                let library = try store.listItems(includeDeleted: true)
                let candidates = library.map { StopLayerPlan.Candidate(id: $0.id, title: $0.title, urls: [$0.externalReference, $0.sourceURL].compactMap { $0 }) }
                var ids: [String] = [], made: [Item] = []
                for entry in plan.links {
                    if let known = candidates.first(where: { $0.matches(url: entry.url) }) { ids.append(known.id); continue }
                    let item = Item(
                        id: "item-" + UUID().uuidString.lowercased(), title: entry.title ?? entry.url, mediaType: "article", text: nil,
                        externalReference: entry.url, status: "ready", externalReferenceType: "url", sourceURL: entry.url, createdAt: now)
                    ids.append(item.id); made.append(item)
                }
                guard made.count <= room else { report.waiting.append("\(name): \(made.count) new items at once"); continue }
                room -= made.count
                for item in made { try store.saveItem(item) }
                if let title = plan.title {
                    try store.saveItemCollection(ItemCollection(id: plan.key, name: title, itemIDs: ids, createdAt: now))
                    try store.saveCollectionEntryWhys(CollectionEntryWhys(
                        id: plan.key, by: plan.by, whys: Dictionary(plan.links.compactMap { e in e.why.map { (e.url, $0) } }, uniquingKeysWith: { a, _ in a }), updatedAt: now))
                }
                var stops = 0
                if let reply = list.stopReply {
                    let live = try store.listItems(includeDeleted: false)
                    stops = try StopLayerPlan.attachArrival(
                        reply: reply, library: live.map { .init(id: $0.id, title: $0.title, urls: [$0.externalReference, $0.sourceURL].compactMap { $0 }) },
                        identity: { StopLayerPlan.identity(id: $0, store: store) }, text: { StopLayerPlan.itemText(id: $0, store: store) },
                        store: store, now: now).reduce(0) { $0 + $1.count }
                }
                taken.insert(key)
                report.arrived.append("\(plan.title ?? name): \(made.count) new items, \(ids.count - made.count) already in the Library, \(stops) Margins waiting for their text")
            }
        }

        // Packets, which today's scan passes over. By name, so "1-…", "2-…" keep the AI's order.
        let packets = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension.lowercased() == "spokenmargins" }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for (index, url) in packets.enumerated() {
            let name = url.lastPathComponent
            guard index < Self.packetsPerOpening else { report.waiting.append(name); continue }
            let place = keep.appending(path: "packets/\(UUID().uuidString)")
            var used = false
            defer { if !used { try? FileManager.default.removeItem(at: place) } }
            let packet: VerifiedSpokenMarginsPackage
            do { packet = try SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: place) }
            catch SpokenMarginsPackageArchiveError.malformedArchive { report.notReadYet.append(name); continue }
            catch { report.refused.append("\(name): \(error)"); continue }
            guard let digest = packet.manifest.contentDigest, !taken.contains(digest) else { report.alreadyHere.append(name); continue }
            let about = packet.manifest.item
            let items = try store.listItems(includeDeleted: true)
            var item = SharedPacketItemMatcher.matchingItemId(for: about, among: items).flatMap { id in items.first { $0.id == id } }
            if item == nil {
                guard room > 0 else { report.waiting.append(name); continue }
                room -= 1
                let address = about.enclosureURL ?? about.canonicalURL
                var made = Item(
                    id: "item-" + UUID().uuidString.lowercased(), title: about.title, mediaType: about.itemType == .podcast ? "podcast" : "article", text: nil,
                    externalReference: address, status: "ready", externalReferenceType: "url",
                    media: about.itemType == .podcast ? address.map { ItemMedia(sourceType: .remoteStream, url: $0, durationMs: about.durationMs) } : nil,
                    sourceURL: about.canonicalURL, createdAt: now)
                made.episodeGUID = about.episodeGUID
                made.showTitle = about.showTitle
                try store.saveItem(made)
                item = made
            }
            guard let item else { continue }
            let outcome = try SpokenMarginsPackageImporter.importPackage(
                packet, itemId: item.id, localItem: SharedPacketItemMatcher.localIdentity(for: item, ownedAudiobookDigest: nil), itemText: item.text,
                importedAt: now, repository: store)
            taken.insert(digest)
            switch outcome {
            case .imported(_, let margins): used = true; report.arrived.append("\(about.title): a packet, \(margins.count) Margins")
            case .duplicate: report.alreadyHere.append(name)
            }
        }
        try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
        try JSONEncoder().encode(taken).write(to: ledgerFile, options: .atomic)
        return report
    }

    /// The listener presses Play on one waiting page: only now does its text come, and its Margins find their places in it.
    func play(link: String, text: (String) throws -> String) throws -> (title: String, placed: Int, missing: Int) {
        let wanted = StopLayerPlan.Candidate(id: "", title: "", urls: [link])
        guard var item = try store.listItems(includeDeleted: false).first(where: { ($0.sourceURL ?? $0.externalReference).map(wanted.matches) ?? false })
        else { fail("no such item: \(link)") }
        if item.text == nil { item.text = try text(link); try store.saveItem(item) }
        guard let read = StopLayerPlan.itemText(id: item.id, store: store) else { fail("no text for \(link)") }
        try StopLayerPlan.placePending(itemId: item.id, item: read, store: store)
        let margins = try store.loadImportedCommentaryLayers(itemId: item.id).flatMap { try store.loadImportedCommentaryInterjections(layerId: $0.id) }
        let placed = margins.filter { StopLayerPlan.placement($0.resolution).isPlaced }.count
        return (item.title, placed, margins.count - placed)
    }
}
