package com.spokenmargins.app

import android.content.Intent
import android.net.Uri
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.test.core.app.ActivityScenario
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import java.io.File

/** A friend's file, handed over by Android itself: the real Activity, services and Swift core (#7259). */
@RunWith(RobolectricTestRunner::class)
class OpenFromOutsideTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun aTappedFriendsFileOpensTheArrivalScreen() {
        val packet = File(System.getProperty("repository.root")!!, "Contracts/fixtures/web-packets/app-parent.spokenmargins")
        val tapped = Intent(Intent.ACTION_VIEW, Uri.fromFile(packet), RuntimeEnvironment.getApplication(), MainActivity::class.java)
        ActivityScenario.launch<MainActivity>(tapped).use {
            // That file comes without its source, so the arrival screen asks for the listener's copy.
            compose.waitUntil(30_000) {
                compose.onAllNodesWithText("Add it to your Library").fetchSemanticsNodes().isNotEmpty()
            }
        }
    }
}
