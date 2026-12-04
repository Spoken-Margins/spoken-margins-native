import SessionKit
import SwiftUI

/// The New book club sheet, the Join sheet and the "Continue" form (#1799, Design "New book club sheet" (06),
/// "Join sheet" (07) and "Continue form"; mockups 06 and 07). One form: a picture and two lines say what the server
/// holds, "What our server keeps" opens the full `ClubConsentCopy`, and the pinned button is the agreement, as Share as
/// Link's is (Design decision 2). Nothing reaches the server before the button, so Join can't show the club's name
/// (Design decision 3). The coordinator records the consent, talks to the server and saves the record; this view only
/// asks and reports.
struct ClubStartSheet: View {
    enum Form: Equatable {
        /// "New book club": a club name, your name, then Start club and invite.
        case start
        /// "Join a book club", from an invite link: your name, then Join.
        case join(ClubInvite)
        /// "Clubs": the consent again after the words changed, with no fields.
        case agreeAgain
    }

    /// The UserDefaults key Share saves the sender's name under (`Gate1AppModel+ShareExport.swift`), read back by
    /// `InterjectionSharingState` (`SharingExperience.swift`). The club sheets read and write the same name (Design).
    static let sharingNameKey = "sharingSenderDisplayLabel"
    /// The Design's limit on a club name, in characters.
    static let clubNameLimit = 100

    private let model: Gate1AppModel
    private let form: Form
    @ObservedObject private var clubs: ClubCoordinator
    @Environment(\.dismiss) private var dismiss

    @State private var clubName = ""
    @State private var yourName: String
    /// One Start or Join at a time: a second tap while one runs does nothing.
    @State private var isWorking = false
    /// The alert's words after a failed Start or Join; the sheet stays.
    @State private var failure: String?
    /// Set once the form did its job, so closing the Join sheet then doesn't count as "Not now".
    @State private var finished = false
    @State private var showsServerKeeps = false

