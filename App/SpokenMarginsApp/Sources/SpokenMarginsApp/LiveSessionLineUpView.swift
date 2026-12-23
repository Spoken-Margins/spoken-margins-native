import AVFoundation
import SessionKit
import SessionKitEPUB
import SwiftUI
import UniformTypeIdentifiers

/// Lines a finished live session up with the meeting's transcript (#2481), and optionally its recording.
/// Shows each Margin's new place and its evidence (the match and its score, the matched words and speaker, the
/// estimate) before saving. The same screen lines up a session already saved as a Library item (#6301): there it
/// moves that item's Margins instead of making a new item, and takes no recording (the item has its own).
struct LiveSessionLineUpView: View {
    enum Purpose {
        /// Before Save: makes the Library item.
        case save(onSaved: (Gate1AppModel.SavedLiveSession) -> Void)
        /// On a saved session's item: moves its Margins. `onLinedUp` gets the count and the transcript's file name.
        case item(Gate1AppModel.SavedSessionLineUpOffer, onLinedUp: (Int, String?) -> Void)
    }

    let session: LiveSession
    let purpose: Purpose
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss

    init(session: LiveSession, onSaved: @escaping (Gate1AppModel.SavedLiveSession) -> Void) {
        self.session = session
        self.purpose = .save(onSaved: onSaved)
    }

    init(offer: Gate1AppModel.SavedSessionLineUpOffer, onLinedUp: @escaping (Int, String?) -> Void) {
        self.session = offer.session
        self.purpose = .item(offer, onLinedUp: onLinedUp)
    }

    private enum Picking { case transcript, recording }
    @State private var picking: Picking?
    @State private var showsImporter = false
    @State private var transcript: ImportedTranscript?
    @State private var transcriptName: String?
    @State private var recordingURL: URL?
    @State private var nudgeMs = 0
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var player: AVPlayer?

    private var result: TranscriptAlignment.Result? {
        transcript.map { TranscriptAlignment.align(session: session, transcript: $0, nudgeMs: nudgeMs) }
    }

    private var itemOffer: Gate1AppModel.SavedSessionLineUpOffer? {
        if case .item(let offer, _) = purpose { return offer }
        return nil
    }

    /// The recording Hear plays: the one picked here, or the saved item's own.
    private var hearURL: URL? { recordingURL ?? itemOffer?.hearURL }

