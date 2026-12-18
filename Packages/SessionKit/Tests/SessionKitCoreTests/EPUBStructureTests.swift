import Foundation
import SessionKit
import SessionKitEPUB
import XCTest
import ZIPFoundation

/// The EPUB parser keeps a book's structure: what is read aloud, where each contents entry lands,
/// and the title and authors. Every test builds a real EPUB file and parses it.
final class EPUBStructureTests: XCTestCase {
    // MARK: What is read aloud

    func testTheHeadTitleOfAChapterFileIsNotReadAloud() throws {
        for head in [
            "<head><title>Test Book</title></head>",
            "<head><meta charset=\"utf-8\"/><title>\n  Test Book\n</title><link rel=\"stylesheet\" href=\"s.css\"/></head>",
            "<head><title>Test Book</title><style>p { color: red }</style></head>",
        ] {
            let result = try parse(chapter: "<html>\(head)<body><p>Hello.</p></body></html>")
            XCTAssertEqual(result.package.segments.map(\.text), ["Hello."], head)
            XCTAssertEqual(result.text, "Hello.", head)
        }
    }

    func testABookWithNoContentsDoesNotNameItsChaptersAfterTheHeadTitle() throws {
        var entries = baseEntries(chapters: ["c1": "<html><head><title>Test Book</title></head><body><p>Opening line here.</p></body></html>"])
        entries["OPS/package.opf"] = opf(manifestExtra: "", spine: ["c1"], hasNav: false)
        let result = try parse(entries)
        XCTAssertEqual(result.package.navigation.map(\.title), ["Opening line here."])
    }

    func testABreakOrACellBoundaryKeepsTheWordsApart() throws {
        let rows: [(String, [String])] = [
            ("<h1>Chapter 1<br/>The Beginning</h1>", ["Chapter 1 The Beginning"]),
            ("<p>line one<br />line two</p>", ["line one line two"]),
            ("<p>line one<BR/>line two</p>", ["line one line two"]),
            ("<p>line one<br></br>line two</p>", ["line one line two"]),
            ("<table><tr><td>2019</td><td>Paris</td></tr><tr><th>2020</th><th>Rome</th></tr></table>", ["2019 Paris 2020 Rome"]),
            ("<dl><dt>Term</dt><dd>Meaning</dd></dl>", ["Term Meaning"]),
            ("<div>first</div><div>second</div>", ["first second"]),
            ("<p>one</p><hr/><p>two</p>", ["one", "two"]),
            // Inline elements sit inside a word and must not split it.
            ("<p>w<em>or</em>d and <span>sp</span><b>an</b></p>", ["word and span"]),
            ("<p>H<sub>2</sub>O and x<sup>2</sup></p>", ["H2O and x2"]),
            ("<p><a href=\"#n1\">link</a>ed</p>", ["linked"]),
        ]
        for (body, expected) in rows {
            let result = try parse(chapter: "<html><body>\(body)</body></html>")
            XCTAssertEqual(result.package.segments.map(\.text), expected, body)
        }
    }

    // MARK: Where a contents entry lands

    func testContentsEntriesThatLinkIntoOneFileLandAtTheirOwnElements() throws {
        let chapter = """
        <html><body><h2 id="a">Chapter A</h2><p>Text of A.</p><section id="b"><h2>Chapter B</h2><p>Text of B.</p></section><p>More B.</p><h2 id="c">Chapter C</h2><p>Text of C.</p></body></html>
        """
        let nav = navDocument("""
        <li><a href="chapter.xhtml#a">Chapter A</a></li><li><a href="chapter.xhtml#b">Chapter B</a></li><li><a href="chapter.xhtml#c">Chapter C</a></li>
        """)
        let result = try parse(baseEntries(chapters: ["chapter": chapter], nav: nav))
        let map = try XCTUnwrap(result.package.derivedListeningMap())
        XCTAssertEqual(map.chapters.map(\.title), ["Chapter A", "Chapter B", "Chapter C"])
        let starts = map.chapters.map { result.text.dropFirst($0.startChar).prefix(9) }
        XCTAssertEqual(starts, ["Chapter A", "Chapter B", "Chapter C"])
    }

