import SwiftUI
import SessionKit

enum Build23ImportedLayerPresentation {
    static let provenanceSymbolName = "person.crop.circle"

    /// How the friend's Margins play, in the friend's words (`FriendArrivalWords`).
    static func playModeLabel(_ mode: ImportedCommentaryRevealMode) -> String {
        FriendArrivalWords.playModeLabel(mode)
    }

    /// - Parameter isApproximate: the placement is a guess (`ImportedAnchorResolution.isApproximatePlacement`), such
    ///   as a Margin placed by the words on one side of it only (#6398); never "verified".
    static func marginResolutionLabel(_ resolution: AnchorResolutionEvidenceClass, isApproximate: Bool = false) -> String {
        if isApproximate, resolution == .transcriptVerified { return "Transcript estimate" }
        switch resolution {
        case .exactEdition:
            return "Exact edition"
        case .articleTextVerified:
            return "Article text verified"
        case .transcriptVerified:
            return "Transcript verified"
        case .acousticVerified:
            return "Audio verified"
        case .fused:
            return "Combined evidence"
        case .mapInterpolated:
            return "Listening map estimate"
        case .timestampFallback:
            return "Approximate timestamp"
        case .recipientConfirmed:
            return "Recipient confirmed"
        case .ambiguous:
            return "Could fit more than one place"
        case .absentFromRecipientEdition:
            return "Not found in this edition"
        case .unresolved:
            return "Unresolved"
        @unknown default:
            return "Unresolved"
        }
    }

    static func provenanceAccessibilityLabel(
        for layer: Build23ImportedLayerSnapshot, includesSender: Bool = true, leadingTitle: String? = nil
    ) -> String {
        FriendArrivalWords.layerAccessibilityLabel(
            senderLabel: layer.senderLabel, isEnabled: layer.isEnabled, isMuted: layer.isMuted,
            mode: layer.revealMode, placementProblem: FriendArrivalWords.placementProblem(layer.sourceResolution),
            includesSender: includesSender, leadingTitle: leadingTitle
        )
    }
}

@MainActor
struct Build23ImportedMarginPresentation: View {
    @ObservedObject var coordinator: Build23SharingCoordinator

    var showsMargins = true
    /// The friend's intro above already names the sender, so the section's own "From Cole" heading is dropped (#3788).
    var hidesHeading = false
    /// The intro above names the sender, so a single card drops its own "From Cole" line too (#3855). Two or more cards keep
    /// their names (`FriendArrivalWords.hidesLayerSenderLine`).
    var friendIntroShowing = false
    /// The item screen's record of which cards have scrolled past, so one leaving doesn't strand the page (#6141).
    var place: FriendCardsPlace? = nil

    var body: some View {
        Build23ImportedLayerList(
            layers: coordinator.importedLayers, coordinator: coordinator, showsMargins: showsMargins, hidesHeading: hidesHeading,
            friendIntroShowing: friendIntroShowing, place: place
        )
        .equatable()
        // One presenter only: the item screen's, not the Timeline's copy that can be mounted over it.
        .modifier(PointCheckCover(center: coordinator.markCenter, enabled: showsMargins))
    }
}

private struct Build23ImportedLayerList: View, Equatable {
    let layers: [Build23ImportedLayerSnapshot]
    let coordinator: Build23SharingCoordinator
    let showsMargins: Bool
    let hidesHeading: Bool
    /// Part of `==`: without it the card would not redraw when the intro goes (#3855).
    let friendIntroShowing: Bool
    let place: FriendCardsPlace?
    /// The card whose "Hide this sender" was tapped, until the listener confirms or cancels (#2846).
    @State private var pendingHide: Build23ImportedLayerSnapshot?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The layer and Margin ids of the Margin the listener is being asked to hide (#2846).
    @State private var pendingHideMargin: HideMarginRequest?

    private struct HideMarginRequest: Identifiable, Equatable {
        let layerID: String
        let marginID: String
        var id: String { marginID }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layers == rhs.layers && lhs.coordinator === rhs.coordinator && lhs.showsMargins == rhs.showsMargins
            && lhs.hidesHeading == rhs.hidesHeading && lhs.friendIntroShowing == rhs.friendIntroShowing && lhs.place === rhs.place
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !hidesHeading, let heading = FriendArrivalWords.sectionTitle(
                senderLabels: layers.filter { $0.stopSetTitle == nil }.map(\.senderLabel),
                stopSets: layers.count { $0.stopSetTitle != nil }) {
                Text(heading)
                    .font(.title3.weight(.bold))
                    .screenTitle()
                    .foregroundStyle(AppColors.text)
            }

            // A plain stack: nothing on the item screen is lazy; a lazy stack there froze the screen on scroll (#3781). Both
            // callers draw this only with a layer to show. A card whose last Margin is hidden fades and the next moves up
            // (#5818); the page's own stack is never animated, so the last card simply goes.
            VStack(alignment: .leading, spacing: 16) {
                ForEach(layers) { layer in
                    Group {
                        if let title = layer.stopSetTitle {
                            VStack(alignment: .leading, spacing: 8) {
                                stopSetCard(layer, title: title)
                                if showsMargins, layer.pointsToCheck > 0 { checkPointsButton(layer) }
                            }
                        } else {
                            layerCard(layer)
                        }
                    }
                    .motionTransition(.opacity)
                }
            }
            .motionAnimation(.easeOut(duration: 0.3), value: layers.map(\.id))
        }
        .frame(maxWidth: 760, alignment: .leading)
        .padding(.vertical, 12)
    }

