import SessionKit
import SwiftUI
import UniformTypeIdentifiers

/// Where a filing control is drawn: the player's dark listening surface, or the bone screens (the Margins tab).
enum MarginFilingSurface {
    case listening
    case page

    var accent: Color { self == .listening ? AppColors.listeningAccent : AppColors.evergreen }
    var secondary: Color { self == .listening ? AppColors.watchSecondary : AppColors.secondaryText }
    var filledBackground: Color { self == .listening ? AppColors.listeningAccent.opacity(0.16) : AppColors.softGreen }
    var filledText: Color { self == .listening ? .white : AppColors.text }
}

/// The screen a filing chip is drawn on (`MarginFilingCenter.chipsShown`): set once by the list that holds the rows.
private struct MarginFilingScreenKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var marginFilingScreen: String? {
        get { self[MarginFilingScreenKey.self] }
        set { self[MarginFilingScreenKey.self] = newValue }
    }
}

/// The chip under one of the listener's own Margins (#6061 Design, screens 2 to 5): the phone's suggestion (dashed, ✦),
/// the project it is filed in (filled, folder), or "File…". It opens the filing menu. With no project there is no chip.
struct MarginFilingChip: View {
    /// The Margin's session-scoped id (`MarginRow.id`).
    let marginID: String
    var surface: MarginFilingSurface = .listening
    @ObservedObject private var center = MarginFilingCenter.shared
    @Environment(\.marginFilingScreen) private var screen
    @State private var addingProject = false
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 32

