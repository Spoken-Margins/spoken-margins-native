import SwiftUI
import WidgetKit

/// The watch-face complication (#5621): the app's mark, one tap from the face into the Watch app's recorder. A launcher
/// with no live state (Design default 1): it shows the same thing all day, so it never goes stale on the face. Every
/// family carries `WatchOneTapRecord.url`, which the Watch app reads as "start a Margin".
struct RecordMarginWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchOneTapRecord.widgetKind, provider: RecordMarginProvider()) { _ in
            RecordMarginComplication()
                .widgetURL(WatchOneTapRecord.url)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Spoken Margins")
        .description("Record a Margin in one tap.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct RecordMarginEntry: TimelineEntry {
    let date: Date
}

/// One entry that never changes.
struct RecordMarginProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecordMarginEntry { RecordMarginEntry(date: Date()) }

    func getSnapshot(in context: Context, completion: @escaping (RecordMarginEntry) -> Void) {
        completion(RecordMarginEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecordMarginEntry>) -> Void) {
        completion(Timeline(entries: [RecordMarginEntry(date: Date())], policy: .never))
    }
}

/// The four families, as the Design draws them.
struct RecordMarginComplication: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Spoken Margins, Record a Margin")
            .accessibilityHint("Starts recording.")
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                RecordMarginMark()
                    .padding(6) // the mark at about 62% of the diameter
            }
            .widgetLabel("Record a Margin")
        case .accessoryCorner:
            RecordMarginMark()
                .widgetLabel {
                    Text("Record")
                }
        case .accessoryRectangular:
            HStack(spacing: 7) {
                RecordMarginMark()
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Spoken Margins")
                        .font(.headline)
                        .foregroundStyle(renderingMode == .fullColor ? RecordMarginMark.coral : Color.primary)
                        .widgetAccentable()
                    Text("Record a Margin")
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AccessoryWidgetBackground().clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)))
        case .accessoryInline:
            // Inline takes the face's own colour and an SF Symbol only.
            Label("Record a Margin", systemImage: "mic.fill")
        default:
            RecordMarginMark()
        }
    }
}
