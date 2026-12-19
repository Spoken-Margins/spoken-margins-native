import SessionKit
import SwiftUI

/// Under a research collection's row (#5872, Design "Screens"): one ochre dot per stop in the source (a filled dot, or a
/// ring for a stop the AI says you've heard explained before), at most eight then "+N", and the words
/// "4 stops · 1 heard before", "2 stops · 1 not found" or "Stops waiting". The dots are a picture of the words, which
/// carry the meaning on their own (never shape or colour alone); VoiceOver hears "4 stops, 1 you've heard before".
struct CollectionStopDotsRow: View {
    let source: CollectionStopTrail.Source
    let line: String

    var body: some View {
        HStack(spacing: 8) {
            if !source.stops.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(source.stops.prefix(CollectionStopTrail.maxDots))) { stop in
                        Circle()
                            .strokeBorder(AppColors.ochreText, lineWidth: 1.5)
                            .background(Circle().fill(stop.heard ? Color.clear : AppColors.ochreText))
                            .frame(width: 8, height: 8)
                    }
                    if source.stops.count > CollectionStopTrail.maxDots {
                        Text("+\(source.stops.count - CollectionStopTrail.maxDots)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(AppColors.secondaryText)
                    }
                }
                .accessibilityHidden(true)
            }
            Text(line)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CollectionStopTrail.rowAccessibility(source) ?? line)
        .accessibilityIdentifier("library.collection.stops")
    }
}

/// Under a collection's row, the AI's one line on why it chose that source (#6467, Design on the issue): "Why:" in
/// semibold, then the line, in the stop line's footnote style and inset. It wraps and is never cut short (the list caps
/// it at 160 characters). VoiceOver hears "Why Claude chose it: …". A row whose entry gave no line shows nothing here.
struct CollectionEntryWhyRow: View {
    let why: String
    let by: String?

    var body: some View {
        (Text(CollectionEntryWhys.label).fontWeight(.semibold) + Text(" " + why))
            .font(.footnote)
            .foregroundStyle(AppColors.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(CollectionEntryWhys.accessibilityLabel(why, by: by))
            .accessibilityIdentifier("library.collection.why")
    }
}
