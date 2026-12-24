import SessionKit
import SwiftUI

/// The chip row under one of the listener's own Margins: its project (#6061) on the left and its vault tags (#6062) on
/// the right, two fixed half-width slots, so a label that changes on its own never moves the other chip or the row
/// (#6478). With no vault it is the project chip alone, as before.
struct MarginChipRow: View {
    /// The Margin's session-scoped id (`MarginRow.id`).
    let marginID: String
    var surface: MarginFilingSurface = .listening
    @ObservedObject private var tags = MarginTagCenter.shared
    @Environment(\.marginFilingScreen) private var screen
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if tags.chipsShown(screen: screen) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                VStack(alignment: .leading, spacing: 0) { MarginFilingChip(marginID: marginID, surface: surface) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                MarginTagChip(marginID: marginID, surface: surface)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            MarginFilingChip(marginID: marginID, surface: surface)
        }
    }
}

private func markedName(_ pick: VaultPick) -> String { (pick.kind == .tag ? "# " : "◇ ") + pick.name }

private func spoken(_ picks: [VaultPick]) -> String {
    picks.map { ($0.kind == .tag ? "tag " : "note ") + $0.name }.joined(separator: ", ")
}

/// Tagged: filled, with the first pick's name. Suggested: a quiet dashed hairline with ✦. Nothing yet: a small #.
struct MarginTagChip: View {
    let marginID: String
    var surface: MarginFilingSurface = .listening
    @ObservedObject private var center = MarginTagCenter.shared
    @State private var picking = false
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 32

    var body: some View {
        // A real container: the sheet's host must not change when a pick changes which chip is inside.
        ZStack(alignment: .leading) {
            switch center.chipState(marginID) {
            case .tagged(let picks):
                Menu { taggedMenu(picks) } label: { filled(picks) }
                    .menuStyle(.button)
                    .accessibilityLabel("Tags and notes: \(picks.map(\.name).joined(separator: ", ")). Opens choices.")
                    .accessibilityIdentifier(identifier)
            case .suggested(let picks):
                Menu { suggestedMenu(picks) } label: { suggested(picks) }
                    .menuStyle(.button)
                    .accessibilityLabel("Suggested: \(spoken(picks)). Opens choices.")
                    .accessibilityIdentifier(identifier)
            case .none:
                Button { picking = true } label: { empty }
                    .accessibilityLabel("Add tags and notes")
                    .accessibilityIdentifier(identifier)
            }
        }
        .buttonStyle(.plain)
        .trackedSheet(isPresented: $picking) { MarginTagPicker(marginID: marginID) }
    }

    private var identifier: String { "marginTags.chip.\(marginID)" }

    @ViewBuilder
    private func suggestedMenu(_ picks: [VaultPick]) -> some View {
        let title = picks.count == 1 ? "Add it" : picks.count == 2 ? "Add both" : "Add all \(picks.count)"
        Button { center.add(picks, to: marginID) } label: { Label(title, systemImage: "sparkles") }
        ForEach(picks) { pick in
            Button(markedName(pick)) { center.add([pick], to: marginID) }
        }
        Divider()
        Button("Choose tags and notes…") { picking = true }
        Button("Not these") { center.notThese(marginID) }
    }

    @ViewBuilder
    private func taggedMenu(_ picks: [VaultPick]) -> some View {
        ForEach(picks) { pick in
            Button { center.remove(pick, from: marginID) } label: { Label(markedName(pick), systemImage: "checkmark") }
        }
        Divider()
        Button("Choose tags and notes…") { picking = true }
    }

    private func more(_ picks: [VaultPick]) -> String { picks.count > 1 ? " +\(picks.count - 1)" : "" }

