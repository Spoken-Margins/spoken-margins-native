import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import SessionKit
import ZIPFoundation

public struct EPUBParserLimits: Equatable, Sendable {
    public var maximumEntries: Int
    public var maximumEntryBytes: Int64
    public var maximumExpandedBytes: Int64
    public var maximumXMLDepth: Int

    public init(
        maximumEntries: Int = 4_096,
        maximumEntryBytes: Int64 = 8 * 1_024 * 1_024,
        maximumExpandedBytes: Int64 = 128 * 1_024 * 1_024,
        maximumXMLDepth: Int = 128
    ) {
        self.maximumEntries = maximumEntries
        self.maximumEntryBytes = maximumEntryBytes
        self.maximumExpandedBytes = maximumExpandedBytes
        self.maximumXMLDepth = maximumXMLDepth
    }
}

public enum EPUBImportError: Error, LocalizedError, Equatable {
    case malformedPackage(String)
    case protectedContent
    case unsafeArchivePath(String)
    case archiveLimitExceeded(String)
    case unsupportedEncryption
    case emptySpine

    public var errorDescription: String? {
        switch self {
        case .malformedPackage(let reason): return "The EPUB package is malformed: \(reason)."
        case .protectedContent: return "This EPUB is protected and cannot be imported."
        case .unsafeArchivePath(let path): return "The EPUB contains an unsafe path: \(path)."
        case .archiveLimitExceeded(let reason): return "The EPUB exceeds a safe import limit: \(reason)."
        case .unsupportedEncryption: return "This EPUB uses unsupported encryption."
        case .emptySpine: return "The EPUB has no readable spine content."
        }
    }
}

public struct EPUBImportResult: Equatable, Sendable {
    public var package: CanonicalSourcePackage
    public var text: String
}

public final class EPUBParser: @unchecked Sendable {
    private let limits: EPUBParserLimits

    public init(limits: EPUBParserLimits = EPUBParserLimits()) {
        self.limits = limits
    }