    init(model: Gate1AppModel, form: Form) {
        self.model = model
        self.form = form
        _clubs = ObservedObject(wrappedValue: model.clubs)
        _yourName = State(initialValue: model.sharingState.senderDisplayLabel)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if isJoin { joinHeader }
                    ClubPicture(reversed: isJoin)
                    if form == .start {
                        field(
                            ClubWords.clubNameLabel, placeholder: ClubWords.clubNamePlaceholder, text: $clubName,
                            identifier: "club.start.name"
                        )
                        .textContentType(.organizationName)
                        .textInputAutocapitalization(.words)
                    }
                    if form != .agreeAgain {
                        field(
                            ClubWords.yourNameLabel, placeholder: ClubWords.yourNameLabel, text: $yourName,
                            identifier: "club.start.yourName"
                        )
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                    }
                    lines
                    serverKeepsLink
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AppColors.background)
            .safeAreaInset(edge: .bottom) { actionButton }
            .miniPlayerKeepOut()
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showsServerKeeps) { serverKeeps.miniPlayerKeepOut() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isJoin ? ClubWords.notNow : ClubWords.cancel) {
                        if isJoin { clubs.pendingInvite = nil }
                        dismiss()
                    }
                    .disabled(isWorking)
                    .accessibilityIdentifier("club.start.cancel")
                }
            }
            .alert(
                failure ?? "",
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
            ) {
                Button("OK", role: .cancel) { failure = nil }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isWorking)
        .onChange(of: clubName) { _, name in
            if name.count > Self.clubNameLimit { clubName = String(name.prefix(Self.clubNameLimit)) }
        }
        .onDisappear {
            // Swiping the Join sheet down is "Not now": the invite stops waiting (Design, "Join sheet").
            if isJoin, !finished { clubs.pendingInvite = nil }
        }
    }

    // MARK: Pieces

    private var isJoin: Bool {
        if case .join = form { return true }
        return false
    }

    private var navigationTitle: String {
        switch form {
        case .start: ClubWords.startTitle
        case .join: ""
        case .agreeAgain: ClubWords.continueTitle
        }
    }

    /// Join's eyebrow and serif title, drawn in the sheet rather than the bar (mockup 07).
    private var joinHeader: some View {
        VStack(spacing: 6) {
            Text(ClubWords.joinEyebrow.uppercased())
                .font(.footnote.weight(.bold))
                .tracking(1.2)
                .foregroundStyle(AppColors.evergreen)
                .accessibilityLabel(ClubWords.joinEyebrow)
            Text(ClubWords.joinTitle)
                .font(.system(.largeTitle, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .screenTitle()
        }
        .frame(maxWidth: .infinity)
    }

    /// A small upper-case label over a rounded field, as in the mockups.
    private func field(_ label: String, placeholder: String, text: Binding<String>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label.uppercased())
                .font(.footnote.weight(.medium))
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityHidden(true)
            AppTextField(placeholder, text: text)
                .submitLabel(.done)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(AppColors.inputBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppColors.border) }
                .disabled(isWorking)
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
        }
    }

    /// The two lines under the fields: what the key means, then the form's second fact.
    private var lines: some View {
        VStack(alignment: .leading, spacing: 12) {
            line("key.horizontal", ClubWords.keyLine)
            if isJoin {
                line("clock", ClubWords.hearAllLine)
            } else {
                line("arrow.uturn.backward", ClubWords.removeLine)
            }
        }
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(AppColors.evergreen)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(text)
                .font(.body)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var serverKeepsLink: some View {
        Button { showsServerKeeps = true } label: {
            Text(ClubWords.serverKeepsLink)
                .frame(minHeight: 44, alignment: .leading)
        }
            .font(.body)
            .foregroundStyle(AppColors.evergreen)
            .contentShape(Rectangle())
            .accessibilityIdentifier("club.serverKeeps")
    }

    /// "What our server keeps": the full consent words, unchanged, with the same button pinned (Design).
    private var serverKeeps: some View {
        ScrollView {
            Text(ClubConsentCopy.message)
                .font(.body)
                .foregroundStyle(AppColors.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(20)
        }
        .background(AppColors.background)
        .safeAreaInset(edge: .bottom) { actionButton }
        .navigationTitle(ClubWords.serverKeepsLink)
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: The button

    private var buttonTitle: String {
        switch form {
        case .start: isWorking ? ClubWords.startingButton : ClubWords.startButton
        case .join: isWorking ? ClubWords.joiningButton : ClubWords.joinButton
        case .agreeAgain: ClubWords.continueButton
        }
    }

    private var buttonIdentifier: String {
        switch form {
        case .start: "club.start.button"
        case .join: "club.join.button"
        case .agreeAgain: "club.continue.button"
        }
    }

    /// Start needs a club name with a letter; Join and Continue are always ready.
    private var formIsReady: Bool {
        form == .start ? ClubWords.isUsableClubName(clubName) : true
    }

    private var actionButton: some View {
        Button(action: act) {
            Text(buttonTitle)
                .frame(maxWidth: .infinity, minHeight: 50)
                .contentShape(Rectangle())
        }
        .buttonStyle(PrimaryButtonStyle())
        // Dimmed until the form is ready; while working the label itself says so ("Starting…").
        .opacity(formIsReady ? 1 : 0.5)
        .disabled(!formIsReady || isWorking)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(AppColors.background)
        .accessibilityIdentifier(buttonIdentifier)
    }

    private func act() {
        guard !isWorking, formIsReady else { return }
        switch form {
        case .start:
            let name = clubName.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = saveYourName()
            isWorking = true
            Task {
                do {
                    let record = try await clubs.start(name: name, yourName: label)
                    finished = true
                    dismiss()
                    clubs.openClub(record.clubId)
                    clubs.inviteToShare = record.invite
                } catch {
                    isWorking = false
                    failure = Self.message(for: error, joining: false)
                }
            }
        case .join(let invite):
            saveYourName()
            isWorking = true
            Task {
                do {
                    let record = try await clubs.join(invite)
                    finished = true
                    clubs.pendingInvite = nil
                    dismiss()
                    clubs.openClub(record.clubId)
                } catch {
                    isWorking = false
                    failure = Self.message(for: error, joining: true)
                }
            }
        case .agreeAgain:
            clubs.recordConsent()
            finished = true
            dismiss()
            clubs.pullToRefresh() // the check that stopped for the missing consent runs again
        }
    }

    /// Keeps "Your name" where Share keeps it, so the next share and the club posts carry the same name. Returns the
    /// name to send, or nil when it's blank.
    @discardableResult
    private func saveYourName() -> String? {
        let trimmed = yourName.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmed, forKey: Self.sharingNameKey)
        model.sharingState.senderDisplayLabel = trimmed
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The coordinator already throws `ClubActionError`; wrapping one again would lose its words to the generic line.
    static func message(for error: Error, joining: Bool) -> String {
        (error as? ClubActionError)?.message ?? ClubActionError(error, joining: joining).message
    }
}
