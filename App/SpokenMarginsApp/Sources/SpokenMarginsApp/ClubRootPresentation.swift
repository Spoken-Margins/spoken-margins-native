import SessionKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The one club sheet the root view shows (#1799): New book club, Join, the "Continue" form, or the system share
/// sheet with an invite. One `sheet(item:)` holds them all, so going from Start straight to the share sheet waits for
/// Start to close instead of colliding with it.
enum ClubSheetRequest: Identifiable, Equatable {
    case start
    case join(ClubInvite)
    case agreeAgain
    case invite(ClubInvite)

    var id: String {
        switch self {
        case .start: "start"
        case .join(let invite): "join::\(invite.id)"
        case .agreeAgain: "agreeAgain"
        case .invite(let invite): "invite::\(invite.id)"
        }
    }

    /// Which sheet shows now. A held invite waits for the Terms (a cold install opened from an invite), and nothing
    /// shows while another sheet that hands off to a club sheet (Follow) is still up.
    @MainActor static func current(clubs: ClubCoordinator, termsShowing: Bool) -> ClubSheetRequest? {
        guard ClubsFeature.built, !clubs.holdsSheets else { return nil }
        if clubs.isAgreeAgainPresented { return .agreeAgain }
        if clubs.isStartSheetPresented { return .start }
        if let invite = clubs.inviteToShare { return .invite(invite) }
        if let invite = clubs.pendingInvite, !termsShowing { return .join(invite) }
        return nil
    }

    /// The sheet closed: clear what asked for it.
    @MainActor func dismissed(in clubs: ClubCoordinator) {
        switch self {
        case .start:
            clubs.isStartSheetPresented = false
            clubs.marginDestinationAwaitsStart = false // closed without a club: the answer stays as it was (#6339)
        case .agreeAgain: clubs.isAgreeAgainPresented = false
        case .invite(let invite): if clubs.inviteToShare == invite { clubs.inviteToShare = nil }
        case .join(let invite): if clubs.pendingInvite == invite { clubs.pendingInvite = nil }
        }
    }
}

/// The root view's club sheets and the alert for a club link that can't open.
struct ClubRootPresentation: ViewModifier {
    @ObservedObject var model: Gate1AppModel
    @ObservedObject var clubs: ClubCoordinator

    func body(content: Content) -> some View {
        content
            .trackedSheet(item: Binding(
                get: { ClubSheetRequest.current(clubs: clubs, termsShowing: model.isTermsOfUsePresented) },
                set: { newValue in
                    guard newValue == nil,
                          let shown = ClubSheetRequest.current(clubs: clubs, termsShowing: model.isTermsOfUsePresented) else { return }
                    shown.dismissed(in: clubs)
                }
            )) { request in
                switch request {
                case .start: ClubStartSheet(model: model, form: .start)
                case .join(let invite): ClubStartSheet(model: model, form: .join(invite))
                case .agreeAgain: ClubStartSheet(model: model, form: .agreeAgain)
                case .invite(let invite):
                    ClubInviteActivityView(message: ClubWords.inviteMessage(clubName: clubs.record(invite.id)?.name ?? ""), url: invite.url())
                        .ignoresSafeArea()
                }
            }
            .alert(ClubWords.linkProblemTitle, isPresented: Binding(
                get: { clubs.linkProblem != nil },
                set: { if !$0 { clubs.linkProblem = nil } }
            )) {
                Button("OK", role: .cancel) { clubs.linkProblem = nil }
            } message: {
                Text(clubs.linkProblem ?? "")
            }
    }
}

extension View {
    func clubSheets(_ model: Gate1AppModel) -> some View {
        modifier(ClubRootPresentation(model: model, clubs: model.clubs))
    }
}

#if canImport(UIKit)
/// The system share sheet with a club's invite: "Join Thursday Readers on Spoken Margins" and the link. The key rides
/// in the link's `#` part, which our server never sees.
struct ClubInviteActivityView: UIViewControllerRepresentable {
    let message: String
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [message, url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#else
struct ClubInviteActivityView: View {
    let message: String
    let url: URL
    var body: some View { Text("\(message)\n\(url.absoluteString)").textSelection(.enabled).padding() }
}
#endif