    public func parse(url: URL, itemId: String, sourceDocumentId: String) throws -> EPUBImportResult {
        let archive: Archive
        do { archive = try Archive(url: url, accessMode: .read) }
        catch { throw EPUBImportError.malformedPackage("archive_open") }
        let entries = Array(archive)
        guard entries.count <= limits.maximumEntries else {
            throw EPUBImportError.archiveLimitExceeded("entry_count")
        }
        var expanded: Int64 = 0
        for entry in entries {
            try validate(path: entry.path)
            let size = Int64(entry.uncompressedSize)
            guard size <= limits.maximumEntryBytes else {
                throw EPUBImportError.archiveLimitExceeded("entry_size")
            }
            expanded += size
            guard expanded <= limits.maximumExpandedBytes else {
                throw EPUBImportError.archiveLimitExceeded("expanded_size")
            }
        }
        // Only locked text refuses a book. Font obfuscation (IDPF `http://www.idpf.org/2008/embedding`,
        // Adobe `http://ns.adobe.com/pdf/enc#RC`) and other encrypted non-text resources leave the
        // chapters readable, so those entries are ignored. An entry that names no resource can't be
        // told apart from locked text, so it refuses.
        let encryption = try encryptionManifest(in: archive)
        if encryption.hasUnlocatedEntry || encryption.covers("META-INF/container.xml") {
            throw EPUBImportError.unsupportedEncryption
        }
        guard let containerEntry = archive["META-INF/container.xml"] else {
            throw EPUBImportError.malformedPackage("missing_container")
        }
        let container = ContainerXMLDelegate(maximumDepth: limits.maximumXMLDepth)
        try parseXML(try read(containerEntry, from: archive), delegate: container)
        guard let opfPath = container.rootfilePath else {
            throw EPUBImportError.malformedPackage("missing_rootfile")
        }
        try validate(path: opfPath)
        if encryption.covers(opfPath) { throw EPUBImportError.unsupportedEncryption }
        guard let opfEntry = archive[opfPath] else {
            throw EPUBImportError.malformedPackage("missing_opf")
        }
        let opf = OPFXMLDelegate(maximumDepth: limits.maximumXMLDepth)
        try parseXML(try read(opfEntry, from: archive), delegate: opf)
        guard !opf.spine.isEmpty else { throw EPUBImportError.emptySpine }
        let base = (opfPath as NSString).deletingLastPathComponent

        var combined = ""
        var segments: [SpeakableSegment] = []
        var spineFiles: [String: SpineFile] = [:]
        for (spineIndex, idref) in opf.spine.enumerated() {
            guard let href = opf.manifest[idref]?.href else { continue }
            let path = Self.withoutDotSegments(resolve(path: href, relativeTo: base))
            try validate(path: path)
            if encryption.covers(path) { throw EPUBImportError.unsupportedEncryption }
            guard let entry = archive[path] else { continue }
            let xhtml = XHTMLTextDelegate(maximumDepth: limits.maximumXMLDepth)
            try parseXML(try read(entry, from: archive), delegate: xhtml)
            if spineFiles[idref] == nil, !xhtml.blocks.isEmpty {
                spineFiles[idref] = SpineFile(firstSegment: segments.count, segmentCount: xhtml.blocks.count, anchors: xhtml.anchors)
            }
            for (blockIndex, block) in xhtml.blocks.enumerated() where !block.isEmpty {
                if !combined.isEmpty { combined.append("\n\n") }
                let utf8Start = combined.utf8.count
                combined.append(block)
                let segmentId = String(format: "spine-%04d-segment-%04d", spineIndex + 1, blockIndex + 1)
                let locator = SourceLocator(
                    documentId: sourceDocumentId,
                    spineItemId: idref,
                    segmentId: segmentId,
                    utf8Start: utf8Start,
                    utf8End: combined.utf8.count
                )
                segments.append(SpeakableSegment(id: segmentId, text: block, locator: locator))
            }
        }
        guard !segments.isEmpty else { throw EPUBImportError.emptySpine }

        let navigation = try navigationNodes(opf: opf, base: base, archive: archive, encryption: encryption, sourceDocumentId: sourceDocumentId, segments: segments, spineFiles: spineFiles)
        let package = CanonicalSourcePackage(
            id: "canonical-\(itemId)",
            itemId: itemId,
            sourceDocumentId: sourceDocumentId,
            format: .epub,
            title: opf.title ?? url.deletingPathExtension().lastPathComponent,
            author: opf.author,
            language: opf.language,
            navigation: navigation,
            segments: segments
        )
        return EPUBImportResult(package: package, text: combined)
    }

    private func navigationNodes(
        opf: OPFXMLDelegate,
        base: String,
        archive: Archive,
        encryption: EncryptionManifest,
        sourceDocumentId: String,
        segments: [SpeakableSegment],
        spineFiles: [String: SpineFile]
    ) throws -> [CanonicalNavigationNode] {
        let navItem = opf.manifest.values.first { $0.properties.split(separator: " ").contains("nav") }
        let ncxItem = opf.spineTOC.flatMap { opf.manifest[$0] }
        guard let item = navItem ?? ncxItem else {
            return segments.enumerated().map { index, segment in
                CanonicalNavigationNode(id: "chapter-\(index + 1)", title: segment.text.split(separator: " ").prefix(8).joined(separator: " "), locator: segment.locator)
            }
        }
        let path = Self.withoutDotSegments(resolve(path: item.href, relativeTo: base))
        try validate(path: path)
        if encryption.covers(path) { throw EPUBImportError.unsupportedEncryption }
        guard let entry = archive[path] else { return [] }
        let nav = NavigationXMLDelegate(maximumDepth: limits.maximumXMLDepth)
        try parseXML(try read(entry, from: archive), delegate: nav)
        let navigationBase = (path as NSString).deletingLastPathComponent
        // Contents links may climb (`../Text/c1.xhtml`) or carry `./`; compare collapsed paths.
        var manifestByPath: [String: String] = [:]
        for (id, item) in opf.manifest.sorted(by: { $0.key < $1.key }) {
            let key = Self.collapsed(resolve(path: item.href, relativeTo: base))
            if manifestByPath[key] == nil || spineFiles[id] != nil { manifestByPath[key] = id }
        }
        func locator(for href: String) -> SourceLocator? {
            guard !href.isEmpty else { return nil }
            let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let referencedPath = Self.collapsed(resolve(path: parts[0], relativeTo: navigationBase))
            guard let spineId = manifestByPath[referencedPath], let file = spineFiles[spineId] else { return nil }
            var block = 0
            if parts.count > 1 {
                let fragment = (parts[1].removingPercentEncoding ?? parts[1]).precomposedStringWithCanonicalMapping
                // A fragment that names no element lands at the file's start.
                block = file.anchors[fragment].map { min($0, file.segmentCount - 1) } ?? 0
            }
            return segments[file.firstSegment + block].locator
        }
        func convert(_ node: RawNavigationNode, id: String) -> CanonicalNavigationNode {
            let locator = locator(for: node.href)
            return CanonicalNavigationNode(
                id: id,
                title: node.title,
                locator: locator,
                children: node.children.enumerated().map { convert($0.element, id: "\(id)-\($0.offset + 1)") }
            )
        }
        return nav.nodes.enumerated().map { convert($0.element, id: "nav-\($0.offset + 1)") }
    }

