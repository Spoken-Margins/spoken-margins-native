import SessionKit
import SwiftUI

/// **What next?** at the foot of a research collection (#5872, Design "Flow" 7): what this round sends (the topic, which
/// sources were heard and how far, the listener's own Margins on the collection with their words behind one switch, and
/// the stops passed by with Next Stop), and **Send to My AI**, which copies the prompt and opens the share sheet. No
/// paste here: the reply comes back the one way every reply does (Your AI's paste, the Library card, Files, Quick
/// Folder) and lands as "<topic>, round 2". A friend's Margins never go.
struct ResearchWhatNextSheet: View {
    let model: Gate1AppModel
    let row: LibraryCollectionRow
    let trail: CollectionStopTrail

    /// On by default here: the listener's own words are what this round is about (Design "Screens").
    @AppStorage("researchWhatNext.includeMarginWords") private var includeMarginWords = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name)
                            .font(.headline)
                            .foregroundStyle(AppColors.text)
                        Text(ResearchNextRound.sourcesLine(sources))
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                    Toggle(isOn: $includeMarginWords) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(margins.count == 1 ? "Your 1 Margin here" : "Your \(margins.count) Margins here")
                            Text(includeMarginWords ? "With their words" : "Where they are, not their words")
                                .font(.footnote)
                                .foregroundStyle(AppColors.secondaryText)
                        }
                    }
                    .tint(AppColors.evergreen)
                    .disabled(margins.isEmpty)
                    .accessibilityIdentifier("whatNext.includeWords")
                    if !trail.stops.isEmpty {
                        LabeledContent("Stops you skipped", value: "\(skipped.count) of \(trail.count)")
                            .accessibilityIdentifier("whatNext.skipped")
                    }
                }
                Section {
                    Button(action: send) {
                        Label(ResearchNextRound.sendTitle, systemImage: "paperplane")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("whatNext.send")
                } footer: {
                    Text("Your AI's reply comes back the usual way: Paste Your AI's Reply in Your AI, or the Library's card.")
                }
            }
            .miniPlayerKeepOut()
            .navigationTitle(ResearchNextRound.sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("whatNext.close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("whatNext.sheet")
    }

    private var finished: Set<String> { Set(trail.sources.filter(\.isFinished).map(\.itemID)) }

    private var sources: [ResearchNextRound.Source] {
        row.progress.entries.map { entry in
            let isFinished = entry.state == .finished
            return ResearchNextRound.Source(
                title: entry.row.title, url: entry.row.sourceLinkIsRestricted ? nil : entry.row.sourceURL,
                percentHeard: isFinished ? 100 : (entry.row.continuationProgressPercent ?? 0), isFinished: isFinished)
        }
    }

    /// The listener's own Margins on the collection's sources, oldest first.
    private var margins: [ResearchNextRound.Margin] {
        let titles = Dictionary(row.progress.entries.map { ($0.itemID, $0.row.title) }, uniquingKeysWith: { first, _ in first })
        return model.marginRows.map(\.interjection)
            .filter { titles[$0.itemId] != nil }
            .sorted { $0.createdAt < $1.createdAt }
            .map { margin in
                ResearchNextRound.Margin(
                    sourceTitle: titles[margin.itemId] ?? "",
                    words: margin.displayText ?? margin.cleanedTranscript ?? margin.transcript, minutesIn: nil)
            }
    }

    /// The stops the listener moved past with Next Stop on this trail.
    private var skipped: [ResearchNextRound.Skipped] {
        let ids = StopTrailState.shared.skippedStopIDs(in: trail.collectionID)
        let titles = Dictionary(row.progress.entries.map { ($0.itemID, $0.row.title) }, uniquingKeysWith: { first, _ in first })
        return trail.stops.filter { ids.contains($0.id) }.map {
            ResearchNextRound.Skipped(sourceTitle: titles[$0.itemID] ?? "", note: $0.note)
        }
    }

    /// The stops whose quotes weren't found in this copy (#6471), so the AI can quote them again or drop them.
    private var notFound: [ResearchNextRound.NotFound] {
        let titles = Dictionary(row.progress.entries.map { ($0.itemID, $0.row.title) }, uniquingKeysWith: { first, _ in first })
        return ResearchNextRound.notFound(in: trail, titles: titles)
    }

    /// Copies the round's prompt, starts expecting the reply, and opens the share sheet with it.
    private func send() {
        let prompt = ResearchNextRound.make(
            topic: row.name, by: model.stopTrailContributor(for: row), sources: sources, margins: margins,
            skipped: skipped, notFound: notFound, includesMarginWords: includeMarginWords)
        #if canImport(UIKit)
        UIPasteboard.general.string = prompt
        AIReplyExpectation.start(changeCount: UIPasteboard.general.changeCount)
        ShareFilePresenter.present(items: [prompt]) { (completed: Bool) in
            AIReplyExpectation.recordChangeCount(UIPasteboard.general.changeCount)
            if completed { dismiss() }
        }
        #endif
    }
}