    private func filled(_ picks: [VaultPick]) -> some View {
        HStack(spacing: 6) {
            if picks.first?.kind == .tag { Text("#").bold() }
            Text((picks.first?.name ?? "") + more(picks)).lineLimit(1).truncationMode(.tail)
            Image(systemName: "chevron.down").imageScale(.small).font(.caption.weight(.semibold))
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(surface.filledText)
        .padding(.horizontal, 12)
        .frame(minHeight: height)
        .background(Capsule().fill(surface.filledBackground))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func suggested(_ picks: [VaultPick]) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").imageScale(.small)
            Text(picks.first?.kind == .tag ? "#" : "◇")
            Text((picks.first?.name ?? "") + more(picks)).lineLimit(1).truncationMode(.tail)
            Image(systemName: "chevron.down").imageScale(.small).font(.caption.weight(.semibold))
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(surface.secondary)
        .padding(.horizontal, 12)
        .frame(minHeight: height)
        .background(Capsule().strokeBorder(surface.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 0.75, dash: [4, 3])))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var empty: some View {
        Text("#")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(surface.secondary)
            .frame(width: height, height: height)
            .background(Circle().strokeBorder(surface.secondary.opacity(0.6), lineWidth: 1))
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }
}

/// "Tags and notes": the Margin's words with its picks, the vault's read card, and every tag, with notes by search.
struct MarginTagPicker: View {
    let marginID: String
    @ObservedObject private var center = MarginTagCenter.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    /// The order is fixed when the sheet opens: tags found during a first read join the end.
    @State private var order: [String] = []
    /// Fixed when the sheet opens too: nothing that arrives by itself may move a row (#6478).
    @State private var suggestions: [VaultPick] = []
    @State private var missing: Set<String> = []
    @State private var found: [VaultVocabularyIndex.Choice] = []
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var presenter = ListRowPresenter()