    func testAFragmentIsFoundWhateverItsEncodingAndAMissingOneFallsBackToTheFileStart() throws {
        let chapter = """
        <html><body><p>Intro.</p><h2 id="caf\u{E9} 2">Two</h2><p>Body two.</p><h2 id="three">Three</h2></body></html>
        """
        // The fragment spells é decomposed and percent-encodes the space; "#nowhere" names no element.
        let nav = navDocument("""
        <li><a href="chapter.xhtml#nowhere">Start</a></li><li><a href="chapter.xhtml#cafe%CC%81%202">Two</a></li><li><a href="chapter.xhtml#three">Three</a></li>
        """)
        let result = try parse(baseEntries(chapters: ["chapter": chapter], nav: nav))
        let map = try XCTUnwrap(result.package.derivedListeningMap())
        XCTAssertEqual(map.chapters.map(\.title), ["Start", "Two", "Three"])
        XCTAssertEqual(map.chapters.map { String(result.text.dropFirst($0.startChar).prefix { $0 != "\n" }) }, ["Intro.", "Two", "Three"])
    }

    func testAnIdOnAWrapperLandsOnTheFirstWordsAfterIt() throws {
        let chapter = """
        <html><body><div>Lead text<section id="s"><p>Section text.</p></section><p>Mid <a id="m"/>sentence.</p><p>End.</p><span id="tail"/></div></body></html>
        """
        let nav = navDocument("""
        <li><a href="chapter.xhtml">Lead</a></li><li><a href="chapter.xhtml#s">Section</a></li><li><a href="chapter.xhtml#m">Mid</a></li><li><a href="chapter.xhtml#tail">Tail</a></li>
        """)
        let result = try parse(baseEntries(chapters: ["chapter": chapter], nav: nav))
        let starts = result.package.navigation.map { node in node.locator.map { String(result.text.utf8.dropFirst($0.utf8Start).prefix(4))! } }
        // An id after the last words falls back to the file's last block.
        XCTAssertEqual(starts, ["Lead", "Sect", "Mid ", "End."])
    }

    func testNCXNavPointsWithFragmentsLandAtTheirOwnElements() throws {
        var entries = baseEntries(chapters: ["chapter": "<html><body><h2 id=\"x\">X</h2><p>Text x.</p><h2 id=\"y\">Y</h2><p>Text y.</p></body></html>"])
        entries["OPS/package.opf"] = opf(manifestExtra: "<item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>", spine: ["chapter"], hasNav: false, toc: "ncx")
        entries["OPS/toc.ncx"] = """
        <?xml version="1.0"?><ncx><navMap><navPoint id="p1"><navLabel><text>X</text></navLabel><content src="chapter.xhtml#x"/></navPoint><navPoint id="p2"><navLabel><text>Y</text></navLabel><content src="chapter.xhtml#y"/></navPoint></navMap></ncx>
        """
        let map = try XCTUnwrap(try parse(entries).package.derivedListeningMap())
        XCTAssertEqual(map.chapters.map(\.title), ["X", "Y"])
    }

    func testAContentsLinkThatClimbsToASiblingFolderFindsItsChapter() throws {
        var entries = baseEntries(chapters: [:])
        entries["OPS/package.opf"] = opf(
            manifestExtra: "<item id=\"c1\" href=\"Text/c1.xhtml\" media-type=\"application/xhtml+xml\"/><item id=\"c2\" href=\"./Text/c2.xhtml\" media-type=\"application/xhtml+xml\"/>",
            spine: ["c1", "c2"], hasNav: true, navHref: "Nav/nav.xhtml"
        )
        entries["OPS/Text/c1.xhtml"] = "<html><body><p>One.</p></body></html>"
        entries["OPS/Text/c2.xhtml"] = "<html><body><p>Two.</p></body></html>"
        entries["OPS/Nav/nav.xhtml"] = navDocument("<li><a href=\"../Text/c1.xhtml\">First</a></li><li><a href=\"./../Text/./c2.xhtml\">Second</a></li>")
        entries.removeValue(forKey: "OPS/nav.xhtml")
        let map = try XCTUnwrap(try parse(entries).package.derivedListeningMap())
        XCTAssertEqual(map.chapters.map(\.title), ["First", "Second"])
    }

