import XCTest
@testable import SessionKit

/// The Help card's progress and the guided tour's stage (#1019, P30 of the Gate1AppModel split).
/// Before the move these rules were covered only by app-hosted tests on a simulator.
final class OnboardingProgressTests: XCTestCase {
    private let allStages: [GuidedOnboardingStage] = [
        .inactive, .practiceInterjection, .reviewTimeline, .optionalAI, .exportSession, .complete
    ]

    private func progress(
        steps: [String]? = nil,
        stage: String? = nil,
        dismissed: Bool = false
    ) -> OnboardingProgress {
        OnboardingProgress(storedSteps: steps, storedStage: stage, isCardDismissed: dismissed)
    }

    private func progress(stage: GuidedOnboardingStage, steps: Set<OnboardingStep> = []) -> OnboardingProgress {
        var value = progress(stage: stage.rawValue)
        value.mark(steps)
        return value
    }

    // MARK: What is stored, and how it loads

    /// Build 29 wrote these names. A changed raw value would reset a listener's tour or hide a step.
    func testStoredNamesAreTheOnesEarlierBuildsWrote() {
        XCTAssertEqual(OnboardingStep.allCases.map(\.rawValue), [
            "first_interjection", "reviewed_timeline", "exported_session",
            "added_own_source", "added_from_safari", "added_from_files", "added_podcast",
            "saw_first_margin_prompt", // added by #2852; earlier builds drop the name
            "heard_first_margin", // added by #4711; earlier builds drop the name
            "saved_from_share_sheet" // added by #5836; earlier builds drop the name
        ])
        XCTAssertEqual(OnboardingStep.core, [.firstInterjection, .reviewedTimeline], "#5873: exporting left the core loop")
        XCTAssertEqual(OnboardingStep.sourceExploration, [.addedOwnSource, .addedFromSafari, .addedFromFiles, .addedPodcast])
        XCTAssertEqual(allStages.map(\.rawValue), [
            "inactive", "practice_interjection", "review_timeline", "optional_ai", "export_session", "complete"
        ])
        XCTAssertEqual(OnboardingEvidenceClassifier.defaultSeededItemIDs, ["item-spoken-margins-overview", "guided-onboarding"])
    }

    func testUnknownStoredNamesAreDroppedAndAMissingOrUnknownStageReadsAsInactive() {
        let loaded = progress(steps: ["reviewed_timeline", "not_a_step", "", "First_Interjection"], stage: "not_a_stage")
        XCTAssertEqual(loaded.completedSteps, [.reviewedTimeline], "only exact names count")
        XCTAssertEqual(loaded.stage, .inactive)
        XCTAssertEqual(progress(stage: "").stage, .inactive)
        XCTAssertEqual(progress(stage: nil).stage, .inactive)
        XCTAssertEqual(progress(steps: nil).completedSteps, [])
        XCTAssertEqual(progress(steps: []).completedSteps, [])

        let known = progress(steps: ["added_podcast", "first_interjection"], stage: "review_timeline", dismissed: true)
        XCTAssertEqual(known.completedSteps, [.addedPodcast, .firstInterjection])
        XCTAssertEqual(known.stage, .reviewTimeline)
        XCTAssertTrue(known.isCardDismissed)
        XCTAssertFalse(progress().isCardDismissed)
    }

    /// #5873: the tour's "AI is optional" and "Open Session Export" stages are gone. A listener an older build left on
    /// either reads as having finished the tour, and nothing can put the tour back on one.
    func testRetiredStoredStagesReadAsComplete() {
        XCTAssertEqual(progress(stage: "optional_ai").stage, .complete)
        XCTAssertEqual(progress(stage: "export_session").stage, .complete)
        XCTAssertEqual(progress(stage: "optional_ai").storedStage, "complete")
        var value = progress()
        value.setStage(.optionalAI)
        XCTAssertEqual(value.stage, .complete)
        value.setStage(.exportSession)
        XCTAssertEqual(value.stage, .complete)
    }

    func testStoredFormsAreSortedRawValuesAndTheRawStage() {
        let value = progress(steps: ["reviewed_timeline", "added_podcast", "first_interjection", "added_own_source"], stage: "review_timeline")
        XCTAssertEqual(value.storedSteps, ["added_own_source", "added_podcast", "first_interjection", "reviewed_timeline"])
        XCTAssertEqual(value.storedStage, "review_timeline")
        XCTAssertEqual(progress().storedSteps, [])
        XCTAssertEqual(progress().storedStage, "inactive")
        // What a build stores, a build reads back unchanged.
        let again = progress(steps: value.storedSteps, stage: value.storedStage, dismissed: value.isCardDismissed)
        XCTAssertEqual(again, value)
    }

