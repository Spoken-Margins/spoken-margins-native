import SwiftUI
import WidgetKit

/// The Watch's widget extension (#5621): one complication, Record a Margin, embedded in the Watch app.
@main
struct SpokenMarginsWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        RecordMarginWidget()
    }
}
