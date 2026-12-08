import Foundation

/// The watch-face complication's one link (#5621): a tap on the Spoken Margins mark opens the Watch app with
/// `spokenmargins://watch-record`, and the app starts a spoken Margin. Foundation only and nothing else, so the Watch
/// widget extension compiles this file and no other SessionKit source.
///
/// The phone's Live Activity taps open the Watch app too (#3249). They must never start a recording, so only this exact
/// link matches: no other host, no path, no query.
public enum WatchOneTapRecord {
    public static let scheme = "spokenmargins"
    public static let host = "watch-record"

    /// The link every complication family carries.
    public static let url = URL(string: "spokenmargins://watch-record")!

    /// The widget's kind. watchOS may hand the tap over as a user activity of this type instead of the link, so the
    /// Watch app listens for both.
    public static let widgetKind = "RecordMargin"

    /// True only for `spokenmargins://watch-record`, in any case. Live-session and compact-control links, other schemes,
    /// a path after the host and a query are all refused.
    public static func matches(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host else { return false }
        guard url.path.isEmpty || url.path == "/" else { return false }
        guard url.query == nil, url.fragment == nil, url.user == nil, url.port == nil else { return false }
        return true
    }
}
