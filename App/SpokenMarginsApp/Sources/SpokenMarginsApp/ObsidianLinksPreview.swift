import SwiftUI

/// The picture under "Link notes for Obsidian" on a notes folder's page (#5553): what the switch does to notes. Off,
/// three Margin notes with code names and nothing joining them. On, a Margin with a readable name linked to its source
/// and the source to its publisher; with people on, the Margin also links to a person it mentions.
///
/// The sample text is fixed, never the listener's notes. It moves only when a switch changes, never when the page
/// opens: the drawn state starts at the switch's value. Through `withMotion`, so under Reduce Motion the final state
/// appears at once. Hidden from VoiceOver: the switch's own line carries the meaning.
struct ObsidianLinksPreview: View {
    let linked: Bool
    let people: Bool

    /// The linked picture's height; the unlinked one is centred in the same room.
    static let height: CGFloat = 124

    @State private var drawn: CGFloat
    @State private var shown: Bool
    @State private var personDrawn: CGFloat
    @State private var personShown: Bool

    init(linked: Bool, people: Bool) {
        self.linked = linked
        self.people = people
        _drawn = State(initialValue: linked ? 1 : 0)
        _shown = State(initialValue: linked)
        _personDrawn = State(initialValue: linked && people ? 1 : 0)
        _personShown = State(initialValue: linked && people)
    }

    var body: some View {
        Group {
            if linked { linkedPicture } else { unlinkedPicture }
        }
        .frame(maxWidth: 329, alignment: .leading)
        // One height for both states (#6356): flipping the switch never moves a control. With the page scrolled to its
        // end, a picture 40 points shorter with links off pulled everything above it, the switch included, down.
        .frame(height: Self.height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: linked) { _, now in
            drawn = 0
            shown = false
            personDrawn = 0
            personShown = false
            guard now else { return }
            withMotion(.easeOut(duration: 0.6)) { drawn = 1 }
            withMotion(.easeOut(duration: 0.45).delay(0.3)) { shown = true }
            if people { revealPerson() }
        }
        .onChange(of: people) { _, now in
            // `people` here is links && people, so turning links on changes both; the links handler reveals then.
            guard linked, personShown != now else { return }
            personDrawn = 0
            personShown = false
            if now { revealPerson() }
        }
        .accessibilityHidden(true)
    }

    private func revealPerson() {
        withMotion(.easeOut(duration: 0.6)) { personDrawn = 1 }
        withMotion(.easeOut(duration: 0.45).delay(0.3)) { personShown = true }
    }

    private var unlinkedPicture: some View {
        VStack(alignment: .leading, spacing: 6) {
            ObsidianPreviewChip(text: "Margin-8f3a1c.md", kind: .margin)
            ObsidianPreviewChip(text: "Margin-c41d07.md", kind: .margin)
            ObsidianPreviewChip(text: "Margin-2b9e44.md", kind: .margin)
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }

    private var linkedPicture: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, 329)
            let margin = CGPoint(x: width * 0.27, y: 22)
            let source = CGPoint(x: width * 0.76, y: 22)
            let publisher = CGPoint(x: width * 0.76, y: 102)
            let person = CGPoint(x: width * 0.27, y: 102)
            ZStack(alignment: .topLeading) {
                ObsidianPreviewLine(from: margin, to: source)
                    .trim(from: 0, to: drawn)
                    .stroke(AppColors.evergreen, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                ObsidianPreviewLine(from: source, to: publisher)
                    .trim(from: 0, to: drawn)
                    .stroke(AppColors.evergreen, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                if people {
                    ObsidianPreviewLine(from: margin, to: person)
                        .trim(from: 0, to: personDrawn)
                        .stroke(AppColors.evergreen, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                }
                ObsidianPreviewChip(text: "Why the tide matters", kind: .margin)
                    .position(margin)
                ObsidianPreviewChip(text: "The Quiet Engine", kind: .source)
                    .position(source)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown ? 0 : 8)
                ObsidianPreviewChip(text: "Harbor Review", kind: .source)
                    .position(publisher)
                    .opacity(shown ? 1 : 0)
                    .offset(y: shown ? 0 : 8)
                if people {
                    ObsidianPreviewChip(text: "Mara Quill", kind: .person)
                        .position(person)
                        .opacity(personShown ? 1 : 0)
                        .offset(y: personShown ? 0 : 8)
                }
            }
        }
    }
}

/// A straight link between two chips' centres, drawn under the chips so only the gap between them shows.
private struct ObsidianPreviewLine: Shape {
    let from: CGPoint
    let to: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        return path
    }
}

/// One note in the picture: a Margin (the capture colours with an ochre edge), a source or publisher (soft green), or
/// a person you mention (neutral, outlined, with a person glyph; plum is kept for friends and shared things).
private struct ObsidianPreviewChip: View {
    enum Kind { case margin, source, person }

    let text: String
    let kind: Kind

    var body: some View {
        HStack(spacing: 4) {
            if kind == .person {
                Image(systemName: "person").font(.caption2)
            }
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.leading, kind == .margin ? 11 : 8)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .foregroundStyle(kind == .margin ? AppColors.interjectText : AppColors.text)
        .background(fill)
        .overlay(alignment: .leading) {
            if kind == .margin {
                Rectangle().fill(AppColors.ochre).frame(width: 3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            if kind == .person {
                RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(AppColors.border, lineWidth: 1)
            }
        }
        .fixedSize()
    }

    private var fill: Color {
        switch kind {
        case .margin: AppColors.captureBackground
        case .source: AppColors.softGreen
        case .person: AppColors.panel
        }
    }
}