    // MARK: Marking steps

    func testMarkingReportsAChangeOnlyWhenTheSetGrew() {
        var value = progress()
        XCTAssertEqual(value.mark([.addedOwnSource, .addedFromFiles]), .steps)
        XCTAssertEqual(value.mark([.addedOwnSource]), [], "already there")
        XCTAssertEqual(value.mark([]), [], "nothing to add")
        XCTAssertEqual(value.mark([.addedOwnSource, .addedPodcast]), .steps, "one new step among old ones")
        XCTAssertEqual(value.completedSteps, [.addedOwnSource, .addedFromFiles, .addedPodcast])
        XCTAssertEqual(value.storedSteps, ["added_from_files", "added_own_source", "added_podcast"])
        XCTAssertEqual(value.stage, .inactive, "marking a step never moves the tour")
    }

    func testSettingTheStageAlwaysReportsAStageChange() {
        var value = progress(stage: "review_timeline")
        XCTAssertEqual(value.setStage(.reviewTimeline), .stage, "the same stage is still written")
        XCTAssertEqual(value.setStage(.complete), .stage)
        XCTAssertEqual(value.stage, .complete)
        XCTAssertEqual(value.completedSteps, [], "setting the stage marks nothing")
    }

    func testDismissingAndRestoringTheCardAlwaysReportACardChange() {
        var value = progress()
        XCTAssertEqual(value.dismissCard(), .card)
        XCTAssertTrue(value.isCardDismissed)
        XCTAssertEqual(value.dismissCard(), .card, "dismissing twice is still written")
        XCTAssertEqual(value.restoreCard(), .card)
        XCTAssertFalse(value.isCardDismissed)
        XCTAssertEqual(value.restoreCard(), .card)
        XCTAssertEqual(value.stage, .inactive)
        XCTAssertEqual(value.completedSteps, [])
    }

    // MARK: Each stage advances from exactly one stage

    func testSavingAMarginMarksTheStepAndAdvancesOnlyThePracticeStage() {
        for stage in allStages {
            var value = progress(stage: stage)
            let change = value.firstInterjectionSaved()
            XCTAssertTrue(value.isComplete(.firstInterjection), "from \(stage)")
            if stage == .practiceInterjection {
                XCTAssertEqual(value.stage, .reviewTimeline)
                XCTAssertEqual(change, [.steps, .stage])
            } else {
                XCTAssertEqual(value.stage, OnboardingProgress.liveStage(stage), "\(stage) stays where it is")
                XCTAssertEqual(change, .steps, "from \(stage)")
            }
        }
        var again = progress(stage: .reviewTimeline, steps: [.firstInterjection])
        XCTAssertEqual(again.firstInterjectionSaved(), [], "a second Margin changes nothing in the tour")
    }

    func testReviewingTheTimelineMarksTheStepAndAdvancesOnlyTheReviewStage() {
        for stage in allStages {
            var value = progress(stage: stage)
            let change = value.timelineReviewed()
            XCTAssertTrue(value.isComplete(.reviewedTimeline), "from \(stage)")
            if stage == .reviewTimeline {
                XCTAssertEqual(value.stage, .complete, "#5873: reviewing finishes the tour")
                XCTAssertEqual(change, [.steps, .stage])
            } else {
                XCTAssertEqual(value.stage, OnboardingProgress.liveStage(stage), "\(stage) stays where it is")
                XCTAssertEqual(change, .steps, "from \(stage)")
            }
        }
    }

    func testExportingMarksTheStepAndMovesNoStage() {
        for stage in allStages {
            var value = progress(stage: stage)
            let change = value.sessionExported()
            XCTAssertTrue(value.isComplete(.exportedSession), "from \(stage)")
            XCTAssertEqual(value.stage, OnboardingProgress.liveStage(stage), "\(stage) stays where it is")
            XCTAssertEqual(change, .steps, "from \(stage)")
        }
    }

    /// Pausing and finishing the tour both set `inactive`, from wherever the tour is.
    func testPausingOrFinishingMovesTheTourToInactiveFromAnyStage() {
        for stage in allStages {
            var value = progress(stage: stage, steps: [.firstInterjection])
            XCTAssertEqual(value.setStage(.inactive), .stage, "from \(stage)")
            XCTAssertEqual(value.stage, .inactive)
            XCTAssertEqual(value.completedSteps, [.firstInterjection], "the steps stay")
        }
    }

