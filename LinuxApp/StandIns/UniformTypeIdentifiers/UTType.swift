@_exported import Foundation
/// Real for the types the app names; the system's own registry of every type is not here.
public struct UTType: Hashable, Sendable, Codable {
    public let identifier: String
    public init?(_ id: String) { identifier = id }
    fileprivate init(id: String) { identifier = id }
    public init(exportedAs id: String, conformingTo: UTType? = nil) { identifier = id }
    public init(importedAs id: String, conformingTo: UTType? = nil) { identifier = id }
    public init?(filenameExtension e: String, conformingTo: UTType? = nil) {
        guard let r = Self.table.first(where: { $0.1.contains(e.lowercased()) }) else { return nil }
        identifier = r.0
    }
    public init?(mimeType: String, conformingTo: UTType? = nil) { guard let r = Self.table.first(where: { $0.2 == mimeType }) else { return nil }; identifier = r.0 }
    static let table: [(String, [String], String, [String])] = [
        ("com.adobe.pdf", ["pdf"], "application/pdf", ["public.data", "public.content"]),
        ("public.plain-text", ["txt", "text"], "text/plain", ["public.text"]),
        ("public.utf8-plain-text", [], "", ["public.plain-text", "public.text"]),
        ("public.html", ["html", "htm"], "text/html", ["public.text"]),
        ("public.json", ["json"], "application/json", ["public.text"]),
        ("public.xml", ["xml"], "application/xml", ["public.text"]),
        ("net.daringfireball.markdown", ["md", "markdown"], "text/markdown", ["public.text"]),
        ("public.rtf", ["rtf"], "text/rtf", ["public.text"]),
        ("public.png", ["png"], "image/png", ["public.image"]),
        ("public.jpeg", ["jpg", "jpeg"], "image/jpeg", ["public.image"]),
        ("public.heic", ["heic"], "image/heic", ["public.image"]),
        ("com.compuserve.gif", ["gif"], "image/gif", ["public.image"]),
        ("org.webmproject.webp", ["webp"], "image/webp", ["public.image"]),
        ("public.svg-image", ["svg"], "image/svg+xml", ["public.image"]),
        ("public.mp3", ["mp3"], "audio/mpeg", ["public.audio"]),
        ("com.apple.m4a-audio", ["m4a"], "audio/mp4", ["public.audio"]),
        ("com.microsoft.waveform-audio", ["wav"], "audio/wav", ["public.audio"]),
        ("com.apple.coreaudio-format", ["caf"], "audio/x-caf", ["public.audio"]),
        ("public.mpeg-4", ["mp4"], "video/mp4", ["public.movie"]),
        ("public.zip-archive", ["zip"], "application/zip", ["public.archive"]),
        ("org.idpf.epub-container", ["epub"], "application/epub+zip", ["public.data"]),
        ("org.openxmlformats.wordprocessingml.document", ["docx"], "", ["public.data"]),
        ("com.spokenmargins.package", ["spokenmargins"], "", ["public.data"]),
        ("public.comma-separated-values-text", ["csv"], "text/csv", ["public.delimited-values-text", "public.plain-text", "public.text", "public.data"]),
    ]
    private var row: (String, [String], String, [String])? { Self.table.first { $0.0 == identifier } }
    public var preferredFilenameExtension: String? { row?.1.first }
    public var preferredMIMEType: String? { row.flatMap { $0.2.isEmpty ? nil : $0.2 } }
    public var localizedDescription: String? { identifier }
    public var isDynamic: Bool { identifier.hasPrefix("dyn.") }
    public func conforms(to t: UTType) -> Bool { self == t || (row?.3.contains(t.identifier) ?? false) || (t == .data && row != nil) || (t == .content && row != nil) }
    public static let pdf = Self(id: "com.adobe.pdf"), plainText = Self(id: "public.plain-text"), utf8PlainText = Self(id: "public.utf8-plain-text"), text = Self(id: "public.text")
    public static let html = Self(id: "public.html"), json = Self(id: "public.json"), xml = Self(id: "public.xml"), rtf = Self(id: "public.rtf"), image = Self(id: "public.image")
    public static let png = Self(id: "public.png"), jpeg = Self(id: "public.jpeg"), heic = Self(id: "public.heic"), gif = Self(id: "com.compuserve.gif"), webP = Self(id: "org.webmproject.webp"), svg = Self(id: "public.svg-image")
    public static let mpeg4Movie = Self(id: "public.mpeg-4"), mp3 = Self(id: "public.mp3"), mpeg4Audio = Self(id: "com.apple.m4a-audio"), wav = Self(id: "com.microsoft.waveform-audio"), audio = Self(id: "public.audio"), movie = Self(id: "public.movie"), audiovisualContent = Self(id: "public.audiovisual-content")
    public static let zip = Self(id: "public.zip-archive"), archive = Self(id: "public.archive"), epub = Self(id: "org.idpf.epub-container"), folder = Self(id: "public.folder"), directory = Self(id: "public.directory")
    public static let data = Self(id: "public.data"), content = Self(id: "public.content"), item = Self(id: "public.item"), url = Self(id: "public.url"), fileURL = Self(id: "public.file-url"), propertyList = Self(id: "com.apple.property-list"), package = Self(id: "com.apple.package"), delimitedText = Self(id: "public.delimited-values-text"), commaSeparatedText = Self(id: "public.comma-separated-values-text"), webArchive = Self(id: "com.apple.webarchive")
}
extension URL {
    public func appendingPathComponent(_ n: String, conformingTo t: UTType) -> URL { appendingPathComponent(n).appendingPathExtension(t.preferredFilenameExtension ?? "") }
}
