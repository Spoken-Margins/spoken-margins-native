import SwiftUI
import SessionKit

/// A run of links the writer put side by side in one sentence, as one Timeline card (#5537): a header with the count,
/// the shared host and the place; the phrase with the linked words marked; then one row per link, each one tap to open
/// it. Pressing a row, or VoiceOver focus on it, deepens its word in the phrase, so "of" plainly leads to /glasswing.
/// Before, each link was a card of its own, which read as one link split into four.
struct TimelineLinkRunRow<Menu: View>: View, Equatable {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let entry: TimelineRailEntry
    let run: TimelineLinkRun
    let isFirst: Bool
    let isLast: Bool
    let isExpanded: Bool
    let open: (SourceElement) -> Void
    let toggleExpanded: () -> Void
    @ViewBuilder let menu: (SourceElement) -> Menu

    /// The element whose row is pressed (a ButtonStyle reports it) or holds VoiceOver focus.
    @State private var pressed: String?
    @AccessibilityFocusState private var focused: String?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry.id == rhs.entry.id && lhs.run == rhs.run && lhs.entry.position == rhs.entry.position
            && lhs.isFirst == rhs.isFirst && lhs.isLast == rhs.isLast
            && lhs.isExpanded == rhs.isExpanded
    }

    private var accessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }
    private var lit: String? { pressed ?? focused }
    private var accent: Color { AppColors.dynamicColor(TimelineRowPalette.labelColor(kind: .source)) }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if !accessibilitySize {
                TimelineRailSpine(isFirst: isFirst, isLast: isLast, markerTop: 14) {
                    Circle().fill(accent).frame(width: 13, height: 13)
                }
            }
            card
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardChrome(fill: AppColors.dynamicColor(TimelineRowPalette.fill(kind: .source, isCurrent: false).color),
                            stroke: TimelineRowPalette.stroke(kind: .source, isCurrent: false), cornerRadius: 14)
                .padding(.bottom, 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(entry.accessibilityIdentifier)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                header
                // At accessibility sizes the phrase only repeats the rows' words, in the same order, and pushes the
                // destinations under the dock; VoiceOver still reads it in this element's label.
                if !accessibilitySize {
                    Text(phrase)
                        .font(.callout)
                        .foregroundStyle(AppColors.text)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 4)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenHeader)

            ForEach(Array(run.elements.prefix(run.visibleRowCount(expanded: isExpanded)).enumerated()), id: \.element.id) { index, element in
                row(element, index: index)
                    .motionTransition(.opacity.combined(with: .offset(y: 8)))
            }
            let hidden = run.hiddenRowCount(expanded: isExpanded)
            if hidden > 0 {
                moreRow(hidden: hidden)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Label(TimelineRowLines.linkRunHeader(count: run.elements.count, sharedHost: run.sharedHost,
                                                 accessibilitySize: accessibilitySize),
                  systemImage: TimelineRowLines.kindSystemImage(.link))
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(entry.cornerLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize()
        }
    }

    /// The phrase with each linked word semibold on a light evergreen tint; the lit one deeper and underlined, so the change
    /// doesn't rest on colour alone. No underline otherwise and no accent text: the phrase is not a control.
    private var phrase: AttributedString {
        var text = AttributedString(run.phrase)
        let characters = Array(run.phrase)
        for (offset, range) in run.phraseRanges.enumerated() where range.lowerBound >= 0 && range.upperBound <= characters.count {
            let lower = text.characters.index(text.startIndex, offsetBy: range.lowerBound)
            let upper = text.characters.index(text.startIndex, offsetBy: range.upperBound)
            let isLit = run.elements[offset].id == lit
            text[lower..<upper].font = .callout.weight(.semibold)
            text[lower..<upper].backgroundColor = AppColors.evergreen.opacity(isLit ? 0.4 : 0.16)
            if isLit { text[lower..<upper].underlineStyle = Text.LineStyle.single }
        }
        return text
    }

    private var spokenHeader: String {
        TimelineRowLines.spokenLabel(role: entry.rowRole, title: run.spokenPhrase, spokenPosition: entry.spokenPosition,
                                     currentSpoken: nil, containsCurrent: false) ?? run.spokenPhrase
    }

    private func row(_ element: SourceElement, index: Int) -> some View {
        Button { open(element) } label: {
            rowContent(element, index: index)
                .padding(.horizontal, 12)
                .padding(.vertical, accessibilitySize ? 10 : 0)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(lit == element.id ? AppColors.evergreen.opacity(0.1) : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(LinkRunRowButtonStyle(id: element.id, pressed: $pressed))
        .overlay(alignment: .top) { Rectangle().fill(AppColors.border).frame(height: 0.5) }
        .contextMenu { menu(element) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TimelineRowLines.linkRunRowLabel(words: element.label, fullDestination: run.fullDestinations[index]))
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isLink)
        .accessibilityAction { open(element) }
        .accessibilityActions { menu(element) }
        .accessibilityFocused($focused, equals: element.id)
        .accessibilityIdentifier("timeline.sourceElement.\(element.id)")
    }

    @ViewBuilder
    private func rowContent(_ element: SourceElement, index: Int) -> some View {
        let words = Text(element.label)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppColors.text)
            .multilineTextAlignment(.leading)
        let arrow = Image(systemName: "arrow.up.right")
            .font(.footnote)
            .foregroundStyle(AppColors.secondaryText)
            .accessibilityHidden(true)
        if accessibilitySize {
            // The words over the whole address, which wraps at "/", "-" and "." rather than mid-word, and never truncates.
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    words.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    arrow
                }
                Text(Self.breakable(run.fullDestinations[index]))
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                words
                    .lineLimit(2)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                destination(element, index: index)
                arrow
            }
        }
    }

    /// The path when the header names the host; otherwise the host, kept whole, then the path, which truncates in the
    /// middle so its end, which tells links apart, always shows.
    @ViewBuilder
    private func destination(_ element: SourceElement, index: Int) -> some View {
        let shown = run.destinations[index]
        if run.sharedHost == nil, let host = element.timelineLinkHost, shown.hasPrefix(host), shown.count > host.count {
            HStack(spacing: 0) {
                Text(host).fixedSize()
                Text(String(shown.dropFirst(host.count))).lineLimit(1).truncationMode(.middle)
            }
            .font(.footnote)
            .foregroundStyle(AppColors.secondaryText)
        } else {
            Text(shown)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func moreRow(hidden: Int) -> some View {
        Button(action: toggleExpanded) {
            Label(TimelineRowLines.linkRunMoreTitle(hidden: hidden), systemImage: "chevron.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accent)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Rectangle().fill(AppColors.border).frame(height: 0.5) }
        .accessibilityLabel(TimelineRowLines.linkRunMoreSpoken(hidden: hidden))
        .accessibilityIdentifier("timeline.linkRun.more.\(run.id)")
    }

    /// The address with a zero-width space after each "/", "-" and ".", so a long one breaks there. Display only.
    static func breakable(_ address: String) -> String {
        var result = ""
        for character in address {
            result.append(character)
            if character == "/" || character == "-" || character == "." { result.append("\u{200B}") }
        }
        return result
    }
}

/// A run row's press: reported to the card, which lights the row's word in the phrase and tints the row. The tint change
/// goes through `withMotion`, so under Reduce Motion it is instant.
private struct LinkRunRowButtonStyle: ButtonStyle {
    let id: String
    @Binding var pressed: String?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, isPressed in
                withMotion(.easeOut(duration: 0.12)) {
                    if isPressed {
                        pressed = id
                    } else if pressed == id {
                        pressed = nil
                    }
                }
            }
    }
}
