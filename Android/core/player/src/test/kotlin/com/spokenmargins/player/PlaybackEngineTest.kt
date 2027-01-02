package com.spokenmargins.player

import com.spokenmargins.contracts.*
import com.spokenmargins.contracts.fakes.Samples
import kotlinx.coroutines.launch
import org.junit.Assert.*
import org.junit.Test

class PlaybackEngineTest {
    private val episode = Samples.episode.id
    private val article = Samples.article.id

    @Test fun startsFromTheSavedPlaceAndPrefersTheDownloadedFile() = rigTest(MemoryStore().apply {
        places[Samples.episode.id] = SavedPlace(positionMs = 600_000, durationMs = 2_520_000)
    }) {
        library.downloaded = "/downloads/salt"
        engine.play(episode)
        pass(1_000)
        assertEquals("/downloads/salt", (transport.source as Source.Recording).uri)
        assertEquals(601_000, state.positionMs)
        assertTrue(state.playing)
    }

    @Test fun anotherVoiceReadingIsSaidOnceUntilTheChosenOneIsBack() = rigTest {
        val why = "Kitten is reading because the phone's voice couldn't."
        transport.voiceNow = VoiceNow(why)
        engine.play(article)
        pass(1_000)
        assertEquals(why, state.notice)
        engine.dismissNotice()
        pass(1_000)
        assertNull("said, and OK'd", state.notice)
        transport.voiceNow = null // between one narration and the next
        pass(500)
        transport.voiceNow = VoiceNow(why)
        pass(500)
        assertNull(state.notice)
        transport.voiceNow = VoiceNow(null)
        pass(500)
        assertNull(state.notice)
        transport.voiceNow = VoiceNow(why)
        pass(500)
        assertEquals("it happened again", why, state.notice)
        engine.dismissNotice()
        transport.voiceNow = VoiceNow(why, "another")
        pass(500)
        assertEquals("another voice chosen, and it can't read either", why, state.notice)
    }

    @Test fun anItemHeardToItsEndStartsAgain() = rigTest(MemoryStore().apply {
        places[Samples.episode.id] = SavedPlace(positionMs = 2_520_000, durationMs = 2_520_000, finished = true)
    }) {
        engine.play(episode)
        assertEquals(0, state.positionMs)
    }

    @Test fun theLibraryKnowsWhereTheListenerIs() = rigTest(MemoryStore().apply {
        places[Samples.episode.id] = SavedPlace(positionMs = 1_000, durationMs = 2_520_000)
    }, withPlaces = true) {
        places.open[episode] = ListeningPlace("on-phone", mediaTimeMs = 600_000)
        engine.play(episode)
        pass(12_000)
        engine.pause()
        pass(100)
        assertEquals("the Library's place, not the player's own", 612_000, state.positionMs)
        assertTrue(places.saved.isNotEmpty() && places.saved.all { it.sessionId == "on-phone" && it.charStart == null })
        assertEquals(612_000L, places.saved.last().timeMs)

        engine.seekTo(2_519_000)
        engine.resume()
        pass(1_000)
        transport.listener?.onEnded()
        pass(100)
        assertTrue(places.saved.last().ended)
        engine.seekTo(4_000)
        pass(100)
        assertNull("hearing it again is a new listen", places.saved.last().sessionId)
    }

    @Test fun openingAndClosingAnItemIsNotListeningToIt() = rigTest(withPlaces = true) {
        places.open[article] = ListeningPlace("on-phone", charStart = 40)
        store.lastItemId = article
        engine.restore()
        engine.close()
        pass(1_000)
        assertTrue(places.saved.isEmpty())
    }

    @Test fun aLibraryThatCantBeReadLeavesThePlayersOwnPlace() = rigTest(MemoryStore().apply {
        places[Samples.episode.id] = SavedPlace(positionMs = 600_000, durationMs = 2_520_000)
    }, withPlaces = true) {
        places.broken = true
        engine.play(episode)
        pass(1_000)
        assertEquals(601_000, state.positionMs)
        assertEquals(1, places.apply { broken = false }.let { engine.pause(); pass(6_000); it.saved.size })
    }