    private var picks: [VaultPick] { center.book.picks(marginID) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    marginCard
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(AppColors.secondaryText)
                        AppTextField(searchPrompt, text: $query)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .accessibilityIdentifier("marginTags.search")
                    }
                    readCard
                }
                if query.trimmingCharacters(in: .whitespaces).isEmpty { sections } else { results }
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .navigationTitle("Tags and notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .listRowPresenterHost(presenter)
            .miniPlayerKeepOut()
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            center.pickerOpened()
            order = center.index.tags.map(\.name)
            suggestions = center.book.margins[marginID].flatMap { $0.state == .open ? $0.suggestions : nil } ?? []
            missing = center.lastRead == nil ? [] : Set(picks.filter { !known($0) }.map(\.id))
            found = center.index.search(query)
        }
        .onChange(of: query) { _, query in found = center.index.search(query) }
        .onChange(of: center.index) { _, index in
            let listed = Set(order)
            order += index.tags.map(\.name).filter { !listed.contains($0) }
            // Rows already shown stay where they are; new matches join the end.
            let matches = index.search(query)
            let latest = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let kept = found.compactMap { latest[$0.id] }
            let keptIDs = Set(kept.map(\.id))
            found = kept + matches.filter { !keptIDs.contains($0.id) }
        }
    }

    private var searchPrompt: String { center.vaultLabel.map { "Search \($0)" } ?? "Search your vaults" }

    private var marginCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(center.words(marginID)).font(.system(.body, design: .serif)).lineLimit(3)
            Text(picks.map(markedName).joined(separator: "  "))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppColors.captureOchreText)
        }
        .foregroundStyle(AppColors.interjectText)
        .padding(12)
        .padding(.leading, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 14))
        .overlay(alignment: .leading) { Rectangle().fill(AppColors.ochre).frame(width: 3).padding(.vertical, 10).padding(.leading, 6) }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    /// One fixed shape whatever it says: the warning and its button keep their room when there is nothing to warn of,
    /// so a read that ends never pushes the list (#6478).
    private var readCard: some View {
        let warns = center.problem != nil || center.partialFolder != nil
        let large = typeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: 4) {
            Text(readLine).font(.footnote).foregroundStyle(AppColors.secondaryText)
                .lineLimit(large ? 3 : 1, reservesSpace: true)
            ProgressView(value: Double(center.reading?.read ?? 0), total: Double(max(center.reading?.total ?? 1, 1)))
                .tint(AppColors.evergreen)
                .opacity(center.reading == nil ? 0 : 1)
            Group {
                if let problem = center.problem {
                    FailureMessageLabel(problem)
                } else {
                    Label("Only \(center.partialFolder ?? "") is read.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(AppColors.ochreText)
                }
            }
            .font(.footnote)
            .lineLimit(large ? 4 : 2, reservesSpace: true)
            .opacity(warns ? 1 : 0)
            .accessibilityHidden(!warns)
            Button("Choose \(center.vaultToChoose ?? "your vault")") {
                presenter.pickFolder { result in
                    if case .success(let url) = result { center.chooseVault(url) }
                }
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.borderless)
            .lineLimit(1)
            .opacity(warns ? 1 : 0)
            .disabled(!warns)
            .accessibilityHidden(!warns)
            .accessibilityIdentifier("marginTags.chooseVault")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("marginTags.readCard")
    }

    private var readLine: String {
        if let reading = center.reading {
            return "Reading \(reading.vaultName) · \(reading.read.formatted()) of \(reading.total.formatted()) notes"
        }
        guard let date = center.lastRead else { return "Not read yet" }
        let when = Date().timeIntervalSince(date) < 60
            ? "just now" : RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
        return "Read \(when) · \(center.index.tags.count.formatted()) tags · \(center.index.notes.count.formatted()) notes"
    }

    @ViewBuilder
    private var sections: some View {
        let other = picks.filter { pick in !suggestions.contains { $0.id == pick.id } }
        if !suggestions.isEmpty {
            Section { ForEach(suggestions) { row($0, detail: "") } } header: { Label("Suggested", systemImage: "sparkles") }
        }
        if !other.isEmpty {
            Section("On this Margin") {
                ForEach(other) { pick in row(pick, detail: missing.contains(pick.id) ? "Not in \(center.vaultLabel ?? "your vaults") now" : "") }
            }
        }
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let tags = center.index.tags.sorted { (position[$0.name] ?? Int.max) < (position[$1.name] ?? Int.max) }
        Section {
            if tags.isEmpty, center.reading == nil {
                Text("\(center.vaultLabel ?? "Your vault") has no tags yet.").foregroundStyle(AppColors.secondaryText)
            }
            ForEach(tags, id: \.name) { tag in
                let choice = center.index.choice(tag)
                row(choice.pick, detail: choice.detail)
            }
        } header: {
            Text("Tags")
        } footer: {
            Text("Notes show when you search: \(center.index.notes.count.formatted()) in \(center.vaultLabel ?? "your vaults").")
        }
    }

    private func known(_ pick: VaultPick) -> Bool {
        switch pick.kind {
        case .tag: center.index.tags.contains { $0.name.caseInsensitiveCompare(pick.name) == .orderedSame }
        case .note: center.index.search(pick.name, limit: 5).contains { $0.pick.id == pick.id }
        }
    }

    @ViewBuilder
    private var results: some View {
        Section {
            if found.isEmpty {
                Text("Nothing in \(center.vaultLabel ?? "your vaults") called “\(query)”.").foregroundStyle(AppColors.secondaryText)
            }
            ForEach(found) { choice in row(choice.pick, detail: choice.detail) }
        }
    }

    private func row(_ pick: VaultPick, detail: String) -> some View {
        let selected = picks.contains { $0.id == pick.id }
        return Button {
            if selected { center.remove(pick, from: marginID, confirmed: false) }
            else { center.add([pick], to: marginID, confirmed: false) }
        } label: {
            HStack(spacing: 10) {
                Text(pick.kind == .tag ? "#" : "◇").font(.headline).foregroundStyle(AppColors.evergreen).frame(minWidth: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pick.name).font(.body.weight(.medium)).foregroundStyle(AppColors.text)
                    if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(AppColors.secondaryText) }
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AppColors.primaryAction : AppColors.border)
                    .imageScale(.large)
            }
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((pick.kind == .tag ? "Tag " : "Note ") + pick.name + (detail.isEmpty ? "" : ", " + detail))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