    func testAContentsHeadingWithNoLinkKeepsTheChaptersUnderIt() throws {
        var entries = baseEntries(chapters: [
            "c1": "<html><body><p>One.</p></body></html>",
            "c2": "<html><body><p>Two.</p></body></html>",
            "c3": "<html><body><p>Three.</p></body></html>",
        ], nav: navDocument("""
        <li><span>Part One</span><ol><li><span class="num">1.</span> <a href="c1.xhtml">Chapter 1</a></li><li><a href="c2.xhtml"><span>Chapter</span> 2</a></li></ol></li><li><span>  </span><ol><li><a href="c3.xhtml">Chapter 3</a></li></ol></li>
        """))
        entries["OPS/package.opf"] = opf(manifestExtra: "", spine: ["c1", "c2", "c3"], hasNav: true)
        let result = try parse(entries)
        let map = try XCTUnwrap(result.package.derivedListeningMap())
        XCTAssertEqual(map.chapters.map(\.title), ["Chapter 1", "Chapter 2", "Chapter 3"])
        XCTAssertEqual(result.package.navigation.first?.title, "Part One")
        XCTAssertNil(result.package.navigation.first?.locator)
    }

    func testOnlyTheTableOfContentsNavBecomesChapters() throws {
        // Landmarks and the page list are other navs in the same document; their entries are not chapters.
        let nav = """
        <?xml version="1.0"?><html xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="landmarks"><ol><li><a epub:type="bodymatter" href="chapter.xhtml#b">Begin Reading</a></li></ol></nav>
        <nav epub:type="toc" id="toc"><ol><li><a href="chapter.xhtml#a">Chapter A</a></li><li><a href="chapter.xhtml#b">Chapter B</a></li></ol></nav>
        <nav epub:type="page-list" hidden=""><ol><li><a href="chapter.xhtml#p1">1</a></li><li><a href="chapter.xhtml#p2">2</a></li></ol></nav>
        </body></html>
        """
        let chapter = "<html><body><h2 id=\"a\">A</h2><p id=\"p1\">Text a.</p><h2 id=\"b\">B</h2><p id=\"p2\">Text b.</p></body></html>"
        let result = try parse(baseEntries(chapters: ["chapter": chapter], nav: nav))
        XCTAssertEqual(result.package.navigation.map(\.title), ["Chapter A", "Chapter B"])
    }

    // MARK: Title and authors

    func testTheMainTitleAndEveryAuthorAreKept() throws {
        let rows: [(metadata: String, title: String, author: String?)] = [
            ("<dc:title>Main</dc:title><dc:title>A Subtitle</dc:title><dc:creator>Ann One</dc:creator><dc:creator>Bob Two</dc:creator>", "Main", "Ann One, Bob Two"),
            // EPUB 3.0-3.2: a title refined as "main" is the title wherever it sits.
            ("<dc:title id=\"t1\">A Subtitle</dc:title><dc:title id=\"t2\">Main</dc:title><meta refines=\"#t1\" property=\"title-type\">subtitle</meta><meta refines=\"#t2\" property=\"title-type\">main</meta><dc:creator>Ann One</dc:creator>", "Main", "Ann One"),
            // EPUB 2: opf:role marks authors; an illustrator is not an author.
            ("<dc:title>Main</dc:title><dc:creator opf:role=\"aut\">Ann One</dc:creator><dc:creator opf:role=\"ill\">Ivy Ink</dc:creator><dc:creator opf:role=\"aut\">Bob Two</dc:creator>", "Main", "Ann One, Bob Two"),
            // EPUB 3: roles come from refines.
            ("<dc:title>Main</dc:title><dc:creator id=\"c1\">Ann One</dc:creator><dc:creator id=\"c2\">Ed Itor</dc:creator><meta refines=\"#c1\" property=\"role\" scheme=\"marc:relators\">aut</meta><meta refines=\"#c2\" property=\"role\" scheme=\"marc:relators\">edt</meta>", "Main", "Ann One"),
            // Only non-authors listed: keep them rather than show none.
            ("<dc:title>Main</dc:title><dc:creator opf:role=\"edt\">Ed Itor</dc:creator>", "Main", "Ed Itor"),
            // Blank first title, repeated author, stray whitespace.
            ("<dc:title>  </dc:title><dc:title>\n  Real\n  Title </dc:title><dc:creator>Ann One</dc:creator><dc:creator> Ann One </dc:creator>", "Real Title", "Ann One"),
            ("<dc:title>Only</dc:title>", "Only", nil),
        ]
        for row in rows {
            var entries = baseEntries(chapters: ["chapter": "<html><body><p>Hi.</p></body></html>"])
            entries["OPS/package.opf"] = opf(manifestExtra: "", spine: ["chapter"], hasNav: true, metadata: row.metadata)
            let package = try parse(entries).package
            XCTAssertEqual(package.title, row.title, row.metadata)
            XCTAssertEqual(package.author, row.author, row.metadata)
        }
    }