    @Test fun ownSpokenMarginPlaysWhereItWasMadeThenTheSourceCarriesOnThere() = rigTest {
        margins.all.value = listOf(own(5_000))
        engine.play(episode)
        pass(5_250)
        assertEquals("own", state.playingMarginId)
        assertFalse(transport.playing)
        val heldAt = transport.positionMs
        pass(2_500)
        assertNull(state.playingMarginId)
        assertTrue(transport.playing)
        assertTrue("no jump back", transport.positionMs >= heldAt)
        pass(5_000)
        assertEquals("heard once", 1, voice.heard.size)
    }

    @Test fun aFriendsWrittenMarginIsChimedReadWithTheirNameAndMarkedHeard() = rigTest {
        margins.all.value = listOf(Margin("f", episode, place = MarginPlace(mediaTimeMs = 2_000), createdAt = "2026-12-23T00:00:00Z",
            text = "I don't buy this.", senderName = "Sam", heard = false))
        engine.play(episode)
        pass(2_300)
        assertEquals(MarginSound(chime = true, audioPath = null, speech = "Sam wrote: I don't buy this."), voice.heard.single())
        pass(2_500)
        assertTrue(margins.all.value.single().heard)
    }

    @Test fun ownWrittenMarginIsShownAndNothingStops() = rigTest {
        margins.all.value = listOf(Margin("w", episode, place = MarginPlace(mediaTimeMs = 2_000), createdAt = "2026-12-23T00:00:00Z", text = "Mine"))
        engine.play(episode)
        pass(2_300)
        assertEquals("w", state.arrivedMarginId)
        assertTrue(transport.playing)
        assertTrue(voice.heard.isEmpty())
        pass(31_000)
        assertNull(state.arrivedMarginId)
    }

    @Test fun skippingAMarginThatStartedByItselfPlaysOn() = rigTest {
        margins.all.value = listOf(own(1_000))
        engine.play(episode)
        pass(1_300)
        engine.stopMargin()
        assertTrue(transport.playing)
        assertNull(state.playingMarginId)
    }

    @Test fun stoppingAMarginTheListenerAskedForLeavesTheSourcePaused() = rigTest {
        margins.all.value = listOf(own(900_000))
        engine.play(episode)
        engine.playMargin("own")
        pass(300)
        assertEquals("own", state.playingMarginId)
        engine.stopMargin()
        assertFalse(transport.playing)
        assertFalse(state.playing)
    }

    @Test fun aMarginPlayedOverAPausedSourceLeavesItPaused() = rigTest {
        margins.all.value = listOf(own(900_000))
        engine.play(episode)
        engine.pause()
        engine.playMargin("own")
        pass(3_000)
        assertEquals(1, voice.heard.size)
        assertFalse(transport.playing)
    }

    @Test fun pausingDuringAMarginPausesTheVoiceAndPlayResumesTheVoice() = rigTest {
        margins.all.value = listOf(own(1_000))
        engine.play(episode)
        pass(1_300)
        engine.pause()
        pass(10_000)
        assertEquals("own", state.playingMarginId)
        assertTrue(voice.paused)
        assertFalse(state.playing)
        engine.resume()
        assertFalse(transport.playing)
        pass(2_500)
        assertTrue(transport.playing)
    }

    @Test fun savingAMarginStepsBackThreeSecondsAndDoesNotReplayItAtOnce() = rigTest {
        engine.play(episode)
        pass(10_000)
        val place = engine.beginCapture()
        assertEquals(10_000L, place.mediaTimeMs)
        assertFalse(transport.playing)
        margins.all.value = listOf(own(10_000))
        engine.endCapture()
        assertEquals(7_000, transport.positionMs)
        assertTrue(transport.playing)
        pass(5_000)
        assertTrue("the new Margin must not play straight back", voice.heard.isEmpty())
    }

    @Test fun cancellingACaptureReturnsToTheExactPlaceAndAPausedSourceStaysPaused() = rigTest {
        engine.play(episode)
        pass(10_000)
        engine.pause()
        engine.beginCapture()
        engine.cancelCapture()
        assertEquals(10_000, transport.positionMs)
        assertFalse(transport.playing)
    }