    var body: some View {
        // Chips show for the whole visit or not at all, so projects loading after the screen drew never push the rows
        // down (#6478); a project the listener adds shows them at once.
        if center.chipsShown(screen: screen) {
            let state = center.chipState(marginID)
            Menu {
                menuItems(state)
            } label: {
                label(state)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel(MarginFilingWords.chipAccessibility(state, name: center.projectName))
            .accessibilityHint("Opens filing choices")
            .accessibilityIdentifier("marginFiling.chip.\(marginID)")
            .onAppear { center.noteShown(marginID) }
            .trackedSheet(isPresented: $addingProject) {
                if let output = center.output { NewProjectSheet(coordinator: output) }
            }
        } else {
            Color.clear.frame(width: 0, height: 0)
                .onAppear { center.noteNoChips(screen: screen) }
        }
    }

    @ViewBuilder
    private func menuItems(_ state: MarginFiling.ChipState) -> some View {
        if case .suggested(let id) = state, let name = center.projectName(id) {
            Button { center.file(marginID, in: id) } label: {
                Label(MarginFilingWords.fileIn(name), systemImage: "sparkles")
            }
        }
        // Every project by name, the suggested one too (Design, screen 4 rule: "File in <suggested>", then every project).
        ForEach(center.projects) { project in
            Button { center.file(marginID, in: project.id) } label: {
                if case .filed(let id) = state, id == project.id {
                    Label(project.name, systemImage: "checkmark")
                } else {
                    Text(project.name)
                }
            }
        }
        Button { center.file(marginID, in: nil) } label: {
            if case .none = state, center.book.filing(marginID)?.declined == true {
                Label(MarginFilingWords.notFiled, systemImage: "checkmark")
            } else {
                Text(MarginFilingWords.notFiled)
            }
        }
        Divider()
        Button { addingProject = true } label: { Label(MarginFilingWords.newProject, systemImage: "plus") }
    }

    private func label(_ state: MarginFiling.ChipState) -> some View {
        let parts: (symbol: String, text: String, style: ChipStyle) = {
            switch state {
            case .suggested(let id): return ("sparkles", center.projectName(id) ?? "", .suggested)
            case .filed(let id): return ("folder.fill", center.projectName(id) ?? "", .filed)
            case .none: return ("folder", MarginFilingWords.fileEllipsis, .none)
            }
        }()
        return HStack(spacing: 6) {
            Image(systemName: parts.symbol).imageScale(.small)
            // One line, the end of a long name cut: a suggestion arriving on its own must not make the chip taller and
            // move the rows under it (#6478; Default taken on #6061, replacing the Design's wrap at AX5). The whole name
            // is in the VoiceOver label and the menu.
            Text(parts.text).lineLimit(1).truncationMode(.tail)
            Image(systemName: "chevron.down").imageScale(.small).font(.caption.weight(.semibold))
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(parts.style == .filed ? surface.filledText : parts.style == .suggested ? surface.accent : surface.secondary)
        .padding(.horizontal, 12)
        .frame(minHeight: height)
        .background {
            switch parts.style {
            case .filed: Capsule().fill(surface.filledBackground)
            case .suggested: Capsule().strokeBorder(surface.accent, style: StrokeStyle(lineWidth: 1.25, dash: [4, 3]))
            case .none: Capsule().strokeBorder(surface.secondary.opacity(0.6), lineWidth: 1)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private enum ChipStyle { case suggested, filed, none }
}

/// "File N as suggested · Spoken Margins 1 · House 1 · File all" (#6061 Design, screen 2): shown when two or more of the
/// shown Margins carry a suggestion the listener hasn't answered. File all is the screen's one filled accent button.
///
/// It never moves a Margin row on its own (AGENTS.md, #6478): whether it has room is decided when the screen appears
/// (`MarginFilingBarHold`, kept per screen by `MarginFilingCenter`; the screen calls `screenLeft` when it closes). The room
/// is kept when a bar is due or two or more shown Margins still wait for a suggestion; the card says "Suggesting
/// projects…" until they are in. The card has one fixed shape, so what it says never changes its height. Only File all
/// takes the room away.
struct MarginFilingBarView: View {
    /// The screen this bar belongs to, for its hold (`MarginFilingCenter.barDisplay`): one per screen visit.
    let screen: String
    /// The shown Margins' session-scoped ids, in the order shown.
    let marginIDs: [String]
    var surface: MarginFilingSurface = .listening
    @ObservedObject private var center = MarginFilingCenter.shared

    var body: some View {
        MarginFilingBarContent(display: center.barDisplay(screen: screen, marginIDs: marginIDs), surface: surface) { bar in
            center.barFiledAll(screen: screen, bar)
        }
    }
}

/// What the File all bar draws for a `MarginFilingBarHold.Display`. Separate from `MarginFilingBarView` so a test can mount
/// each state and compare where the rows under it land.
///
/// Every state draws the same card: a title line and a second line, each held to one line, and the File all button's
/// place (hidden while there is nothing to file). A title or counts line too wide for one line falls back to a shorter
/// one ("File 10", "3 projects"), never to a second line (audit on 6b28604).
struct MarginFilingBarContent: View {
    let display: MarginFilingBarHold.Display
    var surface: MarginFilingSurface = .listening
    let fileAll: (MarginFilingBar) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The Design's rise (8 pt, 0.45 s) when the suggestions are in, drawn as an offset so nothing under it moves.
    @State private var risen = false

    var body: some View {
        switch display {
        case .none:
            EmptyView()
        case .bar(let bar):
            card(title: [bar.title, MarginFilingWords.barShortTitle(count: bar.marginIDs.count)],
                 line: [bar.countsLine, MarginFilingWords.barProjects(bar.counts.count)],
                 accessibilityLabel: bar.accessibilityLabel, bar: bar)
                .offset(y: risen || reduceMotion ? 0 : 8)
                .opacity(risen || reduceMotion ? 1 : 0)
                .onAppear {
                    guard !risen else { return }
                    withMotion(.easeOut(duration: 0.45)) { risen = true }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("marginFiling.bar")
        case .finding(let waiting):
            card(title: [MarginFilingWords.findingTitle], line: [MarginFilingWords.findingLine(waiting: waiting)],
                 accessibilityLabel: MarginFilingWords.findingTitle + " " + MarginFilingWords.findingLine(waiting: waiting), bar: nil)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("marginFiling.barFinding")
        case .settled:
            card(title: [MarginFilingWords.settledTitle], line: [MarginFilingWords.settledLine],
                 accessibilityLabel: MarginFilingWords.settledTitle + ". " + MarginFilingWords.settledLine, bar: nil)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("marginFiling.barSettled")
        }
    }

    /// One line of text: the first choice that fits, else the last, cut.
    private func oneLine(_ choices: [String], font: Font, color: Color) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                Text(choice).fixedSize(horizontal: true, vertical: false)
            }
            Text(choices.last ?? "").lineLimit(1).truncationMode(.tail)
        }
        .font(font)
        .foregroundStyle(color)
    }

    private func card(title: [String], line: [String], accessibilityLabel: String, bar: MarginFilingBar?) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                oneLine(title, font: .subheadline.weight(.semibold), color: surface == .listening ? .white : AppColors.text)
                oneLine(line, font: .footnote, color: surface.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            // The button's place is kept in every state, so the card is one height whatever it says.
            Button { if let bar { fileAll(bar) } } label: {
                Text(MarginFilingWords.fileAll)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(surface == .listening ? AppColors.captureText : .white)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(Capsule().fill(surface == .listening ? AppColors.listeningAccent : AppColors.primaryAction))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(bar == nil ? 0 : 1)
            .disabled(bar == nil)
            .accessibilityHidden(bar == nil)
            .accessibilityIdentifier("marginFiling.fileAll")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 14)
                .fill(surface == .listening ? AppColors.listeningAccent.opacity(0.12) : AppColors.panel)
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(
                    surface == .listening ? AppColors.listeningAccent.opacity(0.35) : AppColors.border, lineWidth: 0.75))
        }
    }
}

/// New Project (#6061 Design, screen 8): a name, "What goes here" (what the phone reads to suggest it), the folder, and a
/// preview of the note it will get.
struct NewProjectSheet: View {
    @ObservedObject var coordinator: MarginOutputCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var note = ""
    @State private var folder: URL?
    /// The folder picker is asked of this sheet's own host, the one file importer it may have (#5615).
    @StateObject private var presenter = ListRowPresenter()
    @State private var problem: String?
    @State private var adding = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    AppTextField("Spoken Margins", text: $name)
                        .textInputAutocapitalization(.words)
                        .accessibilityIdentifier("newProject.name")
                }
                Section("What goes here") {
                    AppTextField("Topics, people, words that belong here", text: $note, axis: .vertical)
                        .lineLimit(1...4)
                        .accessibilityIdentifier("newProject.note")
                }
                Section("Folder") {
                    Button {
                        presenter.pickFolder { result in
                            if case .success(let url) = result { folder = url; problem = nil }
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder?.lastPathComponent ?? "Choose a folder").font(.headline)
                                    .foregroundStyle(folder == nil ? AppColors.evergreen : AppColors.text)
                                if let parent = folder?.deletingLastPathComponent().lastPathComponent {
                                    Text(parent).font(.footnote).foregroundStyle(AppColors.secondaryText)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(AppColors.secondaryText)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("newProject.folder")
                    if let problem { FailureMessageLabel(problem).font(.footnote) }
                }
                Section("Preview") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Weekly product sync.md").font(.subheadline.weight(.semibold))
                        Text("— A Margin you file in \(name.isEmpty ? "this project" : name)").font(.callout)
                    }
                    .foregroundStyle(AppColors.interjectText)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 12).fill(AppColors.captureBackground)
                            .overlay(alignment: .leading) { Rectangle().fill(AppColors.ochre).frame(width: 3).padding(.vertical, 8).padding(.leading, 6) }
                    }
                    .listRowInsets(EdgeInsets())
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Preview: a note for each source, holding only the Margins you file here")
                }
            }
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { add() }
                        .disabled(adding || folder == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("newProject.add")
                }
            }
            .listRowPresenterHost(presenter)
            .miniPlayerKeepOut()
        }
    }

    private func add() {
        guard let folder else { return }
        adding = true
        Task {
            let outcome = await coordinator.addProject(name: name, note: note, folder: folder)
            adding = false
            switch outcome {
            case .added: dismiss()
            case .failed(let line): problem = line
            }
        }
    }
}

