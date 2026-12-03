import Foundation

/// The short paper the pick screen's document sheet offers as "Try a short paper" (#5602). #5603 bundles it; until
/// then there is none, and the document tile opens Files directly.
enum FirstRunSamplePaper {
    static var bundledURL: URL? { nil }
    /// "Title · N pages · N min", shown under the row once the paper exists.
    static var detail: String? { nil }
}
