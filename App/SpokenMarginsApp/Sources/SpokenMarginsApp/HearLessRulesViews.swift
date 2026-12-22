import SessionKit
import SwiftUI

/// Rules' **Hear less** group (#5875): Quiet shows, Hidden shows and Episodes passed on, each a row with its count that
/// opens a plain list, newest first, every entry kept, each with its own undo. Hidden when all three are empty. What it
/// lists is `HearLessLedger`, read once from the stores that already hold each kind.
struct HearLessRulesSection: View {
    let model: Gate1AppModel
    let artwork: FollowingArtworkCache
    @ObservedObject private var state = HearLessState.shared

    var body: some View {
        let ledger = state.ledger
        if !ledger.isEmpty {
            Section(HearLessWords.group) {
                if !ledger.quietShows.isEmpty {
                    NavigationLink {
                        HearLessQuietShowsScreen(model: model, artwork: artwork)
                            .miniPlayerKeepOut()
                    } label: {
                        groupRow(HearLessWords.quietShows, count: ledger.quietShows.count,
                                 line: HearLessWords.quietShowsLine(ledger.quietShows.map(\.title)))
                    }
                    .accessibilityIdentifier("rules.hearLess.quiet")
                }
                if !ledger.hiddenShows.isEmpty {
                    NavigationLink {
                        HearLessHiddenShowsScreen(model: model)
                            .miniPlayerKeepOut()
                    } label: {
                        groupRow(HearLessWords.hiddenShows, count: ledger.hiddenShows.count, line: HearLessWords.hiddenShowsLine)
                    }
                    .accessibilityIdentifier("rules.hearLess.hidden")
                }
                if let newest = ledger.passedOn.first {
                    NavigationLink {
                        HearLessPassedOnScreen(model: model)
                            .miniPlayerKeepOut()
                    } label: {
                        groupRow(HearLessWords.passedOn, count: ledger.passedOn.count, line: HearLessWords.newestLine(newest.title))
                    }
                    .accessibilityIdentifier("rules.hearLess.passedOn")
                }
            }
        }
    }

    private func groupRow(_ title: String, count: Int, line: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(AppColors.text)
                Spacer(minLength: 8)
                Text("\(count)").font(.body).foregroundStyle(AppColors.secondaryText)
            }
            Text(line)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .lineLimit(2)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// A Hear less list's frame: plain, bone, inline title; it pops back when its last entry goes.
private struct HearLessListFrame<Content: View>: View {
    let title: String
    let isEmpty: Bool
    let identifier: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List { content() }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: isEmpty) { _, empty in if empty { dismiss() } }
            .accessibilityIdentifier(identifier)
    }
}

/// Rules › Hear less › Quiet shows: each with **Hear as usual**.
struct HearLessQuietShowsScreen: View {
    let model: Gate1AppModel
    let artwork: FollowingArtworkCache
    @ObservedObject private var state = HearLessState.shared

    var body: some View {
        HearLessListFrame(title: HearLessWords.quietShows, isEmpty: state.ledger.quietShows.isEmpty, identifier: "rules.hearLess.quietScreen") {
            ForEach(state.ledger.quietShows) { show in
                CatalogShowRowLayout(artworkURL: artwork.artworkURL(for: show.subscriptionId)) {
                    Text(show.title).font(.headline)
                } control: {
                    hearLessButton(HearLessWords.hearAsUsual, about: show.title) { await model.hearLessHearAsUsual(show) }
                }
                .padding(.vertical, 4)
                .listRowBackground(Color.clear)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(HearLessWords.hearAsUsual) { Task { await model.hearLessHearAsUsual(show) } }
                        .tint(AppColors.swipeEvergreen)
                }
            }
        }
    }
}

/// Rules › Hear less › Hidden shows: each with **Show again**, which lifts the hide and doesn't follow (as before).
struct HearLessHiddenShowsScreen: View {
    let model: Gate1AppModel
    @ObservedObject private var state = HearLessState.shared

    var body: some View {
        HearLessListFrame(title: HearLessWords.hiddenShows, isEmpty: state.ledger.hiddenShows.isEmpty, identifier: "rules.hearLess.hiddenScreen") {
            Section {
                ForEach(state.ledger.hiddenShows) { show in
                    HearLessHiddenShowRow(title: show.title, artworkURL: show.artworkURL, hiddenAt: show.hiddenAt) {
                        await model.hearLessShowAgain(show)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(HearLessWords.showAgain) { Task { await model.hearLessShowAgain(show) } }
                            .tint(AppColors.swipeEvergreen)
                    }
                }
            } footer: {
                Text(CatalogPackWords.notForMeScreenFooter).font(.footnote)
            }
        }
    }
}

/// One hidden show, the same row in Rules and in the catalog drawer's Hidden shows.
struct HearLessHiddenShowRow: View {
    let title: String
    let artworkURL: String?
    let hiddenAt: Date
    let showAgain: @MainActor () async -> Void

    var body: some View {
        CatalogShowRowLayout(artworkURL: artworkURL.flatMap(URL.init(string:))) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(HearLessWords.hiddenOn(hiddenAt)).font(.caption).foregroundStyle(AppColors.secondaryText)
            }
        } control: {
            hearLessButton(HearLessWords.showAgain, about: title, action: showAgain)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.clear)
    }
}

/// Rules › Hear less › Episodes passed on: title, show and date, with **Bring back**. Older Show less marks are listed
/// here too, once per episode.
struct HearLessPassedOnScreen: View {
    let model: Gate1AppModel
    @ObservedObject private var state = HearLessState.shared

    var body: some View {
        HearLessListFrame(title: HearLessWords.passedOn, isEmpty: state.ledger.passedOn.isEmpty, identifier: "rules.hearLess.passedOnScreen") {
            ForEach(state.ledger.passedOn) { row in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.headline).foregroundStyle(AppColors.text).lineLimit(3)
                        Text([row.showTitle, row.at.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    hearLessButton(HearLessWords.bringBack, about: row.title) { await model.hearLessBringBack(row) }
                }
                .padding(.vertical, 4)
                .listRowBackground(Color.clear)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(HearLessWords.bringBack) { Task { await model.hearLessBringBack(row) } }
                        .tint(AppColors.swipeEvergreen)
                }
            }
        }
    }
}

/// A list entry's one undo button, at least 44 pt, naming its entry for VoiceOver.
@MainActor
private func hearLessButton(_ title: String, about name: String, action: @escaping @MainActor () async -> Void) -> some View {
    Button {
        Task { await action() }
    } label: {
        Text(title).frame(minHeight: 44).contentShape(Rectangle())
    }
    .buttonStyle(.bordered)
    .accessibilityLabel("\(title), \(name)")
}
