import SwiftUI
import SessionKit

/// What a club's Report sheet reports (#1799, Design on the issue, "Report sheet"): the whole club, from the ⋯ menu's
/// "Report this club…", or one friend's Margin, from its long-press "Report this Margin…".
enum ClubReportTarget: Identifiable {
    case club
    case margin(SharedMarginRow)

    var id: String {
        switch self {
        case .club: "club"
        case .margin(let row): row.id
        }
    }
}

/// "Report this Margin" (the Margin's row on top) or "Report this club": the reply box's report form
/// (`ReportFormSheet`, rules in `ReplyReportForm`) with the club's words and no toggle. A Margin report names its post
/// and carries the read proof; a club report names no post and sends no bearer; abuse material adds the invite link
/// (`ReplyBoxRequests.report(invite:post:…)`). Done says "Reported. Reference <ref>.", then a reported post is marked
/// skipped and hidden in the club's record, and a reported club is checked again, which the server's `410` ends.
struct ClubReportSheet: View {
    let model: Gate1AppModel
    let clubId: String
    let target: ClubReportTarget

    init(model: Gate1AppModel, clubId: String, target: ClubReportTarget) {
        self.model = model
        self.clubId = clubId
        self.target = target
    }

    private var row: SharedMarginRow? {
        if case .margin(let row) = target { return row }
        return nil
    }

    var body: some View {
        let model = model, clubId = clubId, layerId = row?.layer.id
        ReportFormSheet(
            title: row == nil ? ClubWords.reportClubTitle : ClubWords.reportMarginTitle,
            purpose: row == nil ? .club : .clubMargin,
            identifierPrefix: "club.report",
            footnote: row == nil ? ClubWords.reportClubFootnote : ClubWords.reportMarginFootnote,
            top: {
                if let row {
                    Section { ClubReportMarginRow(row: row) }
                }
            },
            sendReport: { category, reason, _ in
                guard let found = Self.target(model: model, clubId: clubId, layerId: layerId) else { return .failed }
                return await Self.actions(model).report(found.invite, post: found.seq, category: category, reason: reason)
            },
            sendReason: { reference, reason in
                guard let found = Self.target(model: model, clubId: clubId, layerId: layerId) else { return false }
                return await Self.actions(model).sendReason(found.invite, post: found.seq, reference: reference, reason: reason)
            },
            finish: { completion in
                Task { @MainActor in
                    guard completion.hidesAnswer else { return model.reportConfirmation(completion.banner) }
                    if let layerId {
                        // The post is skipped and hidden before the banner shows.
                        if let seq = Self.target(model: model, clubId: clubId, layerId: layerId)?.seq {
                            await model.clubs.markReported(post: seq, clubId: clubId)
                        }
                        model.refreshMarginRows()
                        model.reportConfirmation(completion.banner)
                    } else {
                        // The banner first: the check that reads the club's `410` and ends it can take a moment.
                        model.reportConfirmation(completion.banner)
                        await model.clubs.refresh(clubId: clubId)
                    }
                }
            }
        )
    }

    /// The club's invite and, for a Margin, the post it reports. Nil when the record or its key is gone, or no friend's
    /// post here carries the Margin's layer: nothing is sent.
    @MainActor
    private static func target(model: Gate1AppModel, clubId: String, layerId: String?) -> (invite: ClubInvite, seq: Int?)? {
        guard let record = model.clubs.record(clubId), let invite = record.invite else { return nil }
        guard let layerId else { return (invite: invite, seq: nil) }
        guard let seq = ClubReportActions.post(carrying: layerId, in: record) else { return nil }
        return (invite: invite, seq: seq)
    }

    /// The coordinator's club transport, behind the club consent at its current version, as every club request is.
    @MainActor
    private static func actions(_ model: Gate1AppModel) -> ClubReportActions {
        model.clubs.makeReportActions()
    }
}

/// The reported Margin, on top of the sheet: who, where, and its words.
private struct ClubReportMarginRow: View {
    let row: SharedMarginRow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(FriendName.usable(row.layer.displayLabel) ?? "A friend", systemImage: "person.2")
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
            Text(row.interjection.approvedTranscript)
                .font(.system(.body, design: .serif))
                .foregroundStyle(AppColors.text)
                .lineLimit(4)
            Text("\(row.itemTitle) · \(row.positionDescription)")
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("club.report.margin")
    }
}