    @Test fun afterAMarginOnAnArticleReadingStartsAtTheSentence() = rigTest {
        engine.play(article)
        pass(4_500) // character 45, inside "The sea was the first clock."
        val place = engine.beginCapture()
        assertEquals(45, place.charStart)
        engine.endCapture()
        assertEquals(Samples.articleText.indexOf("The sea") * 100L, transport.positionMs)
    }

    @Test fun aShortInterruptionResumesAFewSecondsBack() = rigTest {
        engine.play(episode)
        pass(20_000)
        engine.onFocusLost(transient = true)
        assertFalse(transport.playing)
        pass(10_000)
        engine.onFocusGained()
        pass(0)
        assertTrue(transport.playing)
        assertEquals(17_000, transport.positionMs)
    }

    @Test fun nothingResumesAfterAPermanentLossUnpluggedHeadphonesOrAPauseDuringTheInterruption() = rigTest {
        engine.play(episode)
        for (stop in listOf<() -> Unit>(
            { engine.onFocusLost(transient = false) },
            { engine.onBecomingNoisy() },
            { engine.onFocusLost(transient = true); engine.pause() },
        )) {
            engine.resume()
            stop()
            engine.onFocusGained()
            pass(1_000)
            assertFalse(transport.playing)
        }
    }

    @Test fun aMarginTheSystemPausedCarriesOnButOneTheListenerPausedDoesNot() = rigTest {
        margins.all.value = listOf(own(1_000))
        engine.play(episode)
        pass(1_300)
        engine.onFocusLost(transient = true)
        assertTrue(voice.paused)
        engine.onFocusGained()
        assertFalse(voice.paused)
        engine.onFocusLost(transient = true)
        engine.onBecomingNoisy()
        engine.onFocusGained()
        assertTrue(voice.paused)
    }

    @Test fun playRightAfterChoosingAnItemStartsThatItemAndPauseStopsItStarting() = rigTest {
        engine.play(episode)
        engine.pause()
        library.textDelay = 1_000
        scope.launch { engine.play(article) }
        pass(0)
        engine.resume()
        assertFalse("the item being replaced must not start", transport.playing)
        engine.pause()
        pass(2_000)
        assertEquals(article, state.itemId)
        assertFalse(transport.playing)
    }

    @Test fun skippingOneOfTwoMarginsAtASpotGoesToTheOther() = rigTest {
        margins.all.value = listOf(own(1_000, "one"), own(1_000, "two"))
        engine.play(episode)
        pass(1_300)
        val first = state.playingMarginId
        engine.stopMargin()
        pass(100)
        assertNotNull(state.playingMarginId)
        assertNotEquals(first, state.playingMarginId)
        assertFalse(transport.playing)
    }

    @Test fun seekingPastAMarginTheListenerPausedStaysPaused() = rigTest {
        margins.all.value = listOf(own(1_000))
        engine.play(episode)
        pass(1_300)
        engine.pause()
        engine.seekTo(50_000)
        assertNull(state.playingMarginId)
        assertFalse(transport.playing)
    }

    @Test fun refusedFocusPlaysNothingAndSaysSo() = rigTest {
        focus.allow = false
        engine.play(episode)
        assertFalse(transport.playing)
        assertFalse(state.playing)
        assertNotNull(state.error)
    }

    @Test fun theNextQueuedItemStartsAndOneThatIsGoneIsSkipped() = rigTest {
        engine.play(episode)
        engine.setQueue(listOf("deleted", article, episode))
        assertEquals("what is playing is never queued", listOf("deleted", article), state.queue)
        transport.listener!!.onEnded()
        pass(0)
        assertEquals(article, state.itemId)
        assertTrue(state.playing)
        assertEquals(emptyList<String>(), state.queue)
        assertTrue(library.items.value.first { it.id == episode }.finished)
    }

    @Test fun endOfItemTimerStopsThereAndKeepsTheQueue() = rigTest {
        engine.play(episode)
        engine.setQueue(listOf(article))
        engine.sleepAtEndOfItem()
        assertTrue(state.sleepsAtEndOfItem)
        transport.listener!!.onEnded()
        pass(0)
        assertEquals(episode, state.itemId)
        assertEquals(listOf(article), state.queue)
        assertEquals("Stopped at the end of the episode.", state.notice)
        assertFalse(state.sleepsAtEndOfItem)
    }

