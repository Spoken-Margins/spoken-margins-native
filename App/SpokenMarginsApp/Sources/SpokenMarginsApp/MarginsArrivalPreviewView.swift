import SessionKit
import SwiftUI

/// The arrival preview (owner's prototype v3, part of #3216): its own screen before listening starts. A welcome line,
/// then the same Margin list as the Margins tab with "Start with this Margin" on each row, and the start choices
/// pinned at the bottom while the list scrolls above them. Nothing plays until the listener picks one.
struct MarginsArrivalPreviewView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var filter: PlaybackMarginsList.Filter = .all
    /// Wraps every start here, as the item screen's own buttons are wrapped, so a friend's link still hears "Opened"
    /// (#5275) when the listener starts from the preview.
    var starting: (_ start: () -> Void) -> Void = { $0() }

    var body: some View {
        let source = MarginsTabSource(model: model)
        let threads = MarginsTabList.filter(MarginsTabList.threads(source.rows), filter)
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(MarginsArrivalPreview.welcomeLine(source.countedRows))
                            .font(.system(.title3, design: .serif).weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("arrival.welcome")
                        Text(MarginsArrivalPreview.explanation)
                            .font(.footnote)
                            .foregroundStyle(AppColors.watchSecondary)
                    }
                    .padding(.bottom, 10)
                    .overlay(alignment: .bottom) { Rectangle().fill(AppColors.watchSecondary.opacity(0.24)).frame(height: 1) }
                    .padding(.bottom, 4)
                    if dynamicTypeSize.isAccessibilitySize {
                        // At accessibility sizes three pinned starts filled the screen and left a strip for the Margins
                        // (Test Desk, #5717): there they sit here, above the list, and scroll with it.
                        startButtons(source).buttonStyle(.plain).padding(.bottom, 10)
                    }
                    controlsLine(hasFriendsMargins: source.rows.contains { !$0.isYours })
                    if threads.isEmpty {
                        Text("No Margins in this filter.").foregroundStyle(AppColors.watchSecondary)
                    }
                    MarginsThreadListView(
                        source: source, threads: threads, mode: .arrival, playheadMs: 0, starting: starting, didStart: { dismiss() })
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .foregroundStyle(.white)
            .background(AppColors.listeningBackground.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !dynamicTypeSize.isAccessibilitySize { startBar(source) }
            }
            .toolbarBackground(AppColors.listeningBackground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationTitle(model.selectedItem.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.left").font(.body.weight(.semibold)) }
                        .accessibilityLabel("Back")
                        .accessibilityIdentifier("arrival.back")
                }
            }
        }
        .accessibilityIdentifier("arrival.screen")
    }

    /// The filter and the Autoplay menu, on the same rule as the Margins tab: the menu shows when the list has a friend's
    /// Margin, the rows drawn here.
    @ViewBuilder
    private func controlsLine(hasFriendsMargins: Bool) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            PlaybackMarginsFilterView(selection: $filter)
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
            if hasFriendsMargins {
                Spacer(minLength: 0)
                MarginsAutoplayMenu()
            }
        }
    }

    /// The three start choices, pinned under the list.
    private func startBar(_ source: MarginsTabSource) -> some View {
        startButtons(source)
        .buttonStyle(.plain)
        .padding(.horizontal, 22)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .background(AppColors.listeningBackground)
        // Rows read as scrolling under the pinned starts (#5689).
        .background(alignment: .top) {
            LinearGradient(colors: [AppColors.listeningBackground.opacity(0), AppColors.listeningBackground],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 40)
                .offset(y: -40)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .top) { Rectangle().fill(AppColors.watchSecondary.opacity(0.24)).frame(height: 1) }
    }

    /// The three starts, top to bottom: pinned under the list, or above it at accessibility sizes.
    private func startButtons(_ source: MarginsTabSource) -> some View {
        let firstUnheard = MarginsArrivalPreview.startWithUnheard(source.countedRows, canStart: source.canJump)
        return VStack(spacing: 6) {
            Button {
                guard let firstUnheard else { return }
                starting { source.jump(to: firstUnheard, model: model) }
                dismiss()
            } label: {
                Label(MarginsControlCenter.startWithUnheardLabel, systemImage: "play.fill")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(AppColors.interjectText)
                    .background(AppColors.listeningAccent, in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(firstUnheard == nil)
            .accessibilityIdentifier("arrival.startUnheard")
            Button {
                // 0:00: the preview only shows before the listener has a place, so starting the item starts there.
                starting { model.startItem(id: model.selectedItem.id) }
                dismiss()
            } label: {
                Text(MarginsControlCenter.startFromBeginningLabel)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(.white)
                    .background(AppColors.watchControl, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AppColors.watchSecondary.opacity(0.24)))
            }
            .accessibilityIdentifier("arrival.startBeginning")
            quietStartButton(source)
        }
    }

    /// "Episode first, Margins later" (#5689): the same start as "Start from the beginning", at 0:00, with the item's
    /// Margins off for this listen. Nothing is marked heard and the senders are told nothing more than the other starts tell
    /// them; the pill's "Margins off" turns them back on, and the end of the item does too.
    private func quietStartButton(_ source: MarginsTabSource) -> some View {
        let noun = model.selectedItem.sourceNoun
        return Button {
            let itemId = model.selectedItem.id
            starting {
                // Quiet first, so the playback screen opens on Now and nothing rises at the first Margin.
                model.startQuietListen(itemId: itemId)
                model.startItem(id: itemId)
            }
            dismiss()
        } label: {
            HStack(spacing: 8) {
                StruckMarginBubble()
                Text(MarginsArrivalPreview.quietStartLabel(noun: noun))
                    .multilineTextAlignment(.center)
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 6 : 0)
            .foregroundStyle(.white)
            .background(AppColors.watchControl, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AppColors.watchSecondary.opacity(0.24)))
        }
        .accessibilityLabel(MarginsArrivalPreview.quietStartAccessibilityLabel(noun: noun, rows: source.countedRows))
        .accessibilityIdentifier("arrival.startQuiet")
    }
}
