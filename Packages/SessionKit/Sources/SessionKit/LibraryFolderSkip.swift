import Foundation

/// What a folder import does with a file it can't add (#6518): a file the listener can fix gets a "Not added" row with
/// the fix, and a picture or any other file is left out, named in a folded line with nothing to do. Pure words and rules;
/// `LibraryFolderWalk` sorts each skipped file with it, and the collection screen draws its groups with it.
///
/// "Not added" means there is something to fix; "left out" means there is nothing to do (#6518 Design, Default 6).
public enum LibraryFolderSkip {
    /// The folded groups of left-out files.
    public enum LeftOutGroup: String, Equatable, Sendable, CaseIterable {
        case pictures
        case others
    }

    public static let pagesReason = "Pages file: in Pages, export it as PDF or Word (.docx)"
    public static let richTextReason = "Rich text file: save it as Word (.docx) or PDF"
    public static let slidesReason = "Slides: export them as PDF"
    public static let transcriptReason = "Meeting transcript: add it on its own from Import from Files"
    public static let webPageReason = "Saved web page: open it in Safari and share it"
    public static let audioReason = "Audio the app doesn't play: convert it to .m4a or .mp3"
    /// A failed member that kept no reason of its own.
    public static let failedFileReason = "Couldn't add this file."

    private static let pictureExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "webp", "bmp", "svg",
    ]

    /// The fix for a file of this extension, or nil when the file is either added or left out. `ext` is the file's
    /// extension, in any case.
    public static func reason(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "doc": return LibraryFolderWalk.oldWordReason
        case "pages": return pagesReason
        case "rtf", "rtfd", "odt": return richTextReason
        case "key", "ppt", "pptx", "odp": return slidesReason
        case "vtt", "srt": return transcriptReason
        case "html", "htm", "webarchive": return webPageReason
        case "wav", "aif", "aiff", "aac", "flac", "ogg", "opus", "caf": return audioReason
        default: return nil
        }
    }

    /// The group a left-out file is named in, by its file name.
    public static func leftOutGroup(ofName name: String) -> LeftOutGroup {
        pictureExtensions.contains((name as NSString).pathExtension.lowercased()) ? .pictures : .others
    }

    /// The first line inside an opened group, and the reason a left-out file keeps in the record.
    public static func detail(of group: LeftOutGroup) -> String {
        switch group {
        case .pictures: return "Nothing to listen to in a picture."
        case .others: return "Not a kind of file the app reads."
        }
    }

    /// "3 pictures left out", "1 other file left out".
    public static func title(of group: LeftOutGroup, count: Int) -> String {
        switch group {
        case .pictures: return count == 1 ? "1 picture left out" : "\(count) pictures left out"
        case .others: return count == 1 ? "1 other file left out" : "\(count) other files left out"
        }
    }

    /// What the group offers under its rows, by where the collection came from.
    public enum Footer: Equatable, Sendable {
        /// A folder picked in Import from Files: a "Choose the folder again" button, then `note`.
        case chooseFolderAgain
        /// A Quick Folder subfolder: no button.
        case quickFolder
        /// A link list: no button.
        case linkList

        public static let chooseFolderAgainTitle = "Choose the folder again"

        public var note: String {
            switch self {
            case .chooseFolderAgain: return "Fixed a file? Only what’s new is added."
            case .quickFolder: return "Fixed a file? Save it in the Quick Folder again."
            case .linkList: return "Fix the list and add it again."
            }
        }

        public var offersChooseAgain: Bool { self == .chooseFolderAgain }
    }
}
