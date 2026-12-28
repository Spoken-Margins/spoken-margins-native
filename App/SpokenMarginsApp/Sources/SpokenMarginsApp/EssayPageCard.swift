import SwiftUI
import SessionKit
import SessionKitEPUB
import SessionKitPersistence

/// Gathers a collection's items and Margins into an `EssayPage` and writes it as a Word file (#6007), off the main
/// thread. Nothing here is kept: the file is made in a temporary folder each time and handed to the share sheet.
enum EssayPageMaker {
    struct Made: Sendable {
        let page: EssayPage
        /// The first Margin left off for having no words yet, and its item, for the card's line.
        let firstUnwritten: (marginId: String, itemId: String)?
    }

    /// One row of the collection: the item it shows (the newest draft, #5523) and whether it is the assignment.
    struct Member: Hashable, Sendable {
        let itemID: String
        let isAssignment: Bool
    }

    /// One Margin's passage and words, for "Your page has begun", which shows the passage before the words exist.
    static func quote(
        itemID: String, marginID: String, store: SQLiteSessionStore
    ) async -> (passage: String, words: String?, transcriptionPending: Bool)? {
        await Task.detached(priority: .userInitiated) {
            () -> (passage: String, words: String?, transcriptionPending: Bool)? in
            guard let item = try? store.loadItem(id: itemID),
                  let margin = (try? store.loadInterjections(itemId: itemID))?.first(where: { $0.id == marginID })
            else { return nil }
            let structured = item.mediaType == "pdf" ? (try? store.loadStructuredDocument(itemId: itemID)) ?? nil : nil
            let source = EssayPage.Source(item: item, isAssignment: false, margins: [margin], structured: structured)
            return (EssayPage.passage(of: margin, in: source), EssayPage.words(of: margin),
                    margin.transcriptionStatus == "pending")
        }.value
    }

    static func page(title: String, members: [Member], store: SQLiteSessionStore, now: Date = Date()) async -> Made? {
        await Task.detached(priority: .userInitiated) { () -> Made? in
            var sources: [EssayPage.Source] = []
            var marginItem: [String: String] = [:]
            for member in members {
                let id = member.itemID
                guard let item = try? store.loadItem(id: id), item.deletedAt == nil else { continue }
                let margins = (try? store.loadInterjections(itemId: id)) ?? []
                for margin in margins { marginItem[margin.id] = id }
                let structured = item.mediaType == "pdf" ? (try? store.loadStructuredDocument(itemId: id)) ?? nil : nil
                sources.append(.init(item: item, isAssignment: member.isAssignment, margins: margins, structured: structured))
            }
            let page = EssayPage.make(title: title, sources: sources, madeOn: now)
            let first = page.unwritten.first.flatMap { id in marginItem[id].map { (id, $0) } }
            return Made(page: page, firstUnwritten: first)
        }.value
    }

    enum Failure: Error { case nothing }

    /// Writes the page to a fresh temporary file under a name of its own.
    static func write(_ page: EssayPage) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("EssayPage", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(page.fileName)
            try EssayPageDocx.write(page, to: url)
            return url
        }.value
    }
}