    /// Reads `META-INF/encryption.xml`. A missing or blank file lists nothing; one that can't be parsed
    /// refuses the book, because the text might be locked.
    private func encryptionManifest(in archive: Archive) throws -> EncryptionManifest {
        guard let entry = archive["META-INF/encryption.xml"] else { return EncryptionManifest(resources: []) }
        let data = try read(entry, from: archive)
        guard !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return EncryptionManifest(resources: [])
        }
        let delegate = EncryptionXMLDelegate(maximumDepth: limits.maximumXMLDepth)
        do { try parseXML(data, delegate: delegate) }
        catch let error as EPUBImportError {
            if case .malformedPackage = error { throw EPUBImportError.unsupportedEncryption }
            throw error
        }
        // Linux's parser reports no error for a document cut off mid-way, so an element that never
        // closed is a file that can't be trusted to list everything.
        guard delegate.depth == 0 else { throw EPUBImportError.unsupportedEncryption }
        return EncryptionManifest(resources: delegate.resources)
    }

    private func read(_ entry: Entry, from archive: Archive) throws -> Data {
        var data = Data()
        _ = try archive.extract(entry) { chunk in
            guard data.count + chunk.count <= Int(limits.maximumEntryBytes) else {
                throw EPUBImportError.archiveLimitExceeded("streamed_entry_size")
            }
            data.append(chunk)
        }
        return data
    }

    private func parseXML(_ data: Data, delegate: XMLParserDelegate & DepthLimitedXMLDelegate) throws {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), delegate.depthError == nil else {
            throw delegate.depthError ?? EPUBImportError.malformedPackage(parser.parserError?.localizedDescription ?? "xml")
        }
    }

    private func validate(path: String) throws {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        guard !normalized.hasPrefix("/"), !normalized.split(separator: "/").contains("..") else {
            throw EPUBImportError.unsafeArchivePath(path)
        }
    }

    private func resolve(path: String, relativeTo base: String) -> String {
        let decoded = path.removingPercentEncoding ?? path
        let withoutFragment = decoded.split(separator: "#", maxSplits: 1).first.map(String.init) ?? decoded
        return base.isEmpty ? withoutFragment : (base as NSString).appendingPathComponent(withoutFragment)
    }

    /// `OPS/./Text/c1.xhtml` → `OPS/Text/c1.xhtml`, the name the archive stores. `..` is left for `validate`.
    private static func withoutDotSegments(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).filter { $0 != "." }.joined(separator: "/")
    }

    /// `a/./b/../c` → `a/c`. Used only to match a contents link to a manifest item; archive reads
    /// still go through `validate`, so a path that climbs out of the package is never opened.
    private static func collapsed(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.replacingOccurrences(of: "\\", with: "/").split(separator: "/") {
            if part == "." { continue }
            if part == "..", let last = parts.last, last != ".." { parts.removeLast(); continue }
            parts.append(part)
        }
        return parts.joined(separator: "/").precomposedStringWithCanonicalMapping
    }
}

/// Where one spine file's text sits among the book's segments, and which block each element id starts.
private struct SpineFile {
    var firstSegment: Int
    var segmentCount: Int
    var anchors: [String: Int]
}

