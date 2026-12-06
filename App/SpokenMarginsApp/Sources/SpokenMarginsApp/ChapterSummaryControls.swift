import SwiftUI
import SessionKit

/// The Chapters card's heading row for an episode with publisher chapters (#2060): the heading, then the Summarize
/// button or the "✦ Summaries by on-device AI" tag, and one reason line under it. At accessibility sizes the button
/// drops under the heading at full width.
struct ChapterSummaryHeading: View {
    let state: ChapterSummaryButtonState
    let downloadFraction: Double?
    let summarize: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    heading
                    Spacer(minLength: 8)
                    control
                }
                VStack(alignment: .leading, spacing: 8) {
                    heading
                    control.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(minHeight: 44)
            if let reason = state.reasonLine {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("item.chapterSummaries.reason")
            }
        }
    }

    private var heading: some View {
        Text("Chapters")
            .font(.system(.title3, design: .serif).weight(.bold))
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var control: some View {
        switch state.kind {
        case .hidden:
            EmptyView()
        case .done:
            Label {
                Text(ChapterSummaryButtonState.tagText)
            } icon: {
                Image(systemName: "sparkles").foregroundStyle(AppColors.evergreen)
            }
            .font(.footnote)
            .foregroundStyle(AppColors.secondaryText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ChapterSummaryButtonState.tagAccessibilityLabel)
            .accessibilityIdentifier("item.chapterSummaries.tag")
        default:
            Button(action: summarize) {
                HStack(spacing: 6) {
                    glyph
                    Text(state.label ?? "")
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(AppColors.evergreen)
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .background(AppColors.softGreen, in: Capsule())
                .expandedHitArea(vertical: 5)
            }
            .buttonStyle(.plain)
            .disabled(!state.isTappable)
            .accessibilityLabel(state.accessibilityLabel ?? "")
            .accessibilityAddTraits(state.isWorking ? .updatesFrequently : [])
            .accessibilityIdentifier("item.chapterSummaries.button")
        }
    }

    @ViewBuilder
    private var glyph: some View {
        if state.isWorking {
            let fraction = state.ringFraction(downloadFraction: downloadFraction)
            // A new ring when it switches between filling and spinning, so the spin starts on its own appearance.
            ChapterSummaryRing(fraction: fraction)
                .id(fraction == nil)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        } else {
            Image(systemName: state.kind == .tryAgain ? "arrow.clockwise" : "sparkles")
                .accessibilityHidden(true)
        }
    }
}

/// The button's 16 pt ring: filled by a fraction when one is known, spinning otherwise (still under Reduce Motion).
private struct ChapterSummaryRing: View {
    let fraction: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle().stroke(AppColors.evergreen.opacity(0.25), lineWidth: 2)
            Circle()
                .trim(from: 0, to: fraction.map { max(0.04, $0) } ?? 0.3)
                .stroke(AppColors.evergreen, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .rotationEffect(.degrees(fraction == nil && spinning ? 360 : 0))
        }
        .onAppear {
            guard fraction == nil, !reduceMotion else { return }
            withMotion(.linear(duration: 1).repeatForever(autoreverses: false)) { spinning = true }
        }
    }
}

/// One publisher chapter on the item screen (#2060): the exact start, the publisher's title, and under it the one slot
/// (the publisher's description, else the on-device sentence, else nothing). The row being written shows two
/// shimmering bars. VoiceOver reads the row as one element whose default action plays from the chapter.
struct ChapterSummaryRow: View {
    let chapter: MediaTimelineChapter
    let detail: String?
    let isBeingWritten: Bool
    let play: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: play) {
            GutterRow(gutterWidth: 52, alignment: .firstTextBaseline, spacing: 12) {
                Text(formatPlaybackTime(chapter.startMs))
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(AppColors.evergreen)
            } content: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(chapter.title)
                            .font(.headline)
                            .foregroundStyle(AppColors.text)
                            .multilineTextAlignment(.leading)
                        if let detail {
                            Text(detail)
                                .font(.footnote)
                                .foregroundStyle(AppColors.secondaryText)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .transition(.opacity.combined(with: .offset(y: 8)))
                        } else if isBeingWritten {
                            ChapterSummaryPlaceholder()
                        }
                    }
                    Spacer()
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "play.fill")
                            .foregroundStyle(AppColors.evergreen)
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(minHeight: 52)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ChapterRowSpeech.label(title: chapter.title, startMs: chapter.startMs, detail: detail))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("mediaChapter.jump.\(chapter.id)")
    }
}

/// Two 9 pt bars, 92% and 58% wide, that shimmer while the chapter's sentence is written; still under Reduce Motion.
private struct ChapterSummaryPlaceholder: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 4.5).frame(width: geometry.size.width * 0.92, height: 9)
                RoundedRectangle(cornerRadius: 4.5).frame(width: geometry.size.width * 0.58, height: 9)
            }
            .foregroundStyle(AppColors.secondaryText.opacity(dim ? 0.12 : 0.24))
        }
        .frame(height: 23)
        .padding(.top, 3)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withMotion(.easeInOut(duration: 0.9).repeatForever()) { dim = true }
        }
    }
}
