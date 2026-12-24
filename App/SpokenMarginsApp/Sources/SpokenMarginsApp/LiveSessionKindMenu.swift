import SwiftUI
import SessionKit

/// The live session's Kind control (#5628 Design, screen 6): a "Kind" caption over a menu that shows the kind's full
/// name, which wraps and is never cut. The four kinds are inside, in the start screen's order, with the current one
/// ticked. It replaces a segmented control whose fourth segment had to say "Other" while the title said "Something
/// else": one kind, one name.
struct LiveSessionKindMenu: View {
    @Binding var kind: ElsewhereKind
    var identifier: String = "liveSession.kind"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Kind")
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityHidden(true)
            Menu {
                Picker("Kind", selection: $kind) {
                    ForEach(ElsewhereKind.shownOrder, id: \.self) { kind in
                        Label(kind.label, systemImage: kind.systemImage).tag(kind)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: kind.systemImage)
                        .foregroundStyle(AppColors.evergreen)
                        .accessibilityHidden(true)
                    Text(kind.label)
                        .foregroundStyle(AppColors.text)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Kind")
            .accessibilityValue(kind.label)
            .accessibilityIdentifier(identifier)
        }
    }
}
