package com.spokenmargins.recording

import android.content.Context
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

@RunWith(RobolectricTestRunner::class)
class RecordingServiceTest {
    /** Android kills an app that asks for a foreground service and stops it before it showed its notification. */
    @Test fun aRecordingOverBeforeTheServiceStartedStillShowsItsNotification() {
        val context: Context = RuntimeEnvironment.getApplication()
        RecordingService.start(context)
        RecordingService.stop(context)
        assertNull(shadowOf(RuntimeEnvironment.getApplication()).nextStoppedService)
        val service = Robolectric.buildService(RecordingService::class.java).create().startCommand(0, 1).get()
        assertTrue(shadowOf(service).lastForegroundNotification != null)
        assertTrue(shadowOf(service).isStoppedBySelf)
        assertFalse(shadowOf(service).isForegroundStopped)
    }
}