    @Test fun aMinutesTimerCarriesIntoTheNextItem() = rigTest {
        engine.play(episode)
        engine.setQueue(listOf(article))
        engine.setSleepTimer(15)
        val endsAt = state.sleepTimerEndsAtMs
        transport.listener!!.onEnded()
        pass(0)
        assertEquals(article, state.itemId)
        assertEquals(endsAt, state.sleepTimerEndsAtMs)
    }

    @Test fun aMinutesTimerFadesThenPauses() = rigTest {
        engine.play(episode)
        engine.setSleepTimer(1)
        pass(55_000)
        assertTrue(transport.loudness in 0.3f..0.7f)
        pass(6_000)
        assertFalse(transport.playing)
        assertEquals(1f, transport.loudness)
        assertEquals("Sleep timer paused playback.", state.notice)
        assertNull(state.sleepTimerEndsAtMs)
    }

    @Test fun aTimerThatRunsOutWhileRecordingPausesAfterwards() = rigTest {
        engine.play(episode)
        engine.setSleepTimer(1)
        pass(30_000)
        engine.beginCapture()
        pass(60_000)
        engine.endCapture()
        assertFalse(transport.playing)
        assertEquals("Sleep timer paused playback.", state.notice)
    }

    @Test fun endOfChapterStopsAtTheNextChapter() = rigTest {
        engine.play(episode) // chapters at 0, 640 s and 1500 s
        pass(1_000)
        engine.sleepAtEndOfChapter()
        pass(0)
        assertTrue(state.sleepsAtEndOfChapter)
        pass(640_000)
        assertFalse(transport.playing)
        assertEquals("Paused at the end of the chapter.", state.notice)
    }

    @Test fun chapterButtonsMoveBetweenChapters() = rigTest {
        engine.play(episode)
        engine.nextChapter()
        pass(0)
        assertEquals(640_000, transport.positionMs)
        engine.nextChapter()
        pass(0)
        engine.previousChapter()
        pass(0)
        assertEquals(640_000, transport.positionMs)
    }

    @Test fun speedIsKeptInQuarterStepsWithinTheRange() = rigTest {
        engine.setSpeed(1.6f)
        assertEquals(1.5f, state.speed)
        assertEquals(1.5f, store.speed)
        engine.setSpeed(9f)
        assertEquals(2f, transport.rate)
    }

    @Test fun afterARelaunchTheLastItemComesBackPausedWithoutTakingAudio() = rigTest(MemoryStore().apply {
        lastItemId = Samples.episode.id
        places[Samples.episode.id] = SavedPlace(positionMs = 90_000, durationMs = 2_520_000)
    }) {
        engine.restore()
        pass(1_000)
        assertEquals(episode, state.itemId)
        assertEquals(90_000, state.positionMs)
        assertFalse(state.playing)
        assertEquals(0, focus.requests)
    }

    @Test fun thePlaceIsSavedWhilePlayingAndOnPause() = rigTest {
        engine.play(episode)
        pass(12_000)
        assertTrue(store.places.getValue(episode).positionMs >= 9_000)
        engine.pause()
        assertEquals(12_000, store.places.getValue(episode).positionMs)
    }

    @Test fun aListenBackEpisodePlaysByItsChaptersAndLeavesNoTrace() = rigTest {
        engine.play(episode)
        pass(8_000)
        engine.setQueue(listOf(article))
        engine.playEpisode("/cache/back.m4a", "Listen back", listOf(Chapter("m1", "One", startMs = 0), Chapter("m2", "Two", startMs = 4_000)))
        assertEquals("listen-back", state.itemId)
        assertTrue(state.playing)
        assertEquals(8_000, store.places.getValue(episode).positionMs)
        engine.nextChapter()
        pass(0)
        assertEquals(4_000, state.positionMs)
        pass(6_000)
        transport.listener!!.onEnded()
        pass(0)
        assertEquals("the queue doesn't start", "listen-back", state.itemId)
        assertEquals(listOf(article), state.queue)
        assertNull(store.places["listen-back"])
        assertEquals(episode, store.lastItemId)
        assertFalse(library.items.value.any { it.id == "listen-back" })
        engine.play(episode)
        assertEquals(8_000, state.positionMs)
    }

