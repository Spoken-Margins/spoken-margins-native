import Foundation
import SessionKit
import SessionKitPersistence

/// What the club rows and screen show, worked out here so Kotlin only draws (#6948). Ports the iPhone's
/// `ClubPresentation` and `ClubScreen` rules.
enum ClubViews {
    struct FaceView: Encodable {
        let name: String, initial: String, tone: String
        init(_ face: ClubFeed.Face) { name = face.name; initial = face.initial; tone = face.tone.rawValue }
    }

    struct Row: Encodable {
        let clubId: String, name: String, subtitle: String
        let newCount: Int
        let faces: [FaceView]
        let spoken: String
    }

    struct Entry: Encodable {
        /// `id` is the record's own; `key` is the id the Margins screens use ("<session>::<id>", "shared::<layer>::<id>").
        let id: String, key: String, name: String
        let isOwn: Bool, isNew: Bool, isSpoken: Bool, canHideSender: Bool
        let words: String?, audioPath: String?, spokenLength: String?
        let momentLine: String
        let mediaTimeMs: Int?, charStart: Int?
        let layerId: String?, senderName: String?
        let spoken: String
    }

    struct Thread: Encodable { let itemId: String; let title: String; let line: String; let entries: [Entry] }

    struct Banner: Encodable {
        /// "ended", "agree", "joining", "paused", "tooOld", "offline" or "unreachable".
        let kind: String
        let text: String
        let action: String?
    }

    struct Pinned: Encodable {
        /// "postNew", "postYours", "invite", "startNew", "full" or "none".
        let kind: String
        let title: String
        let enabled: Bool
    }

    struct Screen: Encodable {
        let present: Bool
        var name = "", eyebrow = "", peopleLine = ""
        var ended = false, empty = false, muted = false, showsMenu = false, menuInvite = false, menuPost = false
        var faces: [FaceView] = []
        var banner: Banner?
        var threads: [Thread] = []
        var pinned = Pinned(kind: "none", title: "", enabled: false)
        var link: String?
        var inviteMessage = ""
        var emptyTitle = ClubWords.justYou, emptyNote = ClubWords.emptyFootnote
        var leaveTitle = "", leaveMessage = ClubWords.leaveMessage, hideSenderMessage = ""
    }

    static func clock(_ ms: Int) -> String {
        let seconds = max(0, ms) / 1000
        let tail = String(format: "%02d", seconds % 60)
        return seconds >= 3600 ? "\(seconds / 3600):\(String(format: "%02d", seconds / 60 % 60)):\(tail)" : "\(seconds / 60):\(tail)"
    }

    /// The listener's own Margins as the Post rules see them, and the records behind them.
    static func ownMargins(store: SQLiteSessionStore) throws -> ([ClubFeed.OwnMargin], [String: Interjection]) {
        var own: [ClubFeed.OwnMargin] = []
        var records: [String: Interjection] = [:]
        for item in try store.listItemSummaries() {
            for margin in try store.loadInterjections(itemId: item.id) where margin.status == "active" {
                records[margin.id] = margin
                own.append(ClubFeed.OwnMargin(
                    marginId: margin.id, itemId: margin.itemId, createdAt: margin.createdAt,
                    canShare: MarginPlacePresentation.offersShare(margin),
                    sharedDigests: Set((margin.sharedAs ?? []).map(\.packageDigest))))
            }
        }
        return (own, records)
    }

    private struct Friend {
        let layer: ImportedCommentaryLayer
        let margin: ImportedCommentaryInterjection
        var mediaTimeMs: Int? { margin.resolution.localMediaTimeMs ?? margin.anchorEvidence.mediaTimeMs }
        var senderName: String { FriendName.usable(layer.displayLabel) ?? FollowingFriends.unnamedFriendName }
    }

    /// The club's friends' Margins in the Library: its own layers, minus what was reported or hidden, and minus copies of
    /// the listener's own that came back.
    private static func friends(of record: ClubRecord, store: SQLiteSessionStore, hidden: HiddenSenders) throws -> [Friend] {
        let owned = record.ownedLayerIds
        let layers = hidden.visible(try store.loadImportedCommentaryLayers().filter {
            owned.contains($0.id) && $0.deletedAt == nil && !record.hidesReported($0)
        })
        var friends: [Friend] = []
        for layer in layers {
            guard let itemId = layer.itemId else { continue }
            let own = OwnMarginEchoes.identities(of: try store.loadInterjections(itemId: itemId).filter { $0.status != "deleted" })
            friends += hidden.visible(try store.loadImportedCommentaryInterjections(layerId: layer.id))
                .filter { !OwnMarginEchoes.isEcho($0, in: layer, ownIdentities: own) }
                .map { Friend(layer: layer, margin: $0) }
        }
        return friends.sorted { $0.margin.createdAt < $1.margin.createdAt }
    }

