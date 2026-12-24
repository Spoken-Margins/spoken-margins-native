import Foundation

/// PLOS papers print white "a1111111111" lines over their "Check for updates" badge (#6902): text nobody can see.
/// Five such short lines were cut into a "Table" whose picture was the badge. The extractor keeps them in the text,
/// so offsets stay as an earlier build imported them, and gives them a role that is neither read nor shown.
public enum PDFPlaceholderLine {
    /// The whole line is that placeholder, once or repeated. Anything else on the line keeps it an ordinary line.
    public static func matches(_ text: String) -> Bool {
        text.range(of: #"^\s*a1{10}(?:\s+a1{10})*\s*$"#, options: .regularExpression) != nil
    }
}