/// A project on Notes & Files (#6061 Design, screen 7): the folder tile, its name, and "Project · N filed".
struct ProjectDestinationRow: View {
    let row: MarginOutputCoordinator.GrownRow
    @ObservedObject private var center = MarginFilingCenter.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 12) {
            if !dynamicTypeSize.isAccessibilitySize { SettingsTile(symbol: "folder.fill", tint: AppColors.evergreen) }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.destination.name).font(.headline).foregroundStyle(AppColors.text)
                if row.needsAccess {
                    FailureMessageLabel("Needs folder access").font(.footnote)
                } else {
                    Text(MarginFilingWords.projectRowLine(filed: center.filedCount(row.destination.id)))
                        .font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.project.\(row.destination.id)")
    }
}

/// A project's page, above the folder's own sections: its name and "What goes here" (#6061).
struct ProjectFieldsSection: View {
    @ObservedObject var coordinator: MarginOutputCoordinator
    let id: String
    @State private var name = ""
    @State private var note = ""

    var body: some View {
        Section {
            AppTextField("Name", text: $name)
                .onSubmit(save)
                .accessibilityIdentifier("project.name")
            AppTextField("What goes here", text: $note, axis: .vertical)
                .lineLimit(1...4)
                .onSubmit(save)
                .accessibilityIdentifier("project.note")
        } header: {
            Text("Project")
        }
        .onAppear {
            let project = coordinator.grownDestination(id)
            name = project?.name ?? ""
            note = project?.filingNote ?? ""
        }
        .onDisappear(perform: save)
    }

    private func save() { coordinator.updateProject(id, name: name, note: note) }
}