    static func rows(now: Date = Date()) throws -> [Row] {
        let store = try CoreContext.current().store
        let hidden = try ClubPosting.hiddenSenders().current
        let titles = Dictionary(try store.listItemSummaries().map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        return try store.loadClubs()
            .sorted { ClubFeed.sortDate(of: $0) > ClubFeed.sortDate(of: $1) }
            .map { record in
                let friends = try friends(of: record, store: store, hidden: hidden)
                let new = friends.filter { $0.margin.isNewToListener }
                let subtitle = ClubFeed.rowSubtitle(
                    record: record, newCount: new.count, newSenders: new.reversed().map(\.senderName),
                    newestTitle: new.last.flatMap { $0.layer.itemId }.flatMap { titles[$0] },
                    lastTitle: (record.posts.last?.itemId ?? friends.last?.layer.itemId).flatMap { titles[$0] }, now: now)
                return Row(
                    clubId: record.clubId, name: record.name, subtitle: subtitle, newCount: new.count,
                    faces: ClubFeed.faces(of: record, hidden: hidden).map(FaceView.init),
                    spoken: ClubWords.rowAccessibility(clubName: record.name, subtitle: subtitle, newCount: new.count))
            }
    }

    static func screen(clubId: String, connection: ClubFeed.Connection, progress: String?, now: Date = Date()) throws -> Screen {
        let store = try CoreContext.current().store
        guard let record = try store.loadClubs().first(where: { $0.clubId == clubId }) else { return Screen(present: false) }
        let hidden = try ClubPosting.hiddenSenders().current
        let (own, records) = try ownMargins(store: store)
        let postable = ClubFeed.postable(own, in: record)
        let offerable = ClubFeed.offerable(own, in: record)
        let pinned = ClubFeed.pinnedAction(
            record: record, postableCount: postable.count, hasOfferable: !offerable.isEmpty, connection: connection)
        let serverOpen = ![ClubFeed.Connection.paused, .buildTooOld, .needsConsent].contains(connection)
        let people = ClubFeed.people(of: record, hidden: hidden)

        var screen = Screen(present: true)
        screen.name = record.name
        screen.ended = record.hasEnded
        screen.eyebrow = record.hasEnded ? ClubWords.endedEyebrow : ClubWords.eyebrow
        screen.empty = !record.hasAnyPost && !record.hasEnded
        screen.peopleLine = ClubFeed.peopleLine(people)
        screen.faces = people.map(FaceView.init)
        screen.banner = banner(record: record, connection: connection, progress: progress)
        screen.threads = try threads(record, store: store, hidden: hidden, own: records, now: now)
        screen.pinned = pinnedView(pinned, record: record)
        screen.muted = record.muted
        screen.showsMenu = !record.hasEnded
        screen.menuInvite = serverOpen && pinned != .invite && record.invite != nil
        screen.menuPost = serverOpen && pinned == .invite && !offerable.isEmpty
        screen.link = record.invite?.url().absoluteString
        screen.inviteMessage = ClubWords.inviteMessage(clubName: record.name)
        screen.leaveTitle = ClubWords.leaveTitle(record.name)
        screen.hideSenderMessage = ClubWords.hideSenderMessage(clubName: record.name)
        return screen
    }

    private static func banner(record: ClubRecord, connection: ClubFeed.Connection, progress: String?) -> Banner? {
        if let reason = record.endedReason {
            return Banner(kind: "ended", text: ClubWords.ended(reason), action: ClubWords.removeFromFollowing)
        }
        let agree = Banner(kind: "agree", text: ClubWords.agreeAgain, action: ClubWords.review)
        if connection == .needsConsent { return agree }
        if let progress { return Banner(kind: "joining", text: progress, action: nil) }
        switch connection {
        case .ok: return nil
        case .offline: return Banner(kind: "offline", text: ClubWords.offline, action: nil)
        case .unreachable: return Banner(kind: "unreachable", text: ClubWords.unreachable, action: nil)
        case .paused: return Banner(kind: "paused", text: ClubWords.paused, action: nil)
        case .buildTooOld: return Banner(kind: "tooOld", text: ClubWords.tooOld, action: nil)
        case .needsConsent: return agree
        }
    }

    private static func pinnedView(_ action: ClubFeed.PinnedAction, record: ClubRecord) -> Pinned {
        switch action {
        case .postNew(let count, let enabled): Pinned(kind: "postNew", title: ClubWords.postNew(count), enabled: enabled)
        case .postYours(let enabled): Pinned(kind: "postYours", title: ClubWords.postYours, enabled: enabled)
        case .invite: Pinned(kind: "invite", title: ClubWords.invite, enabled: record.invite != nil)
        case .startNew: Pinned(kind: "startNew", title: ClubWords.startNew, enabled: true)
        case .full: Pinned(kind: "full", title: ClubWords.full, enabled: false)
        case .none: Pinned(kind: "none", title: "", enabled: false)
        }
    }

    /// Each club item, newest post first, with its friends' Margins and the listener's own posted ones, oldest moment
    /// first. An item with nothing left to show drops out.
    private static func threads(
        _ record: ClubRecord, store: SQLiteSessionStore, hidden: HiddenSenders, own: [String: Interjection], now: Date
    ) throws -> [Thread] {
        let friends = try friends(of: record, store: store, hidden: hidden)
        let posted = Set(record.postedMarginIds)
        let ownDigests = Set(record.posts.filter(\.isOwn).map(\.packageDigest))
        let mine = own.values.filter { margin in
            posted.contains(margin.id) || (margin.sharedAs ?? []).contains { ownDigests.contains($0.packageDigest) }
        }
        let summaries = Dictionary(try store.listItemSummaries().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ClubFeed.itemsInOrder(of: record).compactMap { item -> Thread? in
            let itemText = (try? store.loadItem(id: item.itemId))?.text
            var entries: [(timeMs: Int?, createdAt: Date, view: Entry)] = []
            for friend in friends where friend.layer.itemId == item.itemId {
                let margin = friend.margin
                let text = margin.approvedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                let isSpoken = margin.audioDurationMs != nil
                entries.append((friend.mediaTimeMs, margin.createdAt, entry(
                    id: margin.id, key: "shared::\(friend.layer.id)::\(margin.id)", name: friend.senderName, isOwn: false, isNew: margin.isNewToListener,
                    words: isSpoken || text.isEmpty ? nil : text, isSpoken: isSpoken,
                    audioPath: ClubPosting.voicePath(margin.audioPath),
                    spokenMs: isSpoken ? margin.audioDurationMs : nil, timeMs: friend.mediaTimeMs,
                    charStart: utf16Offset(margin.resolution.localStartChar, in: itemText), createdAt: margin.createdAt, layer: friend.layer, now: now)))
            }
            for margin in mine where margin.itemId == item.itemId {
                let voice = ClubPosting.voicePath(margin)
                let text = margin.displayText ?? margin.cleanedTranscript ?? margin.transcript
                entries.append((margin.anchor.mediaTimeMs, margin.createdAt, entry(
                    id: margin.id, key: "\(margin.sessionId)::\(margin.id)", name: ClubWords.you, isOwn: true, isNew: false, words: voice == nil ? text : nil,
                    isSpoken: voice != nil, audioPath: voice, spokenMs: nil, timeMs: margin.anchor.mediaTimeMs,
                    charStart: margin.anchor.mediaTimeMs == nil ? utf16Offset(margin.anchor.startChar, in: itemText) : nil,
                    createdAt: margin.createdAt, layer: nil, now: now)))
            }
            guard !entries.isEmpty else { return nil }
            entries.sort { a, b in
                switch (a.timeMs, b.timeMs) {
                case let (x?, y?) where x != y: x < y
                case (_?, nil): true
                case (nil, _?): false
                default: a.createdAt < b.createdAt
                }
            }
            let summary = summaries[item.itemId]
            let length = summary.flatMap {
                ItemLengthWords.total(textCharacterCount: $0.textCharacterCount, mediaDurationMs: $0.media?.durationMs, playbackSpeed: 1)?.visible
            }
            return Thread(
                itemId: item.itemId, title: summary?.title ?? "",
                line: ClubWords.itemLine(
                    length: length, position: nil, finished: summary?.sourceCompletedAt != nil, marginCount: entries.count),
                entries: entries.map(\.view))
        }
    }

    /// The core's offsets count characters; the player's count UTF-16 units.
    private static func utf16Offset(_ characters: Int?, in text: String?) -> Int? {
        guard let characters, let text else { return nil }
        let index = text.index(text.startIndex, offsetBy: max(characters, 0), limitedBy: text.endIndex) ?? text.endIndex
        return index.utf16Offset(in: text)
    }

    private static func entry(
        id: String, key: String, name: String, isOwn: Bool, isNew: Bool, words: String?, isSpoken: Bool, audioPath: String?,
        spokenMs: Int?, timeMs: Int?, charStart: Int?, createdAt: Date, layer: ImportedCommentaryLayer?, now: Date
    ) -> Entry {
        let date = ClubFeed.dateWords(createdAt, now: now)
        var parts = [name]
        if let timeMs { parts.append("at \(clock(timeMs))") }
        parts.append(date)
        parts.append(isSpoken ? "spoken Margin" : "written Margin")
        if let spokenMs { parts.append(clock(spokenMs)) }
        if let words { parts.append(words) }
        if isNew { parts.append("new") }
        return Entry(
            id: id, key: key, name: name, isOwn: isOwn, isNew: isNew, isSpoken: isSpoken,
            canHideSender: SenderID.valid(layer?.senderId) != nil, words: words, audioPath: audioPath,
            spokenLength: spokenMs.map(clock), momentLine: ClubWords.momentLine(timeLabel: timeMs.map(clock), date: date),
            mediaTimeMs: timeMs, charStart: charStart, layerId: layer?.id, senderName: layer?.displayLabel,
            spoken: parts.joined(separator: ", "))
    }
}