    @Test fun skipsUseTheListenersLengths() = rigTest {
        settings.settings.value = settings.settings.value.copy(skipForwardSeconds = 45, skipBackSeconds = 10)
        engine.play(episode)
        pass(20_000)
        engine.skipForward()
        assertEquals(65_000, transport.positionMs)
        engine.skipBack()
        assertEquals(55_000, transport.positionMs)
        engine.play(article)
        engine.skipForward()
        pass(0)
        assertEquals(Samples.articleText.indexOf("The sea") * 100L, transport.positionMs)
    }

    @Test fun aNewDefaultSpeedReplacesTheOnePickedBefore() = rigTest {
        pass(0)
        engine.setSpeed(2f)
        settings.settings.value = settings.settings.value.copy(displayName = "Cole")
        pass(0)
        assertEquals("another setting leaves the speed", 2f, state.speed)
        settings.settings.value = settings.settings.value.copy(defaultSpeed = 1.25f)
        pass(0)
        assertEquals(1.25f, transport.rate)
    }

    @Test fun mixingIsOfferedOnlyWhenChosenAndEndsWithTheItem() = rigTest {
        engine.play(episode)
        engine.setMix(true)
        assertFalse("not offered in Settings", state.mixing)
        preferences.value = PlayerPreferences(offerMix = true)
        pass(0)
        engine.setMix(true)
        engine.setLowerOtherAudio(true)
        engine.setVoiceLevel(0.5f)
        assertEquals(Share.MixAndLower, focus.share)
        assertEquals(0.5f, transport.loudness)
        engine.play(article)
        assertFalse(state.mixing)
        assertEquals(Share.Alone, focus.share)
        assertEquals(1f, transport.loudness)
    }

    @Test fun aDoublePressSkipsUnlessGivenToMargins() = rigTest {
        engine.play(episode)
        engine.onHeadphoneDoublePress()
        assertEquals(15_000, transport.positionMs)
        preferences.value = PlayerPreferences(doublePressMarks = true)
        pass(0)
        engine.onHeadphoneDoublePress()
        pass(0)
        assertEquals(listOf(episode), marks)
    }

    private fun Rig.recordByDoublePress() {
        settings.settings.value = settings.settings.value.copy(headphoneDoublePressAddsMargin = true)
        pass(0)
        engine.onHeadphoneDoublePress()
        pass(0)
    }

    @Test fun stopMarginOrACallEndsAHeadphoneRecording() = rigTest {
        engine.play(episode)
        pass(10_000)
        recordByDoublePress()
        assertEquals("the recorder knows where it belongs", MarginDraft(episode, MarginPlace(mediaTimeMs = 10_000)), recorder.draft)
        scope.launch { recorder.end(StopReason.Phrase) }
        pass(0)
        assertFalse(engine.recordingFromHeadphones)
        assertTrue(transport.playing)
        engine.pause()
        assertFalse("the next press is not taken for the recording's", engine.recordingFromHeadphones)
    }

    @Test fun aDoublePressOffScreenDoesNotTouchTheMicrophone() = rigTest {
        engine.play(episode)
        inFront = false
        recordByDoublePress()
        assertNull(recorder.draft)
        assertTrue(transport.playing)
        assertEquals("Open Spoken Margins to record a Margin.", state.notice)
    }

    @Test fun aRefusedMicrophoneCarriesOn() = rigTest {
        engine.play(episode)
        recorder.refuses = true
        recordByDoublePress()
        assertFalse(engine.recordingFromHeadphones)
        assertTrue(transport.playing)
    }

    @Test fun aDoublePressRecordsAMarginAndTheNextPressSavesIt() = rigTest {
        settings.settings.value = settings.settings.value.copy(headphoneDoublePressAddsMargin = true)
        engine.play(episode)
        pass(10_000)
        engine.onHeadphoneDoublePress()
        pass(0)
        assertTrue(recorder.state.value.recording)
        assertTrue(engine.recordingFromHeadphones)
        assertFalse(transport.playing)
        engine.onHeadphoneDoublePress()
        pass(0)
        assertFalse(recorder.state.value.recording)
        assertEquals(10_000L, recorder.saved.single().place.mediaTimeMs)
        assertTrue(transport.playing)
    }

