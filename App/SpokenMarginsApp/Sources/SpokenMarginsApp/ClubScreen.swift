import SessionKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// A book club's own screen (#1799, Design "Club screen" and "Banners"), pushed from its row on Following: the header and
/// faces line, one banner when the server or the club needs saying, each item's header with ▶ and its thread of Margins,
/// and the one pinned button. The rules (order, N, the button) are `ClubFeed`'s; the words are `ClubWords`.
struct ClubScreen: View {
    @ObservedObject private var model: Gate1AppModel
    @ObservedObject private var clubs: ClubCoordinator
    @ObservedObject private var itemArtwork = ItemArtworkModel.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let clubId: String

    @State private var pendingNewMarginsOffer: NewMarginsOfferRequest?
    @State private var isPostSheetPresented = false
    @State private var reportTarget: ClubReportTarget?
    @State private var isConfirmingLeave = false
    @State private var hidingMargin: SharedMarginRow?
    @State private var hidingSender: SharedMarginRow?
    /// The empty club's four seats grow with the text, to 64 pt, where four still fit across an iPhone SE (#5782).
    @ScaledMetric(relativeTo: .headline) private var seatScale: CGFloat = 1
    private static let seatCap: CGFloat = 64.0 / 56.0

    init(model: Gate1AppModel, clubId: String) {
        _model = ObservedObject(wrappedValue: model)
        _clubs = ObservedObject(wrappedValue: model.clubs)
        self.clubId = clubId
    }

    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        Group {
            if let record = clubs.record(clubId) {
                content(record)
            } else {
                // The club was left or removed on another path while this screen was open.
                ContentUnavailableView(ClubWords.eyebrow, systemImage: "person.3", description: Text("You're no longer in this club."))
            }
        }
        .background(AppColors.bone)
        .task {
            clubs.loadRecordsIfNeeded()
            showPostedMessage(clubs.postedMessage)
        }
        .onChange(of: clubs.postedMessage) { _, message in showPostedMessage(message) }
    }

    /// "Posted to Thursday Readers", once, in the app's confirmation banner.
    private func showPostedMessage(_ message: String?) {
        guard let message else { return }
        model.reportConfirmation(message)
        clubs.postedMessage = nil
    }

    // MARK: The screen

    private func content(_ record: ClubRecord) -> some View {
        let presentation = model.clubPresentation(record)
        let threads = clubThreads(record, presentation: presentation)
        let own = model.clubOwnMargins
        let postable = ClubFeed.postable(own, in: record)
        let offerable = ClubFeed.offerable(own, in: record)
        let connection: ClubFeed.Connection = clubs.needsConsentAgain ? .needsConsent : clubs.connection
        let pinned = ClubFeed.pinnedAction(
            record: record, postableCount: postable.count, hasOfferable: !offerable.isEmpty, connection: connection)
        // Spelled out: a bare `.none` against this enum would be read as Optional.none.
        let showsPinned = pinned != ClubFeed.PinnedAction.none
        let serverOpen = ![ClubFeed.Connection.paused, .buildTooOld, .needsConsent].contains(connection)
        let people = ClubFeed.people(of: record, hidden: model.hiddenSenders.current)
        let isEmpty = !record.hasAnyPost && !record.hasEnded

        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header(record, people: people, showsFaces: !isEmpty)
                if let banner = banner(for: record) {
                    bannerView(banner)
                }
                if isEmpty {
                    emptyState
                }
                ForEach(threads) { thread in
                    threadView(thread, record: record)
                }
                if isAccessibilitySize, showsPinned {
                    pinnedButtons(pinned, record: record)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("club.screen")
        .refreshable { await clubs.refresh(clubId: clubId) }
        .safeAreaInset(edge: .bottom) {
            if !isAccessibilitySize, showsPinned {
                pinnedButtons(pinned, record: record)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(AppColors.bone)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !record.hasEnded {
                ToolbarItem(placement: .topBarTrailing) {
                    menu(
                        record,
                        showsInvite: serverOpen && pinned != .invite && record.invite != nil,
                        showsPost: serverOpen && pinned == .invite && !offerable.isEmpty)
                }
            }
        }
        .newMarginsOffer($pendingNewMarginsOffer)
        .trackedSheet(isPresented: $isPostSheetPresented) {
            ClubPostSheet(model: model, clubId: clubId)
                .environmentObject(model)
        }
        .trackedSheet(item: $reportTarget) { target in
            ClubReportSheet(model: model, clubId: clubId, target: target)
                .environmentObject(model)
        }
        .confirmationDialog(ClubWords.leaveTitle(record.name), isPresented: $isConfirmingLeave, titleVisibility: .visible) {
            Button(ClubWords.leaveConfirm, role: .destructive) { leave() }
            Button(ClubWords.cancel, role: .cancel) {}
        } message: {
            Text(ClubWords.leaveMessage)
        }
    }

    /// Leave and Remove from Following do the same thing, then the screen goes back to Following.
    private func leave() {
        Task {
            await clubs.leave(clubId)
            dismiss()
        }
    }

    // MARK: Header

    private func header(_ record: ClubRecord, people: [ClubFeed.Face], showsFaces: Bool) -> some View {
        let eyebrow = record.hasEnded ? ClubWords.endedEyebrow : ClubWords.eyebrow
        // The faces grow with the text (#5782); at accessibility sizes they sit above the people line, not beside it.
        let facesLayout = isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        return VStack(alignment: .leading, spacing: 12) {
            // The club name stays on the screen at every size, wrapping as it must. Design 15 moved it to the inline
            // navigation title at accessibility sizes, and at AX5 it was gone from the screen (#5782).
            ExperienceEditorialHeader(eyebrow: eyebrow, title: record.name)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("club.header")
            if showsFaces {
                facesLayout {
                    if !people.isEmpty {
                        ClubFacesLine(faces: people)
                    }
                    Text(ClubFeed.peopleLine(people))
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// A club with no posts yet: the listener's face, three empty seats, "Just you so far" and the first-week rule.
    private var emptyState: some View {
        let seat = ClubFaceScale.size(56, scale: seatScale, cap: Self.seatCap)
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(ClubWords.you)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 6)
                    .foregroundStyle(ClubFaceView.onTone)
                    .frame(width: seat, height: seat)
                    .background(Circle().fill(AppColors.evergreen))
                ForEach(0..<3, id: \.self) { _ in
                    Circle()
                        .strokeBorder(AppColors.softGreen, style: StrokeStyle(lineWidth: 2, dash: [5, 5]))
                        .frame(width: seat, height: seat)
                }
            }
            .accessibilityHidden(true)
            Text(ClubWords.justYou)
                .font(.headline)
                .foregroundStyle(AppColors.text)
            Text(ClubWords.emptyFootnote)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    // MARK: Banners

    private enum Banner: Equatable {
        case ended(ClubRecord.EndedReason)
        case agreeAgain
        case joining(done: Int, total: Int)
        case paused
        case tooOld
        case offline
        case unreachable
    }

    /// The one banner that applies. Ended comes first: it never changes, and its Remove link must stay reachable offline.
    private func banner(for record: ClubRecord) -> Banner? {
        if let reason = record.endedReason { return .ended(reason) }
        if clubs.needsConsentAgain { return .agreeAgain }
        if let progress = clubs.progress[clubId] { return .joining(done: progress.done, total: progress.total) }
        switch clubs.connection {
        case .ok: return nil
        case .offline: return .offline
        case .unreachable: return .unreachable
        case .paused: return .paused
        case .buildTooOld: return .tooOld
        case .needsConsent: return .agreeAgain
        }
    }

    @ViewBuilder
    private func bannerView(_ banner: Banner) -> some View {
        switch banner {
        case .ended(let reason):
            ClubBanner(symbol: nil, text: ClubWords.ended(reason), action: (title: ClubWords.removeFromFollowing, run: { leave() }))
        case .agreeAgain:
            ClubBanner(symbol: "hand.raised", text: ClubWords.agreeAgain,
                       action: (title: ClubWords.review, run: { clubs.isAgreeAgainPresented = true }))
        case .joining(let done, let total):
            ClubBanner(symbol: nil, showsSpinner: true, text: ClubWords.joining(done: done, total: total))
        case .paused:
            ClubBanner(symbol: "pause.circle", text: ClubWords.paused)
        case .tooOld:
            ClubBanner(symbol: "pause.circle", text: ClubWords.tooOld)
        case .offline:
            ClubBanner(symbol: "wifi.slash", text: ClubWords.offline)
        case .unreachable:
            ClubBanner(symbol: "exclamationmark.arrow.circlepath", text: ClubWords.unreachable)
        }
    }

    // MARK: Threads

    /// Each club item, newest post first, with its friends' Margins and the listener's own posted ones, oldest moment
    /// first. An item with nothing left to show (deleted from the Library, or every sender hidden) drops out.
    private func clubThreads(_ record: ClubRecord, presentation: ClubPresentation) -> [ClubThread] {
        let posted = Set(record.postedMarginIds)
        let ownDigests = Set(record.posts.filter(\.isOwn).map(\.packageDigest))
        let ownRows = model.marginRows.filter { row in
            row.interjection.status == "active" && (posted.contains(row.interjection.id)
                || (row.interjection.sharedAs ?? []).contains { ownDigests.contains($0.packageDigest) })
        }
        return ClubFeed.itemsInOrder(of: record).compactMap { item in
            let friendRows = presentation.rows.filter { $0.layer.itemId == item.itemId }
            let mine = ownRows.filter { $0.interjection.itemId == item.itemId }
            let entries = (friendRows.map { ClubThreadEntry(friend: $0) } + mine.map { ClubThreadEntry(own: $0) })
                .sorted(by: ClubThreadEntry.momentOrder)
            guard !entries.isEmpty else { return nil }
            let libraryRow = model.libraryItems.first { $0.id == item.itemId }
            let title = libraryRow?.title ?? friendRows.first?.itemTitle ?? mine.first?.itemTitle ?? ""
            return ClubThread(itemId: item.itemId, title: title, libraryRow: libraryRow, entries: entries)
        }
    }

    private func threadView(_ thread: ClubThread, record: ClubRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            itemHeader(thread)
            VStack(spacing: 0) {
                ForEach(Array(thread.entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        Divider().padding(.leading, 24)
                    }
                    marginRow(entry)
                }
            }
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .confirmationDialog(
            "Hide this Margin?",
            isPresented: Binding(get: { hidingMargin.map { row in thread.entries.contains { $0.id == row.id } } ?? false },
                                 set: { if !$0 { hidingMargin = nil } }),
            titleVisibility: .visible,
            presenting: hidingMargin
        ) { row in
            Button(ClubWords.hideMargin, role: .destructive) { model.hideMargin(layer: row.layer, margin: row.interjection) }
            Button(ClubWords.cancel, role: .cancel) {}
        } message: { _ in
            Text(FriendArrivalWords.hideMarginMessage)
        }
        .confirmationDialog(
            "Hide this sender?",
            isPresented: Binding(get: { hidingSender.map { row in thread.entries.contains { $0.id == row.id } } ?? false },
                                 set: { if !$0 { hidingSender = nil } }),
            titleVisibility: .visible,
            presenting: hidingSender
        ) { row in
            Button(ClubWords.hideSender, role: .destructive) { model.hideSender(row.layer.senderId, label: row.layer.displayLabel) }
            Button(ClubWords.cancel, role: .cancel) {}
        } message: { _ in
            Text(ClubWords.hideSenderMessage(clubName: record.name))
        }
    }

    /// 44 pt art, the serif title, "38 min · you're at 24:10", and the 40 pt ▶ that plays through the new-Margins offer.
    /// At accessibility sizes the art and ▶ share a row and the title gets the next one to itself: squeezed between them
    /// at AX5 it had about 250 pt and broke inside "Overstory," with the comma starting a line (#5782).
    @ViewBuilder
    private func itemHeader(_ thread: ClubThread) -> some View {
        let line = itemLine(thread)
        if isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    // The title below is the one element VoiceOver reads; the art is a second place to tap.
                    Button { model.openItemFromTap(id: thread.itemId) } label: { itemArt(thread) }
                        .buttonStyle(.plain)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    playButton(thread)
                }
                openButton(thread) { itemWords(thread, line: line) }
                    .accessibilitySortPriority(1)
            }
            // VoiceOver reads the title before its ▶, as at the default size.
            .accessibilityElement(children: .contain)
        } else {
            HStack(alignment: .center, spacing: 12) {
                openButton(thread) {
                    HStack(alignment: .center, spacing: 12) {
                        itemArt(thread)
                        itemWords(thread, line: line)
                    }
                }
                playButton(thread)
            }
        }
    }

    private func openButton(_ thread: ClubThread, @ViewBuilder label: () -> some View) -> some View {
        Button { model.openItemFromTap(id: thread.itemId) } label: {
            label()
                .frame(minHeight: TapTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens it.")
        .accessibilityIdentifier("club.item.open")
    }

    private func itemWords(_ thread: ClubThread, line: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(thread.title)
                .font(.system(.title3, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .multilineTextAlignment(.leading)
                .lineLimit(isAccessibilitySize ? nil : 2)
            if !line.isEmpty {
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func playButton(_ thread: ClubThread) -> some View {
        Button { playItem(thread.itemId) } label: {
            Image(systemName: "play.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(AppColors.evergreen)
                .frame(width: 40, height: 40)
                .overlay(Circle().stroke(AppColors.evergreen, lineWidth: 2))
                .minimumTapTarget()
        }
        .buttonStyle(.plain)
        .disabled(thread.libraryRow == nil || model.snapshot.isRecording)
        .accessibilityLabel("Play \(thread.title)")
        .accessibilityIdentifier("club.item.play")
    }

    /// The Library row's ▶ path, so a friend's Margins behind the listener's place are offered first, never skipped (#357),
    /// and a friend's unstarted item opens to the arrival preview when its page would show it (#5704).
    private func playItem(_ itemId: String) {
        model.startFromRow(itemId: itemId) {
            model.continueListening(itemId: itemId, offersCatchUp: true) { pendingNewMarginsOffer = $0 }
        }
    }

    private func itemLine(_ thread: ClubThread) -> String {
        guard let row = thread.libraryRow else { return "" }
        let length = ItemLengthWords.total(
            textCharacterCount: row.textCharacterCount, mediaDurationMs: row.mediaDurationMs, playbackSpeed: 1)?.visible
        var position: String?
        if row.hasContinuationSession {
            if let ms = row.continuationMediaTimeMs {
                position = formatPlaybackTime(ms)
            } else if let percent = row.continuationProgressPercent {
                position = "\(percent)%"
            }
        }
        return ClubWords.itemLine(length: length, position: position, finished: row.isCompleted, marginCount: thread.entries.count)
    }

    @ViewBuilder
    private func itemArt(_ thread: ClubThread) -> some View {
        let cover = thread.libraryRow.map { SMExperienceTypeCover(row: $0, size: 44) }
            ?? SMExperienceTypeCover(id: thread.itemId, mediaType: "text", size: 44)
        if let url = itemArtwork.url(forItem: thread.itemId, includingSiteIcon: true) {
            ArtworkThumbnail(url: url, fallback: AnyView(cover))
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
        } else {
            cover
        }
    }

    private func marginRow(_ entry: ClubThreadEntry) -> some View {
        ClubMarginRowView(entry: entry, isRecording: model.snapshot.isRecording) { play(entry) }
            .contentShape(Rectangle())
            .contextMenu { marginActions(entry) }
            .accessibilityActions { marginActions(entry) }
            .accessibilityIdentifier("club.margin")
    }

    /// A friend's Margin plays through the Margins tab's go-to (`goToSharedMargin`); your own through its moment tap.
    private func play(_ entry: ClubThreadEntry) {
        guard !model.snapshot.isRecording, entry.canPlay else { return }
        switch entry.source {
        case .friend(let row): model.goToSharedMargin(row)
        case .own(let row): MarginMomentTap.start(row, model: model)
        }
    }

    /// The long-press items (Design, 12). None is drawn red; your own Margin offers Play from here only.
    @ViewBuilder
    private func marginActions(_ entry: ClubThreadEntry) -> some View {
        Button(ClubWords.playFromHere, systemImage: "play") { play(entry) }
            .disabled(model.snapshot.isRecording || !entry.canPlay)
        if case .friend(let row) = entry.source {
            Button(ClubWords.hideMargin, systemImage: "eye.slash") { hidingMargin = row }
            if SenderID.valid(row.layer.senderId) != nil {
                Button(ClubWords.hideSender, systemImage: "person.crop.circle.badge.xmark") { hidingSender = row }
            }
            Button(ClubWords.reportMargin, systemImage: "flag") { reportTarget = .margin(row) }
        }
    }

    // MARK: Pinned bar and menu

    @ViewBuilder
    private func pinnedButtons(_ action: ClubFeed.PinnedAction, record: ClubRecord) -> some View {
        switch action {
        case .postNew(let count, let enabled):
            ClubCapsuleButton(title: ClubWords.postNew(count), primary: enabled, enabled: enabled) { isPostSheetPresented = true }
        case .postYours(let enabled):
            ClubCapsuleButton(title: ClubWords.postYours, primary: enabled, enabled: enabled) { isPostSheetPresented = true }
        case .invite:
            ClubCapsuleButton(title: ClubWords.invite, enabled: record.invite != nil) { clubs.inviteToShare = record.invite }
        case .startNew:
            ClubCapsuleButton(title: ClubWords.startNew) { clubs.isStartSheetPresented = true }
        case .full:
            VStack(spacing: 8) {
                ClubCapsuleButton(title: ClubWords.full, primary: false, enabled: false, identifier: "club.pinned.full") {}
                ClubCapsuleButton(title: ClubWords.startNew) { clubs.isStartSheetPresented = true }
            }
        case .none:
            EmptyView()
        }
    }

    private func menu(_ record: ClubRecord, showsInvite: Bool, showsPost: Bool) -> some View {
        Menu {
            if showsInvite {
                Button(ClubWords.menuInvite, systemImage: "person.badge.plus") { clubs.inviteToShare = record.invite }
            }
            if showsPost {
                Button(ClubWords.menuPost, systemImage: "square.and.arrow.up") { isPostSheetPresented = true }
            }
            Button(record.muted ? ClubWords.menuUnmute : ClubWords.menuMute, systemImage: record.muted ? "bell" : "bell.slash") {
                let muted = !record.muted
                Task { await clubs.setMuted(muted, clubId: clubId) }
            }
            Button(ClubWords.menuReport, systemImage: "flag") { reportTarget = .club }
            Button(ClubWords.menuLeave, systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                isConfirmingLeave = true
            }
        } label: {
            Label("More", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .minimumTapTarget()
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("club.menu")
    }
}

// MARK: - Pieces

/// One club item and its thread.
private struct ClubThread: Identifiable {
    let itemId: String
    let title: String
    let libraryRow: LibraryItemRow?
    let entries: [ClubThreadEntry]
    var id: String { itemId }
}

/// One Margin in a club thread: a friend's post or the listener's own posted Margin.
private struct ClubThreadEntry: Identifiable {
    enum Source {
        case friend(SharedMarginRow)
        case own(MarginRow)
    }

    let source: Source
    let id: String
    let name: String
    let timeMs: Int?
    let createdAt: Date
    /// The words shown, for a Margin with no recording.
    let words: String?
    let isSpoken: Bool
    let spokenMs: Int?
    let isNew: Bool
    let canPlay: Bool

    init(friend row: SharedMarginRow) {
        source = .friend(row)
        id = row.id
        name = FriendName.usable(row.layer.displayLabel) ?? FollowingFriends.unnamedFriendName
        timeMs = SharedMarginPrompts.mediaTimeMs(row.interjection, in: row.layer)
        createdAt = row.interjection.createdAt
        isSpoken = row.interjection.audioDurationMs != nil // a voice in the packet carries its length; the file itself is the player's (SharedMarginAudioGuardTests)
        let text = row.interjection.approvedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        words = isSpoken || text.isEmpty ? nil : text
        spokenMs = isSpoken ? row.interjection.audioDurationMs : nil
        isNew = row.interjection.showsAsNew
        canPlay = row.canPlayFromMarginsList || row.goesToFromList
    }

    init(own row: MarginRow) {
        source = .own(row)
        id = row.id
        name = ClubWords.you
        timeMs = row.interjection.hasPlace ? row.interjection.anchor.mediaTimeMs : nil
        createdAt = row.interjection.createdAt
        isSpoken = !row.isWritten
        words = row.isWritten ? row.fullText : nil
        spokenMs = nil
        isNew = false
        canPlay = MarginPlacePresentation.offersPlay(row.interjection)
    }

    /// Oldest moment first; Margins with no time follow, by when they were made.
    static func momentOrder(_ a: ClubThreadEntry, _ b: ClubThreadEntry) -> Bool {
        switch (a.timeMs, b.timeMs) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.createdAt < b.createdAt
        }
    }

    /// "Ana, at 12 minutes 48, today, spoken Margin, 24 seconds, new" (Design, Row VoiceOver).
    func accessibilityLabel(date: String) -> String {
        var parts = [name]
        if let timeMs { parts.append("at \(ClubSpokenTime.moment(timeMs))") }
        parts.append(date)
        parts.append(isSpoken ? "spoken Margin" : "written Margin")
        if let spokenMs { parts.append(ClubSpokenTime.length(spokenMs)) }
        if let words { parts.append(words) }
        if isNew { parts.append("new") }
        return parts.joined(separator: ", ")
    }
}

/// A thread row: the ochre bar, the unread dot, the name and "at 12:48 · today", the words or a waveform and length,
/// and ▶. Double-tap plays; the long-press items are its accessibility actions.
private struct ClubMarginRowView: View {
    let entry: ClubThreadEntry
    let isRecording: Bool
    let play: () -> Void
    /// The written words' 19 pt, growing with the listener's text size.
    @ScaledMetric(relativeTo: .body) private var wordsSize: CGFloat = 19

    init(entry: ClubThreadEntry, isRecording: Bool, play: @escaping () -> Void) {
        self.entry = entry
        self.isRecording = isRecording
        self.play = play
    }

    /// The Design's unread blue, never green, so it reads for red-green colour blindness; VoiceOver says "new".
    static let unreadDot = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0x5A / 255, green: 0xA9 / 255, blue: 0xFF / 255, alpha: 1)
        : UIColor(red: 0x0A / 255, green: 0x62 / 255, blue: 0xC9 / 255, alpha: 1) })

    var body: some View {
        let date = ClubFeed.dateWords(entry.createdAt, now: Date())
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(AppColors.ochre)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                    if entry.isNew {
                        Circle()
                            .fill(Self.unreadDot)
                            .frame(width: 8, height: 8)
                    }
                    nameLine(date: date)
                }
                .font(.footnote)
                if let words = entry.words {
                    Text(words)
                        .font(.system(size: wordsSize, design: .serif))
                        .foregroundStyle(AppColors.text)
                        .fixedSize(horizontal: false, vertical: true)
                } else if entry.isSpoken {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(AppColors.ochreText)
                        if let spokenMs = entry.spokenMs {
                            Text(formatPlaybackTime(spokenMs))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(AppColors.secondaryText)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: play) {
                Image(systemName: "play.fill")
                    .font(.body.weight(.bold))
                    .foregroundStyle(AppColors.evergreen)
                    .minimumTapTarget()
            }
            .buttonStyle(.plain)
            .disabled(isRecording || !entry.canPlay)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.accessibilityLabel(date: date))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { play() }
    }

    /// "**Ana** at 12:48 · today".
    private func nameLine(date: String) -> Text {
        let moment = ClubWords.momentLine(timeLabel: entry.timeMs.map { formatPlaybackTime($0) }, date: date)
        let name: Text = Text(entry.name).fontWeight(.bold).foregroundStyle(AppColors.text)
        let rest: Text = Text(" " + moment).foregroundStyle(AppColors.secondaryText)
        return name + rest
    }
}

/// The club screen's banner (Design, "Banners"): a panel row with a leading symbol or spinner, the words, and at most
/// one link.
private struct ClubBanner: View {
    let symbol: String?
    var showsSpinner = false
    let text: String
    var action: (title: String, run: () -> Void)?

    init(symbol: String?, showsSpinner: Bool = false, text: String, action: (title: String, run: () -> Void)? = nil) {
        self.symbol = symbol
        self.showsSpinner = showsSpinner
        self.text = text
        self.action = action
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if showsSpinner {
                ProgressView().accessibilityHidden(true)
            } else if let symbol {
                Image(systemName: symbol)
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .font(.body)
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let action {
                    Button(action: action.run) {
                        Text(action.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(AppColors.evergreen)
                            .frame(minHeight: TapTarget.minimum, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// The pinned capsule: `PrimaryButtonStyle`, or a secondary capsule when it is shown disabled (offline, full).
private struct ClubCapsuleButton: View {
    let title: String
    var primary = true
    var enabled = true
    var identifier = "club.pinned"
    let action: () -> Void

    var body: some View {
        let label = Text(title)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        Group {
            if primary {
                Button(action: action) { label }
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                Button(action: action) { label }
                    .buttonStyle(SecondaryButtonStyle())
                    .opacity(enabled ? 1 : 0.6)
            }
        }
        .clipShape(Capsule())
        .disabled(!enabled)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

/// The spoken forms VoiceOver reads on a thread row.
private enum ClubSpokenTime {
    /// "12 minutes 48", "1 hour 2 minutes 5", "48 seconds".
    static func moment(_ ms: Int) -> String {
        let seconds = max(0, ms / 1_000)
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        let rest = seconds % 60
        var parts: [String] = []
        if hours > 0 { parts.append(unit(hours, "hour")) }
        if hours > 0 || minutes > 0 {
            parts.append(unit(minutes, "minute"))
            parts.append("\(rest)")
        } else {
            parts.append(unit(rest, "second"))
        }
        return parts.joined(separator: " ")
    }

    /// "24 seconds", "1 minute 5 seconds".
    static func length(_ ms: Int) -> String {
        let seconds = max(0, Int((Double(ms) / 1_000).rounded()))
        let minutes = seconds / 60
        let rest = seconds % 60
        guard minutes > 0 else { return unit(rest, "second") }
        return rest == 0 ? unit(minutes, "minute") : "\(unit(minutes, "minute")) \(unit(rest, "second"))"
    }

    private static func unit(_ value: Int, _ word: String) -> String { "\(value) \(word)\(value == 1 ? "" : "s")" }
}