/// The collection screen's "Your page to write from" (#6007): a drawn page with passages and Margins, the count, and
/// Make the Word file, which opens the share sheet with it. Faded with no button until a Margin has words.
struct EssayPageCard: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let members: [EssayPageMaker.Member]
    /// Each row's Margin count, so the page is read again when a Margin is added or removed, not on every row change.
    let marginCounts: [Int]

    @State private var made: EssayPageMaker.Made?
    @State private var isMaking = false
    @State private var failed = false

    private var page: EssayPage? { made?.page }

    var body: some View {
        ExperienceSurface {
            HStack(alignment: .center, spacing: 14) {
                if !dynamicTypeSize.isAccessibilitySize {
                    DrawnEssayPage()
                        .opacity(page?.isEmpty == false ? 1 : 0.35)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your page to write from")
                            .font(.headline)
                        if failed {
                            Label {
                                Text("Couldn't make the page. Your Margins are unchanged.")
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppColors.coral)
                            }
                            .font(.footnote)
                            .accessibilityIdentifier("essayPage.problem")
                        } else if let page, !page.isEmpty {
                            Text(countLine(page))
                                .font(.footnote)
                                .foregroundStyle(AppColors.secondaryText)
                        } else if page != nil {
                            Text("Fills up as you leave Margins on these.")
                                .font(.footnote)
                                .foregroundStyle(AppColors.secondaryText)
                        }
                    }
                    // One element for VoiceOver (Design): "Your page to write from, 7 Margins from 3 sources". The
                    // unwritten line and the button stay their own elements.
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(headerLabel)
                    if let page, let unwritten = made?.firstUnwritten, !page.unwritten.isEmpty {
                        Button {
                            model.openItemFromTap(id: unwritten.itemId)
                        } label: {
                            Text(unwrittenLine(page.unwritten.count) + " ›")
                                .font(.footnote)
                                .foregroundStyle(AppColors.evergreen)
                                .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens where you left it, to try writing it out again")
                        .accessibilityIdentifier("essayPage.unwritten")
                    }
                    if let page, !page.isEmpty {
                        makeButton.padding(.top, 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: TaskKey(title: title, members: members, marginCounts: marginCounts)) { await reload() }
        .accessibilityIdentifier("essayPage.card")
    }

    private var makeButton: some View {
        Button(action: make) {
            HStack(spacing: 8) {
                if isMaking { ProgressView().controlSize(.small) }
                Text(isMaking ? "Making the page…" : failed ? "Try again" : "Make the Word file")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 44)
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
            .padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
        .font(.headline)
        .foregroundStyle(AppColors.evergreen)
        .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .disabled(isMaking)
        .accessibilityIdentifier("essayPage.make")
    }

    private func countLine(_ page: EssayPage) -> String {
        let margins = page.marginCount == 1 ? "1 Margin" : "\(page.marginCount) Margins"
        let sources = page.sourceCount == 1 ? "1 source" : "\(page.sourceCount) sources"
        return "\(margins) · \(sources)"
    }

    private func unwrittenLine(_ count: Int) -> String {
        count == 1 ? "1 spoken Margin isn't written out yet" : "\(count) spoken Margins aren't written out yet"
    }

    private struct TaskKey: Equatable {
        let title: String
        let members: [EssayPageMaker.Member]
        /// Each row's Margin count, so the page is read again when a Margin is added or removed.
        let marginCounts: [Int]
    }

    private var headerLabel: String {
        if failed { return "Your page to write from. Couldn't make the page. Your Margins are unchanged." }
        guard let page else { return "Your page to write from" }
        if page.isEmpty { return "Your page to write from. Fills up as you leave Margins on these." }
        let margins = page.marginCount == 1 ? "1 Margin" : "\(page.marginCount) Margins"
        let sources = page.sourceCount == 1 ? "1 source" : "\(page.sourceCount) sources"
        return "Your page to write from, \(margins) from \(sources)"
    }

    private func reload() async {
        guard let store = model.store else { return }
        made = await EssayPageMaker.page(title: title, members: members, store: store)
    }

    private func make() {
        guard let store = model.store, !isMaking else { return }
        isMaking = true
        failed = false
        Task {
            // Read again at the tap, so a Margin written out since the screen opened is on the page.
            let fresh = await EssayPageMaker.page(title: title, members: members, store: store)
            made = fresh
            defer { isMaking = false }
            guard let page = fresh?.page, !page.isEmpty else { return }
            do {
                let url = try await EssayPageMaker.write(page)
                ShareFilePresenter.present(fileURL: url)
            } catch {
                failed = true
                announceToVoiceOver("Couldn't make the page. Your Margins are unchanged.")
            }
        }
    }
}

/// A small page: grey lines, two quoted passages each with a cream Margin under it. The picture of the result.
private struct DrawnEssayPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            line(0.7)
            quote
            margin
            quote
            margin
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(width: 56, height: 70)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(AppColors.border, lineWidth: 0.5))
    }

    private func line(_ fraction: CGFloat, color: Color = AppColors.border) -> some View {
        GeometryReader { proxy in Capsule().fill(color).frame(width: proxy.size.width * fraction, height: 2.5) }
            .frame(height: 2.5)
    }

    private var quote: some View {
        HStack(spacing: 3) {
            Rectangle().fill(AppColors.ochre).frame(width: 2)
            VStack(spacing: 3) { line(1); line(0.8) }
        }
        .frame(height: 9)
    }

    private var margin: some View {
        HStack(spacing: 3) {
            Rectangle().fill(AppColors.ochre).frame(width: 2)
            VStack(spacing: 3) { line(1, color: AppColors.secondaryText); line(0.6, color: AppColors.secondaryText) }
        }
        .padding(2)
        .background(AppColors.captureBackground)
    }
}
