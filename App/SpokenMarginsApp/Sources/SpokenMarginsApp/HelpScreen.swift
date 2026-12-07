import SessionKit
import SwiftUI

struct HelpScreen: View {
    @EnvironmentObject private var model: Gate1AppModel

    var body: some View {
        NavigationStack {
            List {
                Section("Getting Started") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Learn the core loop")
                                .font(.headline)
                            Spacer()
                            Text("\(model.onboardingCoreCompletedCount) of \(OnboardingStep.core.count)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(AppColors.secondaryText)
                        }
                        ProgressView(
                            value: Double(model.onboardingCoreCompletedCount),
                            total: Double(OnboardingStep.core.count)
                        )
                        .tint(AppColors.evergreen)
                    }
                    .padding(.vertical, 4)
                    OnboardingChecklistRow(
                        title: "Make your first Margin",
                        isComplete: model.isOnboardingStepComplete(.firstInterjection)
                    )
                    OnboardingChecklistRow(
                        title: "Find it in the timeline",
                        isComplete: model.isOnboardingStepComplete(.reviewedTimeline)
                    )
                    OnboardingChecklistRow(
                        title: "Export or copy your Margins",
                        isComplete: model.isOnboardingStepComplete(.exportedSession)
                    )
                    Button(
                        model.hasCompletedCoreOnboarding ? "Replay Guided Tour" : "Start or Resume Guided Tour",
                        action: model.startGuidedOnboarding
                    )
                    .accessibilityIdentifier("help.onboarding.start.button")
                    if model.isOnboardingCardDismissed && !model.hasCompletedCoreOnboarding {
                        Button("Show Progress in the Library", action: model.restoreOnboardingCard)
                            .accessibilityIdentifier("help.onboarding.restoreCard.button")
                    }
                }
                FriendHelpSection(focus: nil)
                Section("Bring In Your Content") {
                    Text("These are optional ways to build your library. You do not need to try every source type to finish onboarding.")
                        .foregroundStyle(AppColors.secondaryText)
                    OnboardingChecklistRow(
                        title: "Add one source of your own",
                        isComplete: model.isOnboardingStepComplete(.addedOwnSource)
                    )
                    OnboardingChecklistRow(
                        title: "Add something from Safari",
                        isComplete: model.isOnboardingStepComplete(.addedFromSafari)
                    )
                    OnboardingChecklistRow(
                        title: "Add something from Files",
                        isComplete: model.isOnboardingStepComplete(.addedFromFiles)
                    )
                    OnboardingChecklistRow(
                        title: "Add a podcast",
                        isComplete: model.isOnboardingStepComplete(.addedPodcast)
                    )
                }
                Section(SafariArticleHelp.title) {
                    SafariShareStepsPicture()
                    SafariExtensionHelpRow()
                }
                Section(ShareSheetHelp.title) {
                    Text(ShareSheetHelp.intro)
                        .accessibilityIdentifier("help.shareSheet.intro")
                    ForEach(Array(ShareSheetHelp.steps.enumerated()), id: \.offset) { index, step in
                        Text("\(index + 1). \(step)")
                            .accessibilityIdentifier("help.shareSheet.step.\(index + 1)")
                    }
                    Text(ShareSheetHelp.rowNote)
                        .accessibilityIdentifier("help.shareSheet.rowNote")
                    Text(ShareSheetHelp.acceptsLine)
                        .accessibilityIdentifier("help.shareSheet.accepts")
                    Text(ShareSheetHelp.peopleNote)
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("help.shareSheet.people")
                }
                Section("Listening Sessions") {
                    Text("Continue Listening resumes your most recent unfinished session. Start New Session creates a separate listening pass with its own notes.")
                    Text("The X in the mini-player saves your place, stops playback, and hides the mini-player. It does not delete the session.")
                }
                Section("Margins") {
                    Text("Tap the record button on the mini player, or Add a Margin on Now Playing, speak your note, then tap Save & resume. The Margin stays attached to the point you were hearing.")
                    Text("Playback restarts before transcription runs in the background. A short pause can still occur while the app saves the recording and switches the audio session back to playback.")
                    Text("Open the Margins tab and tap a Margin to hear its recording or read its transcript.")
                    Text("Hands-free: say \"Add a Margin in Spoken Margins\" or \"Spoken Margins add a Margin\", then say your thought. It goes into your live session, or onto what's playing.")
                    Text("Not driving? Add Record a Margin from the Shortcuts app to Back Tap or the Action Button. It opens Spoken Margins and starts recording. Add a Margin stays the one for hands-free use.")
                    Text("Hands-free ending: say \"stop margin\" or \"end margin\" when you're done. Pauses never end a Margin.")
                    Text("After Siri says the Margin was added, Siri stays open until you dismiss it: press the side button or swipe it away. Spoken Margins has no way to close it. If your listening doesn't start again once Siri has closed, tap Play.")
                }
                if WatchMarginReceiver.watchSupported {
                    Section("Apple Watch") {
                        Text("To keep Spoken Margins on your wrist while you listen, turn on Return to App. On your Apple Watch:")
                        ForEach(Array(WatchReturnToAppSteps.steps.enumerated()), id: \.offset) { index, step in
                            Text("\(index + 1). \(step)")
                                .accessibilityIdentifier("help.watch.step.\(index + 1)")
                        }
                        Text("If Spoken Margins isn't in that list, open the Watch app on your iPhone and install it under Available Apps.")
                    }
                }
                Section("Optional AI") {
                    Text("Summarize Notes uses Apple’s on-device Foundation Model when available. Listening Maps use publisher chapters for podcasts and deterministic structure for native text.")
                    Text("AI-generated Listening Maps are reserved for a future server-hosted option and are not included in this release.")
                    Text("Discuss and third-party API settings are disabled. Copy your Margins to another chatbot and paste its response into the Conversation section if you want that workflow.")
                    LabeledContent("Availability", value: model.localFoundationModelAvailabilityDescription)
                }
                Section("Files and PDFs") {
                    Text("In the Library, tap Add to Library (the plus), then Import from Files. You can also share a PDF, Markdown file, or text file to Spoken Margins from another app.")
                    Text("PDFs must contain extractable text. Image-only or scanned PDFs need OCR before Spoken Margins can import them.")
                }
                Section("Podcast Links") {
                    Text("Paste a podcast episode, RSS, or direct audio URL into Add to Library (the plus on the Library tab). For Spotify, share the specific episode; a show or podcast-page link does not identify one episode.")
                }
                Section("Share and Export") {
                    #if SM_SHARE_LINK_CREATION
                    Text("Share sends your Margins to a friend. A link plays in their web browser, so they don't need the app, and a file opens in Spoken Margins. Export takes the text out for yourself or your tools, as Markdown or JSON.")
                    #else
                    Text("Share sends your Margins to a friend as a file. It opens in Spoken Margins, or in a web browser at app.spokenmargins.com. Export takes the text out for yourself or your tools, as Markdown or JSON.")
                    #endif
                    Text("To export a listening session, tap Export in Listening options, in the menu on the Details screen or on the Timeline. Choose the session, the format, and what to include. Export Session opens the iOS share sheet; Copy puts the generated Markdown or JSON on the clipboard.")
                    Text("From Margins, tap Export for all your Margins in one file, or for one file per listening session. The share sheet lets you choose AirDrop, Save to Files or another app each time.")
                    Text("To report a problem, use Share Diagnostics in Settings. To make the same file from a Shortcut, for example to send it with a screenshot, add the Export Diagnostics action from the Shortcuts app.")
                }
            }
            .navigationTitle("Help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { model.isHelpPresented = false }
                        .accessibilityIdentifier("help.done.button")
                }
            }
            .accessibilityIdentifier("help.screen")
        }
    }
}

private struct OnboardingChecklistRow: View {
    let title: String
    let isComplete: Bool

    var body: some View {
        Label {
            Text(title)
                .foregroundStyle(isComplete ? AppColors.secondaryText : AppColors.text)
        } icon: {
            Image(systemName: isComplete ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isComplete ? AppColors.green : AppColors.secondaryText)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isComplete ? "Complete" : "Not complete")
    }
}

/// The second row of Help's Safari Articles section (#5527): the Safari extension, labelled as another way in.
private struct SafariExtensionHelpRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if dynamicTypeSize >= .accessibility1 {
                heading.labelStyle(.titleOnly)
            } else {
                heading
            }
            Text(SafariArticleHelp.extensionSentence)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("help.safari.extension")
    }

    private var heading: some View {
        Label {
            Text(SafariArticleHelp.extensionHeading)
                .foregroundStyle(AppColors.text)
        } icon: {
            Image(systemName: "puzzlepiece.extension")
                .foregroundStyle(AppColors.evergreen)
        }
        .font(.subheadline.weight(.semibold))
    }
}
