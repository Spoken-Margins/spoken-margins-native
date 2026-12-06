import SwiftUI
import SessionKit

/// The item screen's outside-book mode (#1989 Design, screens 7 and 9): a hero with the generated cover, then the
/// book's sessions, newest first. The newest session shows its Margins as Margin cards, each led by where it was
/// ("about 52:30", "page 118"); older sessions are one row each, and Margins moved onto the book a last row. Both rows
/// open the reading view. The record is read off the main thread when the page opens and again when it changes.
struct OutsideBookPageContent: View {
    let itemId: String
    let kind: ElsewhereKind
    let title: String
    let author: String?
    /// The book's active Margins, as the item screen lists them.
    let margins: [MarginRow]
    let onOpen: (MarginRow) -> Void
    let onReadAll: () -> Void
    let onChangeStop: (_ sessionId: String, _ text: String) -> Void

    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var shelf = OutsideBookShelf.shared
    @ObservedObject private var photoIndex = SavedMarginPhotoIndex.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var record: LiveSessionRecord?
    @State private var risen = true
    @State private var changing: LiveSession?
    @State private var changeText = ""
    /// Older sessions opened in place.
    @State private var openSessions: Set<String> = []

    /// The light ochre in both modes: the dark ochre all but disappears on the cream card (#1989 Design, screen 7).
    private static let cardBar = Color(red: 0xC2 / 255, green: 0x85 / 255, blue: 0x29 / 255)

    private var parts: [LiveSessionRecord.LaterSession] { record.map(OutsideBookAppend.parts(of:)) ?? [] }