private protocol DepthLimitedXMLDelegate: XMLParserDelegate {
    var depthError: EPUBImportError? { get }
}

private class DepthDelegate: NSObject, DepthLimitedXMLDelegate {
    let maximumDepth: Int
    var depth = 0
    var depthError: EPUBImportError?
    init(maximumDepth: Int) { self.maximumDepth = maximumDepth }
    func enter(_ parser: XMLParser) {
        depth += 1
        if depth > maximumDepth { depthError = .archiveLimitExceeded("xml_depth"); parser.abortParsing() }
    }
    func leave() { depth = max(0, depth - 1) }
    // Declared here so subclasses override them. Without the Objective-C runtime (Linux),
    // conformance is fixed on this class, and methods only declared in a subclass would
    // never be called: the protocol's default no-ops would run instead.
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {}
    func parser(_ parser: XMLParser, foundCharacters string: String) {}
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {}
    func parserDidEndDocument(_ parser: XMLParser) {}
}

private final class ContainerXMLDelegate: DepthDelegate {
    var rootfilePath: String?
    override func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        enter(parser)
        if elementName.lowercased().hasSuffix("rootfile") { rootfilePath = attributeDict["full-path"] }
    }
    override func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { leave() }
}

/// What `encryption.xml` says is encrypted: one list of `CipherReference` URIs per `EncryptedData` entry.
private struct EncryptionManifest {
    private let locked: Set<String>
    /// An entry with no usable URI: it could cover anything, so it counts as covering the text.
    let hasUnlocatedEntry: Bool

    init(resources: [[String]]) {
        var locked = Set<String>()
        var unlocated = false
        for uris in resources {
            let usable = uris.map { Self.normalize($0, percentEncoded: true) }.filter { !$0.isEmpty }
            if usable.isEmpty { unlocated = true }
            locked.formUnion(usable)
        }
        self.locked = locked
        self.hasUnlocatedEntry = unlocated
    }

    /// Whether an entry covers the archive path. Case, a leading `./` or `/`, a fragment and
    /// percent-encoding in the entry's URI don't change which resource it names.
    func covers(_ archivePath: String) -> Bool {
        locked.contains(Self.normalize(archivePath, percentEncoded: false))
    }

    private static func normalize(_ path: String, percentEncoded: Bool) -> String {
        var value = path.replacingOccurrences(of: "\\", with: "/")
        if percentEncoded {
            value = value.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? value
            value = value.removingPercentEncoding ?? value
        }
        // Archive paths never hold "..", so collapsing it only affects the entry's URI.
        var parts: [Substring] = []
        for part in value.split(separator: "/") {
            if part == "." { continue }
            if part == "..", !parts.isEmpty { parts.removeLast(); continue }
            parts.append(part)
        }
        return parts.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
    }
}

private final class EncryptionXMLDelegate: DepthDelegate {
    var resources: [[String]] = []
    private var stack: [[String]] = []
    override func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        enter(parser)
        let name = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        if name == "encrypteddata" {
            stack.append([])
        } else if name == "cipherreference", !stack.isEmpty {
            let uri = attributeDict.first { $0.key.lowercased().split(separator: ":").last.map(String.init) == "uri" }?.value ?? ""
            stack[stack.count - 1].append(uri)
        }
    }
    override func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        if name == "encrypteddata", let uris = stack.popLast() { resources.append(uris) }
        leave()
    }
}

private struct OPFManifestItem { var href: String; var mediaType: String; var properties: String }

private final class OPFXMLDelegate: DepthDelegate {
    var manifest: [String: OPFManifestItem] = [:]
    var spine: [String] = []
    var spineTOC: String?
    private struct Field { var id: String?; var text: String; var role: String? }
    private var titles: [Field] = []
    private var creators: [Field] = []
    private var languages: [Field] = []
    /// EPUB 3 `<meta refines="#id" property="…">value</meta>`, keyed by id then property.
    private var refinements: [String: [String: String]] = [:]
    private var capture: String?
    private var captureId: String?
    private var captureRole: String?
    private var captureRefines: (id: String, property: String)?
    private var text = ""

