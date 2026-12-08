import SwiftUI

/// A paragraph mark for paragraph skips; a text glyph for other configured text units.
struct PlaybackTextSkipIcon: View {
    enum Direction { case backward, forward }
    let direction: Direction
    let unit: String

    /// The largest size the icon grows to: `PlayerDockLayout.textSkipIconCap`, where its tested width still fits Now's circle.
    static let cap: DynamicTypeSize = .xxxLarge

    var body: some View {
        HStack(spacing: 3) {
            if direction == .backward { Image(systemName: "chevron.left").font(.caption.bold()) }
            if unit == "paragraph" {
                Text("¶")
            } else {
                Image(systemName: "text.alignleft")
            }
            if direction == .forward { Image(systemName: "chevron.right").font(.caption.bold()) }
        }
        // A chevron beside the lines is wider than a single glyph: at accessibility5 on Now it outgrew the 62 pt circle,
        // which cut both arrowheads off (#5979). It stops growing where it still fits; the compact transport caps it
        // smaller still (`CompactTransportGlyph`).
        .dynamicTypeSize(...Self.cap)
        .accessibilityHidden(true) // The transport button retains its unit-specific spoken label.
    }
}

#Preview("Text skip units") {
    HStack {
        PlaybackTextSkipIcon(direction: .backward, unit: "paragraph")
        PlaybackTextSkipIcon(direction: .forward, unit: "paragraph")
        PlaybackTextSkipIcon(direction: .forward, unit: "sentence")
    }
    .font(.title2)
    .padding()
}
