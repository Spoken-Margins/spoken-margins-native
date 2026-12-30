import SwiftUI
import SessionKit

/// #5626: the pick screen's body when something was shared before the first launch. With no feed (a test that hosts
/// the pick alone) or nothing to show, it is the plain pick.
struct FirstRunArrivalSlot<Pick: View>: View {
    let feed: FirstRunArrivalFeed?
    @Binding var tappedFrame: CGRect?
    /// Something arrived while a tile's sheet was up: the sheet closes so the arrival can be seen.
    let onArrive: () -> Void
    @ViewBuilder let pick: () -> Pick

    var body: some View {
        if let feed {
            Observed(feed: feed, tappedFrame: $tappedFrame, onArrive: onArrive, pick: pick)
        } else {
            pick()
        }
    }

    private struct Observed: View {
        @ObservedObject var feed: FirstRunArrivalFeed
        @Binding var tappedFrame: CGRect?
        let onArrive: () -> Void
        let pick: () -> Pick
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let shown = feed.shown(accessibilitySize: dynamicTypeSize.isAccessibilitySize)
            Group {
                if feed.holdsPick {
                    // The launch is still looking for a page shared before it (#6147): neither the question nor the card.
                    Color.clear.frame(maxWidth: .infinity, minHeight: 1).accessibilityHidden(true)
                } else if let shown {
                    FirstRunArrivalView(shown: shown, tappedFrame: $tappedFrame, pickOther: feed.showPickTiles)
                        .transition(.opacity)
                } else {
                    pick().transition(.opacity)
                }
            }
            .motionAnimation(.easeInOut(duration: reduceMotion ? 0.2 : 0.25), value: shown == nil)
            .onChange(of: shown != nil) { _, arrived in if arrived { onArrive() } }
        }
    }
}

/// "You sent this": one card in the pick tiles' shape with one Play, up to two rows, a count, and "Pick something
/// else" (the #5626 Design).
struct FirstRunArrivalView: View {
    let shown: FirstRunArrival.Shown
    @Binding var tappedFrame: CGRect?
    let pickOther: () -> Void

    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var risen = false
    @State private var cardFrame: CGRect?