    /// EPUB 2 and 3 both make the first `dc:title` the main title; EPUB 3.0-3.2 may instead refine one as `main`.
    var title: String? {
        let usable = titles.filter { !$0.text.isEmpty }
        return (usable.first { $0.id.flatMap { refinements[$0]?["title-type"] }?.lowercased() == "main" } ?? usable.first)?.text
    }

    /// Every author, in order. A creator whose role (EPUB 2 `opf:role`, EPUB 3 refined `role`) is not `aut`
    /// is left out, unless no creator is an author.
    var author: String? {
        let usable = creators.filter { !$0.text.isEmpty }
        let roled = usable.map { field in (field, (field.role ?? field.id.flatMap { refinements[$0]?["role"] })?.lowercased()) }
        let authors = roled.filter { $0.1 == nil || $0.1 == "aut" }.map(\.0)
        var seen = Set<String>()
        let names = (authors.isEmpty ? usable : authors).map(\.text).filter { seen.insert($0).inserted }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    var language: String? { languages.first { !$0.text.isEmpty }?.text }

    override func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        enter(parser)
        let name = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        if name == "item", let id = attributeDict["id"], let href = attributeDict["href"] {
            manifest[id] = OPFManifestItem(href: href, mediaType: attributeDict["media-type"] ?? "", properties: attributeDict["properties"] ?? "")
        } else if name == "itemref", let idref = attributeDict["idref"] { spine.append(idref) }
        else if name == "spine" { spineTOC = attributeDict["toc"] }
        else if name == "title" || name == "creator" || name == "language" {
            capture = name; text = ""
            captureId = attributeDict["id"]
            captureRole = attributeDict.first { $0.key.lowercased().split(separator: ":").last == "role" }?.value
        } else if name == "meta", let refines = attributeDict["refines"], let property = attributeDict["property"] {
            capture = name; text = ""
            let id = refines.hasPrefix("#") ? String(refines.dropFirst()) : refines
            captureRefines = (id, property.lowercased())
        }
    }
    override func parser(_ parser: XMLParser, foundCharacters string: String) { if capture != nil { text += string } }
    override func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        if name == capture {
            let clean = text.collapsingWhitespace
            let field = Field(id: captureId, text: clean, role: captureRole?.collapsingWhitespace.nilIfEmpty)
            switch name {
            case "title": titles.append(field)
            case "creator": creators.append(field)
            case "language": languages.append(field)
            default:
                if let target = captureRefines, refinements[target.id]?[target.property] == nil {
                    refinements[target.id, default: [:]][target.property] = clean
                }
            }
            capture = nil; captureId = nil; captureRole = nil; captureRefines = nil
        }
        leave()
    }
}

private final class XHTMLTextDelegate: DepthDelegate {
    var blocks: [String] = []
    /// Element id → index in `blocks` of the block holding the first words after it (first occurrence wins).
    var anchors: [String: Int] = [:]
    private var current = ""
    private let blockElements: Set<String> = ["p", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote"]
    /// `head` holds the file's `<title>`, which is not part of the chapter's text.
    private let ignoredElements: Set<String> = ["head", "script", "style", "svg", "math", "iframe"]
    /// Elements that sit inside a word (`w<em>or</em>d`). Every other element (`br`, table cells, `div`,
    /// `dd`, …) is a word boundary, so the text on either side never runs together.
    private let inlineElements: Set<String> = [
        "a", "abbr", "acronym", "b", "bdi", "bdo", "big", "cite", "code", "data", "del", "dfn", "em", "font",
        "i", "img", "ins", "kbd", "label", "mark", "nobr", "q", "rb", "rp", "rt", "ruby", "s", "samp", "small",
        "span", "strike", "strong", "sub", "sup", "time", "tt", "u", "var", "wbr",
    ]
    private var ignoredDepth = 0
    override func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        enter(parser)
        let name = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        if ignoredDepth > 0 || ignoredElements.contains(name) { ignoredDepth += 1; return }
        if blockElements.contains(name), !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { flush() }
        else if !blockElements.contains(name), !inlineElements.contains(name) { current += " " }
        if let id = attributeDict["id"]?.precomposedStringWithCanonicalMapping, !id.isEmpty, anchors[id] == nil {
            pendingAnchors.append(id)
        }
    }
    override func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard ignoredDepth == 0 else { return }
        // An id lands on the block that holds the first words after it: the current block when text
        // follows inside it, the next block when a block element starts first.
        if !pendingAnchors.isEmpty, string.contains(where: { !$0.isWhitespace }) { resolveAnchors() }
        current += string
    }
    override func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        if ignoredDepth > 0 { ignoredDepth -= 1 }
        else if blockElements.contains(name) { flush() }
        else if !inlineElements.contains(name) { current += " " }
        leave()
    }
    override func parserDidEndDocument(_ parser: XMLParser) { flush(); resolveAnchors() }
    private var pendingAnchors: [String] = []
    private func resolveAnchors() {
        for id in pendingAnchors where anchors[id] == nil { anchors[id] = blocks.count }
        pendingAnchors.removeAll()
    }
    private func flush() {
        let clean = current.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { blocks.append(clean) }
        current = ""
    }
}