    // MARK: Queries

    func testTheCoreIsCompleteOnlyWhenBothCoreStepsAre() {
        XCTAssertFalse(progress().hasCompletedCore)
        XCTAssertEqual(progress().coreCompletedCount, 0)

        var value = progress()
        value.mark(Set(OnboardingStep.sourceExploration))
        XCTAssertFalse(value.hasCompletedCore, "source steps do not count")
        XCTAssertEqual(value.coreCompletedCount, 0)

        value.mark([.firstInterjection, .exportedSession])
        XCTAssertFalse(value.hasCompletedCore, "exporting is not a core step (#5873)")
        XCTAssertEqual(value.coreCompletedCount, 1)

        value.mark([.reviewedTimeline])
        XCTAssertTrue(value.hasCompletedCore)
        XCTAssertEqual(value.coreCompletedCount, 2)
        XCTAssertEqual(OnboardingStep.core.count, 2, "the Help card shows 'n of 2'")
    }

    func testTheCardShowsUnlessSuppressedFinishedOrDismissed() {
        var value = progress()
        XCTAssertTrue(value.shouldShowCard(suppressed: false))
        XCTAssertFalse(value.shouldShowCard(suppressed: true), "unit tests and UI tests never see it")

        value.mark([.firstInterjection, .exportedSession])
        XCTAssertTrue(value.shouldShowCard(suppressed: false), "one of two is not finished")

        var dismissed = progress()
        dismissed.dismissCard()
        XCTAssertFalse(dismissed.shouldShowCard(suppressed: false))
        dismissed.restoreCard()
        XCTAssertTrue(dismissed.shouldShowCard(suppressed: false))

        value.mark([.reviewedTimeline])
        XCTAssertFalse(value.shouldShowCard(suppressed: false), "finished")
    }

    func testTheCoachShowsOnlyDuringTheTourOnTheTourItem() {
        for stage in allStages {
            let value = progress(stage: stage)
            XCTAssertEqual(value.shouldShowCoach(guidedItemIsSelected: true), stage != .inactive, "\(stage)")
            XCTAssertFalse(value.shouldShowCoach(guidedItemIsSelected: false), "another item is selected: \(stage)")
        }
    }

    /// "Start or Resume Guided Tour" puts the tour where the listener left off. The chain asks the
    /// first missing core step, in order, and sends a finished tour back to the start.
    func testTheTourResumesAtTheFirstCoreStepNotYetDone() {
        let first = OnboardingStep.firstInterjection, reviewed = OnboardingStep.reviewedTimeline
        let exported = OnboardingStep.exportedSession
        let table: [(Set<OnboardingStep>, GuidedOnboardingStage)] = [
            ([], .practiceInterjection),
            ([first], .reviewTimeline),
            ([first, exported], .reviewTimeline),
            ([first, reviewed], .practiceInterjection),
            ([first, reviewed, exported], .practiceInterjection),
            ([reviewed], .practiceInterjection),
            ([exported], .practiceInterjection),
            ([reviewed, exported], .practiceInterjection)
        ]
        for (steps, expected) in table {
            var value = progress()
            value.mark(steps)
            XCTAssertEqual(value.tourResumeStage, expected, "steps \(steps.map(\.rawValue).sorted())")
            value.mark(Set(OnboardingStep.sourceExploration))
            XCTAssertEqual(value.tourResumeStage, expected, "source steps change nothing")
        }
    }

    // MARK: Library evidence (moved from the app's tests)

    func testSeededOnboardingItemsDoNotCountAsUserSourceEvidence() {
        let welcome = item(id: "item-spoken-margins-overview", mediaType: "text", externalReferenceType: "url")
        let guided = item(id: "guided-onboarding", mediaType: "guided_tour", externalReferenceType: "file")

        XCTAssertTrue(OnboardingEvidenceClassifier.sourceSteps(items: [welcome, guided]).isEmpty)
    }