    @Test fun aSleepTimerWarnsOnceAMinuteBefore() = rigTest {
        engine.play(episode)
        engine.setSleepTimer(2)
        pass(50_000)
        assertEquals(0, warnings)
        pass(30_000)
        assertEquals(1, warnings)
    }

    @Test fun closingUnloadsAndKeepsThePlace() = rigTest {
        engine.play(episode)
        pass(8_000)
        engine.close()
        assertNull(state.itemId)
        assertNull(store.lastItemId)
        assertEquals(8_000, store.places.getValue(episode).positionMs)
        assertFalse(transport.playing)
    }

    @Test
    fun aLoadWhoseCallerGoesAwayStillFinishes() = rigTest {
        library.textDelay = 100
        val caller = scope.launch { engine.play(Samples.article.id) }
        pass(10)
        caller.cancel()
        pass(200)
        assertEquals(Samples.article.id, state.itemId)
        assertTrue(state.playing)
    }

    @Test
    fun restoreWaitsForTheLoadAlreadyUnderWay() = rigTest(MemoryStore().apply { lastItemId = Samples.article.id }) {
        library.textDelay = 100
        var seen: String? = null
        scope.launch { engine.restore() }
        pass(10)
        scope.launch {
            engine.restore()
            seen = state.itemId
        }
        pass(200)
        assertEquals(Samples.article.id, seen)
    }

    private fun friends(vararg at: Long) = at.mapIndexed { index, ms ->
        Margin("f$index", episode, place = MarginPlace(mediaTimeMs = ms), createdAt = "2026-12-23T00:00:0${index}Z",
            audioPath = "/m/$index.m4a", senderName = "Sam", heard = false)
    }

    @Test fun hearThemFirstPlaysEachAfterItsLeadInThenReturns() = rigTest {
        store.savePlace(episode, SavedPlace(200_000, null, 1_800_000, false))
        margins.all.value = friends(60_000, 120_000)
        engine.reviewMargins(episode, listOf("f0", "f1"), thenContinue = true)
        assertEquals(40_000L, transport.positionMs)
        assertTrue(transport.playing)
        pass(20_300)
        assertEquals("f0", (engine.mode as Mode.InMargin).id)
        pass(2_300)
        assertTrue("the second one's run-up", transport.positionMs in 100_000L..101_000L)
        assertEquals("the saved place is not the review's", 200_000L, store.place(episode)!!.positionMs)
        pass(22_500)
        assertTrue("back where the listener was", transport.positionMs in 200_000L..202_000L)
        assertTrue(transport.playing)
        assertEquals(2, voice.heard.size)
    }

    @Test fun hearThemFirstCanPauseAtTheEnd() = rigTest {
        margins.all.value = friends(30_000)
        engine.reviewMargins(episode, listOf("f0"), thenContinue = false)
        pass(23_000)
        assertFalse(transport.playing)
        assertEquals(0L, transport.positionMs)
    }

    @Test fun movingDuringAReviewEndsIt() = rigTest {
        margins.all.value = friends(30_000)
        engine.reviewMargins(episode, listOf("f0"), thenContinue = false)
        engine.seekTo(500_000)
        pass(40_000)
        assertTrue(transport.playing)
        assertTrue(voice.heard.isEmpty())
        assertTrue(store.place(episode)!!.positionMs >= 500_000)
    }

    @Test fun listenWithoutThemGoesPastAndLeavesThemUnheard() = rigTest {
        margins.all.value = friends(2_000)
        engine.playWithout(episode, listOf("f0"))
        pass(5_000)
        assertTrue(voice.heard.isEmpty())
        assertTrue(transport.playing)
        assertFalse(margins.all.value.single().heard)
    }

    private fun friend(id: String, ms: Long? = null, char: Int? = null, item: String = Samples.episode.id) = Margin(
        id, item, place = MarginPlace(mediaTimeMs = ms, charStart = char), createdAt = "2026-12-23T00:00:00Z",
        audioPath = "/m/$id.m4a", senderName = "Sam", heard = false)