private struct RawNavigationNode { var title: String; var href: String; var children: [RawNavigationNode] = [] }

private final class RawNavigationBuilder {
    var title = ""
    /// Text of an unlinked `span` heading; used only when the entry has no link text.
    var headingTitle = ""
    var href = ""
    var children: [RawNavigationNode] = []
    /// A linked entry, or an unlinked heading (`<li><span>Part One</span><ol>…`) that keeps its chapters.
    /// An entry with no title passes its chapters up to its parent rather than dropping them.
    func build() -> [RawNavigationNode] {
        let clean = title.collapsingWhitespace.nilIfEmpty ?? headingTitle.collapsingWhitespace
        guard !clean.isEmpty, !href.isEmpty || !children.isEmpty else { return children }
        return [RawNavigationNode(title: clean, href: href, children: children)]
    }
}

private final class NavigationXMLDelegate: DepthDelegate {
    /// The book's contents: the `toc` nav when the document marks one, else the first nav, else
    /// everything (an NCX has no nav). Landmarks and the page list are not chapters.
    var nodes: [RawNavigationNode] {
        if let toc = navs.first(where: \.isTOC) { return toc.nodes }
        if let first = navs.first { return first.nodes }
        return looseNodes
    }
    private var navs: [(isTOC: Bool, nodes: [RawNavigationNode])] = []
    private var navDepth: Int?
    private var looseNodes: [RawNavigationNode] = []
    private var stack: [RawNavigationBuilder] = []
    private var captureDepth: Int?
    private var captureIsHeading = false
    private var text = ""
    override func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        enter(parser)
        let name = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        if name == "nav", navDepth == nil {
            let type = attributeDict.first { $0.key.lowercased().split(separator: ":").last == "type" }?.value ?? ""
            navs.append((type.lowercased().split(whereSeparator: \.isWhitespace).contains("toc"), []))
            navDepth = depth
        }
        if name == "li" || name == "navpoint" { stack.append(RawNavigationBuilder()) }
        if name == "a" || name == "content", let href = attributeDict["href"] ?? attributeDict["src"], stack.last?.href.isEmpty == true {
            stack.last?.href = href
        }
        if captureDepth == nil, let entry = stack.last {
            if (name == "a" || name == "text"), entry.title.isEmpty {
                captureDepth = depth; captureIsHeading = false; text = ""
            } else if name == "span", entry.headingTitle.isEmpty, entry.title.isEmpty {
                captureDepth = depth; captureIsHeading = true; text = ""
            }
        }
    }
    override func parser(_ parser: XMLParser, foundCharacters string: String) { if captureDepth != nil { text += string } }
    override func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased().split(separator: ":").last.map(String.init) ?? elementName.lowercased()
        if depth == captureDepth {
            if captureIsHeading { stack.last?.headingTitle = text } else { stack.last?.title = text }
            captureDepth = nil
            text = ""
        }
        if name == "li" || name == "navpoint", let builder = stack.popLast() {
            let built = builder.build()
            if let parent = stack.last { parent.children.append(contentsOf: built) }
            else if navDepth != nil, !navs.isEmpty { navs[navs.count - 1].nodes.append(contentsOf: built) }
            else { looseNodes.append(contentsOf: built) }
        }
        if depth == navDepth { navDepth = nil }
        leave()
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
    var collapsingWhitespace: String {
        replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