    func testUserOwnedSourcesProduceTypedOnboardingEvidence() {
        let pasted = item(id: "pasted", mediaType: "text", externalReferenceType: nil)
        let webpage = item(id: "webpage", mediaType: "text", externalReferenceType: "url")
        let file = item(id: "file", mediaType: "pdf", externalReferenceType: "file")

        XCTAssertEqual(OnboardingEvidenceClassifier.sourceSteps(items: [pasted]), [.addedOwnSource])
        XCTAssertEqual(OnboardingEvidenceClassifier.sourceSteps(items: [webpage]), [.addedOwnSource, .addedFromSafari])
        XCTAssertEqual(OnboardingEvidenceClassifier.sourceSteps(items: [file]), [.addedOwnSource, .addedFromFiles])
        let transcript = item(id: "transcript", mediaType: "text", externalReferenceType: TranscriptItemText.referenceType)
        XCTAssertEqual(
            OnboardingEvidenceClassifier.sourceSteps(items: [transcript]), [.addedOwnSource, .addedFromFiles],
            "a transcript picked from Files counts as added from Files (#2997)")
    }

    /// Neighbours of the cases above: what makes an item count as "added from Safari" or "from Files".
    func testEvidenceDependsOnTheKindOfSourceAndIgnoresTheSeededItems() {
        let seeded = [
            item(id: "item-spoken-margins-overview", mediaType: "text", externalReferenceType: "url"),
            item(id: "guided-onboarding", mediaType: "guided_tour", externalReferenceType: "file")
        ]
        XCTAssertEqual(OnboardingEvidenceClassifier.sourceSteps(items: [Item]()), [])
        // Safari means a web page's text; a PDF fetched from a link is only "own source".
        let pdfFromLink = item(id: "paper", mediaType: "pdf", externalReferenceType: "url")
        XCTAssertEqual(OnboardingEvidenceClassifier.sourceSteps(items: [pdfFromLink]), [.addedOwnSource])
        // Files means a file reference, whatever the media type.
        let textFromFile = item(id: "notes", mediaType: "text", externalReferenceType: "file")
        XCTAssertEqual(OnboardingEvidenceClassifier.sourceSteps(items: [textFromFile]), [.addedOwnSource, .addedFromFiles])
        let audioFromFile = item(id: "talk", mediaType: "audio", externalReferenceType: "file")
        XCTAssertEqual(OnboardingEvidenceClassifier.sourceSteps(items: [audioFromFile]), [.addedOwnSource, .addedFromFiles])
        // A user's item among the seeded ones still counts; a user's page and file together give both.
        let webpage = item(id: "webpage", mediaType: "text", externalReferenceType: "url")
        XCTAssertEqual(OnboardingEvidenceClassifier.sourceSteps(items: seeded + [webpage]), [.addedOwnSource, .addedFromSafari])
        XCTAssertEqual(
            OnboardingEvidenceClassifier.sourceSteps(items: [webpage, textFromFile]),
            [.addedOwnSource, .addedFromSafari, .addedFromFiles]
        )
        // The classifier treats the ids it is given as the seeded ones.
        XCTAssertEqual(OnboardingEvidenceClassifier.sourceSteps(items: [webpage], seededItemIDs: ["webpage"]), [])
    }

    private func item(id: String, mediaType: String, externalReferenceType: String?) -> Item {
        Item(
            id: id,
            title: id,
            mediaType: mediaType,
            text: "Source text",
            externalReference: "source://\(id)",
            status: "ready",
            externalReferenceType: externalReferenceType
        )
    }

    // MARK: The first Margin prompt (#2852)

    func testThePromptShowsOnceAudioIsOnAndUntilItIsSeenOrAFirstMarginExists() {
        var value = progress()
        XCTAssertFalse(value.shouldShowFirstMarginPrompt(hasActiveSession: false, suppressed: false), "no audio yet")
        XCTAssertTrue(value.shouldShowFirstMarginPrompt(hasActiveSession: true, suppressed: false))
        XCTAssertFalse(value.shouldShowFirstMarginPrompt(hasActiveSession: true, suppressed: true), "tests")

        value.firstMarginPromptSeen()
        XCTAssertFalse(value.shouldShowFirstMarginPrompt(hasActiveSession: true, suppressed: false), "tapped or dismissed once")
        let reloaded = progress(steps: value.storedSteps)
        XCTAssertFalse(reloaded.shouldShowFirstMarginPrompt(hasActiveSession: true, suppressed: false), "and it stays seen")

        XCTAssertFalse(progress(steps: ["first_interjection"]).shouldShowFirstMarginPrompt(hasActiveSession: true, suppressed: false), "a Margin exists")
    }

    func testSeeingThePromptIsNotACoreStepAndDoesNotMoveTheTour() {
        var value = progress(stage: .practiceInterjection)
        value.firstMarginPromptSeen()
        XCTAssertEqual(value.stage, .practiceInterjection)
        XCTAssertEqual(value.coreCompletedCount, 0)
        XCTAssertFalse(value.hasCompletedCore)
    }
}
