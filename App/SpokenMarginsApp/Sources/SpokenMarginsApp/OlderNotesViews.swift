import SessionKit
import SwiftUI

/// A file name drawn as a small chip: what a notes folder calls its notes (#5551). Hidden from VoiceOver; the card says
/// it in words.
struct FileNameChip: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(AppColors.secondaryText)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(AppColors.bone, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(AppColors.border, lineWidth: 0.75) }
            .accessibilityHidden(true)
    }
}

/// An older folder's page (#5551): "Give new notes readable names", what its notes are called now, and the two pictures
/// that switch it to the new notes, each with the name it would give the newest Margin.
struct OlderFolderSwitchCard: View {
    @ObservedObject var coordinator: MarginOutputCoordinator
    let id: String
    let destination: MarginOutputDestination
    @State private var example: MarginOutputCoordinator.OlderFolderExample?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var folder: OlderFolderCardWords.OldFolder {
        .init(linksNotes: destination.linksNotes, starredOnly: destination.scope == .starred,
              createsPersonNotes: destination.createsPersonNotes)
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text(OlderFolderCardWords.switchTitle(folder))
                    .font(.system(.title3, design: .serif).weight(.bold))
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if OlderFolderCardWords.showsNowName(folder), let now = example?.now {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Now").font(.footnote).foregroundStyle(AppColors.secondaryText)
                        FileNameChip(name: now)
                    }
                    .accessibilityHidden(true)
                }
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(OlderFolderCardWords.eyebrow.uppercased())
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(AppColors.evergreen)
                        .accessibilityHidden(true)
                }
                GrowNotesShapeChoice(
                    selected: nil, names: example?.names, drawingHeight: 96, extraHint: OlderFolderCardWords.pictureHint
                ) { coordinator.switchOldToGrown(id, shape: $0) }
            }
            .padding(.vertical, 6)
        } footer: {
            if let line = OlderFolderCardWords.dropsLine(folder) { Text(line) }
        }
        .task(id: id) {
            let found = await coordinator.olderFolderExample(id)
            withMotion(.easeOut(duration: 0.45)) { example = found }
        }
    }
}

/// A switched folder's page (#5551): its older `Margin-<digest>.md` notes, and "Rename N Notes".
///
/// The page counts them (`load`), on its Destination row, which is always there: a `.task` here, on a `Group` whose
/// children were all hidden until the count came, never ran, so the card never came (#6255).
struct OlderNotesSection: View {
    @ObservedObject var coordinator: MarginOutputCoordinator
    let id: String
    let count: OlderNotesCount?
    @Environment(\.listRowPresenter) private var presenter

    /// The folder's older notes, or nil once they were renamed (the result shows instead). The page re-counts when it
    /// flips after a switch or the folder's record changes.
    static func load(coordinator: MarginOutputCoordinator, id: String) async -> OlderNotesCount? {
        guard coordinator.olderNotesResults[id] == nil else { return nil }
        return await coordinator.olderNotesCount(id)
    }

    var body: some View {
        if let result = coordinator.olderNotesResults[id] {
            Section { resultView(result) }
        } else if let count, count.renamable > 0 {
            Section { card(count) }
                .transition(.opacity.combined(with: .offset(y: 8)))
        }
    }

    private func card(_ count: OlderNotesCount) -> some View {
        let renaming = coordinator.olderNotesRenaming.contains(id)
        return VStack(alignment: .leading, spacing: 12) {
            Text(OlderFolderCardWords.olderNotesTitle(count.renamable))
                .font(.system(.title3, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let example = count.example {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Like").font(.footnote).foregroundStyle(AppColors.secondaryText)
                    FileNameChip(name: OlderNoteName.short(fileName: example.old))
                }
                .accessibilityHidden(true)
            }
            Button {
                confirm(count)
            } label: {
                HStack(spacing: 8) {
                    if renaming { ProgressView() }
                    Text(renaming ? OlderFolderCardWords.renaming(count.renamable) : OlderFolderCardWords.renameButton(count.renamable))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(renaming)
            .accessibilityHint(count.example.map { OlderFolderCardWords.renameHint(example: $0.new) } ?? "")
            .accessibilityIdentifier("settings.grownNotes.renameOlder")
        }
        .padding(.vertical, 6)
    }

    private func resultView(_ result: OlderNotesRenameResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(OlderFolderCardWords.renamedTitle(result.renamed)).font(.headline)
            } icon: {
                Image(systemName: "checkmark.circle").foregroundStyle(AppColors.evergreen)
            }
            if let kept = OlderFolderCardWords.keptLine(result.kept) {
                Text(kept).font(.footnote).foregroundStyle(AppColors.secondaryText)
            }
            if let failed = OlderFolderCardWords.failedLine(result.failed) {
                Label {
                    Text(failed).font(.footnote).foregroundStyle(AppColors.text)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(AppColors.ochreText)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.grownNotes.renameResult")
    }

    private func confirm(_ count: OlderNotesCount) {
        let coordinator = coordinator, id = id
        presenter?.confirm(
            OlderFolderCardWords.confirmTitle(count.renamable),
            message: count.example.map(OlderFolderCardWords.confirmMessage(example:)),
            choices: [(OlderFolderCardWords.renameButton(count.renamable), nil, {
                Task { await coordinator.renameOlderNotes(id) }
            })])
    }
}

/// A switched folder whose notes folder went missing (#5551): renamed or moved in Files. Choose It Again follows it;
/// Make a New Folder is the old Try Again.
struct GrownMissingFolderSection: View {
    @ObservedObject var coordinator: MarginOutputCoordinator
    let id: String
    let notesFolderName: String
    @Environment(\.listRowPresenter) private var presenter

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(AppColors.ochreText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(OlderFolderCardWords.missingTitle(notesFolderName)).font(.headline)
                    Text(OlderFolderCardWords.missingLine)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Button {
                chooseAgain()
            } label: {
                Text(OlderFolderCardWords.chooseAgain).frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("settings.grownNotes.chooseAgain")
            Button(OlderFolderCardWords.makeNew) { coordinator.retryGrown(id) }
                .accessibilityIdentifier("settings.grownNotes.tryAgain")
        }
    }

    private func chooseAgain() {
        let coordinator = coordinator, id = id
        presenter?.pickFolder { result in
            switch result {
            case .success(let url): Task { await coordinator.replaceGrownFolder(of: id, with: url) }
            case .failure(let error): coordinator.reportFolderPickFailure(error)
            }
        }
    }
}