    /// A stop set (#5475): one line that opens Find the good parts on Manage. No Mute, play mode, Report or Hide this
    /// sender: the stops are the listener's own choice, silent, and never from a sender.
    private func stopSetCard(_ layer: Build23ImportedLayerSnapshot, title: String) -> some View {
        Button { coordinator.send(.manageStops(layerID: layer.id)) } label: {
            ExperienceSurface(tint: AppColors.plum.opacity(0.08)) {
                // At the largest sizes the symbols go above the words, which would otherwise break inside a word.
                let row = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
                row {
                    Image(systemName: layer.stopsByPerson ? "person.crop.circle" : "sparkles")
                        .foregroundStyle(AppColors.plum)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(AppColors.text)
                            .multilineTextAlignment(.leading)
                        // "1 answered · 1 open" for a set that asks (#6345 Design, "Item screen").
                        if let counts = layer.stopSetCountsLine {
                            Text(counts)
                                .font(.subheadline)
                                .foregroundStyle(AppColors.secondaryText)
                                .multilineTextAlignment(.leading)
                                .accessibilityIdentifier("build23.imported.layer.\(layer.id).decisionCounts")
                        }
                    }
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows where the stops are, and lets you remove them")
        .accessibilityIdentifier("build23.imported.layer.\(layer.id).stops")
        .friendCardPlace(layer.id, in: place)
    }

    /// The AI's points still unanswered, one screen at a time, without listening (#6854).
    private func checkPointsButton(_ layer: Build23ImportedLayerSnapshot) -> some View {
        Button { coordinator.send(.checkPoints(layerID: layer.id)) } label: {
            Text(layer.pointsToCheck == 1 ? "Check 1 point" : "Check \(layer.pointsToCheck) points")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("build23.imported.layer.\(layer.id).checkPoints")
    }

    private func layerCard(_ layer: Build23ImportedLayerSnapshot) -> some View {
        ExperienceSurface(tint: AppColors.plum.opacity(0.08)) {
            VStack(alignment: .leading, spacing: 16) {
                provenanceHeader(layer)
                // Stays after the Margins are heard and the intro is gone, so the listener can still say it arrived (#3902).
                if let offer = layer.receipt {
                    ReplyReceiptButton(
                        content: .init(offer: offer, itemTitle: layer.itemTitle),
                        identifier: "build23.imported.layer.\(layer.id).tellReceived"
                    )
                }
                if showsMargins { marginRail(layer) }

                // The honest note and the controls a listener may still want sit behind one plain title (#3247).
                DisclosureGroup(FriendArrivalWords.aboutTitle) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(FriendArrivalWords.aboutNote)
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        layerStateControls(layer)
                        // A file with no Listening Map proposals says nothing: "0 Listening Map suggestions" is engineering words
                        // to a friend whose file never held one (#3247, "what passes silently stays silent").
                        if layer.listeningMapProposalCount > 0 {
                            Label(proposalCountLabel(layer.listeningMapProposalCount), systemImage: "point.3.connected.trianglepath.dotted")
                                .font(.subheadline)
                                .foregroundStyle(AppColors.secondaryText)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.text)
            }
        }
        .friendCardPlace(layer.id, in: place)
    }

    private func provenanceHeader(_ layer: Build23ImportedLayerSnapshot) -> some View {
        let hidesSender = FriendArrivalWords.hidesLayerSenderLine(introShowing: friendIntroShowing, layerCount: layers.count)
        let provenanceID = "build23.imported.layer.\(layer.id).provenance"
        let title = Text(layer.itemTitle)
            .font(.title3.weight(.semibold))
            .foregroundStyle(AppColors.text)
        return VStack(alignment: .leading, spacing: 12) {
            if hidesSender {
                // The sender line is gone, so the one provenance element (same id) moves onto the title: it reads the
                // title, then the card's state without the leading "From Sam." the intro already said (#3855).
                title
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(
                        Build23ImportedLayerPresentation.provenanceAccessibilityLabel(
                            for: layer, includesSender: false, leadingTitle: layer.itemTitle)
                    ))
                    .accessibilityIdentifier(provenanceID)
            } else {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(FriendArrivalWords.fromLine(senderLabel: layer.senderLabel))
                            .font(.headline)
                            .foregroundStyle(AppColors.text)
                    }
                } icon: {
                    Image(systemName: Build23ImportedLayerPresentation.provenanceSymbolName)
                        .foregroundStyle(AppColors.plum)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(
                    Build23ImportedLayerPresentation.provenanceAccessibilityLabel(for: layer)
                ))
                .accessibilityIdentifier(provenanceID)

                title
            }

            // A passing check says nothing; only a problem with placing the Margins shows (#3247).
            if let problem = FriendArrivalWords.placementProblem(layer.sourceResolution) {
                stateLabel(problem, systemImage: "scope")
            }
        }
    }