    func testTheFirstLanguageIsKept() throws {
        var entries = baseEntries(chapters: ["chapter": "<html><body><p>Hi.</p></body></html>"])
        entries["OPS/package.opf"] = opf(manifestExtra: "", spine: ["chapter"], hasNav: true, metadata: "<dc:title>T</dc:title><dc:language>fr</dc:language><dc:language>en</dc:language>")
        XCTAssertEqual(try parse(entries).package.language, "fr")
    }

    // MARK: Helpers

    private func parse(chapter: String) throws -> EPUBImportResult {
        try parse(baseEntries(chapters: ["chapter": chapter]))
    }

    private func parse(_ entries: [String: String]) throws -> EPUBImportResult {
        let url = try makeEPUB(entries: entries)
        defer { try? FileManager.default.removeItem(at: url) }
        return try EPUBParser().parse(url: url, itemId: "book", sourceDocumentId: "source")
    }

    private func navDocument(_ items: String) -> String {
        "<?xml version=\"1.0\"?><html xmlns:epub=\"http://www.idpf.org/2007/ops\"><body><nav epub:type=\"toc\"><ol>\(items)</ol></nav></body></html>"
    }

    private func opf(
        manifestExtra: String,
        spine: [String],
        hasNav: Bool,
        navHref: String = "nav.xhtml",
        toc: String? = nil,
        metadata: String = "<dc:title>Test Book</dc:title><dc:creator>Author</dc:creator><dc:language>en</dc:language>"
    ) -> String {
        let chapters = spine.filter { !manifestExtra.contains("id=\"\($0)\"") }
            .map { "<item id=\"\($0)\" href=\"\($0).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined()
        let nav = hasNav ? "<item id=\"nav\" href=\"\(navHref)\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>" : ""
        let tocAttribute = toc.map { " toc=\"\($0)\"" } ?? ""
        return """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf"><metadata>\(metadata)</metadata><manifest>\(chapters)\(manifestExtra)\(nav)</manifest><spine\(tocAttribute)>\(spine.map { "<itemref idref=\"\($0)\"/>" }.joined())</spine></package>
        """
    }

    private func baseEntries(chapters: [String: String], nav: String? = nil) -> [String: String] {
        var entries: [String: String] = [
            "mimetype": "application/epub+zip",
            "META-INF/container.xml": "<?xml version=\"1.0\"?><container><rootfiles><rootfile full-path=\"OPS/package.opf\"/></rootfiles></container>",
            "OPS/package.opf": opf(manifestExtra: "", spine: chapters.keys.sorted(), hasNav: true),
            "OPS/nav.xhtml": nav ?? navDocument(chapters.keys.sorted().map { "<li><a href=\"\($0).xhtml\">\($0)</a></li>" }.joined()),
        ]
        for (id, body) in chapters { entries["OPS/\(id).xhtml"] = "<?xml version=\"1.0\"?>" + body }
        return entries
    }

    private func makeEPUB(entries: [String: String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "epub-structure-\(UUID().uuidString).epub")
        let archive = try Archive(url: url, accessMode: .create)
        for path in entries.keys.sorted() {
            let data = Data(entries[path]!.utf8)
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: path == "mimetype" ? .none : .deflate
            ) { position, size in
                let start = Int(position)
                return data.subdata(in: start..<min(start + size, data.count))
            }
        }
        return url
    }
}
