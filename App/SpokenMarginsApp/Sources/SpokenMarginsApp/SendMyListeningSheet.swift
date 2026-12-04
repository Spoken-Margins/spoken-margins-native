import SessionKit
import SwiftUI

/// **Send my listening** (#4050): the file for the listener's AI shown as a picture, one switch for their Margins' words,
/// and **Send to my AI**, which builds the file off the main actor and opens the share sheet. Only a finished share
/// starts waiting for a reply; a cancelled one leaves the sheet open.
struct SendMyListeningSheet: View {
    let model: Gate1AppModel
    var artwork = FollowingArtworkCache()

    @AppStorage(AIRulesState.includeMarginWordsKey) private var includeMarginWords = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var built: (words: Bool, file: ListeningReviewFile.Built)?
    @State private var isPreparing = false
    @State private var failed = false
    @State private var isViewingFile = false
    /// The height the sheet needs to show everything without scrolling, measured from the scroll view.
    @State private var neededHeight: CGFloat = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(AIRulesWords.sheetTitle)
                        .font(.system(.title2, design: .serif).weight(.bold))
                        .foregroundStyle(AppColors.text)
                        .accessibilityAddTraits(.isHeader)
                    if let summary = built?.file.summary {
                        ListeningFilePicture(summary: summary, includesMarginWords: includeMarginWords, artwork: artwork) { isViewingFile = true }
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                    }
                    Toggle(AIRulesWords.includeMarginWords, isOn: $includeMarginWords)
                        .tint(AppColors.evergreen)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityIdentifier("sendListening.includeWords")
                    Text(AIRulesWords.footnote)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                    if !dynamicTypeSize.isAccessibilitySize { sendButton }
                }
                .padding(20)
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
            } action: { _, height in
                neededHeight = height.rounded(.up)
            }
            .miniPlayerKeepOut()
            .safeAreaInset(edge: .bottom) {
                if dynamicTypeSize.isAccessibilitySize { sendButton.padding(.horizontal, 20).padding(.bottom, 8).background(AppColors.bone) }
            }
            .background(AppColors.bone)
            .navigationDestination(isPresented: $isViewingFile) {
                ScrollView([.vertical, .horizontal]) {
                    Text(built?.file.markdown ?? "")
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(AppColors.text)
                        .textSelection(.enabled)
                        .padding(16)
                }
                .background(AppColors.bone)
                .navigationTitle(AIRulesWords.fileScreenTitle)
                .navigationBarTitleDisplayMode(.inline)
                .miniPlayerKeepOut()
                .accessibilityIdentifier("sendListening.file")
            }
        }
        .presentationDragIndicator(.visible)
        .presentationDetents(detents)
        .task(id: includeMarginWords) {
            let words = includeMarginWords
            if let file = await model.buildListeningReview(includeMarginWords: words), words == includeMarginWords {
                built = (words, file)
            }
        }
        .accessibilityIdentifier("sendListening.sheet")
    }

    /// On iPhone the sheet is as tall as what it holds (a height above the screen's is held to the largest the system
    /// allows, which then scrolls); the file screen uses the full height. On iPad it is a form sheet, which ignores these.
    private var detents: Set<PresentationDetent> {
        guard neededHeight > 0, !isViewingFile else { return [.large] }
        return [.height(neededHeight)]
    }

    private var sendButton: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: send) {
                HStack(spacing: 8) {
                    if isPreparing { ProgressView().tint(AppColors.onEvergreen).accessibilityHidden(true) } else { Image(systemName: "arrow.up") }
                    Text(isPreparing ? AIRulesWords.preparing : AIRulesWords.send)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isPreparing)
            .accessibilityIdentifier("sendListening.send")
            if failed { AIRulesRefusal(message: AIRulesWords.makeFailed) }
        }
    }

    /// Builds the file for the switch as it is now (a double tap acts once), writes it and opens the share sheet.
    private func send() {
        guard !isPreparing else { return }
        isPreparing = true
        failed = false
        AccessibilityNotification.Announcement(AIRulesWords.preparingSpoken).post()
        let words = includeMarginWords
        Task { @MainActor in
            var file = built?.words == words ? built?.file : nil
            if file == nil { file = await model.buildListeningReview(includeMarginWords: words) }
            let url: URL? = if let file { await model.writeListeningReviewFile(file) } else { nil }
            isPreparing = false
            guard let url else {
                failed = true
                return
            }
            #if canImport(UIKit)
            ShareFilePresenter.present(items: [url]) { (completed: Bool) in
                guard completed else { return }
                AIRulesState.shared.noteSent()
                dismiss()
            }
            #endif
        }
    }
}