    private func layerStateControls(_ layer: Build23ImportedLayerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(
                "\(FriendArrivalWords.possessiveMargins(senderLabel: layer.senderLabel)) on",
                isOn: Binding(
                    get: { layer.isEnabled },
                    set: { coordinator.send(.setLayerEnabled(id: layer.id, enabled: $0)) }
                )
            )
            .tint(AppColors.evergreen)

            Toggle(
                "Mute \(FriendArrivalWords.possessiveMargins(senderLabel: layer.senderLabel))",
                isOn: Binding(
                    get: { layer.isMuted },
                    set: { coordinator.send(.setLayerMuted(id: layer.id, muted: $0)) }
                )
            )
            .tint(AppColors.evergreen)

            AdaptiveStack(alignment: .firstTextBaseline, spacing: 12) {
                Label(FriendArrivalWords.playModeTitle, systemImage: "eye")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.text)

                AdaptiveSpacer(minLength: 12)

                Picker(
                    FriendArrivalWords.playModeTitle,
                    selection: Binding(
                        get: { layer.revealMode.rawValue },
                        set: { rawValue in
                            guard let mode = ImportedCommentaryRevealMode(rawValue: rawValue) else {
                                return
                            }
                            coordinator.send(.setLayerRevealMode(id: layer.id, mode: mode))
                        }
                    )
                ) {
                    ForEach(ImportedCommentaryRevealMode.allCases, id: \.rawValue) { mode in
                        Text(Build23ImportedLayerPresentation.playModeLabel(mode))
                            .tag(mode.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityValue(Text(
                    Build23ImportedLayerPresentation.playModeLabel(layer.revealMode)
                ))
                .accessibilityIdentifier("build23.imported.layer.\(layer.id).reveal-mode")
            }

            // Opens the share page, where the report form is; no account is needed and the page needs no key (#2846).
            if let reportURL = layer.reportURL {
                Link(destination: reportURL) {
                    Label("Report this link", systemImage: "flag")
                        .font(.subheadline.weight(.semibold))
                }
                .accessibilityHint("Opens the share page in your browser, where you can report this link.")
                .accessibilityIdentifier("build23.imported.layer.\(layer.id).report")
            }

            // An answer through one of this phone's reply boxes: "Report this answer" and "Stop answers through this link"
            // (#4675, screen D). Such a layer came with no share link, so "Report this link" above never shows beside it.
            ReplyBoxCardActions(replyBoxes: coordinator.replyBoxes, layerID: layer.id, senderLabel: layer.senderLabel)

            // Only for Margins whose packet named a sender; an older packet has none, so there is nothing to hide by (#2846).
            if layer.senderId != nil {
                Button(role: .destructive) {
                    pendingHide = layer
                } label: {
                    Label("Hide this sender", systemImage: "eye.slash")
                        .font(.subheadline.weight(.semibold))
                }
                .accessibilityHint("Hides every Margin from this sender on this phone. You can show them again in Settings.")
                .accessibilityIdentifier("build23.imported.layer.\(layer.id).hide-sender")
                .confirmationDialog(
                    "Hide this sender?",
                    isPresented: Binding(get: { pendingHide?.id == layer.id }, set: { if !$0 { pendingHide = nil } }),
                    titleVisibility: .visible
                ) {
                    Button("Hide this sender", role: .destructive) {
                        coordinator.send(.hideSender(layerID: layer.id))
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(FriendArrivalWords.hideSenderMessage)
                }
            }
        }
    }

    /// A card with no Margin left has none to place: a Listening Map card shows its title and About (#5818).
    @ViewBuilder
    private func marginRail(_ layer: Build23ImportedLayerSnapshot) -> some View {
        if !layer.margins.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Where they play")
                    .font(.headline)
                    .foregroundStyle(AppColors.text)

                ForEach(layer.margins) { margin in
                    marginCard(margin, in: layer)
                        .motionTransition(.opacity)
                }
            }
            .motionAnimation(.easeOut(duration: 0.3), value: layer.margins.map(\.id))
        }
    }