    private var actionTitle: String {
        guard itemOffer != nil else { return isSaving ? "Saving…" : "Save to Library" }
        if isSaving { return "Lining Up…" }
        let count = result?.placed.count ?? session.margins.count
        return "Line Up \(count) Margin\(count == 1 ? "" : "s")"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    filesCard
                    if let result { alignmentList(result) }
                    if let errorMessage {
                        Text(errorMessage).font(.callout).foregroundStyle(AppColors.dangerText)
                    }
                }
                .padding(20)
            }
            .background(AppColors.bone)
            // The action stays reachable at every text size, with the rows scrolling under it (#6301 Design).
            .safeAreaInset(edge: .bottom) {
                Button {
                    save()
                } label: {
                    Label(actionTitle, systemImage: itemOffer == nil ? "tray.and.arrow.down" : "text.line.first.and.arrowtriangle.forward")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .filledActionButton()
                .disabled(transcript == nil || isSaving)
                .accessibilityIdentifier("liveSession.lineUp.apply")
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(AppColors.panel)
            }
            .miniPlayerKeepOut()
            .navigationTitle("Line Up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { stopAccess(); dismiss() } }
            }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: allowedTypes) { result in
            switch result {
            case .success(let url): picked(url)
            case .failure(let error): errorMessage = ListenerErrorText.message(for: error)
            }
        }
    }

    private var allowedTypes: [UTType] {
        switch picking {
        case .recording: [.mpeg4Movie, .mpeg4Audio, .mp3, .audio]
        default: [UTType(filenameExtension: "vtt") ?? .plainText, UTType(filenameExtension: "srt") ?? .plainText,
                  UTType(filenameExtension: "docx") ?? .data, .plainText, .text]
        }
    }

    private var filesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                picking = .transcript
                showsImporter = true
            } label: {
                HStack {
                    Label(transcriptName ?? "Choose Transcript", systemImage: "doc.text")
                    Spacer(minLength: 8)
                    if transcriptName != nil { Text("Change").font(.subheadline) }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(transcriptName.map { "Transcript \($0). Change" } ?? "Choose Transcript")
            .accessibilityIdentifier("liveSession.lineUp.transcript")
            if itemOffer == nil {
                Button {
                    picking = .recording
                    showsImporter = true
                } label: {
                    Label(recordingURL.map { "Recording: \($0.lastPathComponent)" } ?? "Add Recording (optional)", systemImage: "waveform")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.bordered)
            }
            if transcript == nil {
                Text(itemOffer == nil
                     ? "Teams, Zoom, Webex, Google Meet and Otter transcripts work. With a recording, it plays the recording; without one, the transcript's text is what you listen to."
                     : "Teams, Zoom, Webex, Google Meet and Otter transcripts work.")
                    .font(.caption).foregroundStyle(AppColors.secondaryText)
            }
        }
    }

    private func alignmentList(_ result: TranscriptAlignment.Result) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(methodLine(result)).font(.subheadline)
            PositionNudgeRow(label: "Shift the others", adjustmentMs: Binding(get: { -nudgeMs }, set: { nudgeMs = -$0 }))
            ForEach(result.placed) { placed in
                marginRow(placed, margin: session.margins.first { $0.id == placed.id })
            }
        }
    }

    /// One Margin as a Margin card: its new place large, the estimate it moved from, the match in words and shape (never
    /// colour alone), and the matched words with their speaker (#6301 Design).
    private func marginRow(_ placed: LiveSessionAlignment.Placed, margin: LiveSessionMargin?) -> some View {
        let row = LiveSessionLineUpRow(placed)
        return HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(AppColors.ochre).frame(width: 3).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.place).font(.headline.monospacedDigit())
                    if let from = row.from { Text(from).font(.subheadline.monospacedDigit()) }
                }
                Text(placed.text).font(.body)
                Label(row.stateLine, systemImage: row.state == .matched ? "checkmark.circle.fill" : row.state == .listenerSet ? "hand.point.up.left.fill" : "circle")
                    .font(.footnote.weight(.semibold))
                if let said = row.said {
                    Text("\u{201C}\(said)\u{201D}").font(.footnote)
                }
                // A session placed by page, percent or chapter says what the listener said, as before.
                if session.usesPlaces, let margin {
                    Text(LiveSessionMarkdown.evidence(margin: margin, placed: placed, session: session)).font(.footnote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if hearURL != nil {
                Button { hear(placed.offsetMs) } label: {
                    // The card's text colour, not the app's evergreen tint, which turns pale in dark mode (#6739).
                    Image(systemName: "play.fill").foregroundStyle(AppColors.interjectText).frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Hear the recording at \(LiveSessionPositionMap.clock(placed.offsetMs))")
            }
        }
        .foregroundStyle(AppColors.interjectText)
        .padding(12)
        .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func methodLine(_ result: TranscriptAlignment.Result) -> String {
        let count = result.matches.count
        switch result.method {
        case .textMatch: return "Lined up by \(count) Margin\(count == 1 ? "" : "s") found in the transcript."
        case .transcriptStart: return "Lined up by the transcript's start time\(count > 0 ? ", \(count) matched" : "")."
        case .roughStart: return "Lined up by where you said you were at the start\(count > 0 ? ", \(count) matched" : ""). Shift if it's off."
        }
    }

    private func picked(_ url: URL) {
        errorMessage = nil
        switch picking {
        case .recording:
            stopAccess()
            _ = url.startAccessingSecurityScopedResource()
            recordingURL = url
            player = nil
        default:
            // A transcript file can be large (a docx is unzipped): it is read and parsed off the main actor.
            let accessed = url.startAccessingSecurityScopedResource()
            Task {
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                do {
                    let parsed = try await Task.detached(priority: .userInitiated) { () -> ImportedTranscript in
                        if url.pathExtension.lowercased() == "docx" {
                            return try TranscriptImport.parse(text: try DocxPlainText.text(from: url))
                        }
                        return try TranscriptImport.parse(data: try Data(contentsOf: url))
                    }.value
                    transcript = parsed
                    transcriptName = url.lastPathComponent
                } catch {
                    errorMessage = ListenerErrorText.message(for: error)
                }
            }
        }
    }

    private func hear(_ offsetMs: Int) {
        guard let hearURL else { return }
        let current = player ?? AVPlayer(url: hearURL)
        player = current
        current.seek(to: CMTime(seconds: max(0, Double(offsetMs) / 1_000 - 3), preferredTimescale: 600))
        current.play()
    }

    private func stopAccess() {
        player?.pause()
        recordingURL?.stopAccessingSecurityScopedResource()
    }

    private func save() {
        guard let transcript, let result else { return }
        isSaving = true
        player?.pause()
        let name = transcriptName
        Task {
            do {
                switch purpose {
                case .save(let onSaved):
                    let saved = try await model.saveLiveSession(session, transcript: transcript, placed: result.placed, recordingURL: recordingURL)
                    model.hangTelemetry.labels.scoped("liveSessionLineUpSaved") {
                        stopAccess()
                        onSaved(saved)
                    }
                case .item(let offer, let onLinedUp):
                    let count = try await model.lineUpSavedSession(offer, transcript: transcript, placed: result.placed)
                    model.hangTelemetry.labels.scoped("savedSessionLineUpApplied") {
                        stopAccess()
                        onLinedUp(count, name)
                    }
                }
            } catch {
                errorMessage = ListenerErrorText.line(prefix: itemOffer == nil ? "Couldn't save:" : "Couldn't line up:", error: error)
            }
            isSaving = false
        }
    }
}