/// The file as a picture (#4050): the period, the counts, the shows with the most items, the newest Margins as chips
/// (words only when the switch is on) and the instructions line. One element for VoiceOver, with View as its action.
private struct ListeningFilePicture: View {
    let summary: ListeningReviewSummary
    let includesMarginWords: Bool
    let artwork: FollowingArtworkCache
    let view: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(AIRulesWords.eyebrow(from: summary.from, to: summary.to))
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(AppColors.secondaryText)
                Spacer(minLength: 8)
                Button(action: view) {
                    Text("\(AIRulesWords.view) ›").font(.system(size: 12, weight: .medium)).foregroundStyle(AppColors.evergreen)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sendListening.view")
            }
            .riseIn(delay: rowDelay(0))
            HStack(spacing: 14) {
                count(summary.played, "played")
                count(summary.shows, summary.shows == 1 ? "show" : "shows")
                count(summary.margins, summary.margins == 1 ? "Margin" : "Margins")
            }
            .riseIn(delay: rowDelay(1))
            ForEach(Array(summary.topShows.enumerated()), id: \.element.id) { index, show in
                HStack(spacing: 8) {
                    ShowArtworkView(url: artwork.artworkURL(for: show.id), title: show.title, size: 22, cornerRadius: 5)
                    Text(show.title).font(.subheadline).foregroundStyle(AppColors.text).lineLimit(1)
                    Spacer(minLength: 6)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(AppColors.border)
                            Capsule().fill(AppColors.evergreen)
                                .frame(width: proxy.size.width * CGFloat(show.finished) / CGFloat(max(1, show.total)))
                        }
                    }
                    .frame(width: 44, height: 8)
                    Text(AIRulesWords.finished(show.finished, of: show.total))
                        .font(.caption)
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize()
                }
                .riseIn(delay: rowDelay(2 + index))
            }
            if summary.margins > 0 {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(Array(chipTexts.enumerated()), id: \.offset) { _, words in chip(words) }
                }
                .motionAnimation(.easeInOut(duration: 0.3), value: includesMarginWords)
                .riseIn(delay: rowDelay(2 + summary.topShows.count))
            }
            VStack(alignment: .leading, spacing: 6) {
                Line().stroke(AppColors.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3])).frame(height: 1)
                Label(AIRulesWords.howToWrite, systemImage: "quote.opening")
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
            }
            .riseIn(delay: rowDelay(3 + summary.topShows.count))
        }
        .padding(14)
        .background(AppColors.bone, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppColors.border) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AIRulesWords.pictureSpoken(summary, includesMarginWords: includesMarginWords))
        .accessibilityAction(named: AIRulesWords.view, view)
        .accessibilityIdentifier("sendListening.picture")
    }

    /// The rows rise in 0.12 s apart when the sheet opens (Design, Send my listening).
    private func rowDelay(_ row: Int) -> Double { 0.12 * Double(row) }

    /// Up to three chips: the newest Margins' first words when the switch is on, redacted bars when it is off.
    private var chipTexts: [String?] {
        let shown = max(1, min(3, summary.margins))
        if !includesMarginWords { return Array(repeating: nil, count: shown) }
        let words = summary.newestMarginWords.prefix(3).map { Optional($0) }
        return words.isEmpty ? Array(repeating: nil, count: shown) : Array(words)
    }

    private func count(_ value: Int, _ word: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(value)").font(.system(size: 15, weight: .semibold)).foregroundStyle(AppColors.text)
            Text(word).font(.subheadline).foregroundStyle(AppColors.secondaryText)
        }
    }

    private func chip(_ words: String?) -> some View {
        HStack(alignment: .top, spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5).fill(AppColors.ochre).frame(width: 3)
            if let words {
                Text("“\(words)”").font(.caption).foregroundStyle(AppColors.interjectText).lineLimit(2)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    // Redacted words: neutral bars, not text.
                    Capsule().fill(AppColors.border).frame(height: 5)
                    Capsule().fill(AppColors.border).frame(width: 30, height: 5)
                }
                .padding(.vertical, 3)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }
}
