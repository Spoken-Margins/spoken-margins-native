import SwiftUI
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

/// The existing source reader sheet, with one selectable chapter and an initial sentence scroll.
///
/// The listener can step to the previous or next chapter and back without leaving the sheet (#1579). Stepping is
/// reading only: it never moves playback, and the playing chapter's lit sentence returns when they step back.
struct NativeTextPeekView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @State private var browser: PlaybackTextReaderBrowser

    static let sheetIdentifier = "nativeText.peek.sheet"
    static let textIdentifier = "nativeText.peek.text"
    static let chapterIdentifier = "nativeText.peek.chapter"
    static let previousIdentifier = "nativeText.peek.previous"
    static let nextIdentifier = "nativeText.peek.next"
    static let playingIdentifier = "nativeText.peek.playing"

    /// - Parameters:
    ///   - target: Chosen by `PlaybackTextReaderTarget.resolve`, the same rule as the More sheet's Text button (#1547).
    ///   - text: The item's stored text and its chapters, which the controls step through. Without chapters there are
    ///     no controls.
    init(title: String, target: PlaybackTextReaderTarget, text: String = "", chapters: [Chapter] = []) {
        self.title = title
        _browser = State(initialValue: PlaybackTextReaderBrowser(text: text, chapters: chapters, opening: target))
    }

    private var reader: PlaybackLivePassage.Reader { browser.reader }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(reader.chapterTitle ?? "Full Text").font(.headline)
                        .accessibilityIdentifier(NativeTextPeekView.chapterIdentifier)
                    if let position = browser.position, position.count > 1 {
                        Spacer(minLength: 8)
                        Text("\(position.number) of \(position.count)")
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .fixedSize()
                            .accessibilityLabel("Chapter \(position.number) of \(position.count)")
                    }
                }
                if !reader.text.isEmpty {
                    NativeTextReader(reader: reader)
                        // Set at the SwiftUI layer too: an identifier on an ancestor replaces the
                        // UITextView's own, so the child must state its identifier explicitly.
                        .accessibilityIdentifier(NativeTextPeekView.textIdentifier)
                } else {
                    Text("No native text is available.")
                    Spacer()
                }
                if let position = browser.position, position.count > 1 { chapterControls }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppColors.inputBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .increasedContrastEdge(cornerRadius: 14)
            .padding(20)
            .navigationTitle(title.isEmpty ? "Source Text" : title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                }
            }
            // Contain the children so the sheet's identifier labels this container
            // instead of being pushed down onto the text view.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(NativeTextPeekView.sheetIdentifier)
        }
    }
}

extension NativeTextPeekView {
    /// Changes the shown chapter, then says which one it is: the text and heading are replaced in place and focus stays
    /// on the pressed button, so VoiceOver would otherwise say nothing (#3728).
    private func stepChapter(_ change: () -> Void) {
        change()
        if let text = VoiceOverAnnouncements.readerChapter(position: browser.position, title: reader.chapterTitle) {
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private var chapterControls: some View {
        HStack(spacing: 12) {
            Button { stepChapter { browser.step(.previous) } } label: {
                Label("Previous chapter", systemImage: "chevron.left").labelStyle(.iconOnly)
            }
            .disabled(!browser.canStep(.previous))
            .accessibilityIdentifier(NativeTextPeekView.previousIdentifier)
            Spacer(minLength: 0)
            if !browser.isAtOpening {
                Button("Playing chapter") { stepChapter { browser.returnToOpening() } }
                    .lineLimit(2)
                    .accessibilityIdentifier(NativeTextPeekView.playingIdentifier)
                Spacer(minLength: 0)
            }
            Button { stepChapter { browser.step(.next) } } label: {
                Label("Next chapter", systemImage: "chevron.right").labelStyle(.iconOnly)
            }
            .disabled(!browser.canStep(.next))
            .accessibilityIdentifier(NativeTextPeekView.nextIdentifier)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .padding(.top, 4)
    }
}

private struct NativeTextReader: UIViewRepresentable {
    let reader: PlaybackLivePassage.Reader
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeUIView(context: Context) -> NativeTextReaderView { NativeTextReaderView() }

    func updateUIView(_ view: NativeTextReaderView, context: Context) {
        // Reading the environment makes Dynamic Type changes update the UIKit font too.
        _ = dynamicTypeSize
        view.display(reader, font: .preferredFont(forTextStyle: .body, compatibleWith: view.traitCollection))
    }
}

/// Uses one text storage so selection can cross sentence and paragraph boundaries.
final class NativeTextReaderView: UITextView {
    private var displayedReader: PlaybackLivePassage.Reader?
    private var displayedFont: UIFont?
    private var pendingInitialRange: NSRange?

    init() {
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        isSelectable = true
        adjustsFontForContentSizeCategory = true
        backgroundColor = .clear
        textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 16, right: 0)
        accessibilityIdentifier = NativeTextPeekView.textIdentifier
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func display(_ reader: PlaybackLivePassage.Reader, font: UIFont) {
        let changedDocument = displayedReader != reader
        guard changedDocument || displayedFont != font else { return }
        let previousSelection = selectedRange
        let previousOffset = contentOffset
        displayedReader = reader
        displayedFont = font
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        let content = NSMutableAttributedString(string: reader.text, attributes: [
            .font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph
        ])
        if let span = ReaderSentenceHighlight.span(textLength: content.length, sentence: reader.currentSentenceRange) {
            Self.applySentenceHighlight(span, to: content)
        }
        attributedText = content
        if changedDocument {
            pendingInitialRange = reader.currentSentenceRange
            setContentOffset(.zero, animated: false)
        } else {
            // A font update may relayout the chapter, but must not replace the user's selection.
            selectedRange = previousSelection
            setContentOffset(previousOffset, animated: false)
        }
        setNeedsLayout()
    }

    /// Draws what `ReaderSentenceHighlight` decided: an ochre fill and a thick underline (#3736). The underline is the
    /// cue that does not rest on hue, so it is always drawn, not only under Differentiate Without Color.
    static func applySentenceHighlight(_ span: ReaderSentenceHighlight.Span, to content: NSMutableAttributedString) {
        content.addAttribute(.backgroundColor, value: dynamicColor(span.fill).withAlphaComponent(span.fillAlpha), range: span.range)
        if span.underlineIsThick {
            content.addAttribute(.underlineStyle, value: NSUnderlineStyle.thick.rawValue, range: span.range)
            content.addAttribute(.underlineColor, value: dynamicColor(span.underline), range: span.range)
        }
    }

    /// Re-resolves with the appearance, like `AppColors.dynamicColor`.
    private static func dynamicColor(_ colors: AppDynamicRGB) -> UIColor {
        UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? colors.dark : colors.light
            return UIColor(red: value.red, green: value.green, blue: value.blue, alpha: 1)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, let range = pendingInitialRange else { return }
        pendingInitialRange = nil
        if let manager = textLayoutManager {
            manager.ensureLayout(for: manager.documentRange)
        } else {
            layoutManager.ensureLayout(for: textContainer)
        }
        // A long sentence may exceed the viewport at accessibility text sizes.
        // Reveal its beginning while retaining the highlight over the entire sentence.
        scrollRangeToVisible(NSRange(location: range.location, length: min(1, range.length)))
    }
}