    private func marginCard(_ margin: Build23ImportedMarginSnapshot, in layer: Build23ImportedLayerSnapshot) -> some View {
        let layerID = layer.id
        // Hiding a card's last Margin usually takes the card, and with it the sender's "Hide this sender", so the confirm
        // carries it (#5818 Design 4a: the card's only Margin and a named sender, whether or not something keeps the card).
        let offersHideSender = layer.margins.count == 1 && layer.senderId != nil
        return VStack(alignment: .leading, spacing: 8) {
            Text(margin.reviewedText)
                .font(.body)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)

            Label(margin.positionDescription, systemImage: "text.line.first.and.arrowtriangle.forward")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(margin.positionDescription)

            if let label = resolutionLabel(margin) {
                Label(label, systemImage: "scope")
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityLabel(Text(label))
            }

            if margin.canListen {
                Button {
                    coordinator.send(.listenToMargin(layerID: layerID, marginID: margin.id))
                } label: {
                    Label("Listen", systemImage: "play.fill")
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("build23.imported.margin.\(margin.id).listen")
            }

            Button(role: .destructive) {
                pendingHideMargin = HideMarginRequest(layerID: layerID, marginID: margin.id)
            } label: {
                Label("Hide this Margin", systemImage: "eye.slash")
                    .font(.subheadline.weight(.semibold))
            }
            .accessibilityHint("Hides this one Margin on this phone. You can show it again in Settings.")
            .accessibilityIdentifier("build23.imported.margin.\(margin.id).hide")
            .confirmationDialog(
                "Hide this Margin?",
                isPresented: Binding(
                    get: { pendingHideMargin?.marginID == margin.id },
                    set: { if !$0 { pendingHideMargin = nil } }),
                titleVisibility: .visible
            ) {
                Button("Hide this Margin", role: .destructive) {
                    coordinator.send(.hideMargin(layerID: layerID, marginID: margin.id))
                }
                if offersHideSender {
                    // This dialog is the confirm; no second one follows.
                    Button("Hide this sender", role: .destructive) {
                        coordinator.send(.hideSender(layerID: layerID))
                    }
                    .accessibilityIdentifier("build23.imported.margin.\(margin.id).hide-sender")
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(offersHideSender
                     ? FriendArrivalWords.hideLastMarginMessage(senderLabel: layer.senderLabel)
                     : FriendArrivalWords.hideMarginMessage)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppColors.panel)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppColors.border, lineWidth: 1)
        }
    }

    /// How the place was found, as a second line under the position. A Margin that wasn't placed has nothing to add
    /// to "Couldn't place this one" (#1974), so it gets no second line; one still being placed says so.
    private func resolutionLabel(_ margin: Build23ImportedMarginSnapshot) -> String? {
        if let placementLabel = margin.placementLabel { return placementLabel }
        switch margin.resolution {
        case .unresolved, .absentFromRecipientEdition, .ambiguous: return nil
        default:
            return Build23ImportedLayerPresentation.marginResolutionLabel(
                margin.resolution, isApproximate: margin.isApproximatePlacement)
        }
    }

    private func stateLabel(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.subheadline)
            .foregroundStyle(AppColors.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func proposalCountLabel(_ count: Int) -> String {
        if count == 1 {
            return "1 Listening Map suggestion"
        }
        return "\(count) Listening Map suggestions"
    }
}
