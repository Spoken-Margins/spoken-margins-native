#if targetEnvironment(macCatalyst)
import UIKit
#else
import AppKit
#endif
@testable import SessionKit
import SwiftUI

// render-spike: draws real app views (symlinked from App/, not copied) to PNGs at iPhone point sizes, in light and
// dark and at the largest accessibility text size. Fixtures only: no Library, no store.
//
//     swift run --package-path Packages/RenderSpike render-spike <out folder>

let outDir = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "artifacts/render-spike", isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let phoneWidth: CGFloat = 393  // iPhone 15/16 points

// MARK: Fixtures

let base = Date(timeIntervalSince1970: 1_790_000_000)

func libraryItem(_ id: String, _ title: String, percent: Int?, newMargins: Int = 0) -> LibraryItemRow {
    var row = LibraryItemRow(id: id, title: title, status: "ready", canDelete: true, hasContinuationSession: percent != nil,
                             continuationProgressPercent: percent, mediaType: "text", addedAt: base,
                             lastListenedAt: base.addingTimeInterval(60))
    row.sharedMargins = SharedMarginTally(total: newMargins, new: newMargins)
    return row
}

let collectionRow: LibraryCollectionRow = {
    let items = [
        libraryItem("a", "The Lighthouse Keepers of the North Coast", percent: 40, newMargins: 2),
        libraryItem("b", "Salvage Rights and the Law of Finds", percent: nil),
        libraryItem("c", "What the Wreck Records About the Storm", percent: nil),
    ]
    let collection = ItemCollection(id: "c1", name: "From Sam", itemIDs: items.map(\.id), createdAt: base)
    return LibraryCollectionListEngine.collectionRows(rows: items, collections: [collection]).first!
}()

func margin(_ id: String, _ words: String, percent: Int) -> Interjection {
    Interjection(
        id: id, itemId: "item", sessionId: "session", targetType: .item, targetId: "item",
        createdAt: base, roughPercent: percent,
        anchor: Anchor(anchorType: .text, startChar: 0, endChar: 12, anchorBefore: "", anchorAfter: "The coast road"),
        audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: words,
        cleanedTranscript: nil, displayText: words, status: "active")
}

func timelineEntries() -> [TimelineRailEntry] {
    let chapter = Chapter(id: "c", title: "The Quest for Sane Regulations", startChar: 0, endChar: 10, percent: 12)
    let link = SourceElement(id: "l", kind: .link, start: 0, label: "Senator Chris Van Hollen", url: "https://example.com/s")
    let note = FootnoteTimelineEntry(label: "3", citationStart: 0, sentenceStart: 0,
                                     noteText: "The survey was funded by the harbour trust and run over three winters.")
    let mine = MarginRow(interjection: margin("m1", "This is the part I want to send to Sam — the keeper's log reads like a diary.", percent: 31),
                         itemTitle: "The Lighthouse Keepers", sessionDate: base)
    return [
        TimelineRailEntry(id: "source.beginning", position: 0, rank: 0, provenance: .source, title: "Beginning", detail: "",
                          action: .beginning),
        TimelineRailEntry(id: "source.chapter.c", position: 12, rank: 0, provenance: .source, title: chapter.title, detail: "",
                          action: .chapter(chapter)),
        TimelineRailEntry(id: "source.element.l", position: 20, rank: 0, provenance: .source, title: link.label, detail: "",
                          action: .sourceElement(link)),
        TimelineRailEntry(id: "footnote.3", position: 26, rank: 0, provenance: .source, title: note.noteText, detail: "",
                          action: .footnote(note)),
        TimelineRailEntry(id: "margin.m1", position: 31, rank: 1, provenance: .myMargin, title: mine.preview,
                          detail: "31% · Dec 18", action: .margin(mine)),
    ]
}

// MARK: Scenes (the real views, arranged as their screens arrange them)

