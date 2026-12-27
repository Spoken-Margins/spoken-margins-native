import SessionKit
import SessionKitAudio
import SwiftUI
import UIKit

/// The status icon and words for a podcast's transcript (#6800), on the Transcript card and in the transcript's top row.
struct PodcastTranscriptStatusLine: View {
    let state: PodcastTranscriptFollow.State
    var lineLimit: Int? = 2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let words = state.words {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if state == .liningUp, !reduceMotion {
                    ProgressView().controlSize(.small).tint(AppColors.listeningAccent)
                } else if let symbol = state.symbol {
                    Image(systemName: symbol).accessibilityHidden(true)
                }
                Text(words).lineLimit(lineLimit).fixedSize(horizontal: false, vertical: true)
            }
            .font(.body)
            .foregroundStyle(AppColors.watchSecondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(words)
        }
    }
}

/// One fixed card on a podcast's Now (#6800): the sentence being spoken, or why the words aren't following. Its height is
/// a label and two body lines at the current text size (capped at xxxLarge), whatever it says, so nothing under it moves
/// when a transcript arrives or the line-up lands (#6478). A tap always opens the transcript.
struct PodcastTranscriptCard: View {
    let state: PodcastTranscriptFollow.State
    /// The sentence playing now, when the words follow and this episode is the one playing.
    let sentence: String?
    let open: () -> Void

    /// The card's line when it follows but nothing of this episode plays.
    static let followingIdleWords = "Read along as it plays"

    private var lineText: String {
        if state.showsSentence { return sentence ?? state.words ?? Self.followingIdleWords }
        return state.words ?? ""
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Transcript")
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AppColors.watchSecondary)
                KeepsRoom(alignment: .topLeading) {
                    Text("Room\nRoom").font(.body).lineLimit(2)
                } content: {
                    line
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppColors.watchControl.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        // The button stays the element, so VoiceOver's and Switch Control's activate runs `open` (#6800): an element of
        // its own (`children: .ignore`) carried no action, and its activate was refused in the reopen test.
        .accessibilityLabel("Transcript, \(lineText)")
        .accessibilityHint("Opens the transcript")
        .accessibilityIdentifier("playback.now.transcriptCard")
    }

    @ViewBuilder
    private var line: some View {
        if state.showsSentence, let sentence {
            Text(sentence)
                .font(.body)
                .foregroundStyle(.white)
                .lineLimit(2)
                .truncationMode(.tail)
                .id(sentence)
                .transition(.opacity)
                .motionAnimation(.easeInOut(duration: 0.3), value: sentence)
        } else if state.showsSentence {
            Text(state.words ?? Self.followingIdleWords)
                .font(.body)
                .foregroundStyle(AppColors.watchSecondary)
                .lineLimit(2)
        } else {
            PodcastTranscriptStatusLine(state: state)
        }
    }
}

/// The transcript's top row on Now (#6800): the status words, the one fix when there is one, and Done.
struct PodcastTranscriptTopRow: View {
    let state: PodcastTranscriptFollow.State
    let fix: (PodcastTranscriptFollow.Fix) -> Void
    let done: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var statusHasFocus: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // At accessibility sizes the status took two broken lines beside Done ("Tim- / ing i…", #6800 desk at AX5)
            // and left room for two lines of words: there only Done is pinned, and the status and its fix lead the
            // words in the transcript's scroll view (PodcastTranscriptScrollingStatus), in full.
            if !typeSize.isAccessibilitySize {
                PodcastTranscriptStatusLine(state: state, lineLimit: 2)
                    .accessibilityFocused($statusHasFocus)
            }
            Spacer(minLength: 8)
            if !typeSize.isAccessibilitySize, let action = state.fix {
                PodcastTranscriptFixButton(action: action, fix: fix)
            }
            Button(action: done) {
                Text("Done")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppColors.listeningAccent)
                    .minimumTapTarget()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("playback.now.transcriptDone")
        }
        .frame(minHeight: 44)
        // The line-up landing while the transcript is open (#6826): VoiceOver goes to the words that say so.
        .onChange(of: state) { old, new in
            guard let words = PodcastTranscriptFollow.landedWords(from: old, to: new) else { return }
            // At accessibility sizes the status is not pinned: it leads the words in the scroll view, which has just gone
            // to the lit sentence. Moving focus up there would scroll it back to the top, so the words are only said.
            if typeSize.isAccessibilitySize {
                AccessibilityNotification.Announcement(words).post()
            } else {
                statusHasFocus = true
            }
        }
    }
}