    private var accessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }
    private var hero: FirstRunArrival.Card { shown.hero }
    private var heroWords: Words { Words(card: hero, rows: model.libraryItems) }
    private var heroIsAProblem: Bool { hero.state == .offline || heroWords.failureReason != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(shown.heading)
                .font(.system(.largeTitle, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 18)
            card
                .padding(.top, accessibilitySize ? 20 : 28)
                .opacity(risen ? 1 : 0)
                .offset(y: risen || reduceMotion ? 0 : 8)
            if !shown.others.isEmpty { rows.padding(.top, 18) }
            if let more = FirstRunArrival.moreLine(shown.moreCount) {
                footnoteLine(more).padding(.top, 10)
            }
            if let failure = shown.failureLine {
                footnoteLine(failure).padding(.top, 6).accessibilityIdentifier("firstRun.arrival.failureLine")
            }
            if heroIsAProblem {
                if let entry = retryEntry {
                    textButton("Try again", identifier: "firstRun.arrival.retry") { model.retryImportInboxEntry(entry) }
                        .padding(.top, 10)
                }
            } else {
                textButton("Pick something else", identifier: "firstRun.arrival.pickOther", action: pickOther)
                    .padding(.top, shown.others.isEmpty ? 10 : 2)
            }
        }
        .onAppear { withMotion(.easeOut(duration: 0.45)) { risen = true } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("firstRun.arrival")
    }

    // MARK: The card

    private var card: some View {
        let words = heroWords
        return VStack(spacing: 0) {
            if !accessibilitySize {
                ZStack {
                    pictureGround
                    FirstRunArrivalArt(
                        pageOnly: heroIsAProblem,
                        moving: hero.state == .ready && words.isReady && !reduceMotion)
                        .frame(width: 320, height: 150)
                        .opacity(words.isReady ? 1 : 0.45)
                }
                .frame(height: 160)
                .clipped()
                .accessibilityHidden(true)
                Rectangle().fill(AppColors.border).frame(height: 0.5)
            }
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    if !accessibilitySize {
                        switch FirstRunArrivalWords.sourceSlot(
                            source: words.source, loading: !words.isReady, problem: heroIsAProblem, sourceless: words.isSourceless) {
                        case .text(let source):
                            Text(source).font(.footnote.weight(.semibold)).foregroundStyle(AppColors.secondaryText)
                        case .placeholder:
                            // Until the drain reads the host, so the title and Play don't move when it comes (Design, Loading).
                            Text(verbatim: " ").font(.footnote.weight(.semibold)).hidden()
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .overlay(placeholderBar(height: 10, fraction: 0.4))
                        case .hidden:
                            EmptyView()
                        }
                    }
                    if let title = words.title {
                        Text(title)
                            .font(.system(.title3, design: .serif).weight(.bold))
                            .foregroundStyle(AppColors.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 3).padding(.bottom, 2)
                    } else {
                        placeholderBar(height: 18, fraction: 0.78).frame(height: 25)
                    }
                    if heroIsAProblem {
                        statusLine(FirstRunArrivalWords.statusLine(for: hero.state) ?? "")
                    } else if let kind = words.kindLine {
                        Text(kind).font(.footnote).foregroundStyle(AppColors.secondaryText)
                    } else {
                        placeholderBar(height: 10, fraction: 0.34).frame(height: 18)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(cardLabel(words))
                .accessibilityIdentifier("firstRun.arrival.card")
                primaryButton(words).padding(.top, 14)
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(labelGround)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardFrame = $0 }
    }

    @ViewBuilder
    private func primaryButton(_ words: Words) -> some View {
        if heroIsAProblem {
            capsule(filled: true) {
                Text("Pick something else")
            } action: { pickOther() }
            .accessibilityIdentifier("firstRun.arrival.pickOther")
        } else if words.isReady, let itemId = hero.itemId {
            capsule(filled: true) {
                Label("Play", systemImage: "play.fill")
            } action: { play(itemId) }
            .accessibilityHint("Plays it now")
            .accessibilityIdentifier("firstRun.arrival.play")
        } else {
            capsule(filled: false) {
                HStack(spacing: 8) { ProgressView(); Text("Getting it…") }
            } action: {}
            .disabled(true)
            .accessibilityLabel("Getting what you sent")
            .accessibilityIdentifier("firstRun.arrival.play")
        }
    }

    private func capsule<Content: View>(filled: Bool, @ViewBuilder label: () -> Content, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label()
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(filled ? Color.white : AppColors.secondaryText)
                .background(filled ? AppColors.primaryAction : AppColors.softGreen, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func play(_ itemId: String) {
        tappedFrame = cardFrame
        _ = model.startItem(id: itemId)
    }

    // MARK: Rows

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(shown.others.enumerated()), id: \.element.id) { index, card in
                if index > 0 { Rectangle().fill(AppColors.border).frame(height: 0.5).padding(.leading, 70) }
                row(card, index: index)
            }
        }
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
    }

    private func row(_ card: FirstRunArrival.Card, index: Int) -> some View {
        let words = Words(card: card, rows: model.libraryItems)
        return HStack(spacing: 14) {
            Group {
                if words.isReady {
                    FirstRunArrivalMiniPage(isPDF: words.isPDF)
                } else if card.state == .offline {
                    Image(systemName: "icloud.slash").foregroundStyle(AppColors.warningText)
                } else {
                    ProgressView()
                }
            }
            .frame(width: 40, height: 48)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(words.title ?? card.host ?? "Coming in")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let kind = words.kindLine {
                    Text(kind).font(.footnote).foregroundStyle(AppColors.secondaryText)
                } else if card.state == .offline {
                    Text("Waiting for a connection").font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if words.isReady, let itemId = card.itemId {
                Button { play(itemId) } label: {
                    Image(systemName: "play.circle").font(.title2).foregroundStyle(AppColors.evergreen)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play \(words.title ?? "it")")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("firstRun.arrival.row.\(index)")
    }

    // MARK: Pieces

    private func statusLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(AppColors.warningText)
        .padding(.top, 8)
    }

    private func placeholderBar(height: CGFloat, fraction: CGFloat) -> some View {
        GeometryReader { proxy in
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(AppColors.border.opacity(0.75))
                .frame(width: proxy.size.width * fraction, height: height)
                .frame(maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }

    private func footnoteLine(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(AppColors.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    private func textButton(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(AppColors.evergreen)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func cardLabel(_ words: Words) -> String {
        if !words.isReady, !heroIsAProblem { return "Getting what you sent." }
        let status = heroIsAProblem ? FirstRunArrivalWords.statusLine(for: hero.state) : nil
        let label = FirstRunArrivalWords.accessibilityLabel(
            heading: shown.heading, title: words.title ?? "something", source: words.source,
            kind: heroIsAProblem ? "" : (words.kind ?? ""), spokenLength: words.spokenLength)
        return [label, status].compactMap { $0 }.joined(separator: " ")
    }

    /// The Import Inbox entry a failed share sits in; refusals are deleted, so they get no Try again.
    private var retryEntry: ImportInboxEntry? {
        guard heroWords.failureReason != nil else { return nil }
        let id = hero.id
        return model.importInbox.first { entry in
            switch entry.kind {
            case .sourceLink: id == "link:" + entry.payloadID
            case .browserText: id == "text:" + entry.payloadID
            }
        }
    }

    private var pictureGround: Color {
        colorScheme == .dark ? Color(red: 0x2E / 255, green: 0x40 / 255, blue: 0x33 / 255) : AppColors.softGreen
    }

    private var labelGround: Color {
        colorScheme == .dark ? Color(red: 0x21 / 255, green: 0x29 / 255, blue: 0x24 / 255) : AppColors.panel
    }

    /// A card's words: from its Library row once the item is in, else from the handoff.
    struct Words {
        var title: String?
        var source: String?
        var isSourceless = false
        var kind: String?
        var kindLine: String?
        var spokenLength: String?
        var isReady = false
        var isPDF = false
        var failureReason: String?

        init(card: FirstRunArrival.Card, rows: [LibraryItemRow]) {
            if case .failed(let reason, _) = card.state { failureReason = reason }
            if card.state == .ready, let itemId = card.itemId, let row = rows.first(where: { $0.id == itemId }) {
                isReady = true
                title = row.title
                source = FirstRunArrivalWords.readySourceLine(
                    sourceURL: row.sourceURL, sourceReference: row.sourceReference, pendingHost: card.host)
                let kind = row.openingOnly ? FreeOpening.rowLabel : LibraryRowWording.kindLabel(
                    mediaType: row.mediaType, sourceReference: row.sourceReference,
                    sourceReferenceType: row.sourceReferenceType, usesNewReader: row.usesNewReader)
                self.kind = kind
                isPDF = kind.hasPrefix("PDF")
                let length = ItemLengthWords.total(
                    textCharacterCount: row.textCharacterCount, mediaDurationMs: row.mediaDurationMs, playbackSpeed: 1)
                kindLine = FirstRunArrivalWords.kindLine(kind: kind, length: length?.visible)
                spokenLength = length?.spoken
            } else {
                source = card.host
                isSourceless = card.isSourceless
                switch card.state {
                case .offline, .failed: title = FirstRunArrivalWords.pendingTitle(title: card.title, host: card.host) ?? "Something you sent"
                case .loading, .ready: title = card.title
                }
            }
        }
    }
}

/// A page, a dashed arrow and five voice bars: what was sent becomes something to hear. The page alone, faded, when
/// nothing is promised yet (offline, couldn't read it). One drawing for every kind (Design, Default 9).
struct FirstRunArrivalArt: View {
    let pageOnly: Bool
    let moving: Bool

    var body: some View {
        TimelineView(AnimationTimelineSchedule(paused: !moving)) { context in
            let time = moving ? context.date.timeIntervalSinceReferenceDate : 0
            HStack(spacing: 18) {
                page
                if !pageOnly {
                    arrow(phase: time.truncatingRemainder(dividingBy: 1.2) / 1.2)
                    bars(time: time)
                }
            }
        }
    }

    private var page: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(AppColors.panel)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 7) {
                    Capsule().fill(AppColors.text).frame(width: 52, height: 7)
                    ForEach(0..<4, id: \.self) { line in
                        Capsule().fill(AppColors.secondaryText.opacity(0.4)).frame(width: line == 3 ? 40 : 62, height: 5)
                    }
                }
                .padding(14)
            }
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppColors.border, lineWidth: 1.5) }
            .frame(width: 92, height: 116)
    }

    private func arrow(phase: Double) -> some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 7)); path.addLine(to: CGPoint(x: 60, y: 7))
            path.move(to: CGPoint(x: 51, y: 0)); path.addLine(to: CGPoint(x: 60, y: 7)); path.addLine(to: CGPoint(x: 51, y: 14))
        }
        .stroke(AppColors.evergreen, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 5], dashPhase: -11 * phase))
        .frame(width: 60, height: 14)
    }

    /// Five bars; once ready they pulse in a 1.1 s wave, 0.15 s apart.
    private func bars(time: Double) -> some View {
        let heights: [CGFloat] = [34, 58, 80, 52, 30]
        return HStack(alignment: .center, spacing: 7) {
            ForEach(0..<5, id: \.self) { index in
                let wave = moving ? (sin((time - Double(index) * 0.15) * 2 * .pi / 1.1) + 1) / 2 : 1
                Capsule()
                    .fill(AppColors.evergreen)
                    .frame(width: 9, height: heights[index] * (0.6 + 0.4 * wave))
            }
        }
        .frame(width: 80, height: 90)
    }
}