struct LibraryScene: View {
    var body: some View {
        VStack(spacing: 0) {
            LibraryCollectionRowView(row: collectionRow, isCurrent: false, open: {}, play: {}, addToQueue: {}, rename: {},
                                     exportMargins: {}, delete: {})
                .padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            LibraryCollectionRowView(row: collectionRow, isCurrent: true, isPlayingNow: true, open: {}, play: {}, addToQueue: {},
                                     rename: {}, exportMargins: {}, delete: nil)
                .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .background(AppColors.background)
    }
}

struct MarginRowsScene: View {
    var body: some View {
        VStack(spacing: 0) {
            PlaybackMarginRowView(title: "This is the part I want to send to Sam — the keeper's log reads like a diary.",
                                  detail: "Chapter 2 · ¶4 · Dec 18", isShared: false, identifier: "m1",
                                  star: .init(isStarred: true, action: {}), showDetails: {}, play: {})
            PlaybackMarginRowView(title: "Sam: I'd never heard of the law of finds before this.", detail: "31% · Dec 17",
                                  isShared: true, identifier: "m2", goesTo: true, showDetails: {}, play: {})
            PlaybackMarginRowView(title: "Written note with a countdown", detail: "40% · Dec 16", countdown: "Plays in 0:12",
                                  isShared: false, identifier: "m3", star: .init(isStarred: false, action: {}),
                                  showDetails: {}, play: {})
        }
        .padding(.horizontal, 16)
        .background(AppColors.listeningBackground)
    }
}

struct TimelineScene: View {
    var body: some View {
        let entries = timelineEntries()
        VStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                TimelineRailRow(entry: entry, isCurrent: index == 2, isFirst: index == 0, isLast: index == entries.count - 1,
                                hidden: index == 1 ? .init(hiddenCount: 12, hasNew: true, containsCurrent: false) : nil,
                                currentLine: index == 2 ? "Current passage · 20%" : nil, action: {})
            }
        }
        .padding(.horizontal, 18)
        .background(AppColors.background)
    }
}

// MARK: Rendering

@MainActor
func render(_ name: String, _ view: some View, scheme: ColorScheme, size: DynamicTypeSize) -> TimeInterval {
    let start = Date()
    let root = view
        .frame(width: phoneWidth)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.colorScheme, scheme)
        .environment(\.dynamicTypeSize, size)
        .preferredColorScheme(scheme)
    let renderer = ImageRenderer(content: root)
    renderer.scale = 3
    let variant = "\(scheme == .dark ? "dark" : "light")-\(size == .large ? "default" : "ax5")"
    #if targetEnvironment(macCatalyst)
    guard let image = renderer.uiImage, let data = image.pngData() else { print("FAILED \(name)"); return 0 }
    let url = outDir.appending(path: "\(name)-catalyst-\(variant).png")
    let pixels = (Int(image.size.width * image.scale), Int(image.size.height * image.scale))
    #else
    var cgImage: CGImage?
    NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        cgImage = renderer.cgImage
    }
    guard let cgImage, let data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
        print("FAILED \(name)"); return 0
    }
    let url = outDir.appending(path: "\(name)-appkit-\(variant).png")
    let pixels = (cgImage.width, cgImage.height)
    #endif
    try? data.write(to: url)
    let seconds = Date().timeIntervalSince(start)
    print(String(format: "%@ %dx%d %.3fs", url.lastPathComponent, pixels.0, pixels.1, seconds))
    return seconds
}

@MainActor
func main() {
    #if !targetEnvironment(macCatalyst)
    _ = NSApplication.shared
    #endif
    let total = Date()
    for scheme in [ColorScheme.light, .dark] {
        for size in [DynamicTypeSize.large, .accessibility5] {
            _ = render("1-library-collection-row", LibraryScene(), scheme: scheme, size: size)
            _ = render("2-margin-rows", MarginRowsScene(), scheme: scheme, size: size)
            _ = render("3-timeline-rows", TimelineScene(), scheme: scheme, size: size)
        }
    }
    print(String(format: "rendered 12 PNGs in %.2fs", Date().timeIntervalSince(total)))
}

MainActor.assumeIsolated { main() }
