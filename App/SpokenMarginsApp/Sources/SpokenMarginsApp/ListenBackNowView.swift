import SessionKit
import SwiftUI

/// Now Playing's Now pane while the week plays (#5630): the Margin being heard, with its source and place, its words,
/// a friend's reply under it, and "Keep listening here". At the end, "That's your week" and the thoughts added.
/// The panes, the control row and Add a Margin are the player's own; a Margin added here is a thought on the source.
struct ListenBackNowView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var week = ListenBackWeek.shared
    @State private var playbackTick = 0 // the lead-in countdown follows the playhead
    @State private var notebook: MarginsReadingTarget?
    @State private var noteURL: URL?
    @State private var makingNote = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let _ = playbackTick
        let at = model.snapshot.currentMediaTimeMs ?? 0
        VStack(alignment: .leading, spacing: 16) {
            if let episode = week.episode {
                if model.snapshot.phase == .finished || at >= episode.durationMs - 1_000 {
                    end(episode)
                } else {
                    margin(episode, at: at)
                }
            } else {
                Text(model.selectedItem.title)
                    .font(.system(.largeTitle, design: .serif).weight(.bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
        .trackedSheet(item: $notebook) { target in
            MarginsReadingView(itemId: target.itemId, itemTitle: target.itemTitle).environmentObject(model)
        }
        .fileShareSheet($noteURL)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("listenBack.now")
    }

    // MARK: One Margin

    @ViewBuilder private func margin(_ episode: ListenBackHistory.Episode, at: Int) -> some View {
        let number = episode.marginNumber(atMs: at)
        let id = episode.marginIds.indices.contains(number - 1) ? episode.marginIds[number - 1] : nil
        let row = id.flatMap { ListenBackWeek.row($0, in: model) }
        let kept = week.keptRows(model: model).count
        eyebrow("LISTEN BACK · \(number) OF \(episode.marginIds.count)" + (kept > 0 ? " · \(kept) KEPT" : ""))
            .contentTransition(.numericText())
            .motionAnimation(.easeOut(duration: 0.3), value: kept)
        Text(row?.itemTitle ?? model.selectedItem.title)
            .font(.system(.largeTitle, design: .serif).weight(.bold))
            .foregroundStyle(.white)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        if let row {
            Text(placeLine(row))
                .font(.subheadline)
                .foregroundStyle(AppColors.watchSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let mate = similarMate(of: row, episode: episode) {
                Label("Goes with your Margin on \(mate)", systemImage: "arrow.left.and.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppColors.listeningAccent)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("listenBack.thread")
            }
            // At accessibility sizes the card can fill the pane, which would push Keep and Next behind the player's dock
            // (Test Desk look on b8d4275), so there they come first, above the card.
            if typeSize.isAccessibilitySize { sortButtons(row) }
            marginCard(row, episode: episode, number: number, at: at)
            if !typeSize.isAccessibilitySize { sortButtons(row) }
            ForEach(ListenBackWeek.replies(to: row.interjection, in: model.sharedMarginRows), id: \.id) { reply in
                replyCard(name: reply.layer.displayLabel ?? "A friend", words: reply.interjection.approvedTranscript)
            }
            if canKeepListening(row) {
                // "Play from here", not "Keep listening here": Keep now sorts the Margin (#6353), and two "Keep"s
                // side by side would be read as one.
                Button { MarginMomentTap.start(row, model: model, fromLeadIn: true) } label: {
                    Label("Play from here", systemImage: "play.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppColors.listeningAccent)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Keep listening to \(row.itemTitle) from just before this Margin")
                .accessibilityIdentifier("listenBack.keepListening")
            }
        }
    }

    /// Keep and Next under the Margin being heard (#6353). Keep is the one action; letting a Margin play on, or Next,
    /// lets it go. Side by side, stacked at accessibility sizes so neither label is cut.
    @ViewBuilder private func sortButtons(_ row: MarginRow) -> some View {
        let kept = week.isKept(row)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Button { week.toggleKeep(row) } label: {
                Label(kept ? "Kept" : "Keep", systemImage: kept ? "bookmark.fill" : "bookmark")
                    .font(.headline)
                    .foregroundStyle(AppColors.listeningAccent)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(AppColors.listeningAccent.opacity(kept ? 0.30 : 0.18),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(kept ? "Kept" : "Keep")
            .accessibilityHint(kept ? "Takes it back" : "Keeps this Margin for the note at the end of your week")
            .accessibilityAddTraits(kept ? .isSelected : [])
            .accessibilityIdentifier("listenBack.keep")
            Button { week.next(model: model) } label: {
                Label("Next", systemImage: "forward.end")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.35), lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Goes on to your next Margin")
            .accessibilityIdentifier("listenBack.next")
        }
        .sensoryFeedback(.selection, trigger: kept)
    }

    /// The source of the first other Margin in this one's thread, for "Goes with your Margin on Hard Fork".
    private func similarMate(of row: MarginRow, episode: ListenBackHistory.Episode) -> String? {
        guard let mate = episode.similarMates(of: ListenBackItem.marginKey(row.interjection)).first,
              let mateRow = ListenBackWeek.row(mate, in: model) else { return nil }
        let source = model.libraryItems.first { $0.id == mateRow.interjection.itemId }?.sourceTitle?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (source?.isEmpty == false ? source : nil) ?? mateRow.itemTitle
    }

    private func marginCard(_ row: MarginRow, episode: ListenBackHistory.Episode, number: Int, at: Int) -> some View {
        let words = row.fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(AppColors.ochre).frame(width: 4).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform").accessibilityHidden(true)
                    Text(meta(row, episode: episode, number: number, at: at))
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AppColors.ochreText)
                Text(words.isEmpty ? MarginsReadingView.wordsComing : words)
                    .font(.system(size: 18, design: .serif))
                    .foregroundStyle(AppColors.interjectText)
                    .fixedSize(horizontal: false, vertical: true)
                if week.thoughtAnswering == ListenBackItem.marginKey(row.interjection) {
                    Text("✓ Thought saved")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppColors.evergreen)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .accessibilityIdentifier("listenBack.thoughtSaved")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func replyCard(name: String, words: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(AppColors.plum).frame(width: 4).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("\(name) replied").font(.footnote.weight(.semibold)).foregroundStyle(AppColors.plum)
                Text(words).font(.system(.body, design: .serif)).foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// "The episode, then your Margin in 0:06" during the lead-in; then "Your Margin · 0:24", or "You wrote".
    private func meta(_ row: MarginRow, episode: ListenBackHistory.Episode, number: Int, at: Int) -> String {
        let voiceStart = episode.voiceStartsMs.indices.contains(number - 1) ? episode.voiceStartsMs[number - 1] : nil
        // With no lead-in it opens on the second form (Design): the source's name and chapter are read, not a lead-in.
        if let voiceStart, at < voiceStart, !episode.hasNoLeadIn(ListenBackItem.marginKey(row.interjection)) {
            return "\(leadInNoun(row)), then your Margin in \(Self.clock(voiceStart - at))"
        }
        if row.isWritten { return "You wrote" }
        return "Your Margin · \(Self.clock(max(0, at - (voiceStart ?? at))))"
    }

    private func leadInNoun(_ row: MarginRow) -> String {
        if row.interjection.replyTo != nil { return "The reply" }
        switch model.libraryItems.first(where: { $0.id == row.interjection.itemId })?.mediaType.lowercased() {
        case "podcast", "audiobook": return "The episode"
        case "pdf": return "The PDF"
        default: return "The article"
        }
    }

    /// "Planet Money · Ch. 3 · 21:03 · Sunday": the show or site, the place line and the day it was made.
    private func placeLine(_ row: MarginRow) -> String {
        let weekday = DateFormatter()
        weekday.setLocalizedDateFormatFromTemplate("EEEE")
        let source = model.libraryItems.first { $0.id == row.interjection.itemId }?.sourceTitle
        // An own reply reads "Your reply to Sam" there (Design), as the week's chapter does.
        let place = ListenBackWeek.replyName(to: row.interjection, model: model).map { "Your reply to \($0)" }
            ?? (row.interjection.hasPlace ? row.placeDescription() : nil)
        return [source, place, weekday.string(from: row.interjection.createdAt)]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Hidden when the source is gone, is an outside book, or the Margin is on an AI reply.
    private func canKeepListening(_ row: MarginRow) -> Bool {
        let itemId = row.interjection.itemId
        return row.interjection.targetType == .item
            && model.libraryItems.contains { $0.id == itemId }
            && OutsideBookShelf.shared.index?.entry(itemId: itemId) == nil
            && MarginRowTap.action(for: row.interjection) == .playMoment
    }

    // MARK: The end

    @ViewBuilder private func end(_ episode: ListenBackHistory.Episode) -> some View {
        let thoughts = week.thoughts(model: model)
        eyebrow("LISTEN BACK · \(ListenBackItem.dateRange(weekStart: episode.weekStart, weekEnd: episode.weekEnd).uppercased())")
        Text("That's your week")
            .font(.system(.largeTitle, design: .serif).weight(.bold))
            .foregroundStyle(.white)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .accessibilityAddTraits(.isHeader)
        let kept = week.keptRows(model: model)
        Text([ListenBackSort.endLine(heard: episode.marginIds.count, kept: kept.count),
              thoughts.isEmpty ? nil : "\(thoughts.count) \(thoughts.count == 1 ? "thought" : "thoughts") added"]
                .compactMap { $0 }.joined(separator: " · "))
            .font(.subheadline)
            .foregroundStyle(AppColors.watchSecondary)
        keptSection(kept, episode: episode)
        ForEach(thoughts) { row in
            Button { notebook = MarginsReadingTarget(itemId: row.interjection.itemId, itemTitle: row.itemTitle) } label: {
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 2).fill(AppColors.ochre).frame(width: 4).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text([row.itemTitle, row.interjection.hasPlace ? row.placeDescription() : "", "today"]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.footnote.weight(.semibold)).foregroundStyle(AppColors.ochreText)
                        Text(row.fullText.isEmpty ? MarginsReadingView.wordsComing : row.fullText)
                            .font(.system(.body, design: .serif)).foregroundStyle(AppColors.interjectText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens its Margins")
        }
    }

    /// The kept Margins, the ones that go together first, and "Make a note of 3 kept" (#6353). Nothing when none was kept.
    @ViewBuilder private func keptSection(_ kept: [MarginRow], episode: ListenBackHistory.Episode) -> some View {
        if !kept.isEmpty {
            let entries = kept.map {
                WeekKeptNote.Entry(marginId: ListenBackItem.marginKey($0.interjection), sourceTitle: $0.itemTitle,
                                   placeLine: nil, words: $0.fullText, createdAt: $0.interjection.createdAt)
            }
            let groups = WeekKeptNote.groups(kept: entries, similarGroups: episode.similarGroups ?? [])
            let byKey = Dictionary(kept.map { (ListenBackItem.marginKey($0.interjection), $0) }, uniquingKeysWith: { a, _ in a })
            // First, under the line that counts them: below the cards it sat behind the player's dock (Test Desk look on b8d4275).
            Button {
                guard !makingNote else { return }
                makingNote = true
                Task {
                    noteURL = await week.keptNoteURL(model: model)
                    makingNote = false
                }
            } label: {
                Label("Make a note of \(kept.count) kept", systemImage: "doc.text")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(AppColors.primaryAction, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(makingNote)
            .accessibilityHint("Shares one note of the Margins you kept, to your notes app")
            .accessibilityIdentifier("listenBack.makeNote")
            ForEach(Array(groups.together.enumerated()), id: \.offset) { _, group in
                eyebrow("GOES TOGETHER")
                VStack(spacing: 6) {
                    ForEach(Array(group.enumerated()), id: \.element.marginId) { index, entry in
                        if index > 0 {
                            Image(systemName: "arrow.left.and.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppColors.listeningAccent)
                                .accessibilityHidden(true)
                        }
                        if let row = byKey[entry.marginId] { keptCard(row) }
                    }
                }
            }
            if !groups.alone.isEmpty {
                if !groups.together.isEmpty { eyebrow("KEPT") }
                ForEach(groups.alone, id: \.marginId) { entry in
                    if let row = byKey[entry.marginId] { keptCard(row) }
                }
            }
        }
    }

    /// A kept Margin at the end of the week: its source and words; a tap opens its Margins.
    private func keptCard(_ row: MarginRow) -> some View {
        Button { notebook = MarginsReadingTarget(itemId: row.interjection.itemId, itemTitle: row.itemTitle) } label: {
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2).fill(AppColors.ochre).frame(width: 4).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text([row.itemTitle, row.interjection.hasPlace ? row.placeDescription() : ""]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.footnote.weight(.semibold)).foregroundStyle(AppColors.ochreText)
                    Text(row.fullText.isEmpty ? MarginsReadingView.wordsComing : row.fullText)
                        .font(.system(.body, design: .serif)).foregroundStyle(AppColors.interjectText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens its Margins")
        .accessibilityIdentifier("listenBack.kept")
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.bold))
            .tracking(1.15)
            .foregroundStyle(AppColors.listeningAccent)
            .accessibilityLabel(text.capitalized)
    }

    static func clock(_ ms: Int) -> String {
        let seconds = max(0, ms) / 1_000
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}