    private var marginsById: [String: MarginRow] {
        Dictionary(margins.map { ($0.interjection.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The book's Margins that no session holds: moved onto it from elsewhere (J16).
    private var movedIn: [MarginRow] {
        let linked = Set(parts.flatMap { ($0.savedMarginIds ?? [:]).values })
        return margins.filter { !linked.contains($0.interjection.id) }
    }

    private var total: Int { margins.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            hero
            let newestFirst = Array(parts.reversed())
            if let newest = newestFirst.first {
                newestSession(newest)
                ForEach(newestFirst.dropFirst(), id: \.session.id) { part in olderRow(part) }
            }
            if !movedIn.isEmpty { movedInRow }
        }
        .task(id: "\(itemId)-\(shelf.recordGeneration)-\(margins.count)") { await loadRecord() }
        .alert(kind == .paper ? "Which page did you stop at?" : "Where did you stop?", isPresented: Binding(
            get: { changing != nil }, set: { if !$0 { changing = nil } }
        )) {
            TextField(kind == .paper ? "Page" : "1:31:40", text: $changeText)
                .keyboardType(.numbersAndPunctuation)
            Button("Save") {
                if let session = changing { onChangeStop(session.id, changeText) }
                changing = nil
            }
            Button("Cancel", role: .cancel) { changing = nil }
        }
    }

    private func loadRecord() async {
        model.loadOutsideBookShelf() // the author and Mark as Finished read the index
        guard let directory = Gate1AppModel.liveSessionDirectory else { return }
        let id = itemId
        let loaded = await Task.detached(priority: .userInitiated) { LiveSessionRecord.load(itemId: id, from: directory) }.value
        // The first visit after End: the newest session's Margins rise in (under Reduce Motion they appear at rest).
        let justEnded = loaded.flatMap { OutsideBookAppend.parts(of: $0).last?.session.endHeardAt }
            .map { Date().timeIntervalSince($0) < 90 } ?? false
        if justEnded && record == nil {
            risen = false
            record = loaded
            withMotion(.easeOut(duration: 0.45)) { risen = true }
        } else {
            record = loaded
        }
    }

    // MARK: Hero

    @ViewBuilder
    private var hero: some View {
        let byline = [author, MarginCountText.count(total)].compactMap { $0 }.joined(separator: " · ")
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    BookCoverTile(title: title, kind: kind, width: 46)
                    Text(OutsideBook.eyebrow(for: kind)).font(.subheadline.weight(.semibold)).foregroundStyle(AppColors.secondaryText)
                }
                Text(title).font(.system(.title, design: .serif).weight(.bold)).foregroundStyle(AppColors.text)
                Text(byline).font(.subheadline).foregroundStyle(AppColors.secondaryText)
            }
            .accessibilityElement(children: .combine)
        } else {
            HStack(alignment: .bottom, spacing: 16) {
                BookCoverTile(title: title, kind: kind, width: 92)
                VStack(alignment: .leading, spacing: 4) {
                    Text(OutsideBook.eyebrow(for: kind)).font(.footnote.weight(.semibold)).foregroundStyle(AppColors.secondaryText)
                    Text(title).font(.system(size: 30, weight: .bold, design: .serif)).foregroundStyle(AppColors.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(byline).font(.subheadline).foregroundStyle(AppColors.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: Sessions

    private func sessionDay(_ session: LiveSession) -> String {
        let started = session.statedStartedAt ?? session.startedAt
        return Calendar.current.isDateInToday(started) ? "Today" : OutsideBookWords.day(started)
    }

    private func header(_ part: LiveSessionRecord.LaterSession) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(sessionDay(part.session)).font(.headline).foregroundStyle(AppColors.text)
            Spacer(minLength: 8)
            Text(OutsideBookWords.headerFootnote(part.session)).font(.footnote).foregroundStyle(AppColors.secondaryText)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .contextMenu {
            Button("Change Where I Stopped…", systemImage: "pencil") {
                changeText = OutsideBookStop.from(part.session)?.fieldText ?? ""
                changing = part.session
            }
        }
    }

    /// A session's Margins on the book, in the order they were made.
    private func cards(for part: LiveSessionRecord.LaterSession) -> [(LiveSessionMargin, MarginRow)] {
        let byId = marginsById
        return part.session.margins
            .sorted { $0.markedAt < $1.markedAt }
            .compactMap { live in
                guard let savedId = part.savedMarginIds?[live.id], let row = byId[savedId] else { return nil }
                return (live, row)
            }
    }

    private func newestSession(_ part: LiveSessionRecord.LaterSession) -> some View {
        let cards = cards(for: part)
        return VStack(alignment: .leading, spacing: 10) {
            header(part)
            ForEach(Array(cards.enumerated()), id: \.element.1.id) { index, card in
                marginCard(live: card.0, row: card.1, session: part.session)
                    .opacity(risen ? 1 : 0)
                    .offset(y: risen ? 0 : 8)
                    .motionAnimation(risen ? .easeOut(duration: 0.45).delay(0.15 * Double(index)) : nil, value: risen)
            }
        }
    }

    private func marginCard(live: LiveSessionMargin, row: MarginRow, session: LiveSession) -> some View {
        let place = OutsideBookPlaces.label(for: live, in: session)
        let photo = photoIndex.photo(forMarginId: row.interjection.id)
        return Button { onOpen(row) } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if let place {
                            Text(place).font(.system(size: 13, weight: .semibold)).foregroundStyle(AppColors.ochreText)
                        }
                        if live.isSpoken {
                            Image(systemName: "waveform").font(.system(size: 12, weight: .semibold)).foregroundStyle(AppColors.ochreText)
                            if let duration = live.durationMs {
                                Text("· " + LiveSessionPositionMap.clock(duration)).font(.system(size: 13)).foregroundStyle(AppColors.ochreText)
                            }
                        }
                    }
                    Text(row.preview)
                        .font(.body)
                        .foregroundStyle(AppColors.interjectText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if let photo {
                    LiveSessionPhotoThumbnail(source: .kept(photo.photo), surface: .page)
                        .frame(width: 64, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(.vertical, 12)
            .padding(.trailing, 12)
            .padding(.leading, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, style: .continuous)
                    .fill(Self.cardBar)
                    .frame(width: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your Margin" + (place.map { ", \($0)" } ?? "") + ": " + row.preview)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("book.margin.\(row.interjection.id)")
    }

    private func olderRow(_ part: LiveSessionRecord.LaterSession) -> some View {
        let count = (part.savedMarginIds ?? [:]).values.filter { marginsById[$0] != nil }.count
        let isOpen = openSessions.contains(part.session.id)
        return VStack(alignment: .leading, spacing: 10) {
            // Opens in place under its own heading, so each session's Margins stay together (Design, screen 7); the
            // reading view groups a text by paragraphs, not by session.
            Button {
                if isOpen { openSessions.remove(part.session.id) } else { openSessions.insert(part.session.id) }
            } label: {
                HStack {
                    Text(OutsideBookWords.olderSessionRow(part.session, marginCount: count))
                        .font(.subheadline).foregroundStyle(AppColors.text).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.footnote.weight(.semibold)).foregroundStyle(AppColors.secondaryText)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityAddTraits(.isHeader)
            .contextMenu {
                Button("Change Where I Stopped…", systemImage: "pencil") {
                    changeText = OutsideBookStop.from(part.session)?.fieldText ?? ""
                    changing = part.session
                }
            }
            if isOpen {
                ForEach(cards(for: part), id: \.1.id) { card in
                    marginCard(live: card.0, row: card.1, session: part.session)
                }
            }
        }
    }

    private var movedInRow: some View {
        Button(action: onReadAll) {
            HStack {
                Text(OutsideBookWords.movedInRow(
                    sourceTitles: movedIn.map { $0.interjection.movedOrigin?.fromLiveSessionTitle }, marginCount: movedIn.count))
                    .font(.subheadline).foregroundStyle(AppColors.text)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(AppColors.secondaryText)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