    @Test fun aMarginInTheLastStretchPlaysBeforeTheItemFinishes() = rigTest {
        margins.all.value = listOf(friend("end", ms = 2_520_000))
        engine.play(episode, MarginPlace(mediaTimeMs = 2_000_000))
        pass(500)
        transport.listener!!.onEnded()
        transport.listener!!.onEnded() // the narration's end can be told twice
        pass(100)
        assertEquals("end", (engine.mode as Mode.InMargin).id)
        assertNull("not finished while it speaks", state.notice)
        pass(3_000)
        assertEquals(1, voice.heard.size)
        assertFalse(state.playing)
        assertTrue(store.places.getValue(episode).finished)
    }

    @Test fun aMarginInTheLastSentenceOfTextPlays() = rigTest {
        margins.all.value = listOf(friend("late", char = 40, item = article))
        engine.play(article)
        pass(500)
        transport.listener!!.onEnded()
        pass(3_000)
        assertEquals(1, voice.heard.size)
    }

    @Test fun playAfterAnErrorLoadsTheSourceAgain() = rigTest {
        engine.play(episode)
        pass(30_000)
        transport.listener!!.onError("No connection.")
        assertFalse(transport.playing)
        assertEquals(30_000L, store.places.getValue(episode).positionMs)
        val loads = transport.loads
        engine.resume()
        assertEquals(loads + 1, transport.loads)
        assertTrue(transport.playing)
        assertEquals(30_000L, transport.positionMs)
        assertNull(state.error)
    }

    @Test fun anAudiobooksFileAddressIsAFile() = rigTest {
        library.address = "file:///data/books/The%20Sea.m4b"
        assertEquals("/data/books/The Sea.m4b", engine.localAudio(episode))
    }

    @Test fun anEpisodeWithNoAudioSaysSo() = rigTest {
        library.address = null
        engine.play(episode)
        assertEquals("This item can't be played.", state.error)
    }

    @Test fun aReviewKeepsThePlaceAsOfWhenItBegan() = rigTest {
        margins.all.value = listOf(friend("f", ms = 60_000))
        engine.play(episode)
        pass(9_000)
        engine.reviewMargins(episode, listOf("f"), thenContinue = false)
        assertEquals(9_000L, store.places.getValue(episode).positionMs)
    }

    @Test fun aMarkThatFailsIsToldAndNothingCrashes() = rigTest {
        preferences.value = PlayerPreferences(doublePressMarks = true)
        engine.play(episode)
        pass(0)
        markFails = true
        engine.onHeadphoneDoublePress()
        pass(0)
        assertEquals("That spot couldn't be marked.", state.notice)
    }

    @Test fun hearNoteReadsTheFootnoteAndCarriesOn() = rigTest {
        engine.play(article)
        pass(1_000)
        transport.listener!!.onCue("3")
        assertEquals(FootnoteOffer("3"), state.footnote)
        val at = transport.positionMs
        engine.hearNote()
        pass(100)
        assertEquals(FootnoteOffer("3", reading = true), state.footnote)
        assertNull("a note is not a Margin", state.playingMarginId)
        assertFalse(transport.playing)
        pass(2_500)
        assertEquals("/notes/3.wav", voice.heard.single().audioPath)
        assertEquals(listOf("3"), notes.heard)
        assertTrue(transport.playing)
        assertTrue(transport.positionMs >= at)
    }

    @Test fun stopNoteLeavesItUnheardAndTheOfferGoesAway() = rigTest {
        engine.play(article)
        transport.listener!!.onCue("3")
        engine.hearNote()
        pass(100)
        engine.stopNote()
        assertTrue(transport.playing)
        assertTrue(notes.heard.isEmpty())
        engine.seekToChar(1)
        assertNull(state.footnote)
    }

    @Test fun aLongWrittenMarginIsSpokenInPartsThatLoseNothing() {
        val words = "One two three. " .repeat(20) + "x".repeat(90)
        val parts = spokenParts(words, 50)
        assertTrue(parts.all { it.length <= 50 })
        assertEquals(words, parts.joinToString(""))
        assertTrue(parts.first().endsWith("."))
    }

    @Test fun chaptersThatCantBeReadDoNotCrash() = rigTest {
        engine.play(episode)
        library.chaptersFail = true
        engine.nextChapter()
        pass(0)
        assertEquals("The chapters couldn't be read.", state.notice)
    }
}