/// A row's small page glyph; a PDF gets a folded corner and an `ochre` rule.
private struct FirstRunArrivalMiniPage: View {
    let isPDF: Bool

    /// The page's title rule: an `ochre` fill on a PDF (a fill, never text), the text colour otherwise.
    private var ruleColor: Color {
        if isPDF { return AppColors.ochre }
        return AppColors.text
    }

    var body: some View {
        UnevenRoundedRectangle(
            topLeadingRadius: isPDF ? 4 : 6, bottomLeadingRadius: 6, bottomTrailingRadius: 6,
            topTrailingRadius: isPDF ? 12 : 6, style: .continuous)
            .fill(AppColors.panel)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(ruleColor).frame(width: isPDF ? 19 : 26, height: isPDF ? 3 : 4)
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule().fill(AppColors.border).frame(width: 22, height: 3)
                    }
                }
                .padding(.top, 8).padding(.leading, 7)
            }
            .overlay {
                UnevenRoundedRectangle(
                    topLeadingRadius: isPDF ? 4 : 6, bottomLeadingRadius: 6, bottomTrailingRadius: 6,
                    topTrailingRadius: isPDF ? 12 : 6, style: .continuous)
                    .stroke(AppColors.border, lineWidth: 0.75)
            }
            .frame(width: 40, height: 48)
    }
}