/// The Allow button's step: ask for Speech Recognition the first time, or open the app's page in Settings when it was
/// refused before (#6800). `then` runs once the answer is in; the return from Settings is caught by the screen becoming
/// active again.
enum SpeechRecognitionFix {
    @MainActor
    static func perform(then: @escaping @Sendable @MainActor () -> Void) {
        if SpeechRecognitionAccess.state == .notDetermined {
            // iOS answers on a background queue (TCC). The shared nonisolated ask takes that answer; a callback formed
            // here, in a @MainActor function, carried main-actor isolation and trapped (dispatch_assert_queue_fail) on the
            // first Allow at the Test Desk (dd0d7eb).
            Task { @MainActor in
                _ = await SpeechAuthorizationAsk.requestFromSystem()
                then()
            }
            return
        }
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

extension Gate1AppModel {
    /// The words for the selected podcast's Transcript card and top row (#6800).
    func podcastTranscriptState(follow: PodcastTranscriptFollowStore) -> PodcastTranscriptFollow.State {
        PodcastTranscriptFollow.state(
            kind: selectedItem.transcriptKind, mapperStatus: follow.status(for: selectedItem.id),
            speech: SpeechRecognitionAccess.state)
    }

    /// The sentence the selected podcast is playing, when its words follow and it is the item playing (#6800). The
    /// engine's text range is the playing segment's, which is one sentence once lined up.
    var podcastSpokenSentence: String? {
        guard selectedItem.transcriptKind.follows, snapshot.itemId == selectedItem.id,
              snapshot.targetType == TargetType.transcriptBackedMedia.rawValue,
              let start = snapshot.currentTextStart, let end = snapshot.currentTextEnd, end > start else { return nil }
        let text = selectedItem.text
        guard start < text.count else { return nil }
        let lower = text.index(text.startIndex, offsetBy: start)
        let upper = text.index(lower, offsetBy: min(end, text.count) - start)
        let sentence = text[lower..<upper].trimmingCharacters(in: .whitespacesAndNewlines)
        return sentence.isEmpty ? nil : String(sentence.prefix(400))
    }

    /// The fix from the transcript's top row.
    func fixPodcastTranscript(_ fix: PodcastTranscriptFollow.Fix) {
        let itemId = selectedItem.id
        switch fix {
        case .allowSpeechRecognition:
            SpeechRecognitionFix.perform { [weak self] in
                self?.objectWillChange.send() // the card reads Speech Recognition when it draws
                self?.lineUpPodcastTranscriptAgain(itemId: itemId)
            }
        case .tryAgain:
            lineUpPodcastTranscriptAgain(itemId: itemId)
        }
    }

    /// Back in the app, or on another network: an episode whose words wait for Speech Recognition or Wi-Fi tries again.
    /// Those waits are never settled, so this is the same check an open makes; a verdict from this launch still holds.
    func retryPodcastTranscriptIfWaiting() {
        lineUpUntimedTranscriptIfNeeded(itemId: selectedItem.id, kind: selectedItem.transcriptKind)
    }
}

/// The fix for a transcript's state, as a filled capsule (#6800).
struct PodcastTranscriptFixButton: View {
    let action: PodcastTranscriptFollow.Fix
    let fix: (PodcastTranscriptFollow.Fix) -> Void

    var body: some View {
        Button { fix(action) } label: {
            Text(action.title)
                .font(.body.weight(.semibold))
                .foregroundStyle(AppColors.interjectText) // the "playback primary action" pair
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .background(AppColors.listeningAccent, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("playback.now.transcriptFix")
    }
}

/// At accessibility sizes, the open transcript's status and its fix, in full, above its words in its scroll view; the
/// pinned row above keeps only Done (#6800 desk at AX5). At other sizes it draws nothing: the status is pinned.
struct PodcastTranscriptScrollingStatus: View {
    let state: PodcastTranscriptFollow.State
    let fix: (PodcastTranscriptFollow.Fix) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize, state.words != nil || state.fix != nil {
            VStack(alignment: .leading, spacing: 10) {
                PodcastTranscriptStatusLine(state: state, lineLimit: nil)
                if let action = state.fix { PodcastTranscriptFixButton(action: action, fix: fix) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
